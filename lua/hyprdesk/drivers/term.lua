-- SPDX-License-Identifier: GPL-3.0-or-later
-- term: a terminal program on a transparent kitty panel.

local proc = require("hyprdesk.proc")
local kitty = require("hyprdesk.kitty")
local palette = require("hyprdesk.palette")
local drivers = require("hyprdesk.drivers")

---@class hyprdesk.TermDriver: hyprdesk.Driver
local M = { kind = "term" }

---kitty overrides of an element: `kitty = {…}` plus font shortcuts.
---@param spec table
---@return table<string, string|number|boolean>
function M.overrides(spec)
    local o = {}
    if spec.kitty ~= nil then
        if type(spec.kitty) ~= "table" then
            error("kitty must be a table of kitty.conf options", 0)
        end
        for k, v in pairs(spec.kitty) do
            if type(k) ~= "string" or not k:match("^[%w_]+$") then
                error("kitty: bad option name " .. tostring(k), 0)
            end
            if type(v) ~= "string" and type(v) ~= "number" and type(v) ~= "boolean" then
                error("kitty." .. k .. ": expected a string, number or boolean", 0)
            end
            o[k] = v
        end
    end
    if spec.font_size ~= nil then
        if type(spec.font_size) ~= "number" or spec.font_size <= 0 then
            error("font_size must be a positive number", 0)
        end
        o.font_size = spec.font_size
    end
    if spec.font_family ~= nil then
        o.font_family = drivers.need_string(spec.font_family, "font_family")
    end
    return o
end

---Validate the fields every kitty-hosted element shares (fonts, cwd, env, profile, palette).
---@param spec table
---@param cfg hyprdesk.Config
function M.validate_common(spec, cfg)
    spec.profile = kitty.profile(M.overrides(spec), cfg.kitty.config)
    -- panels take the palette's colors (wallust, a table); "kitty" leaves its theme alone
    spec.recolor = cfg.palette and cfg.palette.apply and cfg.palette.source or nil
    if spec.interactive and spec.kind ~= "term" then
        cfg.warnings[#cfg.warnings + 1] = ("%s: interactive works for term and for host = \"media\"; ignored"):format(spec.id)
    end
    spec.interactive = spec.kind == "term" and spec.interactive and true or false
    if spec.transparent_black == nil then
        spec.transparent_black = true
    elseif type(spec.transparent_black) ~= "boolean" then
        error("transparent_black must be true or false", 0)
    end
    if spec.cwd ~= nil then
        spec.cwd = proc.expand(drivers.need_string(spec.cwd, "cwd"))
    end
    if spec.env ~= nil then
        if type(spec.env) ~= "table" then
            error("env must be a table { NAME = \"value\" }", 0)
        end
        for k, v in pairs(spec.env) do
            if type(k) ~= "string" or not k:match("^[%a_][%w_]*$") then
                error("env: bad variable name " .. tostring(k), 0)
            end
            if type(v) ~= "string" and type(v) ~= "number" then
                error("env." .. k .. ": expected a string", 0)
            end
        end
    end
end

function M.validate(spec, cfg)
    local cmd = spec.cmd
    if type(cmd) == "string" then
        if cmd == "" then
            error("cmd is empty", 0)
        end
    elseif type(cmd) == "table" then
        if #cmd == 0 then
            error("cmd is an empty array", 0)
        end
        for i, a in ipairs(cmd) do
            if type(a) ~= "string" and type(a) ~= "number" then
                error(("cmd[%d] must be a string"):format(i), 0)
            end
        end
        if spec.once == nil and cmd.once then
            spec.once = true
        end
    else
        error("cmd is required: a string for sh or an array of arguments", 0)
    end
    M.validate_common(spec, cfg)
    return spec
end

function M.restart_key(spec, _box)
    local cmd = spec.cmd
    if type(cmd) == "table" then
        local list = {}
        for i, a in ipairs(cmd) do
            list[i] = tostring(a)
        end
        cmd = list
    end
    return proc.hash(proc.canon({
        kind = spec.kind, cmd = cmd, once = spec.once or false, cwd = spec.cwd, env = spec.env,
        profile = spec.profile.id, layer = spec.layer, glass = spec.glass or nil,
        -- new in v0.3, only when set: keys of v0.2 panels stay the same
        interactive = spec.interactive or nil, recolor = spec.recolor,
    }))
end

---@param inst hyprdesk.Instance
---@return string[]
function M.program(inst)
    local spec = inst.spec
    local program = type(spec.cmd) == "string" and { "sh", "-c", spec.cmd } or spec.cmd
    return drivers.run_argv(inst, program, { once = spec.once, cwd = spec.cwd, env = spec.env })
end

function M.spawn(inst)
    return kitty.panel(inst, inst.spec.profile, M.program(inst))
end

function M.pause(inst)
    return proc.signal_group(inst.pid, "STOP")
end

function M.resume(inst)
    return proc.signal_group(inst.pid, "CONT")
end

-- hide keeps the program frozen; show only brings the surface back (resume decides later)
function M.hide(inst)
    return proc.signal_group(inst.pid, "STOP") .. "\n" .. kitty.visibility(inst, inst.spec.profile, "hide")
end

function M.show(inst)
    return kitty.visibility(inst, inst.spec.profile, "show")
end

function M.move(inst)
    return kitty.move(inst, inst.spec.profile)
end

---interactive: the pointer left the panel, the keyboard goes back (SPEC §10).
function M.release(inst)
    return kitty.release(inst, inst.spec.profile)
end

---Once the program's PID is known (and when the palette changes): palette, glass underlay,
---transparent color0. With a card the card is the underlay: the panel stays clear.
function M.ready(inst)
    local spec = inst.spec
    local glass = not spec.card and spec.glass or false
    return kitty.colors(inst, spec.profile, {
        palette = spec.recolor and palette.file() or nil,
        glass = glass,
        transparent_black = spec.transparent_black,
        alpha = glass and glass.alpha or 0,
    })
end

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
