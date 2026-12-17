-- SPDX-License-Identifier: GPL-3.0-or-later
-- Scenes (SPEC §7): a day desk, a quiet night with its own wallpaper, a work desk on
-- workspace 4, a light scene on battery. Paths are examples: replace them with your own.
--
-- Prepare the video wallpaper once (VA-API, sized for the screen):
--   hyprdesk prepare ~/Videos/wallpaper.mp4 --box 1920x1080 --fps 30 -o ~/.cache/hyprdesk/wallpaper-1080p30.mp4

local desk = require("hyprdesk")

desk.setup({
    -- base wallpaper of every scene that has none of its own; videos need hyprdesk-media
    -- built (meson setup media/build media && meson compile -C media/build)
    wallpaper = desk.wallpaper({ src = "~/.cache/hyprdesk/wallpaper-1080p30.mp4" }),

    elements = {
        clip = desk.video({
            src = "~/.cache/hyprdesk/clip-768x864.mp4",
            box = desk.region.left({ padding = { "10%", 0, "10%", "10%" } }),
            inactive = "stop", -- heavy: free the memory outside its scenes
        }),
        matrix = desk.term({
            cmd = desk.preset.cmatrix({ color = "magenta", speed = 6 }),
            box = { x = "55%", y = "10%", w = "35%", h = "35%" },
            glass = { tint = "#0E0819", alpha = 0.3 }, -- frosted underlay (costs GPU over a video)
            tags = { "ambient" },
        }),
        bonsai = desk.term({
            cmd = desk.preset.cbonsai({ wait = 8 }),
            box = { x = "55%", y = "50%", w = "20%", h = "40%" },
            tags = { "ambient" },
        }),
        logo = desk.ascii({
            src = "/usr/share/pixmaps/archlinux-logo.png",
            box = { x = "77%", y = "50%", w = "13%", h = "40%" },
        }),
        sysmon = desk.term({
            cmd = { "btop" },
            box = desk.region.right({ padding = "10%" }),
            interactive = true, -- a click gives btop the keyboard; the mouse works inside it
            card = true,
        }),
    },

    scenes = {
        day = { "clip", "matrix", "bonsai", "logo" },
        night = { "bonsai", "logo", wallpaper = desk.wallpaper({ src = "/usr/share/hypr/wall2.png" }) },
        light = { "logo", wallpaper = false }, -- no wallpaper at all
        work = { "sysmon" },
    },
    default_scene = "day",
    scene_rules = { -- top to bottom, the first match wins
        { when = "on_battery", scene = "light" },
        { when = { workspace = 4 }, scene = "work" },
        { when = { time = "22:00-07:00" }, scene = "night" },
    },

    rules = {
        { when = "window_focused", pause = "all" },
        { when = "fullscreen", hide = "all" },
        { when = { any = { "flag:idle", "flag:locked" } }, pause = "all" },
    },
})

hl.bind("SUPER + ALT + P", function() desk.toggle("all") end)
hl.bind("SUPER + ALT + D", function() desk.scene("day") end)
hl.bind("SUPER + ALT + N", function() desk.scene("night") end)
hl.bind("SUPER + ALT + A", function() desk.scene("auto") end) -- back to scene_rules
