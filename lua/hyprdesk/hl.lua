-- SPDX-License-Identifier: GPL-3.0-or-later
-- The only module that touches the global `hl` (Hyprland's Lua API). Normalizes field
-- shapes, wraps every callback in pcall and remembers handles so they can be released.

local log = require("hyprdesk.log")

local M = {}

---@type {kind: string, h: any}[]
local handles = {}
---@type table<table, boolean>
local live_timers = {}

---@return HL.API
local function api()
    return hl
end

---@return boolean
function M.available()
    return type(rawget(_G, "hl")) == "table"
end

---Wrap a callback: errors go to the log and a rate-limited notification instead of
---propagating into Hyprland.
---@param where string
---@param fn function
---@return function
function M.guard(where, fn)
    return function(...)
        local ok, err = xpcall(fn, debug.traceback, ...)
        if not ok then
            local short = tostring(err):match("^[^\n]*") or tostring(err)
            log.warn("%s", err)
            log.error("%s: %s", where, short)
        end
    end
end

-- normalization ---------------------------------------------------------------------------

local function num(v, default)
    return tonumber(v) or default
end

---@param t any
---@param a string
---@param b string
---@return number, number
local function pair(t, a, b)
    if type(t) == "table" or type(t) == "userdata" then
        local x = t[a] or t[1]
        local y = t[b] or t[2]
        return num(x, 0), num(y, 0)
    end
    return 0, 0
end

---@class hyprdesk.Reserved
---@field top number
---@field bottom number
---@field left number
---@field right number

---@class hyprdesk.Monitor: hyprdesk.LayoutMonitor
---@field name string
---@field description string
---@field x number            layout position (logical px)
---@field y number
---@field w number            logical size
---@field h number
---@field scale number
---@field reserved hyprdesk.Reserved
---@field workspace integer|nil   active workspace id
---@field special integer|nil     active special workspace id
---@field fullscreen boolean      active workspace has a fullscreen window

---@param m HL.Monitor
---@return hyprdesk.Monitor
local function norm_monitor(m)
    local scale = num(m.scale, 1)
    if scale <= 0 then
        scale = 1
    end
    local width, height = num(m.width, 0), num(m.height, 0)
    if (width == 0 or height == 0) and type(m.size) == "table" then
        width, height = pair(m.size, "width", "height")
    end
    if num(m.transform, 0) % 2 == 1 then
        width, height = height, width
    end
    local r = m.reserved
    local reserved
    if type(r) == "table" then
        reserved = { top = num(r.top, 0), bottom = num(r.bottom, 0), left = num(r.left, 0), right = num(r.right, 0) }
    else
        local v = num(r, 0)
        reserved = { top = v, bottom = v, left = v, right = v }
    end
    local ws = m.active_workspace
    local sp = m.active_special_workspace
    return {
        name = m.name,
        description = m.description or "",
        x = num(m.x, 0),
        y = num(m.y, 0),
        w = width / scale,
        h = height / scale,
        scale = scale,
        reserved = reserved,
        workspace = ws and ws.id or nil,
        special = sp and sp.id or nil,
        fullscreen = ws and ws.has_fullscreen and true or false,
    }
end

---@class hyprdesk.Window
---@field class string
---@field title string
---@field x number   layout coordinates (logical px)
---@field y number
---@field w number
---@field h number
---@field floating boolean
---@field fullscreen boolean
---@field pinned boolean
---@field workspace integer|nil
---@field monitor string|nil
---@field visible boolean

---@param w HL.Window
---@return hyprdesk.Window
local function norm_window(w)
    local x, y = pair(w.at, "x", "y")
    local ww, wh = pair(w.size, "x", "y")
    local ws = w.workspace
    local mon = w.monitor
    local fs = w.fullscreen
    return {
        class = w.class or "",
        title = w.title or "",
        x = x,
        y = y,
        w = ww,
        h = wh,
        floating = w.floating and true or false,
        fullscreen = fs ~= nil and fs ~= false and fs ~= 0,
        pinned = w.pinned and true or false,
        workspace = ws and ws.id or nil,
        monitor = mon and mon.name or nil,
        visible = (w.mapped ~= false) and not w.hidden,
    }
end

---@class hyprdesk.Layer
---@field namespace string
---@field pid integer
---@field layer integer
---@field x integer
---@field y integer
---@field w integer
---@field h integer
---@field mapped boolean   false: the surface exists but is not shown (a hidden kitty panel)

---@param l HL.LayerSurface
---@return hyprdesk.Layer
function M.norm_layer(l)
    return {
        namespace = l.namespace or "",
        pid = num(l.pid, -1),
        layer = num(l.layer, -1),
        x = num(l.x, 0),
        y = num(l.y, 0),
        w = num(l.w, 0),
        h = num(l.h, 0),
        mapped = l.mapped ~= false,
    }
end

-- queries -----------------------------------------------------------------------------------

---@return string
function M.version()
    local ok, v = pcall(function()
        return api().version()
    end)
    return ok and tostring(v) or "0"
end

---"0.57.2" >= "0.57"?
---@param have string
---@param need string
---@return boolean
function M.version_at_least(have, need)
    local a, b = {}, {}
    for n in have:gmatch("%d+") do
        a[#a + 1] = tonumber(n)
    end
    for n in need:gmatch("%d+") do
        b[#b + 1] = tonumber(n)
    end
    for i = 1, math.max(#a, #b) do
        local x, y = a[i] or 0, b[i] or 0
        if x ~= y then
            return x > y
        end
    end
    return true
end

---@return hyprdesk.Monitor[]
function M.monitors()
    local out = {}
    for _, m in ipairs(api().get_monitors() or {}) do
        out[#out + 1] = norm_monitor(m)
    end
    return out
end

---Find a monitor by name or "desc:<substring>"; nil selector → the first monitor.
---@param selector string|nil
---@return hyprdesk.Monitor|nil
function M.monitor(selector)
    local list = M.monitors()
    if selector == nil then
        return list[1]
    end
    local desc = selector:match("^desc:(.*)$")
    for _, m in ipairs(list) do
        if desc then
            if m.description:find(desc, 1, true) then
                return m
            end
        elseif m.name == selector then
            return m
        end
    end
    return nil
end

---@return hyprdesk.Window[]
function M.windows()
    local out = {}
    for _, w in ipairs(api().get_windows() or {}) do
        out[#out + 1] = norm_window(w)
    end
    return out
end

---Pointer position in layout coordinates (logical px), or nil.
---@return number|nil x, number|nil y
function M.cursor()
    local ok, p = pcall(function()
        return api().get_cursor_pos()
    end)
    if not ok or p == nil then
        return nil, nil
    end
    return pair(p, "x", "y")
end

---@return hyprdesk.Window|nil
function M.active_window()
    local w = api().get_active_window()
    return w and norm_window(w) or nil
end

---@return hyprdesk.Layer[]
function M.layers()
    local out = {}
    for _, l in ipairs(api().get_layers() or {}) do
        out[#out + 1] = M.norm_layer(l)
    end
    return out
end

---Snapshot of what the rules look at, for one monitor. Window coordinates are made
---relative to the monitor.
---@param mon hyprdesk.Monitor
---@return {active_window: hyprdesk.Window|nil, windows: hyprdesk.Window[]}
function M.snapshot(mon)
    local visible = {}
    for _, w in ipairs(M.windows()) do
        local on_ws = w.workspace ~= nil and (w.workspace == mon.workspace or w.workspace == mon.special)
        local here = w.monitor == nil or w.monitor == mon.name
        if w.visible and here and (on_ws or w.pinned) then
            w.x, w.y = w.x - mon.x, w.y - mon.y
            visible[#visible + 1] = w
        end
    end
    local active = M.active_window()
    if active then
        local on_ws = active.workspace ~= nil and (active.workspace == mon.workspace or active.workspace == mon.special)
        local here = active.monitor == nil or active.monitor == mon.name
        if not (active.visible and here and (on_ws or active.pinned)) then
            active = nil
        end
    end
    return { active_window = active, windows = visible }
end

-- actions -----------------------------------------------------------------------------------

---Run a shell command asynchronously (/bin/sh -c).
---@param cmd string
function M.exec(cmd)
    api().exec_cmd(cmd)
end

---@param event string
---@param fn function
---@return any
function M.on(event, fn)
    local sub = api().on(event, M.guard("event " .. event, fn))
    handles[#handles + 1] = { kind = "sub", h = sub }
    return sub
end

---@class hyprdesk.TimerHandle
---@field cancel fun(self: hyprdesk.TimerHandle)

---@param fn function
---@param ms integer
---@param repeating? boolean
---@return hyprdesk.TimerHandle
function M.timer(fn, ms, repeating)
    local handle = { cancelled = false }
    local wrapped = M.guard("timer", function(...)
        if handle.cancelled then
            return
        end
        if not repeating then
            live_timers[handle] = nil
        end
        fn(...)
    end)
    local t = api().timer(wrapped, { timeout = math.max(1, math.floor(ms)), type = repeating and "repeat" or "oneshot" })
    handle.t = t
    function handle:cancel()
        self.cancelled = true
        live_timers[self] = nil
        pcall(function()
            self.t:set_enabled(false)
        end)
    end
    live_timers[handle] = true
    return handle
end

---@param spec HL.LayerRuleSpec
function M.layer_rule(spec)
    local ok, rule = pcall(api().layer_rule, spec)
    if not ok then
        log.warn("layer_rule failed: %s", tostring(rule))
        return nil
    end
    handles[#handles + 1] = { kind = "rule", h = rule }
    return rule
end

local COLORS = { error = "rgb(ff5555)", warn = "rgb(ffb86c)", info = "rgb(a855f7)" }

---@param text string
---@param level? string
function M.notify(text, level)
    api().notification.create({ text = text, timeout = 6000, color = COLORS[level or "info"] or COLORS.info })
end

---Release subscriptions, repeating timers and layer rules created through this module.
function M.release()
    for _, e in ipairs(handles) do
        pcall(function()
            if e.kind == "sub" then
                e.h:remove()
            elseif e.kind == "rule" then
                e.h:set_enabled(false)
            end
        end)
    end
    handles = {}
    local timers = {}
    for h in pairs(live_timers) do
        timers[#timers + 1] = h
    end
    for _, h in ipairs(timers) do
        h:cancel()
    end
    live_timers = {}
end

return M
