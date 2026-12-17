---
name: hyprdesk-live
description: Работа с живой сессией Hyprland для проекта hyprdesk. Пробы Lua-API (hyprctl repl/eval, временные подписки на события), загрузка dev-сборки плагина без правки hyprland.lua, проверка геометрии слоёв и паузы элементов, замер нагрузки iGPU и CPU, уборка за собой. Используй всегда, когда нужно что-то запустить, проверить или измерить в работающем Hyprland, а не только в юнит-тестах, и когда нужно выяснить, как на самом деле ведёт себя hl.* API.
---

# Живая сессия Hyprland

Сессия — это рабочий стол пользователя, а не песочница. Любая проба должна быть короткой,
предсказуемой и убранной за собой.

## Правила

1. Ещё до пробы знать, как её убрать. После неё убрать всё:
   - процессы;
   - подписки (`sub:remove()`);
   - глобальные `_G.__hd_*`;
   - временные файлы.
2. Без спроса нельзя:
   - переключать воркспейсы и фокус;
   - снимать скриншот всего экрана;
   - ставить пакеты;
   - трогать `~/.config/hypr` и `~/.config/quickshell`.
3. `hyprctl reload config-only` — можно. Без `config-only` не нужно: тогда перечитываются
   и мониторы.
4. `hyprctl` синхронный, его команды выполняются в главном потоке композитора. Не гоняй
   его в плотном цикле.
5. Мерить нагрузку на фоне чужой работы бессмысленно: сначала снимай базовую линию.

## Пробы API

- Получить значение: `hyprctl repl 'return <выражение>'`. Возвращает строки и числа;
  таблицы и userdata сериализуй сам.
- Выполнить действие: `hyprctl eval '<код>'`. Печатает `ok` или текст ошибки.
- Имена глобальных переменных для проб — только с префиксом `_G.__hd_`.

Сериализатор полей-таблиц (вставлять прямо в выражение):

```lua
local function s(v) if type(v) == "table" then local t = {} for k, x in pairs(v) do t[#t+1] = tostring(k) .. "=" .. tostring(x) end return "{" .. table.concat(t, ",") .. "}" end return tostring(v) end
```

Временная подписка на событие — узнать, какие аргументы оно передаёт:

```sh
hyprctl eval '_G.__hd_ev = {}; _G.__hd_sub = hl.on("window.active", function(...) local w = (...); _G.__hd_ev[#_G.__hd_ev+1] = "n=" .. select("#", ...) .. " type=" .. type(w) .. " class=" .. tostring(w and w.class) end)'
# дождаться события (не провоцировать его, меняя фокус пользователю)
hyprctl repl 'return table.concat(_G.__hd_ev or {}, "\n")'
hyprctl eval '_G.__hd_sub:remove(); _G.__hd_sub = nil; _G.__hd_ev = nil'
```

Перезагрузка конфига всё равно стирает такие подписки. Но не надейся на неё: удаляй явно.

## Загрузка dev-сборки

**`hyprland.lua` пользователя уже подключает hyprdesk прямо из `~/Code/hyprdesk/lua`.**
Отсюда два следствия:
- Hyprland перезагружает конфиг при изменении любого подключённого Lua-модуля.
  Любая правка `lua/hyprdesk/*.lua` сразу уходит в живую сессию. Пиши файлы так, чтобы код
  оставался рабочим после каждой записи, и не меняй ключи перезапуска несовместимо.
- Пробная сцена через `setup()` заменяет конфиг пользователя: его элементы, которых нет в
  пробе, остановятся как сироты. Поэтому в пробную сцену **копируй элементы пользователя как
  есть** (сейчас это обои `~/.cache/hyprdesk/furina-1080p30.mp4` и правило
  `windows_present → pause all`), тогда они подхватятся с тем же PID. Вернуть всё:
  `hyprctl reload config-only`, пробные элементы остановятся как сироты.

Загрузка:

```sh
D=/home/rick/Code/hyprdesk
hyprctl eval "package.path = '$D/lua/?.lua;$D/lua/?/init.lua;' .. package.path; for k in pairs(package.loaded) do if k:match('^hyprdesk') then package.loaded[k] = nil end end; require('hyprdesk').setup(dofile('$D/examples/dev-scene.lua'))"
hyprctl repl 'return require("hyprdesk").status_text()'
```

- Чтобы подхватить изменения кода, повтори команду. Модули выгрузятся, а согласование
  подхватит уже запущенные процессы.
- Чтобы снять сцену: `hyprctl reload config-only` (вернёт конфиг пользователя). `shutdown()`
  остановит и элементы пользователя.
- Если Lua-состояние потеряно, а процессы остались: `$D/bin/hyprdesk kill-all`.

## Проверки

Геометрия и namespace. Уровни: 0 — background, 1 — bottom, 2 — top, 3 — overlay.

```sh
hyprctl -j layers | jq -c '.[] | .levels | to_entries[] | .key as $l | .value[] | select(.namespace | startswith("hyprdesk")) | {l: $l, namespace, pid, x, y, w, h}'
```

Пауза. PID берётся из `$XDG_RUNTIME_DIR/hyprdesk/<inst>.pid`; `T` значит остановлен,
`S`/`R` — работает. С v0.3 в pid-файле три поля: `<pid> <starttime> <hash>` — `cat` в
переменную даст все три.

```sh
read -r pid _ < "$XDG_RUNTIME_DIR/hyprdesk/<inst>.pid"
awk '{print $3}' /proc/$pid/stat
```

Процессы: `pgrep -af 'hyprdesk|kitten panel|kitty \+kitten panel'`.
Лог плагина: `$XDG_RUNTIME_DIR/hyprdesk/log`.

## Замер нагрузки

```sh
python3 /home/rick/Code/hyprdesk/.claude/skills/hyprdesk-live/scripts/perf.py 5
```

Скрипт выводит занятость GPU по RC6, частоты и по процессам (Hyprland, qs, kitty, mpv,
mpvpaper, программы из сцены и всё, где в командной строке есть `hyprdesk`): CPU, время
3D-движка (`GPU3D%`) и видеодвижка (`VIDEO%`) из DRM fdinfo. RC6 смазан Quickshell и cava
(музыка в браузере — и снег с визуализатором пляшут), поэтому сравнивай по колонкам
процессов: свой процесс плюс Hyprland.

Отрисовку самого клиента можно мерить и без пустого воркспейса: Hyprland шлёт frame callback
и слоям под окнами. Проба `hyprdesk-media` в углу на слое `bottom` + `perf.gpu_ns(pid)` до и
после — так сравнивались настройки mpv. Композицию (колонка Hyprland) — только на пустом
воркспейсе.

Мерь три состояния:
1. без сцены (базовая линия);
2. сцена работает;
3. всё на паузе.

Сравнивай с бюджетом из CLAUDE.md («The machine»). Базовая линия на 2026-12-16 — GPU около 37%,
Hyprland 5.7%, qs 6.2%.

Пока поверх элементов есть окна, Hyprland может их не перерисовывать. Для честного
замера «сцена видна» попроси пользователя открыть пустой воркспейс.

Длинная проверка с пользователем — сценарием в фоне: ждёт пустой воркспейс
(`hyprctl -j activeworkspace` → `windows == 0`, нет special), шаги подписывает уведомлениями
`hl.notification.create({ text = …, timeout = мс })`, перед и после каждого замера заново
проверяет, что воркспейс пуст, в конце сам делает `reload config-only` и проверяет уборку.
Пользователь может уйти посреди замера — такие замеры помечай как неточные.

## Визуальная проверка (только если без неё никак)

1. Попроси пользователя открыть пустой воркспейс.
2. Сними только область элемента: `grim -g "X,Y WxH" <scratchpad>/el.png`.
3. Посмотри снимок (Read) и удали файл.

Невидимый тестовый монитор (`hyprctl output create headless`) — только после эксперимента
проверки побочных эффектов: на нём может запуститься бар и снег Quickshell.

## Уборка — чек-лист

- [ ] `pgrep -af 'hyprdesk|hyprdesk-probe'` пусто (или осталось только то, что пользователь просил оставить)
- [ ] в `hyprctl -j layers` нет `hyprdesk`
- [ ] `hyprctl repl 'local n = 0 for k in pairs(_G) do if tostring(k):match("^__hd_") then n = n + 1 end end return n'` → `0`
- [ ] временные файлы в scratchpad удалены

## Известные грабли

- Пустой воркспейс в сценарии: `hyprctl -j activeworkspace` → `.windows == 0` и
  `hyprctl -j monitors` → `.[0].specialWorkspace.name == ""` (поля `id` у
  `specialWorkspace` в 0.57 нет).
- У btop есть file capabilities: его `/proc/<pid>/environ` принадлежит root, `tr … environ`
  ничего не даст. Опознание — по `starttime` из pid-файла.
- kitty `ls` → `is_focused` не показывает фокус клавиатуры у панели layer-shell. Дошли ли
  клавиши, видит только пользователь.
- Карточка kitty-элемента — свой экземпляр `<id>:card@<монитор>` (процесс `hyprdesk-card`).
- Правка Lua-файлов dev-сборки (worktree) после `hyprctl eval` с её `package.path` живую
  сессию не перезагружала (2026-12-17), но после правки повтори загрузку сам.

- **Правка `lua/hyprdesk/*.lua` скриптом — только атомарно** (временный файл рядом + `mv`).
  `open(path, 'w')` сначала обрезает файл: Hyprland успел перезагрузить конфиг на пустом
  `init.lua` и ушёл в аварийный режим (2026-12-17). После массовой правки — `hyprctl
  reload config-only` и проверка `status_text()`.
- Перезагрузка конфига стирает Lua-состояние. Всё, что создано через `eval`, живёт только
  до неё.
- `hl.exec_cmd` ничего не возвращает, и ошибки команды не видно. При отладке
  перенаправляй вывод в файл в `$XDG_RUNTIME_DIR/hyprdesk/`.
- `kitten panel --lines/--columns NNNpx` округляет размер до символов и добавляет padding
  из kitty.conf (768×864 → 779×875). Используй `--edge=center` с отступами и
  `-o window_padding_width=0`.
- У всех панелей одной `--instance-group` один PID kitty в `hl.get_layers()`. PID
  программы — только из pid-файла.
- `hl.get_layers({namespace = …})` — только точное совпадение.
- Программа внутри kitty — лидер своей сессии (`pgid = pid`). Сигнал группе:
  `kill -STOP -- -<pgid>`.
- **Не запускай плагин с имитацией Hyprland (`tests/fake_hl.lua`) вне `tests/run.lua`.**
  Без подмены `require("hyprdesk.state").dir` она пишет в живой
  `$XDG_RUNTIME_DIR/hyprdesk`: перезаписывает `state.lua` и дописывает лог. Проверить пробный
  конфиг офлайн можно, только если сначала задать `state.dir` в scratchpad.
- `pgrep -f '<строка>'` находит и твою же оболочку: её командная строка содержит эту строку.
  PID процесса бери из pid-файла или `ps -eo pid=,comm=` по имени.
- Оболочка — zsh: `$opts` без кавычек не делится на слова. Нужно `${=opts}` или массив.
- `hl.get_layers()` отдаёт и несмапленные слои (`mapped = false`: спрятанная kitty-панель),
  `hyprctl -j layers` — только видимые. Проверяя видимость из Lua, смотри `l.mapped`.
- У пользователя `binds.workspace_back_and_forth = true`: фокус на уже активный воркспейс
  уводит на предыдущий. Перед `hl.dsp.focus` сверяй `hyprctl activeworkspace` (второе поле
  первой строки: `workspace 8 (8) on monitor …`).
- Пока showcase загружен (`examples/showcase/run start`), правка `lua/hyprdesk/*.lua`
  перезагружает конфиг: showcase сменяется конфигом пользователя, Quickshell остаётся
  остановленным. После правки — снова `run start`; в конце — `run stop`.
- Пользователь может переключить воркспейс посреди съёмки: снимай `grim` только когда
  активен нужный воркспейс (проверка перед каждым снимком), иначе в кадр попадут его окна.
- hyprdesk-media: сигналы только самому PID (`kill -s USR1 <pid>`), не группе: дочерний
  yt-dlp от USR1 умер бы. Сборка без meson: см. команды в `media/meson.build` или собери
  руками wayland-scanner + gcc в `media/build/`.
