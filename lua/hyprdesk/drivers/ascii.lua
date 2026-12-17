-- SPDX-License-Identifier: GPL-3.0-or-later
-- ascii: picture, GIF or video rendered as text art on a kitty panel (bin/hyprdesk-ascii).
-- A still picture is drawn once and costs nothing afterwards; GIFs and videos animate and
-- pause like term elements.

local proc = require("hyprdesk.proc")
local kitty = require("hyprdesk.kitty")
local drivers = require("hyprdesk.drivers")
local term = require("hyprdesk.drivers.term")

---@class hyprdesk.AsciiDriver: hyprdesk.Driver
local M = { kind = "ascii" }

local SYMBOLS = { "ascii", "block", "braille" }
local COLORS = { "full", "256", "palette", "none" }

function M.validate(spec, cfg)
    local src = proc.expand(drivers.need_string(spec.src, "src"))
    spec.src = src
    if drivers.is_url(src) then
        -- a link is a video: mpv opens it through yt-dlp (bin/hyprdesk-ascii)
        if not src:match("^https?://") then
            error("src: only http(s) links are supported", 0)
        end
        spec.media = "video"
    else
        spec.media = drivers.media(src) or "image"
    end
    spec.static = spec.media == "image"
    if type(spec.tool) == "function" then
        -- called with placeholders; hyprdesk-ascii fills in the real panel size
        local tool = spec.tool --[[@as function]]
        local ok, cmd = pcall(tool, src, "${COLUMNS}", "${LINES}")
        if not ok or type(cmd) ~= "string" then
            error("tool: the function must return a shell command string", 0)
        end
        spec.tool_cmd = cmd
        spec.tool = "custom"
    else
        spec.tool = drivers.enum(spec, "tool", { "chafa", "jp2a" }, "chafa")
    end
    spec.symbols = drivers.enum(spec, "symbols", SYMBOLS, "ascii")
    spec.colors = drivers.enum(spec, "colors", COLORS, "full")
    if spec.fps ~= nil and (type(spec.fps) ~= "number" or spec.fps <= 0) then
        error("fps must be a positive number", 0)
    end
    if spec.args ~= nil then
        if type(spec.args) ~= "table" then
            error("args must be an array of strings", 0)
        end
        for i, a in ipairs(spec.args) do
            if type(a) ~= "string" then
                error(("args[%d] must be a string"):format(i), 0)
            end
        end
    end
    spec.fit = drivers.enum(spec, "fit", { "contain", "fill" }, "contain")
    term.validate_common(spec, cfg)
    return spec
end

function M.restart_key(spec, _box)
    return proc.hash(proc.canon({
        kind = "ascii", src = spec.src, tool = spec.tool, tool_cmd = spec.tool_cmd, symbols = spec.symbols,
        colors = spec.colors, fps = spec.fps, args = spec.args, fit = spec.fit,
        profile = spec.profile.id, layer = spec.layer, cwd = spec.cwd, env = spec.env,
        recolor = spec.recolor, -- new in v0.3, only when set
    }))
end

---@param inst hyprdesk.Instance
---@return string[]
function M.program(inst)
    local spec = inst.spec
    local argv = { drivers.bin(inst, "hyprdesk-ascii"), "--colors", spec.colors, "--fit", spec.fit }
    if spec.symbols then
        argv[#argv + 1] = "--symbols"
        argv[#argv + 1] = spec.symbols
    end
    if spec.fps then
        argv[#argv + 1] = "--fps"
        argv[#argv + 1] = tostring(spec.fps)
    end
    if spec.tool == "custom" then
        argv[#argv + 1] = "--command"
        argv[#argv + 1] = spec.tool_cmd
    else
        argv[#argv + 1] = "--tool"
        argv[#argv + 1] = spec.tool
    end
    argv[#argv + 1] = "--"
    argv[#argv + 1] = spec.src
    for _, a in ipairs(spec.args or {}) do
        argv[#argv + 1] = a
    end
    return drivers.run_argv(inst, argv, { cwd = spec.cwd, env = spec.env })
end

function M.spawn(inst)
    return kitty.panel(inst, inst.spec.profile, M.program(inst))
end

M.pause = term.pause
M.resume = term.resume
M.hide = term.hide
M.show = term.show
M.move = term.move
M.ready = term.ready
M.stop = term.stop

return M
