-- SPDX-License-Identifier: GPL-3.0-or-later
-- kitty commands: `kitten panel` launch line, profiles (one kitty process per set of -o
-- overrides) and remote control (hide/show, os-panel geometry).

local proc = require("hyprdesk.proc")
local layout = require("hyprdesk.layout")
local state = require("hyprdesk.state")

local M = {}

-- Overrides every hyprdesk panel needs: transparent, exact size, no cursor animation
-- (a blinking cursor would wake kitty twice a second), remote control over a socket only.
-- Panels are decoration, not terminals: no mouse selection or copying, an arrow pointer,
-- no scrollback. (kitty cannot let clicks pass through; on an empty desktop that is fine.)
-- dynamic_background_opacity: glass panels set their underlay at run time, so they share
-- the kitty process with plain panels (SPEC §9.1).
M.BASE = {
    allow_remote_control = "socket-only",
    background_opacity = "0",
    clear_all_mouse_actions = "yes",
    confirm_os_window_close = "0",
    cursor_blink_interval = "0",
    cursor_trail = "0",
    default_pointer_shape = "arrow",
    dynamic_background_opacity = "yes",
    scrollback_lines = "0",
    window_padding_width = "0",
}

---@class hyprdesk.KittyProfile
---@field id string          short hash, used in --instance-group and the socket name
---@field config string      "user" | "none" | path
---@field overrides string[] sorted "key=value"

---Profile for a set of user overrides. Elements with equal profiles share one kitty process.
---@param overrides table<string, string|number|boolean>|nil
---@param config? string
---@return hyprdesk.KittyProfile
function M.profile(overrides, config)
    local merged = {}
    for k, v in pairs(M.BASE) do
        merged[k] = v
    end
    for k, v in pairs(overrides or {}) do
        if type(v) == "boolean" then
            v = v and "yes" or "no"
        end
        merged[k] = tostring(v)
    end
    local list = {}
    for k, v in pairs(merged) do
        list[#list + 1] = k .. "=" .. v
    end
    table.sort(list)
    config = config or "user"
    local id = proc.hash(config .. "\n" .. table.concat(list, "\n")):sub(1, 6)
    return { id = id, config = config, overrides = list }
end

---@param p hyprdesk.KittyProfile
---@return string
function M.socket(p)
    return state.path("kitty-" .. p.id .. ".sock")
end

---`kitten panel` command line for one element.
---@param inst hyprdesk.Instance
---@param p hyprdesk.KittyProfile
---@param program string[] argv run inside the panel
---@return string
function M.panel(inst, p, program)
    local mg = layout.margins(inst.box, inst.mon)
    local argv = {
        "kitten", "panel",
        "--edge=center",
        "--layer=" .. (inst.spec.layer or "bottom"),
        "--output-name=" .. inst.monitor,
        "--margin-top=" .. mg.top,
        "--margin-left=" .. mg.left,
        "--margin-right=" .. mg.right,
        "--margin-bottom=" .. mg.bottom,
        "--app-id=" .. inst.namespace,
        "--focus-policy=not-allowed",
        "--single-instance",
        "--instance-group=hyprdesk-" .. p.id,
        "--listen-on=unix:" .. M.socket(p),
        "--detach",
        "--detached-log=" .. state.path("kitty-" .. p.id .. ".log"),
    }
    if p.config == "none" then
        argv[#argv + 1] = "--config=NONE"
    elseif p.config ~= "user" then
        argv[#argv + 1] = "--config=" .. proc.expand(p.config)
    end
    for _, kv in ipairs(p.overrides) do
        argv[#argv + 1] = "-o"
        argv[#argv + 1] = kv
    end
    for _, a in ipairs(program) do
        argv[#argv + 1] = a
    end
    return proc.argv(argv)
end

---@param p hyprdesk.KittyProfile
---@param args string[]
---@return string
local function rc(p, args)
    local argv = { "kitten", "@", "--to", "unix:" .. M.socket(p) }
    for _, a in ipairs(args) do
        argv[#argv + 1] = a
    end
    return proc.argv(argv)
end

---@param inst hyprdesk.Instance
---@param p hyprdesk.KittyProfile
---@param action "hide"|"show"
---@return string
function M.visibility(inst, p, action)
    return rc(p, { "resize-os-window", "--match", "pid:" .. inst.pid, "--action=" .. action })
end

---Glass underlay of one panel: background opacity (and color) at run time.
---@param inst hyprdesk.Instance
---@param p hyprdesk.KittyProfile
---@param glass {tint: string|nil, alpha: number}
---@return string
function M.glass(inst, p, glass)
    local match = "pid:" .. inst.pid
    local cmd = rc(p, { "set-background-opacity", "--match", match, ("%g"):format(glass.alpha) })
    if glass.tint then
        cmd = rc(p, { "set-colors", "--match", match, "background=" .. glass.tint }) .. " && " .. cmd
    end
    return "( " .. cmd .. " ) &"
end

---Make the panel's color0 background transparent: programs like cmatrix paint every cell
---with color 0 ("black"), which background_opacity alone leaves opaque. Runs in the
---background; the theme's color0 is read from kitty itself. With glass, color0 cells get
---the underlay's opacity instead.
---@param inst hyprdesk.Instance
---@param p hyprdesk.KittyProfile
---@param alpha? number
---@return string
function M.transparent_black(inst, p, alpha)
    local to = proc.quote("unix:" .. M.socket(p))
    local match = "pid:" .. inst.pid
    return "( c0=$(kitten @ --to " .. to .. " get-colors --match " .. match .. " | awk '$1 == \"color0\" {print $2}')"
        .. " && [ -n \"$c0\" ] && kitten @ --to " .. to .. " set-colors --match " .. match
        .. " \"transparent_background_colors=$c0@" .. ("%g"):format(alpha or 0) .. "\" ) &"
end

---Move/resize a panel in place (the program keeps running).
---@param inst hyprdesk.Instance
---@param p hyprdesk.KittyProfile
---@return string
function M.move(inst, p)
    local mg = layout.margins(inst.box, inst.mon)
    return rc(p, {
        "resize-os-window", "--match", "pid:" .. inst.pid, "--action=os-panel", "--incremental",
        "margin-top=" .. mg.top, "margin-left=" .. mg.left,
        "margin-right=" .. mg.right, "margin-bottom=" .. mg.bottom,
    })
end

return M
