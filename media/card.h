// SPDX-License-Identifier: GPL-3.0-or-later
// The card look (SPEC §9.2), shared by hyprdesk-media and hyprdesk-card: a rounded box
// with a fill, a border inside its edge and a soft shadow outside it, from a signed
// distance field. hyprdesk-media draws it with the GLSL below (the video or picture goes
// into the content rect); hyprdesk-card draws the same thing on the CPU (card_pixel), once.
// Keep the two in step.
//
// Options (sizes in logical px; colors "#RRGGBB", "#RRGGBBAA" or "#RRGGBB:ALPHA"):
//   --radius R          corner radius of the card
//   --padding P         between the border and the content (hyprdesk-media)
//   --border W:COLOR    border inside the card's edge
//   --shadow S:COLOR    shadow outside the card, fading over S px
//   --fill COLOR        card background
//   --margin T,R,B,L    surface beyond the card on each side, room for the shadow

#ifndef HYPRDESK_CARD_H
#define HYPRDESK_CARD_H

#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct card {
    bool on;
    double radius, padding, border, shadow;
    float fill[4], border_rgba[4], shadow_rgba[4]; // straight (not premultiplied) RGBA 0..1
    int margin[4];                                 // top, right, bottom, left
};

// "#RRGGBB", "#RRGGBBAA", optionally followed by ":ALPHA" (0..1, multiplies the alpha).
// Returns false on a malformed color.
static inline bool card_parse_color(const char *s, float rgba[4]) {
    unsigned v;
    size_t len = strcspn(s, ":");
    if (s[0] != '#' || (len != 7 && len != 9))
        return false;
    for (size_t i = 1; i < len; i++) {
        char c = s[i];
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')))
            return false;
    }
    if (sscanf(s + 1, "%x", &v) != 1)
        return false;
    if (len == 7)
        v = (v << 8) | 0xFFu;
    rgba[0] = (float)((v >> 24) & 0xFF) / 255.0f;
    rgba[1] = (float)((v >> 16) & 0xFF) / 255.0f;
    rgba[2] = (float)((v >> 8) & 0xFF) / 255.0f;
    rgba[3] = (float)(v & 0xFF) / 255.0f;
    if (s[len] == ':') {
        char *end;
        double a = strtod(s + len + 1, &end);
        if (*end || a < 0 || a > 1 || end == s + len + 1)
            return false;
        rgba[3] *= (float)a;
    }
    return true;
}

// "W:COLOR" → width and color. Returns false if malformed.
static inline bool card_parse_size_color(const char *s, double *size, float rgba[4]) {
    char *end;
    double v = strtod(s, &end);
    if (end == s || *end != ':' || v < 0 || v > 1000)
        return false;
    *size = v;
    return card_parse_color(end + 1, rgba);
}

static inline bool card_parse_margin(const char *s, int m[4]) {
    char tail;
    if (sscanf(s, "%d,%d,%d,%d%c", &m[0], &m[1], &m[2], &m[3], &tail) != 4)
        return false;
    for (int i = 0; i < 4; i++)
        if (m[i] < 0 || m[i] > 1000)
            return false;
    return true;
}

static inline void card_defaults(struct card *c) {
    memset(c, 0, sizeof(*c));
    // a fill nobody asked for stays invisible
}

// Signed distance from p (relative to the box center) to a rounded box of half size b.
static inline double card_sd(double px, double py, double bx, double by, double r) {
    double m = bx < by ? bx : by;
    if (r > m)
        r = m;
    double qx = fabs(px) - bx + r, qy = fabs(py) - by + r;
    double ox = qx > 0 ? qx : 0, oy = qy > 0 ? qy : 0;
    double inside = qx > qy ? qx : qy;
    if (inside > 0)
        inside = 0;
    return sqrt(ox * ox + oy * oy) + inside - r;
}

static inline double card_clamp01(double v) {
    return v < 0 ? 0 : (v > 1 ? 1 : v);
}

// premultiplied "top over bottom"
static inline void card_over(double top[4], double bottom[4]) {
    double k = 1.0 - top[3];
    for (int i = 0; i < 4; i++)
        bottom[i] = top[i] + bottom[i] * k;
}

// One pixel of a card without content, premultiplied RGBA 0..1. (x, y): pixel center in
// buffer px; card rect (cx, cy, cw, ch) in buffer px; s: buffer px per logical px.
static inline void card_pixel(const struct card *c, double x, double y, double cx, double cy, double cw, double ch,
                              double s, double out[4]) {
    double d = card_sd(x - (cx + cw / 2), y - (cy + ch / 2), cw / 2, ch / 2, c->radius * s);
    double cov = card_clamp01(0.5 - d);
    out[0] = out[1] = out[2] = out[3] = 0;
    if (c->shadow > 0 && c->shadow_rgba[3] > 0) {
        double sig = c->shadow * s / 2.5, t = (d > 0 ? d : 0) / sig;
        double a = c->shadow_rgba[3] * exp(-t * t) * (1.0 - cov);
        out[0] = c->shadow_rgba[0] * a, out[1] = c->shadow_rgba[1] * a, out[2] = c->shadow_rgba[2] * a, out[3] = a;
    }
    double fa = c->fill[3] * cov;
    double f[4] = {c->fill[0] * fa, c->fill[1] * fa, c->fill[2] * fa, fa};
    card_over(f, out);
    if (c->border > 0) {
        double b = cov - card_clamp01(0.5 - (d + c->border * s));
        double ba = c->border_rgba[3] * b;
        double e[4] = {c->border_rgba[0] * ba, c->border_rgba[1] * ba, c->border_rgba[2] * ba, ba};
        card_over(e, out);
    }
}

#ifdef CARD_GLSL
// The same in GLSL; the content texture (premultiplied, top row first) goes into the
// content rect with corners of radius u_radius.y.
static const char CARD_VERT[] =
    "#version 330 core\n"
    "uniform vec2 u_size;\n"
    "out vec2 v_px;\n"
    "void main() {\n"
    "    vec2 p = vec2(float((gl_VertexID << 1) & 2), float(gl_VertexID & 2));\n"
    "    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);\n"
    "    v_px = vec2(p.x, 1.0 - p.y) * u_size;\n" // buffer px, y down
    "}\n";

static const char CARD_FRAG[] =
    "#version 330 core\n"
    "in vec2 v_px;\n"
    "out vec4 o;\n"
    "uniform sampler2D u_tex;\n"
    "uniform vec4 u_card, u_content;\n" // x, y, w, h in buffer px
    "uniform vec2 u_radius;\n"          // card, content
    "uniform float u_border, u_shadow;\n"
    "uniform vec4 u_fill, u_border_c, u_shadow_c;\n" // straight RGBA
    "float sd(vec2 p, vec2 b, float r) {\n"
    "    r = min(r, min(b.x, b.y));\n"
    "    vec2 q = abs(p) - b + r;\n"
    "    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;\n"
    "}\n"
    "vec4 over(vec4 t, vec4 b) { return t + b * (1.0 - t.a); }\n"
    "void main() {\n"
    "    float d = sd(v_px - (u_card.xy + u_card.zw * 0.5), u_card.zw * 0.5, u_radius.x);\n"
    "    float cov = clamp(0.5 - d, 0.0, 1.0);\n"
    "    vec4 col = vec4(0.0);\n"
    "    if (u_shadow > 0.0) {\n"
    "        float t = max(d, 0.0) / (u_shadow / 2.5);\n"
    "        float a = u_shadow_c.a * exp(-t * t) * (1.0 - cov);\n"
    "        col = vec4(u_shadow_c.rgb * a, a);\n"
    "    }\n"
    "    col = over(vec4(u_fill.rgb * u_fill.a, u_fill.a) * cov, col);\n"
    "    float dc = sd(v_px - (u_content.xy + u_content.zw * 0.5), u_content.zw * 0.5, u_radius.y);\n"
    "    vec2 uv = (v_px - u_content.xy) / u_content.zw;\n"
    "    col = over(texture(u_tex, uv) * clamp(0.5 - dc, 0.0, 1.0), col);\n"
    "    if (u_border > 0.0) {\n"
    "        float b = cov - clamp(0.5 - (d + u_border), 0.0, 1.0);\n"
    "        col = over(vec4(u_border_c.rgb * u_border_c.a, u_border_c.a) * b, col);\n"
    "    }\n"
    "    o = col;\n"
    "}\n";
#endif

#endif
