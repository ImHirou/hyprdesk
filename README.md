# hyprdesk

Живой рабочий стол для Hyprland 0.57+ на Lua: видео, терминальные программы, ASCII и
картинки прямо на обоях. Открыл окно — всё замерло и не тратит CPU.

![Пять сцен на пяти воркспейсах](docs/showcase/hero.webp)

| | |
|:-:|:-:|
| ![Эфир с YouTube и cava](docs/showcase/stream.webp) | ![Фильм с YouTube символами](docs/showcase/ascii.webp) |
| Видео и эфиры по ссылке | YouTube символами, вживую |
| ![Логотип проходит все раскладки](docs/showcase/layouts.webp) | ![Терминальные программы](docs/showcase/terminals.webp) |
| Раскладка на лету, без перезапуска | Любые терминальные программы |
| ![Палитра на лету](docs/showcase/palette.webp) | ![Окно закрывает один элемент](docs/showcase/rules.webp) |
| Палитра на лету | Окно закрыло элемент — пауза только у него |

## Установка

```sh
git clone https://github.com/ImHirou/hyprdesk ~/.local/share/hyprdesk
~/.local/share/hyprdesk/install.sh
```

Проверит зависимости (`--deps` поставит их через pacman), соберёт медиа-хост, добавит
команду `hyprdesk` и, спросив, подключит плагин в `hyprland.lua`. Удалить:
`install.sh --uninstall`.

## Конфиг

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

Больше — в [examples/](examples/), все поля и правила — в [SPEC.md](SPEC.md).

```sh
hyprdesk status                           # что запущено и почему
hyprdesk pause                            # всё на паузу; resume — обратно
hyprdesk scene work                       # сцена руками; scene auto — снова по правилам
hyprdesk prepare video.mp4 --box 768x864  # перекодировать под элемент (VA-API)
examples/showcase/run start               # сцены с анимаций выше на WS 6–10; run stop — обратно
```

---

GPL-3.0-or-later · В анимациях: эфир [Claude FM](https://www.youtube.com/watch?v=tRsQsTMvPNg),
[Spring](https://www.youtube.com/watch?v=WhWc3b3KhnY) © Blender Studio (CC BY 4.0), логотип и
обои Hyprland (BSD-3-Clause).
