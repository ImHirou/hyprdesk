-- SPDX-License-Identifier: GPL-3.0-or-later
-- hyprdesk: a live desktop for Hyprland 0.57+ built from elements (terminal programs, text
-- art, pictures, video) on layer-shell surfaces, paused by rules.
--
--   local desk = require("hyprdesk")
--   desk.setup({ elements = { … }, rules = { … } })

local config = require("hyprdesk.config")
local layout = require("hyprdesk.layout")
local drivers = require("hyprdesk.drivers")
local preset = require("hyprdesk.preset")
local log = require("hyprdesk.log")
local hlx = require("hyprdesk.hl")
local reconcile = require("hyprdesk.reconcile")

local M = {}

M.VERSION = "0.3.0-dev"
M.MIN_HYPRLAND = "0.57"

drivers.register("term", require("hyprdesk.drivers.term"))
drivers.register("ascii", require("hyprdesk.drivers.ascii"))
drivers.register("image", require("hyprdesk.drivers.image"))
drivers.register("video", require("hyprdesk.drivers.video"))
drivers.register("wallpaper", require("hyprdesk.drivers.wallpaper"))

-- The running engine lives in the Lua registry, not in package.loaded: a dev reload that
-- clears package.loaded must still find (and detach) the previous engine.
local REG_KEY = "hyprdesk.runtime"

---@return {engine: hyprdesk.Engine, detach: fun()}|nil
local function runtime()
    return debug.getregistry()[REG_KEY]
end

---@return hyprdesk.Engine
local function engine()
    local r = runtime()
    if not r or not r.engine or r.engine.detached then
        error("hyprdesk is not running (setup() has not been called in this config)", 0)
    end
    return r.engine
end

---bin/ next to lua/ when loaded from the repository; "" (use $PATH) otherwise.
---@return string
local function default_bin()
    local src = debug.getinfo(1, "S").source or ""
    local root = src:match("^@(.*)/lua/hyprdesk/init%.lua$")
    return root and (root .. "/bin") or ""
end

-- constructors -----------------------------------------------------------------------------

---Terminal program on a transparent panel.
---@param spec {cmd: string|string[], box: any, once?: boolean, cwd?: string, env?: table, font_size?: number, font_family?: string, kitty?: table, layer?: string, z?: integer, tags?: string[], rules?: boolean, restart?: string, prestart?: boolean, enabled?: boolean, aspect?: string|number, align?: string, animation?: string}
---@return table
function M.term(spec)
    return config.element("term", spec)
end

---Text art from a picture, GIF or video (chafa / mpv --vo=tct).
---@param spec {src: string, box: any, tool?: string|function, symbols?: string, colors?: string, fps?: number, args?: string[], fit?: string, font_size?: number, layer?: string, tags?: string[], rules?: boolean}
---@return table
function M.ascii(spec)
    return config.element("ascii", spec)
end

---Picture on the desktop (kitten icat in v0.1).
---@param spec {src: string, box: any, fit?: string, layer?: string, tags?: string[], rules?: boolean}
---@return table
function M.image(spec)
    return config.element("image", spec)
end

---Video in a region (mpvpaper in v0.1).
---@param spec {src: string, box: any, fit?: string, loop?: boolean, speed?: number, sound?: boolean, volume?: number, hwdec?: string, mpv?: table, tags?: string[], rules?: boolean}
---@return table
function M.video(spec)
    return config.element("video", spec)
end

---Full-screen wallpaper under all elements: a picture (awww) or a video (mpvpaper).
---@param spec {src: string, fit?: string, transition?: string, transition_duration?: number, rules?: boolean, loop?: boolean, hwdec?: string, mpv?: table}
---@return table
function M.wallpaper(spec)
    return config.element("wallpaper", spec)
end

---Element of a kind added with register_kind.
---@param kind string
---@param spec table
---@return table
function M.element(kind, spec)
    if not drivers.get(kind) then
        error("unknown element kind " .. tostring(kind), 2)
    end
    return config.element(kind, spec)
end

---Add an element kind from a Lua module (contract: hyprdesk.Driver in drivers/init.lua). Returns its constructor.
---@param name string
---@param driver hyprdesk.Driver
---@return fun(spec: table): table
function M.register_kind(name, driver)
    drivers.register(name, driver)
    return function(spec)
        return config.element(name, spec)
    end
end

-- layout helpers -------------------------------------------------------------------------------

---@alias hyprdesk.RegionOpts {padding?: any, relative_to?: "monitor"|"usable", w?: any, h?: any}

M.region = {}
for _, name in ipairs({ "full", "left", "right", "top", "bottom", "top_left", "top_right", "bottom_left", "bottom_right", "center" }) do
    ---@param opts? hyprdesk.RegionOpts
    M.region[name] = function(opts)
        return layout.region(name, opts)
    end
end

M.place = layout.place
M.grid = layout.grid
M.preset = preset

-- setup -------------------------------------------------------------------------------------------

local WINDOW_EVENTS = {
    "window.active", "window.open", "window.close", "window.destroy", "window.move_to_workspace",
    "window.fullscreen", "window.update_state", "window.minimize", "window.pin",
    "workspace.active", "workspace.special_active",
}

---@param e hyprdesk.Engine
local function attach(e)
    local poke = function()
        e:poke()
    end
    for _, ev in ipairs(WINDOW_EVENTS) do
        hlx.on(ev, poke)
    end
    if e.needs.window_props then
        -- titles change often (terminals, browsers): only when a rule looks at them
        hlx.on("window.title", poke)
        hlx.on("window.class", poke)
    end
    hlx.on("layer.opened", function(l)
        e:on_layer_opened(hlx.norm_layer(l))
    end)
    hlx.on("layer.closed", function(l)
        e:on_layer_closed(hlx.norm_layer(l))
    end)
    for _, ev in ipairs({ "monitor.added", "monitor.removed", "monitor.layout_changed" }) do
        hlx.on(ev, function()
            e:relayout()
        end)
    end
    hlx.on("hyprland.start", function()
        e:start()
    end)
    hlx.on("hyprland.shutdown", function()
        e:shutdown()
    end)
    hlx.on("config.unload", function()
        e:detach()
    end)
end

local function setup_impl(opts)
    log.set_notifier(hlx.notify)
    local version = hlx.version()
    if not hlx.version_at_least(version, M.MIN_HYPRLAND) then
        log.error("needs Hyprland %s or newer, found %s", M.MIN_HYPRLAND, version)
        return
    end
    local old = runtime()
    if old and old.detach then
        pcall(old.detach)
    end
    local cfg = config.normalize(opts)
    log.debug_enabled = cfg.debug
    local e, rule_errors, rule_warnings = reconcile.new(cfg, cfg.bin or default_bin())
    local errors = {}
    for _, m in ipairs(cfg.errors) do
        errors[#errors + 1] = m
    end
    for _, m in ipairs(rule_errors) do
        errors[#errors + 1] = m
    end
    for _, m in ipairs(cfg.warnings) do
        log.warn("config: %s", m)
    end
    for _, m in ipairs(rule_warnings) do
        log.warn("config: %s", m)
    end
    for _, m in ipairs(errors) do
        log.warn("config error: %s", m)
    end
    if #errors > 0 then
        log.error("%d config error(s): %s%s", #errors, errors[1], #errors > 1 and " …(see the log)" or "")
    end
    debug.getregistry()[REG_KEY] = {
        engine = e,
        detach = function()
            e:detach()
        end,
    }
    attach(e)
    log.info("setup: hyprdesk %s on Hyprland %s, %d element(s), %d rule(s)", M.VERSION, version, #cfg.order, #e.policy.rules)
    -- `Hyprland --verify-config` and the very first config load run without monitors or
    -- before the Wayland socket exists: start on hyprland.start then
    if #hlx.monitors() > 0 and os.getenv("WAYLAND_DISPLAY") then
        e:start()
    end
end

---Build the desktop. Call from hyprland.lua; safe to call on every config reload.
---@param opts table
function M.setup(opts)
    if not hlx.available() then
        error("hyprdesk.setup() must run inside Hyprland (global hl is missing)", 2)
    end
    local ok, err = xpcall(setup_impl, debug.traceback, opts)
    if not ok then
        log.warn("%s", err)
        log.error("setup failed: %s", tostring(err):match("^[^\n]*"))
    end
end

-- control ------------------------------------------------------------------------------------------

-- set while bin/hyprdesk calls in: it prints errors itself, no notification needed
local quiet = false

---Run `fn` against the engine; errors become (nil, message) and a notification.
local function call(fn, ...)
    local ok, r = pcall(function(...)
        return fn(engine(), ...)
    end, ...)
    if not ok then
        if quiet then
            log.warn("%s", tostring(r))
        else
            log.error("%s", tostring(r))
        end
        return nil, tostring(r)
    end
    return r
end

---Pause targets until resume(): "all", "<id>", "@tag", "wallpaper" or a list.
---@param target? any
---@return integer|nil count, string|nil err
function M.pause(target)
    return call(function(e, t)
        return e:set_mode(t, "paused")
    end, target or "all")
end

---Back to automatic (rules decide).
---@param target? any
---@return integer|nil, string|nil
function M.resume(target)
    return call(function(e, t)
        return e:set_mode(t, "auto")
    end, target or "all")
end

---paused ↔ auto.
---@param target? any
---@return integer|nil, string|nil
function M.toggle(target)
    return call(function(e, t)
        return e:toggle(t)
    end, target or "all")
end

---Keep running, ignore the rules (until resume()).
---@param target? any
---@return integer|nil, string|nil
function M.force(target)
    return call(function(e, t)
        return e:set_mode(t, "running")
    end, target or "all")
end

---Stop the processes until start().
---@param target? any
---@return integer|nil, string|nil
function M.stop(target)
    return call(function(e, t)
        return e:set_mode(t, "stopped")
    end, target or "all")
end

---Start again (also clears the "failed" state).
---@param target? any
---@return integer|nil, string|nil
function M.start(target)
    return call(function(e, t)
        return e:set_mode(t, "auto")
    end, target or "all")
end

---New processes for the targets.
---@param target? any
---@return integer|nil, string|nil
function M.restart(target)
    return call(function(e, t)
        return e:restart(t)
    end, target or "all")
end

---Choose the active scene by hand; "auto" returns to scene_rules / default_scene.
---Without an argument: the active scene's name.
---@param name? string
---@return string|nil scene, string|nil err
function M.scene(name)
    return call(function(e, n)
        if n == nil then
            return e.scene or e.scenes.default
        end
        return e:set_scene(n)
    end, name)
end

---External flag for rules ("flag:<name>"), e.g. idle or locked.
---@param name string
---@param on boolean
function M.flag(name, on)
    return call(function(e)
        if type(name) ~= "string" or not name:match("^[%w_%-]+$") then
            error("flag: bad name " .. tostring(name), 0)
        end
        e:set_flag(name, on)
        return true
    end)
end

---@return table|nil
function M.status()
    return call(function(e)
        return e:status()
    end)
end

---@return string
function M.status_text()
    local ok, r = pcall(function()
        return engine():status_text()
    end)
    return ok and r or ("hyprdesk: " .. tostring(r))
end

---"WxH" of what an element shows (used by `hyprdesk prepare --element`): its box, or with a
---card drawn by its host the content inside the border and the padding.
---@param id string
---@return string
function M.box_of(id)
    local e = engine()
    for _, iid in ipairs(e.order) do
        local inst = e.instances[iid]
        if inst.element == id then
            local b = inst.card and require("hyprdesk.card").inset(inst.box, inst.card) or inst.box
            return ("%dx%d"):format(b.w, b.h)
        end
    end
    error("no element " .. tostring(id), 0)
end

---Stop every element and stop listening (until the next setup()).
function M.shutdown()
    local r = runtime()
    if r and r.engine then
        r.engine:shutdown()
    end
end

---Stop listening but leave the elements running (the next setup() adopts them).
function M.detach()
    local r = runtime()
    if r and r.detach then
        r.detach()
    end
end

local VERBS = {
    pause = "paused", resume = "resumed", toggle = "toggled", force = "forced to run",
    stop = "stopped", start = "started", restart = "restarting",
}

---Palette. nil: which one and whether its colors are known; "reload": read the
---colors again and apply them; "loaded": bin/hyprdesk-palette wrote new colors.
---@param cmd? string
---@return string|nil, string|nil
function M.palette(cmd)
    return call(function(e)
        if cmd == "reload" then
            e:palette_reload()
            return "palette: reloading (" .. e.palette.source .. ")"
        elseif cmd == "loaded" then
            e:palette_loaded()
            return "palette: ok"
        elseif cmd ~= nil and cmd ~= "" then
            error("palette: reload | loaded", 0)
        end
        local n = 0
        for _ in pairs(e.colors or {}) do
            n = n + 1
        end
        return ("palette: %s, %s"):format(e.palette.source .. (e.palette.file and (" (" .. e.palette.file .. ")") or ""),
            e.colors and (n .. " colors") or "colors not read yet")
    end)
end

---Entry point for bin/hyprdesk: returns a line of text for the terminal.
---@param cmd string
---@param a? string
---@param b? string
---@return string
function M.cli(cmd, a, b)
    quiet = true
    local ok, r = pcall(M.cli_impl, cmd, a, b)
    quiet = false
    return ok and r or ("error: " .. tostring(r))
end

---@param cmd string
---@param a? string
---@param b? string
---@return string
function M.cli_impl(cmd, a, b)
    if VERBS[cmd] then
        local target = (a == nil or a == "") and "all" or a --[[@as string|string[] ]]
        if a and a:find(",", 1, true) then
            target = {}
            for part in a:gmatch("[^,]+") do
                target[#target + 1] = part
            end
        end
        local n, err = M[cmd](target)
        return n and ("%s: %d element(s)"):format(VERBS[cmd], n) or ("error: " .. tostring(err))
    elseif cmd == "flag" then
        if b ~= "on" and b ~= "off" then
            return "error: usage: hyprdesk flag <name> on|off"
        end
        local ok, err = M.flag(a --[[@as string]], b == "on")
        return ok and ("flag %s %s"):format(a, b) or ("error: " .. tostring(err))
    elseif cmd == "scene" then
        if a == nil or a == "" then
            local s = M.status()
            if not s then
                return "error: hyprdesk is not running"
            end
            return ("%s (%s) · scenes: %s"):format(s.scene or "-", s.manual_scene and "manual" or (s.scene_why or "auto"),
                table.concat(s.scenes, ", "))
        end
        local r, err = M.scene(a)
        return r and ("scene: %s"):format(r) or ("error: " .. tostring(err))
    elseif cmd == "status" then
        return M.status_text()
    elseif cmd == "palette" then
        local r, err = M.palette(a)
        return r or ("error: " .. tostring(err))
    elseif cmd == "box" then
        local ok, r = pcall(M.box_of, a)
        return ok and r or ("error: " .. tostring(r))
    end
    return "error: unknown command " .. tostring(cmd)
end

return M
