-- SPDX-License-Identifier: GPL-3.0-or-later
-- mpv script: draws the playing video as text art in the terminal (hyprdesk ascii elements
-- with a video or a link). Runs inside mpv (LuaJIT, Lua 5.1), not in Hyprland.
--
--   mpv --vo=null --script=mpv-ascii.lua \
--       --script-opts=hdascii-symbols=ascii,hdascii-colors=full,hdascii-fps=15 <src>
--
-- mpv scales every frame down to one pixel per character (2×4 for braille) with a lavfi
-- filter; the script takes it with `screenshot-raw` and prints it:
--   symbols = ascii   — a brightness ramp of 70 characters, colored;
--   symbols = braille — 2×4 dots per character, ordered dithering;
--   colors  = full (24-bit) | 256 | palette (the terminal's 16 colors) | none.
-- Dark pixels become spaces, so the panel stays transparent behind the picture.
---@diagnostic disable: undefined-global

local opts = {
    symbols = "ascii",
    colors = "full",
    fps = 15,
    fit = "contain",
    cols = 0, -- 0: the terminal's size (term-size)
    rows = 0,
    cell = 2.0, -- character height / width
}
require("mp.options").read_options(opts, "hdascii")

local byte, char, fmt, concat, floor = string.byte, string.char, string.format, table.concat, math.floor

-- Paul Bourke's 70 levels, dark to bright: more shapes than " .:-=+*#%@", fewer stripes
local RAMP = {}
do
    local ramp = " .'`^\",:;Il!i><~+_-?][}{1)(|\\/tfjrxnuvczXYUJCLQ0OZmwqpdbkhao*#MW&8%B@$"
    for i = 1, #ramp do
        RAMP[i] = ramp:sub(i, i)
    end
end
local NRAMP = #RAMP

-- braille: dot bit for (dx, dy) and a 2×4 slice of the 4×4 Bayer matrix as thresholds
local BRAILLE_BIT = { [0] = { [0] = 0x01, 0x02, 0x04, 0x40 }, { [0] = 0x08, 0x10, 0x20, 0x80 } }
local BAYER = { [0] = { [0] = 0, 12, 3, 15 }, { [0] = 8, 4, 11, 7 } }
local BRAILLE = {}
for bits = 0, 255 do
    local cp = 0x2800 + bits
    BRAILLE[bits] = char(0xE2, 0x80 + floor(cp / 64) % 64, 0x80 + cp % 64)
end
BRAILLE[0] = " "

-- xterm's default 16 colors: "palette" picks the nearest index, the theme decides the shade
local ANSI = {
    { 0, 0, 0 }, { 205, 0, 0 }, { 0, 205, 0 }, { 205, 205, 0 }, { 0, 0, 238 }, { 205, 0, 205 }, { 0, 205, 205 },
    { 229, 229, 229 }, { 127, 127, 127 }, { 255, 0, 0 }, { 0, 255, 0 }, { 255, 255, 0 }, { 92, 92, 255 },
    { 255, 0, 255 }, { 0, 255, 255 }, { 255, 255, 255 },
}

local function color_code(r, g, b)
    if opts.colors == "full" then
        return fmt("\27[38;2;%d;%d;%dm", r, g, b)
    elseif opts.colors == "256" then
        local function q(v)
            return v < 48 and 0 or (v < 115 and 1 or floor((v - 35) / 40))
        end
        return fmt("\27[38;5;%dm", 16 + 36 * q(r) + 6 * q(g) + q(b))
    end
    -- palette: nearest of the 16, but never color 0 (it is the transparent background)
    local best, bd = 8, math.huge
    for i = 2, 16 do
        local c = ANSI[i]
        local dr, dg, db = r - c[1], g - c[2], b - c[3]
        local d = dr * dr * 3 + dg * dg * 4 + db * db * 2
        if d < bd then
            best, bd = i, d
        end
    end
    best = best - 1
    return best < 8 and fmt("\27[%dm", 30 + best) or fmt("\27[%dm", 90 + best - 8)
end

local SX, SY = 1, 1
if opts.symbols == "braille" then
    SX, SY = 2, 4
end

local cols, rows = 0, 0 -- terminal size
local want = "" -- current lavfi graph

local function term_size()
    if opts.cols > 0 and opts.rows > 0 then
        return opts.cols, opts.rows
    end
    local t = mp.get_property_native("term-size")
    if type(t) == "table" and (t.w or 0) > 0 and (t.h or 0) > 0 then
        return t.w, t.h
    end
    return 80, 24
end

-- scale the video to the characters it will occupy
local function update_filter()
    cols, rows = term_size()
    local w = mp.get_property_number("video-params/dw")
    local h = mp.get_property_number("video-params/dh")
    if not w or not h or w <= 0 or h <= 0 then
        return
    end
    local c, r = cols, rows
    if opts.fit ~= "fill" then
        local aspect = w / h * opts.cell -- in characters
        r = floor(c / aspect + 0.5)
        if r > rows then
            r = rows
            c = floor(r * aspect + 0.5)
        end
    end
    c, r = math.max(c, 1), math.max(r, 1)
    local graph = fmt("lavfi=[fps=%d,scale=%d:%d:flags=area,setsar=1]", opts.fps, c * SX, r * SY)
    if graph ~= want then
        want = graph
        mp.set_property("vf", graph)
        io.write("\27[2J")
    end
end
mp.observe_property("video-params/dw", "number", update_filter)
mp.observe_property("term-size", "native", update_filter)

local function lum(r, g, b)
    return (r * 3 + g * 6 + b) / 2550
end

-- brighten the shadows a little: dark films would otherwise be mostly spaces
local GAMMA = 0.8

-- the character already shows how bright a pixel is: its color only needs the hue, at full
-- brightness (at most 4×, so near-black noise does not light up)
local function vivid(r, g, b)
    local m = math.max(r, g, b)
    if m <= 0 then
        return 0, 0, 0
    end
    local k = math.min(255 / m, 4)
    return math.min(floor(r * k), 255), math.min(floor(g * k), 255), math.min(floor(b * k), 255)
end

local ticks = 0
local drawn_c, drawn_r = 0, 0

local function draw()
    -- term-size may not notify about a resized panel: look at it about once a second
    ticks = ticks + 1
    if ticks % opts.fps == 0 then
        local c, r = term_size()
        if c ~= cols or r ~= rows then
            update_filter()
        end
    end
    local s = mp.command_native({ "screenshot-raw", "video", "bgra" })
    if not s or not s.data or not s.w then
        return
    end
    local d, stride = s.data, s.stride
    local c, r = floor(s.w / SX), floor(s.h / SY)
    if c < 1 or r < 1 then
        return
    end
    local out, n = {}, 0
    if c ~= drawn_c or r ~= drawn_r then
        -- a new frame size (the filter changed, the panel resized): no leftovers around it
        drawn_c, drawn_r = c, r
        n = 1
        out[1] = "\27[2J"
    end
    local x0 = math.max(floor((cols - c) / 2), 0) + 1
    local y0 = math.max(floor((rows - r) / 2), 0) + 1
    local last = nil
    local plain = opts.colors == "none"
    for cy = 0, r - 1 do
        n = n + 1
        out[n] = fmt("\27[%d;%dH", y0 + cy, x0)
        for cx = 0, c - 1 do
            local ch, cr, cg, cb
            if SX == 1 then
                local i = cy * stride + cx * 4 + 1
                local b, g, rr = byte(d, i, i + 2)
                local l = lum(rr, g, b) ^ GAMMA
                ch = RAMP[floor(l * (NRAMP - 1) + 0.5) + 1]
                cr, cg, cb = rr, g, b
            else
                local bits, sr, sg, sb, lit = 0, 0, 0, 0, 0
                for dy = 0, 3 do
                    local row = (cy * 4 + dy) * stride
                    for dx = 0, 1 do
                        local i = row + (cx * 2 + dx) * 4 + 1
                        local b, g, rr = byte(d, i, i + 2)
                        if lum(rr, g, b) ^ GAMMA * 16 > BAYER[dx][dy] + 0.5 then
                            bits = bits + BRAILLE_BIT[dx][dy]
                            sr, sg, sb, lit = sr + rr, sg + g, sb + b, lit + 1
                        end
                    end
                end
                ch = BRAILLE[bits]
                if lit > 0 then
                    cr, cg, cb = floor(sr / lit), floor(sg / lit), floor(sb / lit)
                end
            end
            if ch ~= " " and not plain then
                cr, cg, cb = vivid(cr, cg, cb)
                -- coarse steps: neighbours share a color, fewer escape codes
                local code = color_code(cr - cr % 16, cg - cg % 16, cb - cb % 16)
                if code ~= last then
                    n = n + 1
                    out[n] = code
                    last = code
                end
            end
            n = n + 1
            out[n] = ch
        end
    end
    io.write(concat(out))
    io.flush()
end

io.write("\27[?25l\27[2J")
mp.add_periodic_timer(1 / opts.fps, draw)
