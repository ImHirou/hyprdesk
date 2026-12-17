# hyprdesk — notes for Claude

A Lua plugin for Hyprland 0.57+. It builds a "live" desktop out of elements: a video in an
area of the screen, terminal programs (cbonsai, cmatrix…), ASCII art, pictures. Elements are
paused by rules.

- **SPEC.md** is the source of truth for the architecture and the API. If a decision from
  §4.2 changes, update SPEC first.
- **The scope was agreed with the user in an interview** (SPEC §2). Do not touch the
  "not doing" list (§2.2) unless they ask. They may override the defaults of §18.
- **AUDIT.md** holds the verified facts about the system and the API as of 2026-12-16. If a
  fact is re-checked and has changed, fix AUDIT.
- SPEC.md and AUDIT.md are **local only**: removed from the public git history on
  2026-12-17 and hidden through `.git/info/exclude`. Never commit them and never link them
  from README, `install.sh` or examples. "SPEC §x" in code comments is fine.

## Language

- Talk to the user in Russian. SPEC and AUDIT are in Russian.
- README is in English: the repository is public (the user's decision, 2026-12-17).
- Code, identifiers and code comments are in English, as in the user's `hyprland.lua`.

## Environment (verified, details in AUDIT §2)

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
  measure the load before and after (the `hyprdesk-live` skill, budget in SPEC §13).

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
  (SPEC §6.7).
- Drivers are pure functions "spec → command string", tested against reference strings.
- Shell quoting only through `proc.quote`.
- Repository layout: SPEC §4.4.
- Git: commit as `90635522+ImHirou@users.noreply.github.com`; the remote is
  https://github.com/ImHirou/hyprdesk (public).
