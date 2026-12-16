-- SPDX-License-Identifier: GPL-3.0-or-later
-- Minimal hyprdesk scene: a bonsai on the right, paused while any window has focus.
-- Paste into hyprland.lua (after package.path points at hyprdesk/lua, see README).

local desk = require("hyprdesk")

desk.setup({
    elements = {
        bonsai = desk.term({
            cmd = desk.preset.cbonsai({ wait = 8 }),
            box = desk.region.right({ padding = "10%" }),
        }),
    },
    rules = {
        { when = "window_focused", pause = "all" },
    },
})

hl.bind("SUPER + ALT + P", function() desk.toggle("all") end)
