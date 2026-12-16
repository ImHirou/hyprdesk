-- SPDX-License-Identifier: GPL-3.0-or-later
-- Ready-made command lines for term elements. Each preset returns an argv array;
-- `once = true` on the array means "run once and keep the output on screen".

local M = {}

local function opt(argv, flag, v)
    if v ~= nil then
        argv[#argv + 1] = flag .. "=" .. tostring(v)
    end
end

---cbonsai growing trees forever. Slow by default (balance profile).
---@param o? {wait?: number, time?: number, life?: integer, multiplier?: integer, message?: string, base?: integer, leaf?: string, color?: string, seed?: integer}
---@return string[]
function M.cbonsai(o)
    o = o or {}
    local argv = { "cbonsai", "--live", "--infinite" }
    opt(argv, "--time", o.time or 0.08)
    opt(argv, "--wait", o.wait or 8)
    opt(argv, "--life", o.life)
    opt(argv, "--multiplier", o.multiplier)
    opt(argv, "--message", o.message)
    opt(argv, "--base", o.base)
    opt(argv, "--leaf", o.leaf)
    opt(argv, "--color", o.color)
    opt(argv, "--seed", o.seed)
    return argv
end

---cmatrix rain. speed is cmatrix's update delay 0–10 (higher = slower), default 6.
---@param o? {color?: string, speed?: integer, bold?: boolean, rainbow?: boolean, async?: boolean, japanese?: boolean}
---@return string[]
function M.cmatrix(o)
    o = o or {}
    local argv = { "cmatrix" }
    if o.bold ~= false then
        argv[#argv + 1] = "-b"
    end
    if o.async then
        argv[#argv + 1] = "-a"
    end
    if o.japanese then
        argv[#argv + 1] = "-c"
    end
    argv[#argv + 1] = "-u"
    argv[#argv + 1] = tostring(o.speed or 6)
    if o.rainbow then
        argv[#argv + 1] = "-r"
    elseif o.color then
        argv[#argv + 1] = "-C"
        argv[#argv + 1] = o.color
    end
    return argv
end

---cava with ncurses output. Without `config`, writes a minimal config into the runtime dir.
---@param o? {config?: string, framerate?: integer}
---@return string[]
function M.cava(o)
    o = o or {}
    if o.config then
        return { "cava", "-p", o.config }
    end
    local fr = math.floor(o.framerate or 30)
    local script = "f=\"${XDG_RUNTIME_DIR:-/tmp}/hyprdesk/cava.conf\"; "
        .. "printf '[general]\\nframerate = " .. fr .. "\\n[output]\\nmethod = ncurses\\n' > \"$f\" && exec cava -p \"$f\""
    return { "sh", "-c", script }
end

---@return string[]
function M.btop()
    return { "btop" }
end

---fastfetch printed once; the output stays on screen.
---@param o? {args?: string[]}
---@return string[]
function M.fastfetch(o)
    local argv = { "fastfetch", once = true }
    for _, a in ipairs((o and o.args) or {}) do
        argv[#argv + 1] = a
    end
    return argv
end

return M
