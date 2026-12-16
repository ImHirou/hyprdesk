# hyprdesk

Живой рабочий стол для Hyprland 0.57+ на Lua. Из элементов на слоях layer-shell собирается
сцена:

- терминальные программы (cbonsai, cmatrix, btop…);
- ASCII-арт из картинок, GIF и видео;
- картинки и видео в области экрана;
- обои под всеми элементами.

Элементы ставятся на паузу по правилам: окно в фокусе, полноэкранное окно, элемент закрыт
окнами, батарея, флаги простоя и блокировки. На паузе программа заморожена (SIGSTOP) и не
тратит CPU. Плагин переживает перезагрузку конфига (процессы подхватываются, а не
перезапускаются) и перезапускает упавшие элементы.

Статус: **v0.1**. Архитектура и планы — в [SPEC.md](SPEC.md).

## Требования

| Что | Зачем |
|---|---|
| Hyprland ≥ 0.57 (конфиг на Lua) | — |
| kitty ≥ 0.51 (`kitten panel`) | `term`, `ascii`, `image` |
| chafa | `ascii` |
| ImageMagick (`magick`) | `image` |
| mpvpaper, python3 | `video` и видео-обои (v0.1) |
| awww | обои-картинки |
| ffmpeg с VA-API | `hyprdesk prepare` |
| yt-dlp (по желанию) | `hyprdesk prepare <ссылка>` |

## Установка

```sh
git clone <repo> ~/src/hyprdesk
ln -s ~/src/hyprdesk/bin/hyprdesk ~/.local/bin/hyprdesk   # команда в терминале
```

В начале `~/.config/hypr/hyprland.lua`:

```lua
local HD = os.getenv("HOME") .. "/src/hyprdesk/lua"
package.path = HD .. "/?.lua;" .. HD .. "/?/init.lua;" .. package.path
```

Вспомогательные скрипты плагин находит сам: это `bin/` рядом с `lua/`.

## Пример

```lua
local desk = require("hyprdesk")

desk.setup({
    elements = {
        bonsai = desk.term({
            cmd = desk.preset.cbonsai({ wait = 8 }),
            box = desk.region.right({ padding = "10%" }),
        }),
        logo = desk.ascii({
            src = "/usr/share/pixmaps/archlinux-logo.png",
            box = { x = "77%", y = "50%", w = "13%", h = "40%" },
        }),
    },
    rules = {
        { when = "window_focused", pause = "all" },
        { when = "fullscreen", stop = "all" },
    },
})

hl.bind("SUPER + ALT + P", function() desk.toggle("all") end)
```

Больше примеров — в [examples/](examples/).

## Коротко об API

- **Элементы:** `desk.term`, `desk.ascii`, `desk.image`, `desk.video`, `desk.wallpaper`.
- **Раскладка `box`:**
  - явно: `{ x, y, w, h }` — пиксели, `"10%"`, `"50% - 20px"` или функции;
  - регионы: `desk.region.left({ padding = … })`;
  - якорь: `desk.place({ anchor = "top-right", … })`;
  - сетка: `desk.grid({ cols, rows, gap })`;
  - соотношение сторон: `aspect = "16:9"`.
- **Правила:** `{ when = <условие>, pause | hide | stop = <цели>, delay, resume_delay }`.
  - Условия: `window_focused` (можно с `class`/`title`), `windows_present`, `fullscreen`,
    `covered`, `on_battery`, `flag:<имя>`, `{ workspace = … }`, `{ time = "22:00-07:00" }`,
    функции, `any`/`all`/`not`.
  - Цели: `"all"`, id, `"@тег"`, `"wallpaper"`, список.
- **Терминальные панели** — украшение: мышью их не выделить, фон цвета `color0` прозрачный
  (`transparent_black = false` — оставить как есть). `ascii` по умолчанию рисует цветными
  символами (`symbols = "ascii"`), `"braille"` — точками, `"block"` — блоками.
- **Управление:** `desk.pause/resume/toggle/force/stop/start/restart(цель)`,
  `desk.flag(имя, bool)`, `desk.status_text()`.

## Команда `hyprdesk`

```
hyprdesk pause|resume|toggle|force|stop|start|restart [цель]
hyprdesk flag idle on|off
hyprdesk status
hyprdesk log [-f]
hyprdesk prepare video.mp4 --box 768x864 --fps 30   # перекодировать под элемент (VA-API),
                                                     # тонкие чёрные края исходника срезаются
hyprdesk kill-all                                    # аварийно убрать все процессы hyprdesk
```

## Ограничения v0.1

- Сцены (наборы элементов, переключение по воркспейсу и времени) появятся в v0.2.
- Видео показывает mpvpaper: его поверхность занимает весь экран, `hide` у видео означает
  остановку.
- Kitty-панели не пропускают клики насквозь (на пустом столе это не мешает).
- Картинка через `kitten icat` ложится по сетке символов.

## Лицензия

GPL-3.0-or-later, см. [LICENSE](LICENSE).
