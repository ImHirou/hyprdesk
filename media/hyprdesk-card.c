// SPDX-License-Identifier: GPL-3.0-or-later
// hyprdesk-card: the card under a kitty-hosted element (SPEC §9.2) — a rounded box with a
// fill, a border and a shadow on its own layer-shell surface. The element itself stays
// transparent on top of it.
//
//   hyprdesk-card --output eDP-1 --layer bottom --namespace hyprdesk:matrix:card@eDP-1
//                 --box X,Y,W,H [--margin T,R,B,L] [--radius R] [--border W:COLOR]
//                 [--shadow S:COLOR] [--fill COLOR] [--hidden] [--verbose]
//
// --box is the card; --margin adds surface around it for the shadow. Colors: "#RRGGBB",
// "#RRGGBBAA" or "#RRGGBB:ALPHA". Signals: RTMIN hide (the surface goes), RTMIN+1 show,
// USR1/USR2 nothing (a card is still), TERM/INT/HUP quit.
//
// The card is drawn once on the CPU into a shared-memory buffer (again only when the size
// or the scale changes): no GPU context and no video library, a few MB of memory. Clicks
// go through (empty input region). The main loop sleeps in poll() without a timeout.

#define _GNU_SOURCE
#include <errno.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/signalfd.h>
#include <unistd.h>

#include <wayland-client.h>

#include "card.h"
#include "fractional-scale-v1-client-protocol.h"
#include "viewporter-client-protocol.h"
#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define MAX_OUTPUTS 16

static struct {
    const char *output, *ns;
    uint32_t layer;
    int x, y, w, h;
    bool hidden, verbose;
    struct card card;
} O = {
    .ns = "hyprdesk-card",
    .layer = ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM,
};

struct output {
    struct wl_output *wl;
    uint32_t global;
    char *name;
    int32_t scale;
};

static struct {
    struct wl_display *display;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct wp_viewporter *viewporter;
    struct wp_fractional_scale_manager_v1 *fsm;
    struct output outputs[MAX_OUTPUTS];
    int n_outputs;
    struct output *out;

    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer_surface;
    struct wp_viewport *viewport;
    struct wp_fractional_scale_v1 *fscale;
    struct wl_buffer *buffer;
    int width, height; // logical size from configure
    int scale120;      // preferred fractional scale × 120 (0: unknown)
    int buf_w, buf_h;

    bool quit;
    int exit_code;
} S;

static void say(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "hyprdesk-card %s: ", O.ns);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
}

static void die(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    fprintf(stderr, "hyprdesk-card %s: ", O.ns);
    vfprintf(stderr, fmt, ap);
    fputc('\n', stderr);
    va_end(ap);
    exit(1);
}

static void usage(void) {
    fputs("usage: hyprdesk-card --box X,Y,W,H [--output NAME] [--layer background|bottom|top|overlay]\n"
          "         [--namespace NS] [--margin T,R,B,L] [--radius R] [--border W:COLOR]\n"
          "         [--shadow S:COLOR] [--fill COLOR] [--hidden] [--verbose]\n"
          "colors: #RRGGBB, #RRGGBBAA or #RRGGBB:ALPHA\n"
          "signals: RTMIN hide, RTMIN+1 show, TERM quit\n",
          stderr);
}

static void parse_args(int argc, char **argv) {
    card_defaults(&O.card);
    O.card.on = true;
    for (int i = 1; i < argc; i++) {
        const char *a = argv[i];
#define NEXT() (i + 1 < argc ? argv[++i] : (die("%s needs a value", a), (char *)NULL))
        if (!strcmp(a, "--output")) {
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
        } else if (!strcmp(a, "--margin")) {
            const char *m = NEXT();
            if (!card_parse_margin(m, O.card.margin))
                die("--margin: expected T,R,B,L (0..1000), got %s", m);
        } else if (!strcmp(a, "--radius")) {
            const char *r = NEXT();
            char *end;
            O.card.radius = strtod(r, &end);
            if (*end || end == r || O.card.radius < 0)
                die("--radius: expected a number ≥ 0, got %s", r);
        } else if (!strcmp(a, "--border")) {
            const char *b = NEXT();
            if (!card_parse_size_color(b, &O.card.border, O.card.border_rgba))
                die("--border: expected W:COLOR, got %s", b);
        } else if (!strcmp(a, "--shadow")) {
            const char *s = NEXT();
            if (!card_parse_size_color(s, &O.card.shadow, O.card.shadow_rgba))
                die("--shadow: expected S:COLOR, got %s", s);
        } else if (!strcmp(a, "--fill")) {
            const char *f = NEXT();
            if (!card_parse_color(f, O.card.fill))
                die("--fill: expected a color, got %s", f);
        } else if (!strcmp(a, "--hidden")) {
            O.hidden = true;
        } else if (!strcmp(a, "--verbose")) {
            O.verbose = true;
        } else if (!strcmp(a, "-h") || !strcmp(a, "--help")) {
            usage();
            exit(0);
        } else {
            usage();
            die("unknown option %s", a);
        }
#undef NEXT
    }
    if (O.w <= 0)
        die("--box is required");
    if (O.card.margin[0] > O.y || O.card.margin[3] > O.x)
        die("--margin: the surface would start left of or above the monitor");
}

// --- drawing -----------------------------------------------------------------------------------

static void buffer_release(void *data, struct wl_buffer *b) {
    (void)data;
    (void)b;
}

static const struct wl_buffer_listener buffer_listener = {.release = buffer_release};

static uint8_t to8(double v) {
    long n = lround(v * 255.0);
    return (uint8_t)(n < 0 ? 0 : (n > 255 ? 255 : n));
}

// Draw the card into a new shm buffer of the current buffer size and show it.
static void draw(void) {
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
    if (bw == S.buf_w && bh == S.buf_h && S.buffer) {
        wl_surface_commit(S.surface);
        return;
    }
    size_t stride = (size_t)bw * 4, size = stride * (size_t)bh;
    int fd = memfd_create("hyprdesk-card", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, (off_t)size) < 0)
        die("shared memory: %s", strerror(errno));
    uint32_t *px = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (px == MAP_FAILED)
        die("mmap: %s", strerror(errno));

    double s = (double)bw / S.width; // buffer px per logical px
    const int *m = O.card.margin;
    double cx = m[3] * s, cy = m[0] * s, cw = (S.width - m[1] - m[3]) * s, ch = (S.height - m[0] - m[2]) * s;
    for (int y = 0; y < bh; y++) {
        for (int x = 0; x < bw; x++) {
            double c[4];
            card_pixel(&O.card, x + 0.5, y + 0.5, cx, cy, cw, ch, s, c);
            // ARGB8888, premultiplied
            px[(size_t)y * (size_t)bw + (size_t)x] = (uint32_t)to8(c[3]) << 24 | (uint32_t)to8(c[0]) << 16 |
                                                     (uint32_t)to8(c[1]) << 8 | to8(c[2]);
        }
    }
    munmap(px, size);

    struct wl_shm_pool *pool = wl_shm_create_pool(S.shm, fd, (int32_t)size);
    struct wl_buffer *buf = wl_shm_pool_create_buffer(pool, 0, bw, bh, (int32_t)stride, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    close(fd);
    wl_buffer_add_listener(buf, &buffer_listener, NULL);
    wl_surface_attach(S.surface, buf, 0, 0);
    wl_surface_damage_buffer(S.surface, 0, 0, bw, bh);
    wl_surface_commit(S.surface);
    if (S.buffer)
        wl_buffer_destroy(S.buffer); // replaced by the commit above
    S.buffer = buf;
    S.buf_w = bw;
    S.buf_h = bh;
    if (O.verbose)
        say("drawn %dx%d px (scale %.3f)", bw, bh, s);
}

// --- surface -----------------------------------------------------------------------------------

static void layer_configure(void *data, struct zwlr_layer_surface_v1 *ls, uint32_t serial, uint32_t w, uint32_t h) {
    (void)data;
    zwlr_layer_surface_v1_ack_configure(ls, serial);
    S.width = w ? (int)w : O.w + O.card.margin[1] + O.card.margin[3];
    S.height = h ? (int)h : O.h + O.card.margin[0] + O.card.margin[2];
    draw();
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
    if (S.width > 0)
        draw();
}

static const struct wp_fractional_scale_v1_listener fscale_listener = {.preferred_scale = preferred_scale};

static void create_surface(void) {
    const int *m = O.card.margin;
    int sw = O.w + m[1] + m[3], sh = O.h + m[0] + m[2];
    S.surface = wl_compositor_create_surface(S.compositor);
    struct wl_region *input = wl_compositor_create_region(S.compositor);
    wl_surface_set_input_region(S.surface, input); // empty: clicks go through
    wl_region_destroy(input);
    if (S.viewporter && S.fsm) {
        S.viewport = wp_viewporter_get_viewport(S.viewporter, S.surface);
        S.fscale = wp_fractional_scale_manager_v1_get_fractional_scale(S.fsm, S.surface);
        wp_fractional_scale_v1_add_listener(S.fscale, &fscale_listener, NULL);
    }
    S.layer_surface =
        zwlr_layer_shell_v1_get_layer_surface(S.layer_shell, S.surface, S.out->wl, O.layer, O.ns);
    zwlr_layer_surface_v1_set_size(S.layer_surface, (uint32_t)sw, (uint32_t)sh);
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
    if (S.buffer) {
        wl_buffer_destroy(S.buffer);
        S.buffer = NULL;
    }
    S.buf_w = S.buf_h = 0;
    S.width = S.height = 0;
}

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
    } else if (!strcmp(iface, wl_shm_interface.name)) {
        S.shm = BIND(wl_shm_interface, 1);
    } else if (!strcmp(iface, zwlr_layer_shell_v1_interface.name)) {
        S.layer_shell = BIND(zwlr_layer_shell_v1_interface, 4);
    } else if (!strcmp(iface, wp_viewporter_interface.name)) {
        S.viewporter = BIND(wp_viewporter_interface, 1);
    } else if (!strcmp(iface, wp_fractional_scale_manager_v1_interface.name)) {
        S.fsm = BIND(wp_fractional_scale_manager_v1_interface, 1);
    } else if (!strcmp(iface, wl_output_interface.name) && S.n_outputs < MAX_OUTPUTS) {
        if (version < 4) {
            say("wl_output v%u has no names; hyprdesk-card needs v4", version);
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

// --- main --------------------------------------------------------------------------------------

int main(int argc, char **argv) {
    parse_args(argc, argv);

    sigset_t mask;
    sigemptyset(&mask);
    int sigs[] = {SIGUSR1, SIGUSR2, SIGRTMIN, SIGRTMIN + 1, SIGTERM, SIGINT, SIGHUP};
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++)
        sigaddset(&mask, sigs[i]);
    if (sigprocmask(SIG_BLOCK, &mask, NULL) < 0)
        die("sigprocmask: %s", strerror(errno));
    int sig_fd = signalfd(-1, &mask, SFD_CLOEXEC | SFD_NONBLOCK);
    if (sig_fd < 0)
        die("signalfd: %s", strerror(errno));

    S.display = wl_display_connect(NULL);
    if (!S.display)
        die("cannot connect to the Wayland display");
    struct wl_registry *registry = wl_display_get_registry(S.display);
    wl_registry_add_listener(registry, &registry_listener, NULL);
    wl_display_roundtrip(S.display);
    wl_display_roundtrip(S.display); // output names
    if (!S.compositor || !S.shm || !S.layer_shell)
        die("the compositor has no wl_shm or wlr-layer-shell");
    for (int i = 0; i < S.n_outputs && !S.out; i++) {
        if (!O.output || (S.outputs[i].name && !strcmp(S.outputs[i].name, O.output)))
            S.out = &S.outputs[i];
    }
    if (!S.out)
        die("no output %s", O.output ? O.output : "(none at all)");

    bool hidden = O.hidden;
    if (!hidden)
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
        struct pollfd fds[] = {{wl_fd, POLLIN, 0}, {sig_fd, POLLIN, 0}};
        if (poll(fds, 2, -1) < 0 && errno != EINTR) {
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
        if (fds[1].revents & POLLIN) {
            struct signalfd_siginfo si;
            while (read(sig_fd, &si, sizeof(si)) == sizeof(si)) {
                int sig = (int)si.ssi_signo;
                if (sig == SIGRTMIN) {
                    if (!hidden) {
                        hidden = true;
                        destroy_surface();
                    }
                } else if (sig == SIGRTMIN + 1) {
                    if (hidden) {
                        hidden = false;
                        create_surface();
                    }
                } else if (sig == SIGUSR1 || sig == SIGUSR2) {
                    // pause / resume: nothing moves on a card
                } else {
                    S.quit = true;
                }
            }
        }
    }
    destroy_surface();
    wl_display_disconnect(S.display);
    return S.exit_code;
}
