-- SPDX-License-Identifier: GPL-3.0-or-later
-- hyprdesk showcase: one scene per workspace, 6–10 by default.
--   6  stream     — Claude FM live from YouTube in a rounded card; cava dances to it under glass
--   7  ascii      — a film from YouTube drawn as characters live; the Hyprland logo as ascii,
--                   braille and blocks; a GIF as animated text art
--   8  layouts    — the logo walks through regions, anchors and grid cells (`run tour`),
--                   moving without a restart
--   9  terminals  — btop (click it: keyboard and mouse), cmatrix on glass, cbonsai, Life
--  10  style      — cards, glass, a palette switched on the fly; a window over one element
--                   pauses only that one
--
-- Not a config for hyprland.lua: examples/showcase/run loads it through `hyprctl eval`
-- (setup(require(this).build(opts))) and `run stop` brings your own config back.

local desk = require("hyprdesk")

local M = {}

local HERE = debug.getinfo(1, "S").source:match("^@(.*)/[^/]*$") or "."

M.RADIO = "https://www.youtube.com/watch?v=tRsQsTMvPNg" -- Claude FM, the Claude channel's live radio
M.FILM = "https://www.youtube.com/watch?v=WhWc3b3KhnY" -- Spring, (c) Blender Studio, CC BY 4.0

-- WS 8: every step is a box and the line of code that makes it (shown under the logo).
-- The bottom 14% of the screen is the caption's, so the boxes stay above it.
local grid = desk.grid({ area = { x = "6%", y = "6%", w = "88%", h = "76%" }, cols = 4, rows = 3, gap = 24 })
local GRID = 'local cell = desk.grid({ cols = 4, rows = 3, gap = 24,\n    area = { x = "6%", y = "6%", w = "88%", h = "76%" } })\n'
M.TOUR = {
    { 'desk.region.left({ padding = { "6%", "3%", "16%", "6%" } })',
        desk.region.left({ padding = { "6%", "3%", "16%", "6%" } }) },
    { 'desk.region.right({ padding = { "6%", "6%", "16%", "3%" } })',
        desk.region.right({ padding = { "6%", "6%", "16%", "3%" } }) },
    { 'desk.region.top({ padding = { "6%", "6%", "3%" } })', desk.region.top({ padding = { "6%", "6%", "3%" } }) },
    { 'desk.region.bottom({ padding = { "3%", "6%", "16%" } })', desk.region.bottom({ padding = { "3%", "6%", "16%" } }) },
    { 'desk.region.top_left({ padding = "6%" })', desk.region.top_left({ padding = "6%" }) },
    { 'desk.region.top_right({ padding = "6%" })', desk.region.top_right({ padding = "6%" }) },
    { 'desk.region.bottom_right({ padding = { "3%", "6%", "16%", "3%" } })',
        desk.region.bottom_right({ padding = { "3%", "6%", "16%", "3%" } }) },
    { 'desk.region.bottom_left({ padding = { "3%", "3%", "16%", "6%" } })',
        desk.region.bottom_left({ padding = { "3%", "3%", "16%", "6%" } }) },
    { 'desk.region.center({ w = "30%", h = "45%" })', desk.region.center({ w = "30%", h = "45%" }) },
    { 'desk.place({ anchor = "top-right", w = "22%", h = "32%", margin = "4%" })',
        desk.place({ anchor = "top-right", w = "22%", h = "32%", margin = "4%" }) },
    { 'desk.place({ anchor = "top-left", w = "22%", h = "32%", margin = "4%" })',
        desk.place({ anchor = "top-left", w = "22%", h = "32%", margin = "4%" }) },
    { GRID .. "box = cell(1, 1, 2, 2)  -- column, row, colspan, rowspan", grid(1, 1, 2, 2) },
    { GRID .. "box = cell(3, 1, 2, 1)", grid(3, 1, 2, 1) },
    { GRID .. "box = cell(2, 2, 3, 2)", grid(2, 2, 3, 2) },
    { 'box = { x = "50% - 320px", y = "8%", w = 640, h = "70%" }', { x = "50% - 320px", y = "8%", w = 640, h = "70%" } },
    { "box = function(m) return { x = m.w - m.h * 0.5, y = 0, w = m.h * 0.5, h = m.h * 0.5 } end",
        function(m) return { x = m.w - m.h * 0.5, y = 0, w = m.h * 0.5, h = m.h * 0.5 } end },
}

---The caption of a tour step: the code that makes its box.
---@param step? integer
---@return string
function M.caption(step)
    local code = M.TOUR[((step or 1) - 1) % #M.TOUR + 1][1]
    return code:find("box = ", 1, true) and code or ("box = " .. code)
end

---@param name string snippet in code/ (a fragment of Lua, hence .txt)
---@param box any
local function code_card(name, box)
    return desk.term({
        cmd = { HERE .. "/code.py", HERE .. "/code/" .. name .. ".txt" },
        once = true,
        box = box,
        card = { radius = 14, padding = 16 },
    })
end

---setup() options of the showcase.
---@param o {assets: string, workspace?: integer, step?: integer, caption?: string}
---  caption: a file with the tour's caption (`run` writes M.caption(step) there)
---@return table
function M.build(o)
    local A = o.assets
    local ws = o.workspace or 6
    local logo = A .. "/logo.png"
    local step = M.TOUR[((o.step or 1) - 1) % #M.TOUR + 1]

    local wall = {
        hypr = desk.wallpaper({ src = A .. "/wall-hypr.png" }),
        dark = desk.wallpaper({ src = A .. "/wall-dark.png" }),
        tri = desk.wallpaper({ src = A .. "/wall-tri.png" }),
    }
    local g7 = desk.grid({ area = desk.region.full({ padding = { "5%", "4%" } }), cols = 4, rows = 3, gap = 20 })
    -- btop needs 80×24 characters: the left half is its; the rest is a grid on the right
    local g9 = desk.grid({ area = { x = "52%", y = "5%", w = "45%", h = "90%" }, cols = 2, rows = 3, gap = 20 })
    local g10 = desk.grid({ area = desk.region.full({ padding = { "6%", "4%", "5%" } }), cols = 3, rows = 3, gap = 24 })
    local tile = { radius = 14 }

    return {
        palette = { wallust = A .. "/palette.conf" }, -- `run palette neon|hypr|ember` rewrites it

        elements = {
            -- 6 · stream -----------------------------------------------------------------------
            radio = desk.video({
                src = M.RADIO,
                box = { x = "4%", y = "8%", w = "60%", h = "60%" },
                aspect = "16:9",
                sound = true, -- cava below hears it
                volume = 35,
                interactive = true, -- click: pause / play, wheel: volume
                card = { radius = 18, border = { 2, "accent" }, shadow = 32 },
            }),
            bars = desk.term({
                cmd = desk.preset.cava({ config = HERE .. "/cava.conf" }),
                box = { x = "4%", y = "73%", w = "60%", h = "19%" },
                glass = true,
                card = { radius = 18 },
            }),
            code6 = code_card("stream", { x = "67%", y = "8%", w = "29%", h = "84%" }),

            -- 7 · ascii ------------------------------------------------------------------------
            film = desk.ascii({
                src = M.FILM,
                box = g7(1, 1, 3, 2),
                fps = 15,
                font_size = 7, -- 4× the characters: more detail (a kitty of its own)
                args = { "--start=130" }, -- the close-ups of the girl: a face reads well as text
            }),
            logo_braille = desk.ascii({ src = logo, box = g7(4, 1), symbols = "braille", card = tile }),
            logo_block = desk.ascii({ src = logo, box = g7(4, 2), symbols = "block", card = tile }),
            logo_ascii = desk.ascii({ src = logo, box = g7(3, 3), colors = "palette", card = tile }),
            spin = desk.ascii({ src = A .. "/spin.gif", box = g7(4, 3), symbols = "braille", card = tile }),
            code7 = code_card("ascii", g7(1, 3, 2, 1)),

            -- 8 · layouts ----------------------------------------------------------------------
            -- a new box moves the panel in place (kitty os-panel); the card under it is redrawn
            tour = desk.ascii({ src = logo, box = step[2], symbols = "block", card = { radius = 16 }, animation = "none" }),
            -- one panel for every step: it redraws when `run` rewrites the file (a new command
            -- would restart the panel, and the old caption could still be closing)
            caption = desk.term({
                cmd = { HERE .. "/code.py", "--watch", o.caption or (A .. "/caption.txt") },
                box = { x = "6%", y = "86%", w = "88%", h = "12%" },
                font_size = 20, -- readable in a GIF (its own kitty)
                animation = "none",
            }),

            -- 9 · terminals --------------------------------------------------------------------
            sysmon = desk.term({
                cmd = { "btop", "-p", "2" }, -- cpu, memory, network: no process list in the GIFs
                box = { x = "3%", y = "5%", w = "48%", h = "90%" },
                interactive = true, -- a click gives it the keyboard; the mouse works inside
                card = true,
            }),
            matrix = desk.term({
                cmd = desk.preset.cmatrix({ color = "magenta", speed = 5 }),
                box = g9(1, 1),
                glass = true,
                card = { radius = 16 },
            }),
            bonsai = desk.term({ cmd = desk.preset.cbonsai({ wait = 4, time = 0.05 }), box = g9(2, 1), card = { radius = 16 } }),
            life = desk.term({ cmd = { HERE .. "/life.py", "--seed", logo }, box = g9(1, 2, 2, 1), card = { radius = 16 } }),
            code9 = code_card("terminals", g9(1, 3, 2, 1)),

            -- 10 · style and rules -------------------------------------------------------------
            rain = desk.term({
                cmd = desk.preset.cmatrix({ rainbow = true, speed = 4 }),
                box = g10(1, 1, 1, 2),
                glass = { tint = "#0E0819", alpha = 0.25 },
                card = { radius = 28, border = { 1, "foreground" } },
                tags = { "demo" },
            }),
            soup = desk.term({
                cmd = { HERE .. "/life.py", "--fps", "10" }, -- no picture: a random soup
                box = g10(2, 1, 1, 2),
                card = { radius = 4, border = { 3, "accent" }, shadow = 40 },
                tags = { "demo" },
            }),
            mark = desk.ascii({
                src = logo,
                box = g10(3, 1, 1, 2),
                symbols = "block",
                colors = "palette",
                card = { radius = 40, border = false, fill = "color5", alpha = 0.18 },
                tags = { "demo" },
            }),
            code10 = code_card("rules", g10(1, 3, 3, 1)),
        },

        scenes = {
            home = { wallpaper = wall.hypr },
            stream = { "radio", "bars", "code6", wallpaper = wall.hypr },
            ascii = { "film", "logo_braille", "logo_block", "logo_ascii", "spin", "code7", wallpaper = wall.dark },
            layouts = { "tour", "caption", wallpaper = wall.dark },
            terminals = { "sysmon", "matrix", "bonsai", "life", "code9", wallpaper = wall.dark },
            style = { "rain", "soup", "mark", "code10", wallpaper = wall.tri },
        },
        default_scene = "home",
        scene_rules = {
            { when = { workspace = ws }, scene = "stream" },
            { when = { workspace = ws + 1 }, scene = "ascii" },
            { when = { workspace = ws + 2 }, scene = "layouts" },
            { when = { workspace = ws + 3 }, scene = "terminals" },
            { when = { workspace = ws + 4 }, scene = "style" },
        },

        rules = {
            -- windows on a workspace pause the whole desk — except on the rules workspace
            { when = { all = { "windows_present", { ["not"] = { workspace = ws + 4 } } } }, pause = "all" },
            -- there a window over an element pauses only that element
            { when = { covered = { threshold = 0.5 } }, pause = "@demo" },
            { when = "fullscreen", hide = "all" },
        },
    }
end

return M
