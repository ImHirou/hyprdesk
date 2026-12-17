// SPDX-License-Identifier: GPL-3.0-or-later
// hyprdesk-media: a video or a picture on a layer-shell surface of an exact box (libmpv).
//
//   hyprdesk-media --output eDP-1 --layer bottom --namespace hyprdesk:clip@eDP-1
//                  --box 192,108,768,864 [--fit cover|contain|fill] [--fill '#0E0819:0.35']
//                  [--opaque] [--sound] [--volume 50] [--no-loop] [--speed 1.0] [--hwdec vaapi]
//                  [--fps 30] [--ytdl-format F] [--ytdl-sort S] [--interactive] [--on-click CMD]
//                  [--ipc PATH]
//                  [--card [--radius R] [--padding P] [--border W:COLOR] [--shadow S:COLOR]
//                   [--margin T,R,B,L]]
//                  [--mpv name=value]… [--hidden] [--paused] [--verbose] -- SRC
//
// Signals: USR1 pause, USR2 resume, RTMIN hide (pause + remove the surface), RTMIN+1 show
// (the surface comes back, still paused), TERM/INT/HUP quit.
//
// The surface covers only the box (anchored top-left, exclusive zone -1, so margins count
// from the monitor's corner); with --card also --margin around it, room for the shadow. Without --interactive its input region is empty: clicks go
// through. A frame is drawn only when mpv has a new one and the compositor asked for it
// (frame callback); on pause mpv decodes nothing and nothing is drawn. The main loop sleeps
// in poll() without a timeout.
//
// --card (SPEC §9.2): mpv draws into a texture of the content rect (the box inside the
// border and the padding); a shader (card.h) puts it on a rounded card with a fill (--fill),
// a border and a shadow. Without --card mpv draws straight into the surface, as before.
//
// Parts of the EGL/libmpv setup follow mpvpaper (GPL-3.0, https://github.com/GhostNaN/mpvpaper).

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/signalfd.h>
#include <sys/timerfd.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <linux/input-event-codes.h>

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GL/glcorearb.h>
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <wayland-client.h>
#include <wayland-egl.h>

#define CARD_GLSL
#include "card.h"
#include "cursor-shape-v1-client-protocol.h"
#include "fractional-scale-v1-client-protocol.h"
#include "viewporter-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"

extern char **environ;

#define MAX_OUTPUTS 16
#define MAX_MPV_OPTS 64

// --- options -----------------------------------------------------------------------------------

static struct {
    const char *output, *ns, *src, *fit, *hwdec, *ytdl_format, *ytdl_sort, *ipc, *on_click, *speed;
    uint32_t layer;
    int x, y, w, h;
    bool sound, loop, interactive, opaque, verbose, hidden, paused;
    int volume, fps;
    char fill[12]; // "#AARRGGBB" for mpv's background-color
    const char *fill_arg;
    const char *mpv[MAX_MPV_OPTS];
    int n_mpv;
    struct card card;
} O = {
    .ns = "hyprdesk-media",
    .fit = "cover",
    .hwdec = "vaapi",
    .layer = ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM,
    .loop = true,
    .volume = 50,
    .fill = "#00000000",
};

// --- state -------------------------------------------------------------------------------------

struct output {
    struct wl_output *wl;
    uint32_t global;
    char *name;
    int32_t scale;
};

static struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct wp_viewporter *viewporter;
    struct wp_fractional_scale_manager_v1 *fsm;
    struct wp_cursor_shape_manager_v1 *cursor_mgr;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wp_cursor_shape_device_v1 *cursor_dev;
    struct output outputs[MAX_OUTPUTS];
    int n_outputs;
    struct output *out;

    // the surface: exists while shown
    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer_surface;
    struct wp_viewport *viewport;
    struct wp_fractional_scale_v1 *fscale;
    struct wl_egl_window *egl_window;
    EGLSurface egl_surface;
    struct wl_callback *frame_cb;
    int width, height;   // logical size from configure
    int scale120;        // preferred fractional scale × 120 (0: unknown)
    int buf_w, buf_h;
    bool redraw;

    EGLDisplay egl_display;
    EGLConfig egl_config;
    EGLContext egl_context;

    // --card: mpv draws into tex (content size), the card shader puts it on the surface
    GLuint fbo, tex, prog, vao;
    int tex_w, tex_h;
    GLint u_size, u_tex, u_card, u_content, u_radius, u_border, u_shadow, u_fill, u_border_c, u_shadow_c;

    mpv_handle *mpv;
    mpv_render_context *mpv_gl;
    int mpv_fd, render_fd, sig_fd, timer_fd;
    uint64_t last_frame_ns;

    bool paused, hidden, quit;
    int exit_code;
} S = {.egl_surface = EGL_NO_SURFACE, .mpv_fd = -1, .render_fd = -1, .sig_fd = -1, .timer_fd = -1};

// --- helpers -----------------------------------------------------------------------------------

static void say(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "hyprdesk-media %s: ", O.ns);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
}

static void die(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "hyprdesk-media %s: ", O.ns);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
    exit(1);
}

static uint64_t now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

static void poke_fd(int fd) {
    uint64_t one = 1;
    ssize_t r = write(fd, &one, sizeof(one));
    (void)r;
}

static void drain_fd(int fd) {
    uint64_t v;
    ssize_t r = read(fd, &v, sizeof(v));
    (void)r;
}

static void usage(void) {
    fputs("usage: hyprdesk-media --box X,Y,W,H [--output NAME] [--layer background|bottom|top|overlay]\n"
          "         [--namespace NS] [--fit cover|contain|fill] [--fill '#RRGGBB[:ALPHA]'] [--opaque]\n"
          "         [--sound] [--volume N] [--no-loop] [--speed X] [--hwdec H] [--fps N]\n"
          "         [--ytdl-format F] [--ytdl-sort S] [--interactive] [--on-click CMD] [--ipc PATH]\n"
          "         [--card [--radius R] [--padding P] [--border W:COLOR] [--shadow S:COLOR]\n"
          "                 [--margin T,R,B,L]]\n"
          "         [--mpv name=value]... [--hidden] [--paused] [--verbose] -- SRC\n"
          "signals: USR1 pause, USR2 resume, RTMIN hide, RTMIN+1 show, TERM quit\n",
          stderr);
}

static int parse_int(const char *s, const char *what) {
    char *end;
    errno = 0;
    long v = strtol(s, &end, 10);
    if (errno || *end || v < -1000000 || v > 1000000)
        die("%s: not a number: %s", what, s);
    return (int)v;
}

// "#RRGGBB" or "#RRGGBB:0.35" → "#AARRGGBB"
static void parse_fill(const char *s) {
    unsigned rgb;
    double alpha = 1.0;
    char tail[32] = "";
    if (sscanf(s, "#%6x%31s", &rgb, tail) < 1 || strlen(s) < 7)
        die("--fill: expected #RRGGBB[:ALPHA], got %s", s);
    if (tail[0]) {
        char *end;
        if (tail[0] != ':')
            die("--fill: expected #RRGGBB[:ALPHA], got %s", s);
        alpha = strtod(tail + 1, &end);
        if (*end || alpha < 0 || alpha > 1)
            die("--fill: alpha must be 0..1, got %s", tail + 1);
    }
    snprintf(O.fill, sizeof(O.fill), "#%02X%06X", (unsigned)lround(alpha * 255), rgb & 0xFFFFFFu);
}

static void parse_args(int argc, char **argv) {
    int i = 1;
    for (; i < argc; i++) {
        const char *a = argv[i];
#define NEXT() (i + 1 < argc ? argv[++i] : (die("%s needs a value", a), (char *)NULL))
        if (!strcmp(a, "--")) {
            i++;
            break;
        } else if (!strcmp(a, "--output")) {
            O.output = NEXT();
        } else if (!strcmp(a, "--namespace")) {
            O.ns = NEXT();
        } else if (!strcmp(a, "--layer")) {
            const char *l = NEXT();
            if (!strcmp(l, "background"))
                O.layer = ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND;
            else if (!strcmp(l, "bottom"))
                O.layer = ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM;
            else if (!strcmp(l, "top"))
                O.layer = ZWLR_LAYER_SHELL_V1_LAYER_TOP;
            else if (!strcmp(l, "overlay"))
                O.layer = ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY;
            else
                die("--layer: background, bottom, top or overlay, got %s", l);
        } else if (!strcmp(a, "--box")) {
            const char *b = NEXT();
            char tail;
            if (sscanf(b, "%d,%d,%d,%d%c", &O.x, &O.y, &O.w, &O.h, &tail) != 4 || O.w <= 0 || O.h <= 0 ||
                O.x < 0 || O.y < 0)
                die("--box: expected X,Y,W,H (W, H > 0), got %s", b);
        } else if (!strcmp(a, "--fit")) {
            O.fit = NEXT();
            if (strcmp(O.fit, "cover") && strcmp(O.fit, "contain") && strcmp(O.fit, "fill"))
                die("--fit: cover, contain or fill, got %s", O.fit);
        } else if (!strcmp(a, "--fill")) {
            O.fill_arg = NEXT();
        } else if (!strcmp(a, "--card")) {
            O.card.on = true;
        } else if (!strcmp(a, "--radius") || !strcmp(a, "--padding")) {
            const char *v = NEXT();
            char *end;
            double d = strtod(v, &end);
            if (*end || end == v || d < 0 || d > 1000)
                die("%s: expected a number 0..1000, got %s", a, v);
            *(!strcmp(a, "--radius") ? &O.card.radius : &O.card.padding) = d;
        } else if (!strcmp(a, "--border")) {
            const char *b = NEXT();
            if (!card_parse_size_color(b, &O.card.border, O.card.border_rgba))
                die("--border: expected W:COLOR, got %s", b);
        } else if (!strcmp(a, "--shadow")) {
            const char *v = NEXT();
            if (!card_parse_size_color(v, &O.card.shadow, O.card.shadow_rgba))
                die("--shadow: expected S:COLOR, got %s", v);
        } else if (!strcmp(a, "--margin")) {
            const char *m = NEXT();
            if (!card_parse_margin(m, O.card.margin))
                die("--margin: expected T,R,B,L (0..1000), got %s", m);
        } else if (!strcmp(a, "--opaque")) {
            O.opaque = true;
        } else if (!strcmp(a, "--sound")) {
            O.sound = true;
        } else if (!strcmp(a, "--volume")) {
            O.volume = parse_int(NEXT(), "--volume");
        } else if (!strcmp(a, "--no-loop")) {
            O.loop = false;
        } else if (!strcmp(a, "--speed")) {
            O.speed = NEXT();
        } else if (!strcmp(a, "--hwdec")) {
            O.hwdec = NEXT();
        } else if (!strcmp(a, "--fps")) {
            O.fps = parse_int(NEXT(), "--fps");
        } else if (!strcmp(a, "--ytdl-format")) {
            O.ytdl_format = NEXT();
        } else if (!strcmp(a, "--ytdl-sort")) {
            O.ytdl_sort = NEXT();
        } else if (!strcmp(a, "--interactive")) {
            O.interactive = true;
        } else if (!strcmp(a, "--on-click")) {
            O.on_click = NEXT();
        } else if (!strcmp(a, "--ipc")) {
            O.ipc = NEXT();
        } else if (!strcmp(a, "--mpv")) {
            const char *kv = NEXT();
            if (!strchr(kv, '=') || kv[0] == '=')
                die("--mpv: expected name=value, got %s", kv);
            if (O.n_mpv >= MAX_MPV_OPTS)
                die("--mpv: too many options");
            O.mpv[O.n_mpv++] = kv;
        } else if (!strcmp(a, "--hidden")) {
            O.hidden = true;
        } else if (!strcmp(a, "--paused")) {
            O.paused = true;
        } else if (!strcmp(a, "--verbose")) {
            O.verbose = true;
        } else if (!strcmp(a, "-h") || !strcmp(a, "--help")) {
            usage();
            exit(0);
        } else if (a[0] == '-') {
            usage();
            die("unknown option %s", a);
        } else {
            break;
        }
#undef NEXT
    }
    if (i != argc - 1) {
        usage();
        die("expected exactly one source after the options");
    }
    O.src = argv[i];
    if (O.w <= 0)
        die("--box is required");
    if (O.card.on) {
        // the card has the fill; mpv leaves what the picture does not cover transparent
        if (O.fill_arg && !card_parse_color(O.fill_arg, O.card.fill))
            die("--fill: expected #RRGGBB[AA][:ALPHA], got %s", O.fill_arg);
        double inset = 2 * (O.card.border + O.card.padding);
        if (O.w - inset < 1 || O.h - inset < 1)
            die("--card: the border and the padding leave no room inside %dx%d", O.w, O.h);
        if (O.card.margin[0] > O.y || O.card.margin[3] > O.x)
            die("--margin: the surface would start left of or above the monitor");
        O.opaque = false; // rounded corners
    } else {
        if (O.card.margin[0] || O.card.margin[1] || O.card.margin[2] || O.card.margin[3])
            die("--margin needs --card");
        if (O.fill_arg)
            parse_fill(O.fill_arg);
    }
}

// --- mpv ---------------------------------------------------------------------------------------

static void apply_pause(void) {
    if (S.mpv)
        mpv_set_property_string(S.mpv, "pause", (S.paused || S.hidden) ? "yes" : "no");
}

static void set_opt(const char *name, const char *value) {
    int err = mpv_set_option_string(S.mpv, name, value);
    if (err < 0)
        die("mpv option %s=%s: %s", name, value, mpv_error_string(err));
}

static void on_mpv_wakeup(void *ctx) {
    (void)ctx;
    poke_fd(S.mpv_fd);
}

static void on_mpv_render_update(void *ctx) {
    (void)ctx;
    poke_fd(S.render_fd);
}

static void *get_proc_address(void *ctx, const char *name) {
    (void)ctx;
    return (void *)eglGetProcAddress(name);
}

static void init_mpv(void) {
    S.mpv = mpv_create();
    if (!S.mpv)
        die("mpv_create failed");
    // mpv's default scalers (lanczos chroma, linear/correct downscaling) cost ~16% of the
    // UHD 630 per 1080p30 video, "fast" ~1%. --mpv options come later and can override it.
    set_opt("profile", "fast");
    set_opt("vo", "libmpv");
    set_opt("hwdec", O.hwdec);
    set_opt("terminal", "no");
    set_opt("config", "no");
    set_opt("input-default-bindings", "no");
    set_opt("input-vo-keyboard", "no");
    set_opt("osc", "no");
    set_opt("osd-level", "0");
    set_opt("background-color", O.fill);
    set_opt("background", "color"); // not the checkerboard under pictures with alpha
    set_opt("keep-open", "always");
    set_opt("image-display-duration", "inf");
    set_opt("idle", "yes");
    set_opt("loop-file", O.loop ? "inf" : "no");
    // little RAM: a paused live stream would otherwise buffer up to 150 MiB ahead, 50 behind
    set_opt("demuxer-max-bytes", "32MiB");
    set_opt("demuxer-max-back-bytes", "4MiB");
    if (!strcmp(O.fit, "cover"))
        set_opt("panscan", "1.0");
    else if (!strcmp(O.fit, "fill"))
        set_opt("keepaspect", "no");
    if (O.sound) {
        char v[16];
        snprintf(v, sizeof(v), "%d", O.volume);
        set_opt("volume", v);
        set_opt("audio-client-name", O.ns); // the element's name in the mixer
    } else {
        set_opt("audio", "no");
    }
    if (O.speed)
        set_opt("speed", O.speed);
    if (O.ipc)
        set_opt("input-ipc-server", O.ipc);
    if (O.ytdl_format || O.ytdl_sort)
        set_opt("ytdl", "yes");
    if (O.ytdl_format)
        set_opt("ytdl-format", O.ytdl_format);
    if (O.ytdl_sort) {
        // yt-dlp --format-sort, passed as a map: the value has commas, no string quoting needed
        char *key = "format-sort";
        mpv_node val = {.u.string = (char *)O.ytdl_sort, .format = MPV_FORMAT_STRING};
        mpv_node_list map = {.num = 1, .values = &val, .keys = &key};
        mpv_node node = {.u.list = &map, .format = MPV_FORMAT_NODE_MAP};
        int err = mpv_set_option(S.mpv, "ytdl-raw-options", MPV_FORMAT_NODE, &node);
        if (err < 0)
            die("mpv option ytdl-raw-options: %s", mpv_error_string(err));
    }
    for (int i = 0; i < O.n_mpv; i++) {
        char name[128];
        const char *eq = strchr(O.mpv[i], '=');
        size_t n = (size_t)(eq - O.mpv[i]);
        if (n >= sizeof(name))
            die("--mpv: option name too long");
        memcpy(name, O.mpv[i], n);
        name[n] = 0;
        set_opt(name, eq + 1);
    }
    set_opt("pause", (S.paused || S.hidden) ? "yes" : "no");
    if (mpv_initialize(S.mpv) < 0)
        die("mpv_initialize failed");
    mpv_request_log_messages(S.mpv, O.verbose ? "info" : "warn");

    S.mpv_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    S.render_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
    if (S.mpv_fd < 0 || S.render_fd < 0)
        die("eventfd: %s", strerror(errno));
    mpv_set_wakeup_callback(S.mpv, on_mpv_wakeup, NULL);

    mpv_opengl_init_params gl_init = {.get_proc_address = get_proc_address};
    int advanced = 1;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init},
        {MPV_RENDER_PARAM_WL_DISPLAY, S.display}, // VA-API ↔ EGL interop without copies
        {MPV_RENDER_PARAM_ADVANCED_CONTROL, &advanced},
        {MPV_RENDER_PARAM_INVALID, NULL},
    };
    int err = mpv_render_context_create(&S.mpv_gl, S.mpv, params);
    if (err < 0)
        die("mpv render context: %s", mpv_error_string(err));
    mpv_render_context_set_update_callback(S.mpv_gl, on_mpv_render_update, NULL);

    const char *cmd[] = {"loadfile", O.src, NULL};
    err = mpv_command(S.mpv, cmd);
    if (err < 0)
        die("loadfile %s: %s", O.src, mpv_error_string(err));
}

static void handle_mpv_events(void) {
    for (;;) {
        mpv_event *ev = mpv_wait_event(S.mpv, 0);
        if (ev->event_id == MPV_EVENT_NONE)
            break;
        switch (ev->event_id) {
        case MPV_EVENT_LOG_MESSAGE: {
            mpv_event_log_message *m = ev->data;
            size_t n = strlen(m->text);
            fprintf(stderr, "hyprdesk-media %s: [%s] %.*s\n", O.ns, m->prefix, (int)(n && m->text[n - 1] == '\n' ? n - 1 : n),
                    m->text);
            break;
        }
        case MPV_EVENT_FILE_LOADED:
            if (O.verbose)
                say("playing %s", O.src);
            break;
        case MPV_EVENT_END_FILE: {
            mpv_event_end_file *e = ev->data;
            if (e->reason == MPV_END_FILE_REASON_ERROR) {
                say("cannot play %s: %s", O.src, mpv_error_string(e->error));
                S.exit_code = 1;
                S.quit = true;
            }
            break;
        }
        case MPV_EVENT_SHUTDOWN:
            S.quit = true;
            break;
        default:
            break;
        }
    }
}

// --- EGL ---------------------------------------------------------------------------------------

static void init_egl(void) {
    S.egl_display = eglGetPlatformDisplay(EGL_PLATFORM_WAYLAND_KHR, S.display, NULL);
    if (S.egl_display == EGL_NO_DISPLAY || !eglInitialize(S.egl_display, NULL, NULL))
        die("cannot initialize EGL");
    if (!eglBindAPI(EGL_OPENGL_API))
        die("EGL: no OpenGL API");
    const EGLint attrs[] = {
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT, EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
    };
    EGLint n = 0;
    if (!eglChooseConfig(S.egl_display, attrs, &S.egl_config, 1, &n) || n < 1)
        die("EGL: no RGBA8 config");
    static const int versions[][2] = {{4, 6}, {4, 5}, {4, 3}, {4, 0}, {3, 3}, {3, 2}, {3, 0}};
    for (size_t i = 0; i < sizeof(versions) / sizeof(versions[0]) && !S.egl_context; i++) {
        const EGLint ctx_attrs[] = {
            EGL_CONTEXT_MAJOR_VERSION, versions[i][0], EGL_CONTEXT_MINOR_VERSION, versions[i][1], EGL_NONE,
        };
        S.egl_context = eglCreateContext(S.egl_display, S.egl_config, EGL_NO_CONTEXT, ctx_attrs);
    }
    if (!S.egl_context)
        die("EGL: cannot create an OpenGL context");
    if (!eglMakeCurrent(S.egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, S.egl_context))
        die("EGL: surfaceless context not supported");
}

// --- card (OpenGL) -----------------------------------------------------------------------------

// Entry points through eglGetProcAddress: no link against libGL/libOpenGL.
#define GL_FUNCS(X)                                                                                \
    X(PFNGLGENFRAMEBUFFERSPROC, GenFramebuffers)                                                   \
    X(PFNGLBINDFRAMEBUFFERPROC, BindFramebuffer)                                                   \
    X(PFNGLFRAMEBUFFERTEXTURE2DPROC, FramebufferTexture2D)                                         \
    X(PFNGLCHECKFRAMEBUFFERSTATUSPROC, CheckFramebufferStatus)                                     \
    X(PFNGLGENTEXTURESPROC, GenTextures)                                                           \
    X(PFNGLBINDTEXTUREPROC, BindTexture)                                                           \
    X(PFNGLTEXIMAGE2DPROC, TexImage2D)                                                             \
    X(PFNGLTEXPARAMETERIPROC, TexParameteri)                                                       \
    X(PFNGLACTIVETEXTUREPROC, ActiveTexture)                                                       \
    X(PFNGLCREATESHADERPROC, CreateShader)                                                         \
    X(PFNGLSHADERSOURCEPROC, ShaderSource)                                                         \
    X(PFNGLCOMPILESHADERPROC, CompileShader)                                                       \
    X(PFNGLGETSHADERIVPROC, GetShaderiv)                                                           \
    X(PFNGLGETSHADERINFOLOGPROC, GetShaderInfoLog)                                                 \
    X(PFNGLCREATEPROGRAMPROC, CreateProgram)                                                       \
    X(PFNGLATTACHSHADERPROC, AttachShader)                                                         \
    X(PFNGLLINKPROGRAMPROC, LinkProgram)                                                           \
    X(PFNGLGETPROGRAMIVPROC, GetProgramiv)                                                         \
    X(PFNGLGETPROGRAMINFOLOGPROC, GetProgramInfoLog)                                               \
    X(PFNGLUSEPROGRAMPROC, UseProgram)                                                             \
    X(PFNGLGETUNIFORMLOCATIONPROC, GetUniformLocation)                                             \
    X(PFNGLUNIFORM1IPROC, Uniform1i)                                                               \
    X(PFNGLUNIFORM1FPROC, Uniform1f)                                                               \
    X(PFNGLUNIFORM2FPROC, Uniform2f)                                                               \
    X(PFNGLUNIFORM4FPROC, Uniform4f)                                                               \
    X(PFNGLUNIFORM4FVPROC, Uniform4fv)                                                             \
    X(PFNGLGENVERTEXARRAYSPROC, GenVertexArrays)                                                   \
    X(PFNGLBINDVERTEXARRAYPROC, BindVertexArray)                                                   \
    X(PFNGLDRAWARRAYSPROC, DrawArrays)                                                             \
    X(PFNGLVIEWPORTPROC, Viewport)                                                                 \
    X(PFNGLDISABLEPROC, Disable)

static struct {
#define X(type, name) type name;
    GL_FUNCS(X)
#undef X
} gl;

static GLuint compile(GLenum type, const char *src) {
    GLuint sh = gl.CreateShader(type);
    gl.ShaderSource(sh, 1, &src, NULL);
    gl.CompileShader(sh);
    GLint ok = 0;
    gl.GetShaderiv(sh, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        char msg[1024] = "";
        gl.GetShaderInfoLog(sh, sizeof(msg), NULL, msg);
        die("card shader: %s", msg);
    }
    return sh;
}

static void init_card(void) {
#define X(type, name)                                                                              \
    if (!(gl.name = (type)eglGetProcAddress("gl" #name)))                                         \
        die("OpenGL: no gl" #name);
    GL_FUNCS(X)
#undef X
    S.prog = gl.CreateProgram();
    gl.AttachShader(S.prog, compile(GL_VERTEX_SHADER, CARD_VERT));
    gl.AttachShader(S.prog, compile(GL_FRAGMENT_SHADER, CARD_FRAG));
    gl.LinkProgram(S.prog);
    GLint ok = 0;
    gl.GetProgramiv(S.prog, GL_LINK_STATUS, &ok);
    if (!ok) {
        char msg[1024] = "";
        gl.GetProgramInfoLog(S.prog, sizeof(msg), NULL, msg);
        die("card shader: %s", msg);
    }
#define U(name) S.name = gl.GetUniformLocation(S.prog, #name)
    U(u_size), U(u_tex), U(u_card), U(u_content), U(u_radius), U(u_border), U(u_shadow), U(u_fill), U(u_border_c),
        U(u_shadow_c);
#undef U
    gl.GenVertexArrays(1, &S.vao);
    gl.GenFramebuffers(1, &S.fbo);
    gl.GenTextures(1, &S.tex);
}

// The texture mpv draws into: the content rect in buffer px.
static void card_target(int w, int h) {
    if (w == S.tex_w && h == S.tex_h)
        return;
    gl.BindTexture(GL_TEXTURE_2D, S.tex);
    gl.TexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
    gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    gl.TexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    gl.BindFramebuffer(GL_FRAMEBUFFER, S.fbo);
    gl.FramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, S.tex, 0);
    if (gl.CheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
        die("card: the %dx%d render target is incomplete", w, h);
    gl.BindFramebuffer(GL_FRAMEBUFFER, 0);
    S.tex_w = w;
    S.tex_h = h;
}

// mpv's frame into the content rect, then the card with it onto the surface.
static void render_card(void) {
    double s = (double)S.buf_w / S.width; // buffer px per logical px
    const int *m = O.card.margin;
    double in = O.card.border + O.card.padding;
    int cx = (int)lround((m[3] + in) * s), cy = (int)lround((m[0] + in) * s);
    int cw = (int)lround((O.w - 2 * in) * s), ch = (int)lround((O.h - 2 * in) * s);
    cw = cw < 1 ? 1 : cw;
    ch = ch < 1 ? 1 : ch;
    card_target(cw, ch);
    int flip = 0, block = 0; // top row first, as the shader samples it
    mpv_opengl_fbo fbo = {.fbo = (int)S.fbo, .w = cw, .h = ch, .internal_format = GL_RGBA8};
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
        {MPV_RENDER_PARAM_INVALID, NULL},
    };
    int err = mpv_render_context_render(S.mpv_gl, params);
    if (err < 0)
        say("render: %s", mpv_error_string(err));

    gl.BindFramebuffer(GL_FRAMEBUFFER, 0);
    gl.Viewport(0, 0, S.buf_w, S.buf_h);
    gl.Disable(GL_BLEND); // the triangle writes every pixel
    gl.Disable(GL_SCISSOR_TEST);
    gl.UseProgram(S.prog);
    gl.BindVertexArray(S.vao);
    gl.ActiveTexture(GL_TEXTURE0);
    gl.BindTexture(GL_TEXTURE_2D, S.tex);
    gl.Uniform1i(S.u_tex, 0);
    gl.Uniform2f(S.u_size, (float)S.buf_w, (float)S.buf_h);
    gl.Uniform4f(S.u_card, (float)(m[3] * s), (float)(m[0] * s), (float)(O.w * s), (float)(O.h * s));
    gl.Uniform4f(S.u_content, (float)cx, (float)cy, (float)cw, (float)ch);
    gl.Uniform2f(S.u_radius, (float)(O.card.radius * s), (float)(fmax(O.card.radius - in, 0) * s));
    gl.Uniform1f(S.u_border, (float)(O.card.border * s));
    gl.Uniform1f(S.u_shadow, (float)(O.card.shadow * s));
    gl.Uniform4fv(S.u_fill, 1, O.card.fill);
    gl.Uniform4fv(S.u_border_c, 1, O.card.border_rgba);
    gl.Uniform4fv(S.u_shadow_c, 1, O.card.shadow_rgba);
    gl.DrawArrays(GL_TRIANGLES, 0, 3);
    gl.BindVertexArray(0);
    gl.UseProgram(0);
}

// --- drawing -----------------------------------------------------------------------------------

static const struct wl_callback_listener frame_listener;

static void arm_timer(uint64_t at_ns) {
    struct itimerspec it = {0};
    it.it_value.tv_sec = (time_t)(at_ns / 1000000000ull);
    it.it_value.tv_nsec = (long)(at_ns % 1000000000ull);
    timerfd_settime(S.timer_fd, TFD_TIMER_ABSTIME, &it, NULL);
}

static void render(void) {
    if (S.egl_surface == EGL_NO_SURFACE || S.frame_cb) {
        S.redraw = true; // after the configure / the frame callback
        return;
    }
    uint64_t t = now_ns();
    if (O.fps > 0 && S.last_frame_ns) {
        uint64_t due = S.last_frame_ns + 1000000000ull / (uint64_t)O.fps;
        if (t + 1000000ull < due) {
            S.redraw = true;
            arm_timer(due);
            return;
        }
    }
    S.redraw = false;
    S.last_frame_ns = t;
    if (!eglMakeCurrent(S.egl_display, S.egl_surface, S.egl_surface, S.egl_context)) {
        say("eglMakeCurrent failed: 0x%x", eglGetError());
        return;
    }
    if (O.card.on) {
        render_card();
    } else {
        int flip = 1, block = 0;
        mpv_opengl_fbo fbo = {.fbo = 0, .w = S.buf_w, .h = S.buf_h};
        mpv_render_param params[] = {
            {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
            {MPV_RENDER_PARAM_FLIP_Y, &flip},
            {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
            {MPV_RENDER_PARAM_INVALID, NULL},
        };
        int err = mpv_render_context_render(S.mpv_gl, params);
        if (err < 0)
            say("render: %s", mpv_error_string(err));
    }
    S.frame_cb = wl_surface_frame(S.surface);
    wl_callback_add_listener(S.frame_cb, &frame_listener, NULL);
    if (!eglSwapBuffers(S.egl_display, S.egl_surface))
        say("eglSwapBuffers failed: 0x%x", eglGetError());
    mpv_render_context_report_swap(S.mpv_gl);
}

static void frame_done(void *data, struct wl_callback *cb, uint32_t time) {
    (void)data;
    (void)time;
    wl_callback_destroy(cb);
    S.frame_cb = NULL;
    if (S.redraw)
        render();
}

static const struct wl_callback_listener frame_listener = {.done = frame_done};

// --- surface -----------------------------------------------------------------------------------

static void update_buffer(void) {
    int bw, bh;
    if (S.viewport && S.scale120 > 0) {
        bw = (S.width * S.scale120 + 60) / 120;
        bh = (S.height * S.scale120 + 60) / 120;
        wl_surface_set_buffer_scale(S.surface, 1);
        wp_viewport_set_destination(S.viewport, S.width, S.height);
    } else {
        int s = S.out && S.out->scale > 0 ? S.out->scale : 1;
        bw = S.width * s;
        bh = S.height * s;
        wl_surface_set_buffer_scale(S.surface, s);
    }
    if (bw == S.buf_w && bh == S.buf_h && S.egl_window)
        return;
    S.buf_w = bw;
    S.buf_h = bh;
    if (!S.egl_window) {
        S.egl_window = wl_egl_window_create(S.surface, bw, bh);
        S.egl_surface = eglCreatePlatformWindowSurface(S.egl_display, S.egl_config, S.egl_window, NULL);
        if (S.egl_surface == EGL_NO_SURFACE)
            die("cannot create the EGL surface: 0x%x", eglGetError());
        eglMakeCurrent(S.egl_display, S.egl_surface, S.egl_surface, S.egl_context);
        eglSwapInterval(S.egl_display, 0); // we pace with frame callbacks
    } else {
        wl_egl_window_resize(S.egl_window, bw, bh, 0, 0);
    }
}

static void layer_configure(void *data, struct zwlr_layer_surface_v1 *ls, uint32_t serial, uint32_t w, uint32_t h) {
    (void)data;
    zwlr_layer_surface_v1_ack_configure(ls, serial);
    const int *m = O.card.margin;
    S.width = w ? (int)w : O.w + m[1] + m[3];
    S.height = h ? (int)h : O.h + m[0] + m[2];
    update_buffer();
    render(); // the first frame (mpv draws the current one even while paused)
}

static void layer_closed(void *data, struct zwlr_layer_surface_v1 *ls) {
    (void)data;
    (void)ls;
    say("the compositor closed the surface");
    S.exit_code = 1;
    S.quit = true;
}

static const struct zwlr_layer_surface_v1_listener layer_listener = {
    .configure = layer_configure,
    .closed = layer_closed,
};

static void preferred_scale(void *data, struct wp_fractional_scale_v1 *f, uint32_t scale) {
    (void)data;
    (void)f;
    if ((int)scale == S.scale120)
        return;
    S.scale120 = (int)scale;
    if (S.egl_window) {
        update_buffer();
        render();
    }
}

static const struct wp_fractional_scale_v1_listener fscale_listener = {.preferred_scale = preferred_scale};

static void create_surface(void) {
    const int *m = O.card.margin; // all 0 without --card
    S.surface = wl_compositor_create_surface(S.compositor);
    struct wl_region *input = wl_compositor_create_region(S.compositor);
    if (O.interactive)
        wl_region_add(input, m[3], m[0], O.w, O.h); // the box, not the shadow
    wl_surface_set_input_region(S.surface, input);
    wl_region_destroy(input);
    if (O.opaque) {
        // the compositor may skip drawing what lies under the box
        struct wl_region *opaque = wl_compositor_create_region(S.compositor);
        wl_region_add(opaque, 0, 0, O.w, O.h);
        wl_surface_set_opaque_region(S.surface, opaque);
        wl_region_destroy(opaque);
    }
    if (S.viewporter && S.fsm) {
        S.viewport = wp_viewporter_get_viewport(S.viewporter, S.surface);
        S.fscale = wp_fractional_scale_manager_v1_get_fractional_scale(S.fsm, S.surface);
        wp_fractional_scale_v1_add_listener(S.fscale, &fscale_listener, NULL);
    }
    S.layer_surface =
        zwlr_layer_shell_v1_get_layer_surface(S.layer_shell, S.surface, S.out->wl, O.layer, O.ns);
    zwlr_layer_surface_v1_set_size(S.layer_surface, (uint32_t)(O.w + m[1] + m[3]), (uint32_t)(O.h + m[0] + m[2]));
    zwlr_layer_surface_v1_set_anchor(S.layer_surface,
                                     ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT);
    zwlr_layer_surface_v1_set_margin(S.layer_surface, O.y - m[0], 0, 0, O.x - m[3]);
    zwlr_layer_surface_v1_set_exclusive_zone(S.layer_surface, -1);
    zwlr_layer_surface_v1_set_keyboard_interactivity(S.layer_surface,
                                                     ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE);
    zwlr_layer_surface_v1_add_listener(S.layer_surface, &layer_listener, NULL);
    wl_surface_commit(S.surface);
}

static void destroy_surface(void) {
    if (S.frame_cb) {
        wl_callback_destroy(S.frame_cb);
        S.frame_cb = NULL;
    }
    if (S.egl_surface != EGL_NO_SURFACE) {
        eglMakeCurrent(S.egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, S.egl_context);
        eglDestroySurface(S.egl_display, S.egl_surface);
        S.egl_surface = EGL_NO_SURFACE;
    }
    if (S.egl_window) {
        wl_egl_window_destroy(S.egl_window);
        S.egl_window = NULL;
    }
    if (S.fscale) {
        wp_fractional_scale_v1_destroy(S.fscale);
        S.fscale = NULL;
    }
    if (S.viewport) {
        wp_viewport_destroy(S.viewport);
        S.viewport = NULL;
    }
    if (S.layer_surface) {
        zwlr_layer_surface_v1_destroy(S.layer_surface);
        S.layer_surface = NULL;
    }
    if (S.surface) {
        wl_surface_destroy(S.surface);
        S.surface = NULL;
    }
    S.buf_w = S.buf_h = 0;
    S.redraw = false;
}

// --- pointer (--interactive) -------------------------------------------------------------------

static void run_on_click(void) {
    // `sh -c "cmd &"` returns at once; the command runs on without us waiting for it
    char *cmd;
    if (asprintf(&cmd, "%s &", O.on_click) < 0)
        return;
    char *argv[] = {"/bin/sh", "-c", cmd, NULL};
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    sigset_t none;
    sigemptyset(&none);
    posix_spawnattr_setsigmask(&attr, &none);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK);
    posix_spawn_file_actions_t fa; // its chatter stays out of the element's log; errors do not
    posix_spawn_file_actions_init(&fa);
    posix_spawn_file_actions_addopen(&fa, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    pid_t pid;
    if (posix_spawn(&pid, "/bin/sh", &fa, &attr, argv, environ) == 0)
        waitpid(pid, NULL, 0);
    posix_spawn_file_actions_destroy(&fa);
    posix_spawnattr_destroy(&attr);
    free(cmd);
}

static void ptr_enter(void *d, struct wl_pointer *p, uint32_t serial, struct wl_surface *s, wl_fixed_t x,
                      wl_fixed_t y) {
    (void)d;
    (void)p;
    (void)s;
    (void)x;
    (void)y;
    if (S.cursor_dev)
        wp_cursor_shape_device_v1_set_shape(S.cursor_dev, serial, WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT);
}

static void ptr_leave(void *d, struct wl_pointer *p, uint32_t serial, struct wl_surface *s) {
    (void)d;
    (void)p;
    (void)serial;
    (void)s;
}

static void ptr_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) {
    (void)d;
    (void)p;
    (void)t;
    (void)x;
    (void)y;
}

static void ptr_button(void *d, struct wl_pointer *p, uint32_t serial, uint32_t t, uint32_t button, uint32_t state) {
    (void)d;
    (void)p;
    (void)serial;
    (void)t;
    if (button != BTN_LEFT || state != WL_POINTER_BUTTON_STATE_PRESSED)
        return;
    if (O.on_click) {
        run_on_click(); // hyprdesk decides (manual mode) and signals back
    } else {
        S.paused = !S.paused;
        apply_pause();
    }
}

static void ptr_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t axis, wl_fixed_t value) {
    (void)d;
    (void)p;
    (void)t;
    if (axis != WL_POINTER_AXIS_VERTICAL_SCROLL || !O.sound)
        return;
    const char *cmd[] = {"add", "volume", wl_fixed_to_double(value) < 0 ? "5" : "-5", NULL};
    mpv_command_async(S.mpv, 0, cmd);
}

static void ptr_frame(void *d, struct wl_pointer *p) {
    (void)d;
    (void)p;
}
static void ptr_axis_source(void *d, struct wl_pointer *p, uint32_t s) {
    (void)d;
    (void)p;
    (void)s;
}
static void ptr_axis_stop(void *d, struct wl_pointer *p, uint32_t t, uint32_t a) {
    (void)d;
    (void)p;
    (void)t;
    (void)a;
}
static void ptr_axis_discrete(void *d, struct wl_pointer *p, uint32_t a, int32_t v) {
    (void)d;
    (void)p;
    (void)a;
    (void)v;
}

static const struct wl_pointer_listener pointer_listener = {
    .enter = ptr_enter,
    .leave = ptr_leave,
    .motion = ptr_motion,
    .button = ptr_button,
    .axis = ptr_axis,
    .frame = ptr_frame,
    .axis_source = ptr_axis_source,
    .axis_stop = ptr_axis_stop,
    .axis_discrete = ptr_axis_discrete,
};

static void seat_caps(void *d, struct wl_seat *seat, uint32_t caps) {
    (void)d;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !S.pointer) {
        S.pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(S.pointer, &pointer_listener, NULL);
        if (S.cursor_mgr)
            S.cursor_dev = wp_cursor_shape_manager_v1_get_pointer(S.cursor_mgr, S.pointer);
    }
}

static void seat_name(void *d, struct wl_seat *seat, const char *name) {
    (void)d;
    (void)seat;
    (void)name;
}

static const struct wl_seat_listener seat_listener = {.capabilities = seat_caps, .name = seat_name};

// --- outputs and globals -----------------------------------------------------------------------

static void out_geometry(void *d, struct wl_output *o, int32_t x, int32_t y, int32_t pw, int32_t ph, int32_t sub,
                         const char *make, const char *model, int32_t transform) {
    (void)d, (void)o, (void)x, (void)y, (void)pw, (void)ph, (void)sub, (void)make, (void)model, (void)transform;
}
static void out_mode(void *d, struct wl_output *o, uint32_t f, int32_t w, int32_t h, int32_t r) {
    (void)d, (void)o, (void)f, (void)w, (void)h, (void)r;
}
static void out_done(void *d, struct wl_output *o) {
    (void)d, (void)o;
}
static void out_scale(void *d, struct wl_output *o, int32_t factor) {
    (void)o;
    ((struct output *)d)->scale = factor;
}
static void out_name(void *d, struct wl_output *o, const char *name) {
    (void)o;
    struct output *out = d;
    free(out->name);
    out->name = strdup(name);
}
static void out_description(void *d, struct wl_output *o, const char *desc) {
    (void)d, (void)o, (void)desc;
}

static const struct wl_output_listener output_listener = {
    .geometry = out_geometry,
    .mode = out_mode,
    .done = out_done,
    .scale = out_scale,
    .name = out_name,
    .description = out_description,
};

#define BIND(iface, ver) wl_registry_bind(reg, name, &iface, version < (ver) ? version : (ver))

static void global_add(void *data, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t version) {
    (void)data;
    if (!strcmp(iface, wl_compositor_interface.name)) {
        S.compositor = BIND(wl_compositor_interface, 4);
    } else if (!strcmp(iface, zwlr_layer_shell_v1_interface.name)) {
        S.layer_shell = BIND(zwlr_layer_shell_v1_interface, 4);
    } else if (!strcmp(iface, wp_viewporter_interface.name)) {
        S.viewporter = BIND(wp_viewporter_interface, 1);
    } else if (!strcmp(iface, wp_fractional_scale_manager_v1_interface.name)) {
        S.fsm = BIND(wp_fractional_scale_manager_v1_interface, 1);
    } else if (!strcmp(iface, wp_cursor_shape_manager_v1_interface.name) && O.interactive) {
        S.cursor_mgr = BIND(wp_cursor_shape_manager_v1_interface, 1);
    } else if (!strcmp(iface, wl_seat_interface.name) && O.interactive && !S.seat) {
        S.seat = BIND(wl_seat_interface, 5);
        wl_seat_add_listener(S.seat, &seat_listener, NULL);
    } else if (!strcmp(iface, wl_output_interface.name) && S.n_outputs < MAX_OUTPUTS) {
        if (version < 4) {
            say("wl_output v%u has no names; hyprdesk-media needs v4", version);
            return;
        }
        struct output *o = &S.outputs[S.n_outputs++];
        o->global = name;
        o->scale = 1;
        o->wl = BIND(wl_output_interface, 4);
        wl_output_add_listener(o->wl, &output_listener, o);
    }
}

static void global_remove(void *data, struct wl_registry *reg, uint32_t name) {
    (void)data;
    (void)reg;
    if (S.out && S.out->global == name) {
        say("output %s is gone", S.out->name ? S.out->name : "?");
        S.exit_code = 1;
        S.quit = true;
    }
}

static const struct wl_registry_listener registry_listener = {.global = global_add, .global_remove = global_remove};

// --- signals -----------------------------------------------------------------------------------

static void hide(void) {
    if (S.hidden)
        return;
    S.hidden = true;
    S.paused = true; // like the other hosts: hidden means frozen; show keeps it paused
    apply_pause();
    destroy_surface();
}

static void show(void) {
    if (!S.hidden)
        return;
    S.hidden = false;
    create_surface();
    apply_pause();
}

static void handle_signals(void) {
    struct signalfd_siginfo si;
    while (read(S.sig_fd, &si, sizeof(si)) == sizeof(si)) {
        int sig = (int)si.ssi_signo;
        if (sig == SIGUSR1) {
            S.paused = true;
            apply_pause();
        } else if (sig == SIGUSR2) {
            S.paused = false;
            apply_pause();
        } else if (sig == SIGRTMIN) {
            hide();
        } else if (sig == SIGRTMIN + 1) {
            show();
        } else {
            S.quit = true;
        }
    }
}

// --- main --------------------------------------------------------------------------------------

int main(int argc, char **argv) {
    parse_args(argc, argv);
    S.paused = O.paused;
    S.hidden = O.hidden;

    // Signals arrive through a signalfd. They must be blocked before mpv starts its threads.
    sigset_t mask;
    sigemptyset(&mask);
    int sigs[] = {SIGUSR1, SIGUSR2, SIGRTMIN, SIGRTMIN + 1, SIGTERM, SIGINT, SIGHUP};
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++)
        sigaddset(&mask, sigs[i]);
    if (sigprocmask(SIG_BLOCK, &mask, NULL) < 0)
        die("sigprocmask: %s", strerror(errno));
    S.sig_fd = signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);
    S.timer_fd = timerfd_create(CLOCK_MONOTONIC, TFD_CLOEXEC | TFD_NONBLOCK);
    if (S.sig_fd < 0 || S.timer_fd < 0)
        die("signalfd/timerfd: %s", strerror(errno));
    signal(SIGPIPE, SIG_IGN);

    S.display = wl_display_connect(NULL);
    if (!S.display)
        die("cannot connect to the Wayland display");
    S.registry = wl_display_get_registry(S.display);
    wl_registry_add_listener(S.registry, &registry_listener, NULL);
    wl_display_roundtrip(S.display);
    wl_display_roundtrip(S.display); // output names
    if (!S.compositor || !S.layer_shell)
        die("the compositor has no wlr-layer-shell");
    for (int i = 0; i < S.n_outputs && !S.out; i++) {
        if (!O.output || (S.outputs[i].name && !strcmp(S.outputs[i].name, O.output)))
            S.out = &S.outputs[i];
    }
    if (!S.out)
        die("no output %s", O.output ? O.output : "(none at all)");

    init_egl();
    if (O.card.on)
        init_card();
    init_mpv();
    if (!S.hidden)
        create_surface();

    int wl_fd = wl_display_get_fd(S.display);
    while (!S.quit) {
        while (wl_display_prepare_read(S.display) != 0)
            wl_display_dispatch_pending(S.display);
        if (wl_display_flush(S.display) < 0 && errno != EAGAIN) {
            wl_display_cancel_read(S.display);
            say("lost the Wayland connection");
            S.exit_code = 1;
            break;
        }
        struct pollfd fds[] = {
            {wl_fd, POLLIN, 0}, {S.sig_fd, POLLIN, 0}, {S.mpv_fd, POLLIN, 0}, {S.render_fd, POLLIN, 0},
            {S.timer_fd, POLLIN, 0},
        };
        if (poll(fds, 5, -1) < 0 && errno != EINTR) {
            wl_display_cancel_read(S.display);
            die("poll: %s", strerror(errno));
        }
        if (fds[0].revents & POLLIN) {
            if (wl_display_read_events(S.display) < 0) {
                say("lost the Wayland connection");
                S.exit_code = 1;
                break;
            }
        } else {
            wl_display_cancel_read(S.display);
        }
        if (fds[0].revents & (POLLERR | POLLHUP)) {
            say("the compositor went away");
            S.exit_code = 1;
            break;
        }
        if (wl_display_dispatch_pending(S.display) < 0) {
            S.exit_code = 1;
            break;
        }
        if (fds[1].revents & POLLIN)
            handle_signals();
        if (fds[2].revents & POLLIN) {
            drain_fd(S.mpv_fd);
            handle_mpv_events();
        }
        if (fds[3].revents & POLLIN) {
            drain_fd(S.render_fd);
            if (mpv_render_context_update(S.mpv_gl) & MPV_RENDER_UPDATE_FRAME)
                render();
        }
        if (fds[4].revents & POLLIN) {
            drain_fd(S.timer_fd);
            if (S.redraw)
                render();
        }
    }

    destroy_surface();
    mpv_render_context_free(S.mpv_gl); // before the GL context goes
    mpv_terminate_destroy(S.mpv);
    eglMakeCurrent(S.egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    eglDestroyContext(S.egl_display, S.egl_context);
    eglTerminate(S.egl_display);
    wl_display_disconnect(S.display);
    return S.exit_code;
}
