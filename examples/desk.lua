-- SPDX-License-Identifier: GPL-3.0-or-later
-- The scene from SPEC §3 without scenes (one set of elements); examples/scenes.lua has
-- several. Paths are examples: replace them with your own files.
--
-- Prepare videos once (VA-API, sized for the element):
--   hyprdesk prepare ~/Videos/wallpaper.mp4 --box 1920x1080 --fps 30
--   hyprdesk prepare ~/Videos/clip.mp4 --element clip          (after the first setup)

local desk = require("hyprdesk")

desk.setup({
    -- base wallpaper under everything: a picture (awww) or a prepared video (hyprdesk-media)
    wallpaper = desk.wallpaper({ src = "~/Pictures/wallpaper.png", transition = "fade" }),

    elements = {
        -- video in the left half, 10% from the screen edges, the frame fills the area
        clip = desk.video({
            src = "~/.cache/hyprdesk/clip-768x864.mp4",
            box = desk.region.left({ padding = { "10%", 0, "10%", "10%" } }), -- top right bottom left
            fit = "cover",
            card = { radius = 16, shadow = 24 }, -- rounded corners, a border in the accent color, a shadow
        }),
        matrix = desk.term({
            cmd = desk.preset.cmatrix({ color = "magenta", speed = 6 }),
            box = { x = "55%", y = "10%", w = "35%", h = "35%" },
            tags = { "ambient" },
        }),
        bonsai = desk.term({
            cmd = desk.preset.cbonsai({ wait = 8 }),
            box = { x = "55%", y = "50%", w = "20%", h = "40%" },
            tags = { "ambient" },
            card = true, -- a card under the panel: the terminal sits inside its border and padding
        }),
        logo = desk.ascii({
            src = "/usr/share/pixmaps/archlinux-logo.png",
            box = { x = "77%", y = "50%", w = "13%", h = "40%" },
            colors = "palette", -- the terminal's 16 colors (your kitty theme)
        }),
    },

    -- palette = "wallust", -- colors from wallust (examples/wallust/hyprdesk.conf), applied on the fly

    rules = {
        { when = "window_focused", pause = "all" },             -- a focused window pauses everything
        -- { when = "window_focused", pause = { "clip", "@ambient" } },  -- or only some elements
        { when = "fullscreen", stop = { "clip" } },             -- fullscreen window → unload the video
        { when = "on_battery", stop = "@ambient" },             -- save power on battery
        { when = { any = { "flag:idle", "flag:locked" } }, pause = "all" },
    },
})

hl.bind("SUPER + ALT + P", function() desk.toggle("all") end)
