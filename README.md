# hyprdesk

A live desktop for Hyprland 0.57+, written in Lua: videos, terminal programs, ASCII art and
pictures right on your wallpaper. Open a window and everything freezes, using no CPU.

![Five scenes on five workspaces](docs/showcase/hero.webp)

| | |
|:-:|:-:|
| ![A YouTube stream with cava](docs/showcase/stream.webp) | ![A YouTube film as characters](docs/showcase/ascii.webp) |
| Videos and live streams by link | YouTube as text, live |
| ![The logo walks through every layout](docs/showcase/layouts.webp) | ![Terminal programs](docs/showcase/terminals.webp) |
| Layouts change on the fly, no restart | Any terminal program |
| ![The palette changes on the fly](docs/showcase/palette.webp) | ![A window covers one element](docs/showcase/rules.webp) |
| Palette on the fly | A window covers an element — only that one pauses |

## Install

```sh
git clone https://github.com/ImHirou/hyprdesk ~/.local/share/hyprdesk
~/.local/share/hyprdesk/install.sh
```

It checks the dependencies (`--deps` installs them with pacman), builds the media host, adds
the `hyprdesk` command and, if you agree, hooks the plugin into `hyprland.lua`. To remove:
`install.sh --uninstall`.

## Config

```lua
local desk = require("hyprdesk")

desk.setup({
    wallpaper = desk.wallpaper({ src = "~/Videos/wallpaper.mp4" }),
    elements = {
        radio  = desk.video({ src = "https://youtu.be/…", box = desk.region.left({ padding = "8%" }), card = true }),
        matrix = desk.term({ cmd = desk.preset.cmatrix(), box = { x = "55%", y = "8%", w = "37%", h = "40%" }, glass = true }),
        logo   = desk.ascii({ src = "~/logo.png", box = desk.place({ anchor = "bottom-right", w = "37%", h = "40%", margin = "8%" }) }),
        sysmon = desk.term({ cmd = { "btop" }, box = desk.region.full({ padding = "8%" }), interactive = true }),
    },
    scenes = { day = { "radio", "matrix", "logo" }, work = { "sysmon" } },
    scene_rules = { { when = { workspace = 4 }, scene = "work" } },
    rules = { { when = "windows_present", pause = "all" } },
})
```

More in [examples/](examples/); every field and rule is in [SPEC.md](SPEC.md) (in Russian).

```sh
hyprdesk status                           # what runs and why
hyprdesk pause                            # pause everything; resume to undo
hyprdesk scene work                       # pick a scene by hand; scene auto to go back to rules
hyprdesk prepare video.mp4 --box 768x864  # transcode for an element (VA-API)
examples/showcase/run start               # the scenes above on workspaces 6–10; run stop to undo
```

---

GPL-3.0-or-later · In the animations: the [Claude FM](https://www.youtube.com/watch?v=tRsQsTMvPNg)
live stream, [Spring](https://www.youtube.com/watch?v=WhWc3b3KhnY) © Blender Studio (CC BY 4.0),
the Hyprland logo and wallpapers (BSD-3-Clause).
