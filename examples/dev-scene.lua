-- SPDX-License-Identifier: GPL-3.0-or-later
-- Small scene for live checks (see the hyprdesk-live skill). Loaded with dofile(), returns
-- the setup() options. Uses only programs and files that ship with common packages.
local desk = require("hyprdesk")

return {
    elements = {
        matrix = desk.term({
            cmd = desk.preset.cmatrix({ color = "magenta", speed = 6 }),
            box = { x = "55%", y = "10%", w = "35%", h = "35%" },
            tags = { "ambient" },
            prestart = true,
        }),
        bonsai = desk.term({
            cmd = desk.preset.cbonsai({ wait = 8 }),
            box = { x = "55%", y = "50%", w = "20%", h = "40%" },
            tags = { "ambient" },
            prestart = true,
        }),
        logo = desk.ascii({
            src = "/usr/share/pixmaps/archlinux-logo.png",
            box = { x = "77%", y = "50%", w = "13%", h = "40%" },
        }),
    },
    rules = {
        { when = "window_focused", pause = "all" },
    },
    debug = true,
}
