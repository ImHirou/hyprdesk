# hyprdesk — notes for Claude

A Lua plugin for Hyprland 0.57+. It builds a "live" desktop out of elements: a video in an
area of the screen, terminal programs (cbonsai, cmatrix…), ASCII art, pictures. Elements are
paused by rules.

## Language

- README is in English: the repository is public (the user's decision, 2026-12-17).
- Code, identifiers and code comments are in English, as in the user's `hyprland.lua`.

## Environment (verified)

- Hyprland 0.57.2, Lua-only config. It embeds **Lua 5.5** (`liblua.so.5.5`). The system
  `lua` is 5.5.1 too, so the tests run on the same version.
- API reference: `/usr/share/hypr/stubs/hl.meta.lua` (generated). The 0.57 wiki can hardly
  be read programmatically: check behaviour through the stubs and `hyprctl repl`.
- **A config reload wipes the Lua state**: globals, subscriptions, timers.
- `hl.exec_cmd(cmd)` runs the command asynchronously through `/bin/sh -c` and returns `nil`
  (no PID).
- `hl.get_layers({namespace = …})` matches exactly only. `hl.get_layers()` also returns
  unmapped layers (`mapped = false`, e.g. a hidden kitty panel); `hyprctl -j layers` does not.
- `layer.opened` and `layer.closed` get an `HL.LayerSurface` (`namespace`, `pid`, `layer`,
  `x`, `y`, `w`, `h`). On close `pid = -1`.
- `hl.timer(cb, {timeout = ms, type = "oneshot"|"repeat"})`.
- A window has `size = {x, y}`, a monitor `size = {width, height}` and
  `reserved = {top, bottom, left, right}`.
- Lua 5.5 specifics: `for` loop variables are read-only. Do not use the `global` keyword.

## Hard rules for code that runs inside Hyprland

1. **Never block the main thread.** Forbidden: `io.popen`, `os.execute`, reading pipes,
   sockets and FIFOs, wait loops, `require` of C modules. Allowed: `hl.*`, `io.open` of
   small files in `$XDG_RUNTIME_DIR`, `/proc`, `/sys`.
2. Every `hl.on`, `hl.timer` and `hl.bind` handler runs through `pcall`. An error → the log
   and a notification (at most once per 10 s).
3. Only `lua/hyprdesk/hl.lua` touches `hl.*`.
4. Side effects go out in one batch: one `hl.exec_cmd` per evaluation of the rules.
5. **Signals go only to our own processes**: the PID comes from the pid file and is checked
   against `starttime` in `/proc/<pid>/stat`. Never SIGSTOP a Wayland window (ANR fires):
   only programs inside kitty and our own hosts.
6. Everything must survive a config reload:
   - the state lives in `$XDG_RUNTIME_DIR/hyprdesk/state.lua`;
   - running elements are adopted by their namespace `hyprdesk:<element>@<monitor>`.

## The machine

- Intel UHD 630 iGPU only; the NVIDIA GPU is dead, see the global CLAUDE.md. VA-API decodes
  H.264, HEVC and VP9, **not AV1**.
- A 1080p60 screen. Little RAM, swap nearly full. Hence:
  - one kitty per profile (~130 MB);
  - videos sized for their element, 24–30 fps.
- Idle, the GPU is already ~37% busy (the Quickshell snow). If a change affects drawing,
  measure the load before and after (the `hyprdesk-live` skill). Budget of a scene: running
  with no windows ≤ 10% of one core, ≤ +15 pp GPU, ≤ 350 MB RSS; all paused < 0.5% CPU.

## The live session is the user's desktop

- Anything started, checked or measured in the running Hyprland follows the
  **`hyprdesk-live`** skill (`.claude/skills/hyprdesk-live`).
- Keep probes short. Clean up after yourself: processes, subscriptions from `hyprctl eval`,
  `_G.__hd_*` globals, temporary files.
- Full-screen screenshots only when there is no other way (privacy). Check geometry with
  `hyprctl -j layers`, pausing with `/proc/<pid>/stat`.
- Not without asking:
  - switching workspaces or focus;
  - installing packages;
  - touching `~/.config/hypr` and `~/.config/quickshell` (the user's git repositories);
  - committing.
- `hyprctl reload config-only` is fine: saving the config does the same.
- The user has `binds.workspace_back_and_forth = true`: focusing the active workspace jumps
  to the previous one.

## Commands

- Tests: `lua tests/run.lua` (filter by name: `lua tests/run.lua reconcile`)
- Type check: `lua-language-server --check lua --checklevel=Warning --configpath="$PWD/.luarc.json"`
  (`.luarc.json` adds the Hyprland stubs and Lua 5.5; it is not found without `--configpath`).
- Loading a dev build into the running Hyprland without editing the config: the
  `hyprdesk-live` skill.
- Status: `hyprctl repl 'return require("hyprdesk").status_text()'`
- Emergency cleanup: `bin/hyprdesk kill-all`
- Showcase (workspaces 6–10, Quickshell off and back): `examples/showcase/run start|stop|demo`
- Install / uninstall for users: `install.sh`, `install.sh --uninstall`

## Lua style

- The project license is **GPL-3.0-or-later** (`LICENSE`). Every code file starts with
  `-- SPDX-License-Identifier: GPL-3.0-or-later` (`//` in C).
- 4-space indent. Modules as `local M = {} … return M`, no globals.
- LuaLS annotations (`---@class`, `---@param`) for the public API and the driver contract
  (`lua/hyprdesk/drivers/init.lua`).
- Drivers are pure functions "spec → command string", tested against reference strings.
- Shell quoting only through `proc.quote`.
- Layout: `lua/hyprdesk/` the plugin, `bin/` the CLI and helpers, `media/` the C hosts,
  `share/hyprdesk/` the mpv script, `tests/`, `examples/` (with `showcase/`), `docs/showcase/`.
- Git: commit as `90635522+ImHirou@users.noreply.github.com`; the remote is
  https://github.com/ImHirou/hyprdesk (public).
