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

## Загрузка dev-сборки (фаза 1+, пока hyprland.lua не подключает плагин)

```sh
D=/home/rick/Code/hyprdesk
hyprctl eval "package.path = '$D/lua/?.lua;$D/lua/?/init.lua;' .. package.path; for k in pairs(package.loaded) do if k:match('^hyprdesk') then package.loaded[k] = nil end end; require('hyprdesk').setup(dofile('$D/examples/dev-scene.lua'))"
hyprctl repl 'return require("hyprdesk").status_text()'
```

- Чтобы подхватить изменения кода, повтори команду. Модули выгрузятся, а согласование
  подхватит уже запущенные процессы.
- Чтобы снять сцену: `hyprctl eval 'require("hyprdesk").shutdown()'`, затем
  `hyprctl reload config-only`.
- Если Lua-состояние потеряно, а процессы остались: `$D/bin/hyprdesk kill-all`.

## Проверки

Геометрия и namespace. Уровни: 0 — background, 1 — bottom, 2 — top, 3 — overlay.

```sh
hyprctl -j layers | jq -c '.[] | .levels | to_entries[] | .key as $l | .value[] | select(.namespace | startswith("hyprdesk")) | {l: $l, namespace, pid, x, y, w, h}'
```

Пауза. PID берётся из `$XDG_RUNTIME_DIR/hyprdesk/<inst>.pid`; `T` значит остановлен,
`S`/`R` — работает.

```sh
awk '{print $3}' /proc/<pid>/stat
```

Процессы: `pgrep -af 'hyprdesk|kitten panel|kitty \+kitten panel'`.
Лог плагина: `$XDG_RUNTIME_DIR/hyprdesk/log`.

## Замер нагрузки

```sh
python3 /home/rick/Code/hyprdesk/.claude/skills/hyprdesk-live/scripts/perf.py 5
```

Скрипт выводит занятость GPU по RC6, частоты и CPU по процессам (Hyprland, qs, kitty, mpv,
mpvpaper, программы из сцены и всё, где в командной строке есть `hyprdesk`).

Мерь три состояния:
1. без сцены (базовая линия);
2. сцена работает;
3. всё на паузе.

Сравнивай с бюджетом SPEC §13. Базовая линия на 2026-12-16 — GPU около 37%,
Hyprland 5.7%, qs 6.2%.

Пока поверх элементов есть окна, Hyprland может их не перерисовывать. Для честного
замера «сцена видна» попроси пользователя открыть пустой воркспейс.

## Визуальная проверка (только если без неё никак)

1. Попроси пользователя открыть пустой воркспейс.
2. Сними только область элемента: `grim -g "X,Y WxH" <scratchpad>/el.png`.
3. Посмотри снимок (Read) и удали файл.

Невидимый тестовый монитор (`hyprctl output create headless`) — только после эксперимента
S9 из SPEC: на нём может запуститься бар и снег Quickshell.

## Уборка — чек-лист

- [ ] `pgrep -af 'hyprdesk|hyprdesk-probe'` пусто (или осталось только то, что пользователь просил оставить)
- [ ] в `hyprctl -j layers` нет `hyprdesk`
- [ ] `hyprctl repl 'local n = 0 for k in pairs(_G) do if tostring(k):match("^__hd_") then n = n + 1 end end return n'` → `0`
- [ ] временные файлы в scratchpad удалены

## Известные грабли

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
