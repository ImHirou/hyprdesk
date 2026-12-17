-- SPDX-License-Identifier: GPL-3.0-or-later
-- Pause rules: condition × targets × action (+ delay / resume_delay) → the wanted action
-- for every instance. Pure logic: the context snapshot and the clock come from outside.

local log = require("hyprdesk.log")

local M = {}

---@alias hyprdesk.Action "run"|"pause"|"hide"|"stop"

---@class hyprdesk.Ctx
---@field monitor hyprdesk.Monitor
---@field active_window hyprdesk.Window|nil
---@field windows hyprdesk.Window[]       visible on the monitor, monitor-relative coordinates
---@field flags table<string, boolean>
---@field on_battery boolean
---@field time integer                    minutes since local midnight
---@field scene string                    active scene (the one before the switch, inside scene_rules)

local STRENGTH = { run = 0, pause = 1, hide = 2, stop = 3 }
M.STRENGTH = STRENGTH

---@param a hyprdesk.Action
---@param b hyprdesk.Action
---@return hyprdesk.Action
function M.stronger(a, b)
    return STRENGTH[b] > STRENGTH[a] and b or a
end

local function fail(msg)
    error(msg, 0)
end

local function check_pattern(p, what)
    if type(p) ~= "string" then
        fail(what .. ": expected a Lua pattern string")
    end
    local ok, err = pcall(string.find, "", p)
    if not ok then
        fail(what .. ": bad Lua pattern " .. string.format("%q", p) .. ": " .. tostring(err))
    end
end

local function patterns(v, what)
    if v == nil then
        return nil
    end
    local list = type(v) == "table" and v or { v }
    for _, p in ipairs(list) do
        check_pattern(p, what)
    end
    return list
end

local function any_match(s, list)
    for _, p in ipairs(list) do
        if s:find(p) then
            return true
        end
    end
    return false
end

---Share of `box` covered by windows, sampled on a 16×9 grid of points.
---@param box hyprdesk.Box
---@param windows hyprdesk.Window[]
---@return number
function M.covered_fraction(box, windows)
    if #windows == 0 then
        return 0
    end
    local nx, ny, hit = 16, 9, 0
    for i = 0, nx - 1 do
        local px = box.x + (i + 0.5) * box.w / nx
        for j = 0, ny - 1 do
            local py = box.y + (j + 0.5) * box.h / ny
            for _, w in ipairs(windows) do
                if px >= w.x and px < w.x + w.w and py >= w.y and py < w.y + w.h then
                    hit = hit + 1
                    break
                end
            end
        end
    end
    return hit / (nx * ny)
end

---"22:00-07:00" → start, finish in minutes; the interval may cross midnight.
---@param s any
---@return integer, integer
function M.parse_time_range(s)
    local h1, m1, h2, m2 = tostring(s):match("^%s*(%d%d?):(%d%d)%s*%-%s*(%d%d?):(%d%d)%s*$")
    if not h1 then
        fail(("time: expected \"HH:MM-HH:MM\", got %q"):format(tostring(s)))
    end
    local a, b = tonumber(h1) * 60 + tonumber(m1), tonumber(h2) * 60 + tonumber(m2)
    if a >= 24 * 60 or b > 24 * 60 or tonumber(m1) > 59 or tonumber(m2) > 59 then
        fail(("time: bad time in %q"):format(s))
    end
    return a, b
end

---@param now integer minutes since midnight
---@param a integer
---@param b integer
---@return boolean
function M.in_time_range(now, a, b)
    if a == b then
        return true
    elseif a < b then
        return now >= a and now < b
    end
    return now >= a or now < b
end

---@alias hyprdesk.Cond fun(ctx: hyprdesk.Ctx, inst: hyprdesk.Instance): boolean

local compile_cond

---@param list any
---@param needs table
---@param what string
---@return hyprdesk.Cond[]
local function compile_list(list, needs, what)
    if type(list) ~= "table" or #list == 0 then
        fail(what .. ": expected a non-empty list of conditions")
    end
    local out = {}
    for i, c in ipairs(list) do
        out[i] = compile_cond(c, needs, what .. "[" .. i .. "]")
    end
    return out
end

---@param opts any
---@param needs table
---@return hyprdesk.Cond
local function focused_cond(opts, needs)
    if opts == true or opts == nil then
        return function(ctx)
            return ctx.active_window ~= nil
        end
    end
    if type(opts) ~= "table" then
        fail("window_focused: expected { class = …, title = … }")
    end
    local classes = patterns(opts.class, "window_focused.class")
    local titles = patterns(opts.title, "window_focused.title")
    needs.window_props = true -- re-evaluate on title/class changes
    return function(ctx)
        local w = ctx.active_window
        if not w then
            return false
        end
        if classes and not any_match(w.class, classes) then
            return false
        end
        if titles and not any_match(w.title, titles) then
            return false
        end
        return true
    end
end

---@param opts any
---@param needs table
---@return hyprdesk.Cond
local function covered_cond(opts, needs)
    needs.covered = true
    local threshold = 0.9
    if type(opts) == "number" then
        threshold = opts
    elseif type(opts) == "table" and opts.threshold ~= nil then
        threshold = opts.threshold
    elseif opts ~= true and opts ~= nil and type(opts) ~= "table" then
        fail("covered: expected { threshold = 0.9 }")
    end
    if type(threshold) ~= "number" or threshold <= 0 or threshold > 1 then
        fail("covered.threshold must be in (0, 1]")
    end
    return function(ctx, inst)
        return M.covered_fraction(inst.box, ctx.windows) >= threshold - 1e-9
    end
end

local SIMPLE = {
    window_focused = function(_, needs)
        return focused_cond(nil, needs)
    end,
    windows_present = function()
        return function(ctx)
            return #ctx.windows > 0
        end
    end,
    fullscreen = function()
        return function(ctx)
            if ctx.monitor.fullscreen then
                return true
            end
            for _, w in ipairs(ctx.windows) do
                if w.fullscreen then
                    return true
                end
            end
            return false
        end
    end,
    covered = function(_, needs)
        return covered_cond(nil, needs)
    end,
    on_battery = function(_, needs)
        needs.battery = true
        return function(ctx)
            return ctx.on_battery == true
        end
    end,
}

local function flag_cond(name, needs)
    if type(name) ~= "string" or not name:match("^[%w_%-]+$") then
        fail("flag: bad flag name " .. tostring(name))
    end
    needs.flags = true
    return function(ctx)
        return ctx.flags[name] == true
    end
end

---@param c any
---@param needs table
---@param what string
---@return hyprdesk.Cond
function compile_cond(c, needs, what)
    local t = type(c)
    if t == "function" then
        return function(ctx, inst)
            local ok, r = pcall(c, ctx, inst)
            if not ok then
                log.warn("%s: condition function failed: %s", what, tostring(r))
                return false
            end
            return r and true or false
        end
    elseif t == "string" then
        if SIMPLE[c] then
            return SIMPLE[c](nil, needs)
        end
        local flag = c:match("^flag:(.*)$")
        if flag then
            return flag_cond(flag, needs)
        end
        if c == "screenshare" then
            fail(what .. ": \"screenshare\" is not supported yet")
        end
        fail(("%s: unknown condition %q"):format(what, c))
    elseif t ~= "table" then
        fail(what .. ": expected a condition (string, table or function), got " .. t)
    end
    local key, val = next(c)
    if key == nil then
        fail(what .. ": empty condition table")
    end
    if next(c, key) ~= nil then
        fail(what .. ": one condition per table; combine with { all = {…} } or { any = {…} }")
    end
    if key == "any" or key == "all" then
        local list = compile_list(val, needs, what .. "." .. key)
        local want = key == "any"
        return function(ctx, inst)
            for _, f in ipairs(list) do
                if f(ctx, inst) == want then
                    return want
                end
            end
            return not want
        end
    elseif key == "not" then
        local f = compile_cond(val, needs, what .. ".not")
        return function(ctx, inst)
            return not f(ctx, inst)
        end
    elseif key == "window_focused" then
        return focused_cond(val, needs)
    elseif key == "covered" then
        return covered_cond(val, needs)
    elseif key == "flag" then
        return flag_cond(val, needs)
    elseif key == "workspace" then
        local set = {}
        local list = type(val) == "table" and val or { val }
        for _, w in ipairs(list) do
            if math.type(w) ~= "integer" then
                fail(what .. ".workspace: expected workspace ids (integers)")
            end
            set[w] = true
        end
        return function(ctx)
            return ctx.monitor.workspace ~= nil and set[ctx.monitor.workspace] == true
        end
    elseif key == "time" then
        local a, b = M.parse_time_range(val)
        needs.time = true
        return function(ctx)
            return M.in_time_range(ctx.time, a, b)
        end
    elseif SIMPLE[key] and val == true then
        return SIMPLE[key](nil, needs)
    end
    fail(("%s: unknown condition %q"):format(what, tostring(key)))
    error("unreachable")
end
M.compile_cond = compile_cond

---@alias hyprdesk.Target fun(inst: hyprdesk.Instance): boolean

---@param t any
---@param known table<string, boolean>
---@param what string
---@param warnings string[]
---@return hyprdesk.Target
local function compile_targets(t, known, what, warnings)
    local ty = type(t)
    if ty == "function" then
        return function(inst)
            local ok, r = pcall(t, inst)
            return ok and r and true or false
        end
    elseif ty == "string" then
        if t == "all" then
            return function()
                return true
            end
        elseif t == "wallpaper" then
            -- the base wallpaper and the wallpapers of scenes
            return function(inst)
                return inst.spec.kind == "wallpaper"
            end
        end
        local tag = t:match("^@(.+)$")
        if tag then
            return function(inst)
                return inst.spec.tags[tag] == true
            end
        end
        if not known[t] then
            warnings[#warnings + 1] = ("%s: no element %q"):format(what, t)
        end
        return function(inst)
            return inst.element == t
        end
    elseif ty == "table" then
        local list = {}
        for i, x in ipairs(t) do
            list[i] = compile_targets(x, known, what, warnings)
        end
        return function(inst)
            for _, f in ipairs(list) do
                if f(inst) then
                    return true
                end
            end
            return false
        end
    end
    fail(what .. ": targets must be \"all\", an id, \"@tag\", a list or a function")
    error("unreachable")
end
M.compile_targets = compile_targets

---@class hyprdesk.Rule
---@field index integer
---@field cond hyprdesk.Cond
---@field targets hyprdesk.Target
---@field action hyprdesk.Action
---@field delay integer
---@field resume_delay integer
---@field desc string

---@class hyprdesk.Policy
---@field rules hyprdesk.Rule[]
---@field needs table<string, boolean>
---@field tracks table<string, {raw: boolean|nil, since: integer, active: boolean}>
local Policy = {}
Policy.__index = Policy

local ACTIONS = { "pause", "hide", "stop" }

local function describe(v)
    if type(v) == "string" then
        return v
    elseif type(v) == "function" then
        return "<function>"
    elseif type(v) == "table" then
        local k, x = next(v)
        if math.type(k) == "integer" then
            local parts = {}
            for _, e in ipairs(v) do
                parts[#parts + 1] = describe(e)
            end
            return "{" .. table.concat(parts, ", ") .. "}"
        end
        return "{" .. tostring(k) .. "=" .. describe(x) .. "}"
    end
    return tostring(v)
end

---@param rules table[]
---@param known table<string, boolean> element ids (and "wallpaper")
---@return hyprdesk.Policy, string[] errors, string[] warnings
function M.new(rules, known)
    local self = setmetatable({ rules = {}, needs = {}, tracks = {} }, Policy)
    local errors, warnings = {}, {}
    for i, r in ipairs(rules or {}) do
        local what = "rules[" .. i .. "]"
        local ok, err = pcall(function()
            if type(r) ~= "table" then
                fail(what .. ": expected { when = …, pause = … }")
            end
            if r.when == nil then
                fail(what .. ": missing when")
            end
            local action, targets
            for _, a in ipairs(ACTIONS) do
                if r[a] ~= nil then
                    if action then
                        fail(what .. ": only one of pause / hide / stop per rule")
                    end
                    action, targets = a, r[a]
                end
            end
            if not action then
                fail(what .. ": needs pause = …, hide = … or stop = …")
            end
            for k in pairs(r) do
                if k ~= "when" and k ~= action and k ~= "delay" and k ~= "resume_delay" then
                    fail(what .. ": unknown field " .. tostring(k))
                end
            end
            local delay = r.delay or 0
            local resume_delay = r.resume_delay or 300
            if type(delay) ~= "number" or delay < 0 or type(resume_delay) ~= "number" or resume_delay < 0 then
                fail(what .. ": delay and resume_delay are milliseconds (>= 0)")
            end
            self.rules[#self.rules + 1] = {
                index = i,
                cond = compile_cond(r.when, self.needs, what .. ".when"),
                targets = compile_targets(targets, known, what .. "." .. action, warnings),
                action = action,
                delay = math.floor(delay),
                resume_delay = math.floor(resume_delay),
                desc = describe(r.when) .. " → " .. action .. " " .. describe(targets),
            }
        end)
        if not ok then
            errors[#errors + 1] = tostring(err)
        end
    end
    return self, errors, warnings
end

---Hysteresis: active after the condition held `delay` ms, inactive after it was false
---for `resume_delay` ms. Returns the activity and, if undecided, when to look again.
---@param rule hyprdesk.Rule
---@param id string
---@param raw boolean
---@param now integer
---@return boolean active, integer|nil wake
function Policy:track(rule, id, raw, now)
    local key = rule.index .. "\0" .. id
    local tr = self.tracks[key]
    if not tr then
        -- first look: no history, so the current value applies at once
        tr = { raw = raw, since = now, active = raw and rule.delay == 0 }
        self.tracks[key] = tr
        if raw and not tr.active then
            return false, now + rule.delay
        end
        return tr.active, nil
    end
    if raw ~= tr.raw then
        tr.raw, tr.since = raw, now
    end
    if raw and not tr.active then
        if now - tr.since >= rule.delay then
            tr.active = true
        else
            return false, tr.since + rule.delay
        end
    elseif not raw and tr.active then
        if now - tr.since >= rule.resume_delay then
            tr.active = false
        else
            return true, tr.since + rule.resume_delay
        end
    end
    return tr.active, nil
end

---Wanted action for one instance.
---@param ctx hyprdesk.Ctx
---@param inst hyprdesk.Instance
---@param mode string "auto" | "paused" | "running" | "stopped"
---@param now integer
---@return hyprdesk.Action action, integer|nil wake, integer[] active rule indices
function Policy:decide(ctx, inst, mode, now)
    local active_rules = {}
    if not inst.spec.enabled or mode == "stopped" then
        return "stop", nil, active_rules
    end
    if mode == "running" then
        return "run", nil, active_rules
    end
    local action = mode == "paused" and "pause" or "run"
    local wake
    if inst.spec.rules ~= false then
        for _, r in ipairs(self.rules) do
            if r.targets(inst) then
                local active, w = self:track(r, inst.id, r.cond(ctx, inst), now)
                if w and (not wake or w < wake) then
                    wake = w
                end
                if active then
                    action = M.stronger(action, r.action)
                    active_rules[#active_rules + 1] = r.index
                end
            end
        end
    end
    return action, wake, active_rules
end

return M
