# hyprdesk

Живой рабочий стол для Hyprland 0.57+ на Lua. Из элементов на слоях layer-shell собирается
сцена:

- терминальные программы (cbonsai, cmatrix, btop…);
- ASCII-арт из картинок, GIF и видео;
- картинки и видео в области экрана;
- обои под всеми элементами.

Элементы ставятся на паузу по правилам: окно в фокусе, полноэкранное окно, элемент закрыт
окнами, батарея, флаги простоя и блокировки. На паузе программа заморожена (SIGSTOP) и не
тратит CPU. Сцены — именованные наборы элементов со своими обоями — переключаются клавишей,
по воркспейсу, по времени или по условию. Плагин переживает перезагрузку конфига (процессы
подхватываются, а не перезапускаются) и перезапускает упавшие элементы.

Статус: **v0.2 в работе** (сцены, свой медиа-хост `hyprdesk-media`, стекло). Архитектура и
планы — в [SPEC.md](SPEC.md).

## Требования

| Что | Зачем |
|---|---|
| Hyprland ≥ 0.57 (конфиг на Lua) | — |
| kitty ≥ 0.51 (`kitten panel`) | `term`, `ascii`, `image` |
| chafa | `ascii` |
| ImageMagick (`magick`) | `image` |
| libmpv, wayland, EGL, meson | сборка `hyprdesk-media`: `video` и видео-обои |
| mpvpaper, python3 (по желанию) | `video` и видео-обои с `host = "mpvpaper"` (как в v0.1) |
| awww | обои-картинки |
| ffmpeg с VA-API | `hyprdesk prepare` |
| yt-dlp (по желанию) | `hyprdesk prepare <ссылка>`, видео по ссылке |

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

Медиа-хост — без него видео не покажется (точная область, пауза и hide сигналами, звук,
клики):

```sh
meson setup media/build media && meson compile -C media/build
```

`bin/hyprdesk-media` запускает собранный `media/build/hyprdesk-media`.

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

Сцены:

```lua
desk.setup({
    wallpaper = desk.wallpaper({ src = "~/.cache/hyprdesk/wallpaper-1080p30.mp4" }),
    elements = { clip = desk.video({ … }), matrix = desk.term({ … }), sysmon = desk.term({ … }) },
    scenes = {
        day   = { "clip", "matrix" },
        night = { "matrix", wallpaper = desk.wallpaper({ src = "~/Pictures/night.png" }) },
        work  = { "sysmon" },
    },
    default_scene = "day",
    scene_rules = {                               -- сверху вниз, срабатывает первое
        { when = { workspace = 4 }, scene = "work" },
        { when = { time = "22:00-07:00" }, scene = "night" },
    },
})
hl.bind("SUPER + ALT + N", function() desk.scene("night") end)
hl.bind("SUPER + ALT + A", function() desk.scene("auto") end) -- вернуть автовыбор
```

Больше примеров — в [examples/](examples/).

## Коротко об API

- **Элементы:** `desk.term`, `desk.ascii`, `desk.image`, `desk.video`, `desk.wallpaper`.
  Видео и видео-обои показывает свой хост `hyprdesk-media` (точная область, hide без
  остановки, `sound`, `interactive`, `src = "https://…"` через yt-dlp; качество ссылки
  подбирается по высоте области, не больше 1080p и 30 fps). `host = "mpvpaper"` — прежний
  хост из v0.1. У `image` то же даёт `host = "media"`.
- **Видео рисуется дёшево:** mpv с `profile=fast` (около 1% времени GPU вместо ~16% у
  настроек по умолчанию). Вернуть качество: `mpv = { profile = "high-quality" }`.
- **Сцены:** `scenes = { имя = { "id", …, wallpaper = … } }`, `default_scene`,
  `scene_rules = { { when = <условие>, scene = "имя" } }`. Элемент вне сцены прячется
  (`inactive = "hide"`) или останавливается (`"stop"`). Общие для сцен элементы не трогаются.
- **Стекло:** `glass = true` или `{ tint = "#0E0819", alpha = 0.25 }` — полупрозрачная
  подложка и блюр Hyprland под элементом. Дорого над анимированными обоями.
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
  `desk.scene(имя | "auto")`, `desk.flag(имя, bool)`, `desk.status_text()`.

## Команда `hyprdesk`

```
hyprdesk pause|resume|toggle|force|stop|start|restart [цель]
hyprdesk scene [имя|auto]                            # показать / выбрать сцену
hyprdesk flag idle on|off
hyprdesk status
hyprdesk log [-f]
hyprdesk prepare video.mp4 --box 768x864 --fps 30   # перекодировать под элемент (VA-API),
                                                     # тонкие чёрные края исходника срезаются
hyprdesk kill-all                                    # аварийно убрать все процессы hyprdesk
```

## Ограничения

- С `host = "mpvpaper"` поверхность видео занимает весь экран, а `hide` означает остановку.
- Kitty-панели не пропускают клики насквозь (на пустом столе это не мешает).
- Картинка через `kitten icat` ложится по сетке символов (`host = "media"` — ровно в box).
- Скругления, рамки и тени (карточки) — v0.3.

## Лицензия

GPL-3.0-or-later, см. [LICENSE](LICENSE).
