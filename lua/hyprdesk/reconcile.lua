-- SPDX-License-Identifier: GPL-3.0-or-later
-- The engine: wanted state (rules, manual modes) against the actual one (processes, layers).
-- Adopts running elements after a config reload, starts, pauses, hides, moves and stops
-- them, restarts crashed ones with backoff. All side effects of one pass go out as a single
-- hl.exec_cmd.

local hlx = require("hyprdesk.hl")
local state = require("hyprdesk.state")
local log = require("hyprdesk.log")
local proc = require("hyprdesk.proc")
local layout = require("hyprdesk.layout")
local drivers = require("hyprdesk.drivers")
local policy_mod = require("hyprdesk.policy")
local scenes_mod = require("hyprdesk.scenes")
local card_mod = require("hyprdesk.card")
local palette_mod = require("hyprdesk.palette")
local card_driver = require("hyprdesk.drivers.card")

local M = {}

M.DEBOUNCE_MS = 50
M.STOP_TIMEOUT_MS = 3000
M.LIVENESS_DELAY_MS = 300
M.PID_RETRY_MS = { 50, 100, 200, 400, 800, 1600 }
M.BACKOFF_MS = { 1000, 2000, 4000, 8000, 16000, 32000, 60000 }
M.CRASH_WINDOW_MS = 120000
M.CRASH_LIMIT = 5
M.STABLE_MS = 60000
M.BATTERY_POLL_MS = 30000
-- palette = "wallust": how often to look whether wallust rendered new colors (a `test -nt`
-- in sh; `hyprdesk palette reload` applies them at once)
M.PALETTE_POLL_MS = 10000
-- interactive kitty panels (SPEC §10): where the pointer is, while one is on the desktop; it
-- must stay on the panel this many polls before leaving gives the keyboard back
M.POINTER_POLL_MS = 150
M.POINTER_DWELL = 2
-- a new scene must hold this long before the switch: with the 50 ms event debounce, quick
-- flipping through workspaces does not jerk the scene (SPEC §7.2: 150 ms in total)
M.SCENE_HOLD_MS = 100

---States with a live process and a known layer situation.
local LIVE = { running = true, paused = true, hidden = true }

---@class hyprdesk.Engine
---@field cfg hyprdesk.Config
---@field bin string
---@field instances table<string, hyprdesk.Instance>
---@field order string[]
---@field policy hyprdesk.Policy
---@field scenes hyprdesk.Scenes
---@field needs table<string, boolean>  what the pause rules and scene rules look at
---@field scene string|nil           active scene
---@field scene_why string|nil       "manual", "rule #2", "default"
---@field manual_scene string|nil    chosen by desk.scene(); persists until "auto"
---@field scene_cand? {name: string, since: integer}  a switch waiting out SCENE_HOLD_MS
---@field scene_now? boolean         switch without the hold (manual choice)
---@field scene_settled? boolean     the first choice after setup() was made
---@field mon hyprdesk.Monitor|nil
---@field modes table<string, string>
---@field flags table<string, boolean>
---@field crashes table<string, integer[]>
---@field saved table
---@field battery boolean
---@field profile_starting table<string, string>
---@field started boolean
---@field detached boolean
---@field dirty? boolean           persisted fields changed since the last save
---@field rules_set table<string, boolean>  namespaces with a layer rule already
---@field spawn_seq integer
---@field suspended? boolean         the monitor is gone; nothing starts until it is back
---@field last_saved? string
---@field palette hyprdesk.Palette
---@field palette_id string          first line of the runtime palette file for this source
---@field colors? table<string, string>  palette colors (nil: not known yet)
---@field palette_force? boolean     apply the next palette_loaded() even without a change
local Engine = {}
Engine.__index = Engine

---@param cfg hyprdesk.Config
---@param bin string
---@return hyprdesk.Engine, string[] errors, string[] warnings
function M.new(cfg, bin)
    local saved = state.load()
    local known = { wallpaper = true }
    for id in pairs(cfg.elements) do
        known[id] = true
    end
    local policy, errors, warnings = policy_mod.new(cfg.rules, known)
    local scenes, s_errors, s_warnings = scenes_mod.new(cfg)
    for _, m in ipairs(s_errors) do
        errors[#errors + 1] = m
    end
    for _, m in ipairs(s_warnings) do
        warnings[#warnings + 1] = m
    end
    local needs = {}
    for _, t in ipairs({ policy.needs, scenes.needs }) do
        for k, v in pairs(t) do
            needs[k] = needs[k] or v
        end
    end
    local sc = type(saved.scene) == "table" and saved.scene or {}
    local self = setmetatable({
        cfg = cfg,
        bin = bin,
        instances = {},
        order = {},
        policy = policy,
        scenes = scenes,
        needs = needs,
        scene = scenes:has(sc.active) and sc.active or nil,
        manual_scene = scenes:has(sc.manual) and sc.manual or nil,
        saved = saved,
        modes = type(saved.modes) == "table" and saved.modes or {},
        flags = type(saved.flags) == "table" and saved.flags or {},
        crashes = type(saved.crashes) == "table" and saved.crashes or {},
        battery = false,
        profile_starting = {},
        rules_set = {},
        spawn_seq = 0,
        started = false,
        detached = false,
        palette = cfg.palette,
    }, Engine)
    self.palette_id = M.palette_id(cfg.palette, cfg.kitty.config)
    if cfg.palette.source == "table" then
        self.colors = cfg.palette.colors
    else
        -- left by an earlier setup() (the runtime directory outlives config reloads)
        self.colors = M.read_palette(self.palette_id)
    end
    return self, errors, warnings
end

---Identity of a palette source, written on the first line of the runtime palette file: a
---file left by another source is not taken for this one.
---@param p hyprdesk.Palette
---@param kitty_config string
---@return string
function M.palette_id(p, kitty_config)
    if p.source == "kitty" then
        return "# hyprdesk palette: kitty " .. kitty_config
    elseif p.source == "wallust" then
        return "# hyprdesk palette: wallust " .. tostring(p.file)
    end
    return "# hyprdesk palette: table"
end

---Colors of the runtime palette file if it belongs to `id`.
---@param id string
---@return table<string, string>|nil
function M.read_palette(id)
    local text = state.read_file(palette_mod.file())
    if not text or text:sub(1, #id + 1) ~= id .. "\n" then
        return nil
    end
    return palette_mod.parse(text)
end

-- helpers ---------------------------------------------------------------------------------

---@param inst hyprdesk.Instance
---@return boolean
local function shared(inst)
    return (inst.driver.shared_namespace or inst.spec.shared_namespace) and true or false
end

---@param inst hyprdesk.Instance
---@return boolean
local function static(inst)
    return (inst.driver.static or inst.spec.static) and true or false
end

function Engine:flush(out)
    if #out == 0 or self.detached then
        return
    end
    local script = proc.script(out, state.dir, log.path())
    log.debug("exec:\n%s", script)
    hlx.exec(script)
end

---@param inst hyprdesk.Instance
---@param to hyprdesk.InstanceState
---@param why? string
function Engine:set_state(inst, to, why)
    if inst.state ~= to then
        local quiet = (to == "paused" or to == "running") and (inst.state == "paused" or inst.state == "running")
        local fn = quiet and log.debug or log.info
        fn("%s: %s → %s%s", inst.id, inst.state, to, why and (" (" .. why .. ")") or "")
        inst.state = to
        if (inst.spec.pause_file or inst.driver.pause_file) and (to == "paused" or to == "running") then
            -- read by the IPC helper when it runs, so the last wanted state wins even if
            -- two batches overtake each other
            state.write_file(state.path(inst.id .. ".pause"), to == "paused" and "yes" or "no")
        end
        self.dirty = true
    end
end

---@param inst hyprdesk.Instance
---@param layers hyprdesk.Layer[]
---@return hyprdesk.Layer|nil
function Engine:find_layer(inst, layers)
    for _, l in ipairs(layers) do
        if l.namespace == inst.namespace and (not shared(inst) or (inst.pid and l.pid == inst.pid)) then
            return l
        end
    end
    return nil
end

---Box plus monitor size: panels are placed by margins, which change with either.
---@param b hyprdesk.Box
---@param m hyprdesk.LayoutMonitor
---@return string
local function placement(b, m)
    return layout.geo(b) .. " in " .. math.floor(m.w + 0.5) .. "x" .. math.floor(m.h + 0.5)
end

---Is the process of `inst` alive and still the one we started?
---@param inst hyprdesk.Instance
---@return boolean
function Engine:alive(inst)
    if not inst.pid then
        return false
    end
    if inst.starttime then
        return state.alive(inst.pid, inst.starttime)
    end
    return state.probe(inst.id, inst.pid) ~= nil
end

-- building instances ------------------------------------------------------------------------

---Create or update the instance `id` of an element on `mon`: restart key, namespace, what
---changed since the last build, its layer rule.
---@param id string
---@param element string
---@param spec table
---@param driver hyprdesk.Driver
---@param box hyprdesk.Box
---@param mon hyprdesk.Monitor
---@param card? hyprdesk.Card      drawn by this instance's own process (hyprdesk-media, hyprdesk-card)
---@param rule_extra? table        more layer rule fields
---@return hyprdesk.Instance
function Engine:place(id, element, spec, driver, box, mon, card, rule_extra)
    local inst = self.instances[id]
    if not inst then
        ---@diagnostic disable-next-line: missing-fields
        inst = { id = id, element = element, monitor = mon.name, state = "stopped" } --[[@as hyprdesk.Instance]]
        self.instances[id] = inst
    end
    local old_hash, old_place = inst.hash, inst.box and placement(inst.box, inst.mon)
    inst.mon, inst.spec, inst.driver, inst.bin, inst.seq = mon, spec, driver, self.bin, spec.seq
    inst.box = box
    inst.card = card
    inst.card_margin = card and card_mod.margin(card, box, mon) or nil
    inst.hash = driver.restart_key(spec, box)
    if card then
        -- the card is drawn at start; its colors may come from the palette
        inst.hash = inst.hash .. "+" .. card_mod.key(card, inst.card_margin --[[@as integer[] ]])
    end
    if not driver.move then
        -- surfaces placed against the monitor size cannot follow a new size in place
        inst.hash = inst.hash .. "@" .. math.floor(mon.w + 0.5) .. "x" .. math.floor(mon.h + 0.5)
    end
    inst.namespace = driver.namespace and driver.namespace(inst) or ("hyprdesk:" .. id)
    if old_hash and (LIVE[inst.state] or inst.state == "starting") then
        if old_hash ~= inst.hash then
            inst.needs_restart = true
        elseif old_place and old_place ~= placement(box, mon) and driver.move then
            inst.needs_move = true
        end
    end
    if not shared(inst) and not self.rules_set[inst.namespace] then
        self.rules_set[inst.namespace] = true
        local rule = { match = { namespace = inst.namespace } } ---@type HL.LayerRuleSpec
        if spec.animation == "none" then
            rule.no_anim = true
        else
            rule.animation = spec.animation
        end
        for k, v in pairs(rule_extra or {}) do
            rule[k] = v
        end
        hlx.layer_rule(rule)
    elseif spec.glass and shared(inst) then
        log.warn("%s: glass needs its own layer namespace (host = \"media\")", id)
    end
    return inst
end

---Glass under an element: blur by layer rule. Pixels more transparent than the underlay
---(the card's fill when there is a card) stay unblurred, so blur follows its shape.
---@param glass {alpha: number}|false
---@param card? hyprdesk.Card
---@return table|nil
local function blur_rule(glass, card)
    if not glass then
        return nil
    end
    return { blur = true, ignore_alpha = card and card_mod.ignore_alpha(card) or math.floor(glass.alpha * 80) / 100 }
end

---Resolve boxes for the current monitor; create or update instances. Instances that are
---no longer wanted (the monitor changed) are stopped through `out`.
---@param out string[]
---@return boolean ok  false when there is no monitor
function Engine:build(out)
    local mon = hlx.monitor(self.cfg.monitor)
    if not mon then
        if self.cfg.monitor and #hlx.monitors() > 0 then
            log.error("monitor %s not found", self.cfg.monitor)
        end
        return false
    end
    self.mon = mon
    local order, seen = {}, {}
    for _, eid in ipairs(self.cfg.order) do
        local spec = self.cfg.elements[eid]
        local driver = drivers.get(spec.kind) --[[@as hyprdesk.Driver]]
        local box_spec = spec.kind == "wallpaper" and layout.region("full") or spec.box
        local ok, box = pcall(layout.resolve, box_spec, mon, spec.aspect, spec.align)
        if not ok then
            log.error("element %s: %s", eid, tostring(box))
        else
            local id = eid .. "@" .. mon.name
            local kitty_host = spec.profile ~= nil
            local card = spec.card and card_mod.resolve(spec.card, self.colors, kitty_host and "kitty" or "media", spec.glass)
            local inst
            if card and kitty_host then
                -- a kitty panel cannot draw a card: hyprdesk-card does, on a surface under the
                -- panel, and the panel goes inside the card's border and padding
                inst = self:place(id, eid, spec, driver, card_mod.inset(box, card), mon, nil, nil)
                local cid = card_driver.element_id(eid) .. "@" .. mon.name
                local cspec = {
                    kind = "card", id = card_driver.element_id(eid), seq = spec.seq, layer = spec.layer,
                    animation = spec.animation, inactive = spec.inactive, restart = "on-failure",
                    rules = false, tags = {}, prestart = false, enabled = true, glass = spec.glass,
                }
                local extra = blur_rule(spec.glass, card) or {}
                extra.order = card_driver.ORDER
                local c = self:place(cid, cspec.id, cspec, card_driver, box, mon, card, extra)
                c.parent, inst.companion = id, cid
                order[#order + 1] = id
                order[#order + 1] = cid
                seen[id], seen[cid] = true, true
            else
                inst = self:place(id, eid, spec, driver, box, mon, card or nil, blur_rule(spec.glass, card or nil))
                inst.companion = nil
                order[#order + 1] = id
                seen[id] = true
            end
        end
    end
    self.order = order
    self.dirty = true
    for id, inst in pairs(self.instances) do
        if not seen[id] then
            if self:alive(inst) then
                log.info("%s: no longer wanted on this monitor, stopping", id)
                out[#out + 1] = inst.driver.stop(inst)
            end
            inst.gen = (inst.gen or 0) + 1 -- cancels its pending timers
            self.instances[id] = nil
        end
    end
    return true
end

---setup() again while an instance of the previous one was starting (its process has not
---written the pid file yet): spawning now would start a second copy that also passes the
---token check. Wait for that start instead; a changed config restarts it once it is up.
---@param inst hyprdesk.Instance
---@param s table saved state of the instance
---@return boolean
function Engine:start_under_way(inst, s)
    local timeout = inst.driver.start_timeout or 5000
    if s.state ~= "starting" or math.type(s.since) ~= "integer" or state.now() - s.since >= timeout then
        return false
    end
    inst.state = "starting"
    inst.pid, inst.starttime = nil, nil
    inst.start_at, inst.token = s.since, s.token
    inst.needs_restart = s.hash ~= inst.hash or nil
    if not inst.needs_restart and s.geo and s.geo ~= layout.geo(inst.box) and inst.driver.move then
        inst.needs_move = true
    end
    local p = inst.spec.profile
    if p and not self.profile_starting[p.id] then
        self.profile_starting[p.id] = inst.id -- other panels of its kitty wait for this one
    end
    self.dirty = true
    self:arm_start_timeout(inst)
    return true
end

---Find processes left from the previous Lua state and take them over. Stop orphans.
---@param out string[]
function Engine:adopt(out)
    local layers = hlx.layers()
    local saved = type(self.saved.instances) == "table" and self.saved.instances or {}
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        local s = type(saved[id]) == "table" and saved[id] or {}
        local info = state.probe(id, state.read_pid(id)) or state.probe(id, s.pid)
        if info then
            inst.pid, inst.starttime = info.pid, info.starttime
            self.dirty = true
            local layer = self:find_layer(inst, layers)
            inst.host_pid = layer and not shared(inst) and layer.pid or nil
            if info.hash ~= inst.hash then
                -- config changed (maybe even the namespace): no need to wait for its layer
                inst.state = info.state == "T" and "paused" or "running"
                inst.needs_restart = true
            elseif layer and layer.mapped then
                local frozen = info.state == "T" or s.state == "paused" or s.state == "hidden"
                inst.state = frozen and "paused" or "running"
                local lb = { x = layer.x - self.mon.x, y = layer.y - self.mon.y, w = layer.w, h = layer.h }
                if not shared(inst) and inst.driver.move and layout.geo(lb) ~= layout.geo(inst.box) then
                    inst.needs_move = true
                end
            elseif s.state == "hidden" or (layer and info.state == "T") then
                -- hidden: kitty keeps the surface of a hidden panel, unmapped (a hide sent
                -- now could overtake the show of the next batch)
                inst.state = "hidden"
                if s.geo and s.geo ~= layout.geo(inst.box) and inst.driver.move then
                    inst.needs_move = true
                end
            else
                -- process is up but its layer is not (yet): give it the usual start time
                inst.state = "starting"
                self:arm_start_timeout(inst)
            end
            log.info("%s: adopted pid %d (%s)%s", id, inst.pid, inst.state, inst.needs_restart and ", config changed → restart" or "")
        elseif self:start_under_way(inst, s) then
            log.info("%s: its start from the previous setup is under way, waiting for it", id)
        else
            inst.state = "stopped"
            inst.pid, inst.starttime = nil, nil
            self.dirty = true
        end
    end
    -- orphans: known from state.lua, or hyprdesk:* layers without an element
    local stopped = {}
    local function stop_orphan(id, pid)
        if stopped[id] or self.instances[id] then
            return
        end
        stopped[id] = true
        local info = state.probe(id, pid)
        if info then
            log.info("%s: not in the config any more, stopping pid %d", id, info.pid)
            out[#out + 1] = proc.terminate_group(info.pid)
        end
        -- its runtime files go too, whether the process was still running or not
        local files = {}
        for _, ext in ipairs({ ".pid", ".sock", ".token", ".pause" }) do
            files[#files + 1] = proc.quote(state.path(id .. ext))
        end
        out[#out + 1] = "rm -f " .. table.concat(files, " ")
    end
    for id, s in pairs(saved) do
        stop_orphan(id, state.read_pid(id) or (type(s) == "table" and s.pid or nil))
    end
    for _, l in ipairs(layers) do
        local id = l.namespace:match("^hyprdesk:(.+)$")
        if id then
            stop_orphan(id, state.read_pid(id))
        end
    end
    -- manual modes and crash history of elements that left the config
    for _, t in ipairs({ self.modes, self.crashes }) do
        for id in pairs(t) do
            if not self.instances[id] then
                t[id] = nil
                self.dirty = true
            end
        end
    end
end

-- lifecycle ---------------------------------------------------------------------------------

---Start once a monitor exists. Safe to call repeatedly.
function Engine:start()
    if self.started or self.detached then
        return
    end
    if not os.getenv("WAYLAND_DISPLAY") then
        -- first config load at login: the socket is not there yet (hyprland.start follows)
        log.info("no Wayland socket yet, waiting")
        return
    end
    local out = {}
    if not self:build(out) then
        log.info("no monitor yet, waiting")
        return
    end
    self.started = true
    self:adopt(out)
    if self.needs.battery then
        out[#out + 1] = state.discover_power_cmd(proc.quote)
        hlx.timer(function()
            self:poll_battery()
        end, 500)
        hlx.timer(function()
            self:poll_battery()
        end, M.BATTERY_POLL_MS, true)
    end
    if self.needs.time then
        self:arm_clock()
    end
    self:palette_sync(out)
    self:watch_pointer()
    if self.palette.source == "wallust" then
        local src, file = proc.quote(self.palette.file), proc.quote(palette_mod.file())
        -- cheap check in sh; the helper runs only when wallust wrote the file again
        local poll = "{ test ! -r " .. src .. " || test " .. file .. " -nt " .. src .. " || " .. self:palette_cmd(false) .. " }"
        hlx.timer(function()
            self:flush({ poll })
        end, M.PALETTE_POLL_MS, true)
    end
    self:flush(out)
    self:tick()
end

-- interactive panels -----------------------------------------------------------------------

---A kitty panel with `interactive = true` takes the keyboard on click, and Wayland moves it
---only to another surface: on an empty desktop nothing takes it back. So while such a panel
---is up, the pointer is looked at (a Lua call, no process); when it leaves the panel after
---resting on it, the panel gives the keyboard back. Only when the config has one.
function Engine:watch_pointer()
    for _, inst in pairs(self.instances) do
        if inst.spec.interactive and inst.driver.release then
            hlx.timer(function()
                self:poll_pointer()
            end, M.POINTER_POLL_MS, true)
            return
        end
    end
end

function Engine:poll_pointer()
    if self.detached or not self.started or self.suspended then
        return
    end
    local x, y, out
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if inst.spec.interactive and inst.driver.release then
            if inst.pid and (inst.state == "running" or inst.state == "paused") then
                if not x then
                    x, y = hlx.cursor()
                    if not x then
                        return
                    end
                end
                local b, m = inst.box, self.mon --[[@as hyprdesk.Monitor]]
                local bx, by = m.x + b.x, m.y + b.y
                if x >= bx and x < bx + b.w and y >= by and y < by + b.h then
                    inst.pointer_n = (inst.pointer_n or 0) + 1
                elseif inst.pointer_n then
                    local rested = inst.pointer_n >= M.POINTER_DWELL
                    inst.pointer_n = nil
                    local cmd = rested and inst.driver.release(inst)
                    if cmd then
                        out = out or {}
                        out[#out + 1] = cmd
                    end
                end
            else
                inst.pointer_n = nil
            end
        end
    end
    if out then
        self:flush(out)
    end
end

-- palette ------------------------------------------------------------------------------------

---Command that brings the runtime palette file up to date in the background. The helper
---calls back palette_loaded() when the colors changed (always with `notify`).
---@param notify boolean
---@return string
function Engine:palette_cmd(notify)
    local helper = (self.bin ~= "" and (self.bin .. "/") or "") .. "hyprdesk-palette"
    local p = self.palette
    local kc = self.cfg.kitty.config
    if kc ~= "user" and kc ~= "none" then
        kc = proc.expand(kc)
    end
    local argv = p.source == "kitty" and { helper, "kitty", kc, self.palette_id }
        or { helper, "file", tostring(p.file), self.palette_id }
    if notify then
        argv[#argv + 1] = "--notify"
    end
    return proc.argv(argv) .. " &"
end

---@return boolean
function Engine:has_cards()
    for _, inst in pairs(self.instances) do
        if inst.card then
            return true
        end
    end
    return false
end

---At start: the runtime palette file for this source. A table is written at once (before
---any panel of this batch asks for it); kitty and wallust colors come from the helper.
---@param out string[]
function Engine:palette_sync(out)
    local p = self.palette
    if p.source == "table" then
        local text = self.palette_id .. "\n" .. palette_mod.render(p.colors --[[@as table<string, string>]])
        if state.read_file(palette_mod.file()) ~= text then
            out[#out + 1] = "printf '%s' " .. proc.quote(text) .. " > " .. proc.quote(palette_mod.file())
            -- panels adopted from the last setup() still have the old colors
            self:recolor_panels(out)
        end
    elseif p.source == "wallust" or self:has_cards() then
        -- kitty: the panels keep kitty's own theme, only cards need its colors
        out[#out + 1] = self:palette_cmd(false)
    end
end

---Apply the palette (and what depends on it) to every live panel that takes it.
---@param out string[]
function Engine:recolor_panels(out)
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if inst.spec.recolor and inst.pid and LIVE[inst.state] and inst.driver.ready then
            local cmd = inst.driver.ready(inst)
            if cmd then
                out[#out + 1] = cmd
            end
        end
    end
end

---bin/hyprdesk-palette wrote new colors: panels get them, cards are drawn again.
function Engine:palette_loaded()
    if self.detached or self.palette.source == "table" then
        return
    end
    local colors = M.read_palette(self.palette_id)
    if not colors then
        log.warn("palette: %s holds no colors of this source", palette_mod.file())
        return
    end
    local force = self.palette_force
    self.palette_force = nil
    if not force and self.colors and proc.canon(colors) == proc.canon(self.colors) then
        return
    end
    self.colors = colors
    log.info("palette: new colors (%s)", self.palette.source)
    if not self.started then
        return
    end
    local out = {}
    if self:build(out) then -- cards: new colors → new restart keys
        if self.palette.apply then
            self:recolor_panels(out)
        end
    end
    self:flush(out)
    self:poke(0)
end

---`hyprdesk palette reload`: read the colors again and apply them even if they look the same.
function Engine:palette_reload()
    if self.palette.source == "table" then
        local out = {}
        self:recolor_panels(out)
        self:flush(out)
        return
    end
    self.palette_force = true
    self:flush({ self:palette_cmd(true) })
end

---Re-evaluate right after every minute boundary (time conditions of rules and scenes).
function Engine:arm_clock()
    local ms = (60 - state.daytime() % 60) * 1000 + 50
    hlx.timer(function()
        if self.detached then
            return
        end
        self:poke(0)
        self:arm_clock()
    end, ms)
end

function Engine:poll_battery()
    local b = state.on_battery()
    if b ~= self.battery then
        self.battery = b
        log.info("power: %s", b and "battery" or "AC")
        self:poke(0)
    end
end

---Monitor added/removed/changed: recompute boxes; move or restart what changed.
function Engine:relayout()
    if self.detached then
        return
    end
    if not self.started then
        self:start()
        return
    end
    local out = {}
    if not self:build(out) then
        if not self.suspended then
            log.info("monitor gone: elements wait for it")
        end
        self.suspended = true
        self:flush(out)
        return
    end
    if self.suspended then
        self.suspended = false
        log.info("monitor back")
        -- crashes while the monitor was away say nothing about the elements
        for _, id in ipairs(self.order) do
            local inst = self.instances[id]
            self.crashes[id] = nil
            self.dirty = true
            inst.streak = 0
            if inst.state == "failed" or inst.state == "crashed" then
                inst.gen = (inst.gen or 0) + 1
                self:set_state(inst, "stopped", "monitor back")
            end
        end
    end
    self:flush(out)
    self:poke(0)
end

---Another program's layer came or went: the reserved area (bars) may have changed.
function Engine:poke_relayout()
    if self.relayout_timer or not self.started or self.detached then
        return
    end
    self.relayout_timer = hlx.timer(function()
        self.relayout_timer = nil
        self:relayout()
    end, 200)
end

---Debounced evaluation.
---@param delay? integer ms (default 50)
function Engine:poke(delay)
    if self.detached or not self.started then
        return
    end
    if self.poke_timer then
        return
    end
    self.poke_timer = hlx.timer(function()
        self.poke_timer = nil
        self:tick()
    end, math.max(1, delay or M.DEBOUNCE_MS))
end

---@return hyprdesk.Ctx
function Engine:context()
    local mon = hlx.monitor(self.mon.name) or self.mon --[[@as hyprdesk.Monitor]]
    local snap = hlx.snapshot(mon)
    return {
        monitor = mon,
        active_window = snap.active_window,
        windows = snap.windows,
        flags = self.flags,
        on_battery = self.battery,
        time = state.daytime() // 60,
        scene = self.scene or self.scenes.default,
    }
end

---Choose the scene. A new automatic choice must hold SCENE_HOLD_MS; the first choice after
---setup() and a manual one apply at once.
---@param ctx hyprdesk.Ctx
---@param now integer
---@return integer|nil wake
function Engine:pick_scene(ctx, now)
    local want, why = self.scenes:choose(ctx, self.manual_scene)
    local settled = self.scene_settled
    self.scene_settled = true
    if want == self.scene then
        self.scene_cand = nil
        if why ~= self.scene_why then
            self.scene_why = why
            self.dirty = true
        end
        return nil
    end
    if not settled or self.scene_now then
        self:switch_scene(want, why)
        return nil
    end
    local c = self.scene_cand
    if not c or c.name ~= want then
        c = { name = want, since = now }
        self.scene_cand = c
    end
    if now - c.since >= M.SCENE_HOLD_MS then
        self:switch_scene(want, why)
        return nil
    end
    return c.since + M.SCENE_HOLD_MS
end

---@param name string
---@param why string
function Engine:switch_scene(name, why)
    log.info("scene: %s → %s (%s)", self.scene or "-", name, why)
    self.scene, self.scene_why, self.scene_cand = name, why, nil
    self.dirty = true
end

---While the wallpaper of the new scene is not up yet, the old one stays as it is: the
---switch never shows an empty background. Called after the wants are known, before drive.
function Engine:hold_wallpaper()
    local wid = self.scenes.wallpaper[self.scene]
    local new = wid and self.instances[wid .. "@" .. self.mon.name] or nil
    local pending = new ~= nil and (new.want == "run" or new.want == "pause")
        and new.state ~= "running" and new.state ~= "paused" and new.state ~= "failed"
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        inst.held = nil
        if pending and inst ~= new and inst.spec.kind == "wallpaper" and not inst.in_scene
            and (inst.state == "running" or inst.state == "paused") then
            inst.want = inst.rules_want
            inst.held = true
        end
    end
end

---One evaluation: rules → wanted actions → transitions → one exec.
function Engine:tick()
    if self.detached or not self.started or self.suspended then
        return
    end
    local t0 = log.debug_enabled and state.thread_ns() or nil
    local now = state.now()
    local ctx = self:context()
    local wake = self:pick_scene(ctx, now)
    self.scene_now = nil
    ctx.scene = self.scene --[[@as string]]
    local out = {}
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if not inst.parent then
            local want, w, active = self.policy:decide(ctx, inst, self.modes[id] or "auto", now)
            if w and (not wake or w < wake) then
                wake = w
            end
            inst.rules_want, inst.active_rules = want, active
            inst.in_scene = self.scenes:contains(ctx.scene, inst.element)
            if not inst.in_scene then
                -- outside the active scene: hidden (back at once) or stopped (memory freed)
                want = policy_mod.stronger(want, inst.spec.inactive or "hide")
            end
            inst.want = want
        end
    end
    self:hold_wallpaper()
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if not inst.parent then
            self:drive(inst, inst.want, out, now)
            local c = inst.companion and self.instances[inst.companion]
            if c then
                -- the card follows its element (after it moved this pass)
                c.in_scene, c.want = inst.in_scene, M.companion_want(inst)
                self:drive(c, c.want, out, now)
            end
        end
    end
    self:flush(out)
    self:schedule_wake(wake, now)
    self:save()
    if t0 then
        -- SPEC §14: evaluate() budget is under 1 ms for 20 elements
        log.debug("tick: %.3f ms CPU, %d command(s)", ((state.thread_ns() or t0) - t0) / 1e6, #out)
    end
end

---What the card of an element wants: shown while the element is up (or about to be),
---hidden while the element is hidden or not started, stopped with it.
---@param p hyprdesk.Instance the element
---@return hyprdesk.Action
function M.companion_want(p)
    if p.want == "stop" or p.want == "hide" then
        return p.want
    end
    if p.state == "failed" then
        return "stop"
    end
    if p.state == "deferred" or (p.state == "stopped" and not p.waiting) then
        return "hide" -- not up and not starting now: nothing to put the card under
    end
    return "run"
end

---@param at integer|nil
---@param now integer
function Engine:schedule_wake(at, now)
    if not at then
        return
    end
    if self.wake_timer and self.wake_at and self.wake_at <= at then
        return
    end
    if self.wake_timer then
        self.wake_timer:cancel()
    end
    self.wake_at = at
    -- /proc/uptime ticks in 10 ms; wake a little late rather than early
    self.wake_timer = hlx.timer(function()
        self.wake_timer, self.wake_at = nil, nil
        self:tick()
    end, math.max(1, at - now + 15))
end

---Move one instance towards `want`.
---@param inst hyprdesk.Instance
---@param want hyprdesk.Action
---@param out string[]
---@param now integer
function Engine:drive(inst, want, out, now)
    local d = inst.driver
    local st = inst.state
    if st == "starting" or st == "stopping" or st == "crashed" or st == "failed" then
        return
    end
    if st == "stopped" or st == "deferred" then
        if want == "stop" then
            self:set_state(inst, "stopped")
        elseif want == "run" or (want == "pause" and (inst.spec.prestart or static(inst))) then
            self:spawn(inst, out, now)
        else
            self:set_state(inst, "deferred", "starts when the rules let it run")
        end
        return
    end
    -- live: running | paused | hidden
    if not inst.pid then
        return -- the layer is up but the PID is still being read
    end
    -- Nothing to do → no /proc read (crashes arrive as layer.closed). Something to do →
    -- verify the PID first: signals go only to our own, still living process.
    local busy = inst.needs_restart or want == "stop" or (inst.needs_move and st ~= "hidden")
        or (want == "hide") ~= (st == "hidden")
        or (want == "pause" and st == "running") or (want == "run" and st == "paused")
    if not busy then
        return
    end
    if not self:alive(inst) then
        self:crashed(inst, "process is gone")
        return
    end
    if inst.needs_restart then
        inst.needs_restart = nil
        self:stop(inst, out, "stopped", "restart")
        return
    end
    if want == "stop" then
        self:stop(inst, out, "stopped")
        return
    end
    if want == "hide" then
        if st == "hidden" then
            return
        end
        local cmd = d.hide and d.hide(inst)
        if cmd then
            out[#out + 1] = cmd
            inst.expect_close = true
            self:set_state(inst, "hidden")
        else
            -- no way to hide: stop it, it comes back when the rule lets go
            self:stop(inst, out, "deferred", "hide by stopping")
        end
        return
    end
    if st == "hidden" then
        local cmd = d.show and d.show(inst)
        if cmd then
            out[#out + 1] = cmd
        end
        inst.expect_open = true
        st = "paused" -- shown but still frozen; resumed below if wanted
        self:set_state(inst, "paused")
    end
    if inst.needs_move then
        inst.needs_move = nil
        local cmd = d.move and d.move(inst)
        if cmd then
            out[#out + 1] = cmd
            log.info("%s: moved to %s", inst.id, layout.geo(inst.box))
        end
    end
    -- a static element costs nothing after its first frame: pausing it is a no-op
    if want == "pause" and st == "running" then
        local cmd = not static(inst) and d.pause and d.pause(inst)
        if cmd then
            out[#out + 1] = cmd
        end
        self:set_state(inst, "paused")
    elseif want == "run" and st == "paused" then
        local cmd = d.resume and d.resume(inst) -- also wakes a static element frozen by hide
        if cmd then
            out[#out + 1] = cmd
        end
        self:set_state(inst, "running")
    end
end

---Are other panels of this kitty profile up (so the kitty process exists)?
---@param profile string
---@param except hyprdesk.Instance
---@return boolean
function Engine:profile_live(profile, except)
    for _, inst in pairs(self.instances) do
        if inst ~= except and inst.spec.profile and inst.spec.profile.id == profile and LIVE[inst.state] then
            return true
        end
    end
    return false
end

---@param inst hyprdesk.Instance
function Engine:arm_start_timeout(inst)
    inst.gen = (inst.gen or 0) + 1
    local gen = inst.gen
    hlx.timer(function()
        if inst.gen == gen and inst.state == "starting" then
            self:crashed(inst, "its layer did not appear")
        end
    end, inst.driver.start_timeout or 5000)
end

---@param inst hyprdesk.Instance
---@param out string[]
---@param _now integer
function Engine:spawn(inst, out, _now)
    if inst.card and inst.card.pending then
        -- its card needs a palette color; the palette arrives through palette_loaded()
        self:set_state(inst, "deferred", "waiting for the palette")
        return
    end
    local p = inst.spec.profile
    if p then
        -- the first panel of a profile starts the kitty process; the rest wait for its layer
        local first = self.profile_starting[p.id]
        if not self:profile_live(p.id, inst) then
            if first and first ~= inst.id and self.instances[first] and self.instances[first].state == "starting" then
                inst.waiting = true
                return
            end
            self.profile_starting[p.id] = inst.id
        end
    end
    inst.waiting = nil
    inst.needs_restart, inst.needs_move = nil, nil
    -- hyprdesk-run starts only if the token file still holds its token: a process of an
    -- earlier attempt that comes up late (slow kitty) exits instead of doubling the element
    self.spawn_seq = self.spawn_seq + 1
    inst.token = ("%d.%d"):format(state.now(), self.spawn_seq)
    out[#out + 1] = "rm -f " .. proc.quote(state.pidfile(inst.id))
    out[#out + 1] = "printf '%s' " .. proc.quote(inst.token) .. " > " .. proc.quote(state.path(inst.id .. ".token"))
    out[#out + 1] = inst.driver.spawn(inst)
    inst.pid, inst.starttime = nil, nil
    inst.start_at = state.now()
    self.dirty = true
    inst.expect_close, inst.expect_open = nil, nil
    self:set_state(inst, "starting")
    self:arm_start_timeout(inst)
end

---@param inst hyprdesk.Instance
---@param out string[]
---@param after hyprdesk.InstanceState
---@param why? string
function Engine:stop(inst, out, after, why)
    if not self:alive(inst) then
        inst.pid, inst.starttime = nil, nil
        self.dirty = true
        self:set_state(inst, after, why)
        return
    end
    out[#out + 1] = inst.driver.stop(inst)
    inst.expect_close = inst.state ~= "hidden"
    inst.after_stop = after
    inst.killed = false
    inst.stop_deadline = state.now() + M.STOP_TIMEOUT_MS
    self:set_state(inst, "stopping", why)
    inst.gen = (inst.gen or 0) + 1
    self:watch_stop(inst, inst.gen)
end

---Poll until the process and its layer are gone; SIGKILL after the timeout.
---@param inst hyprdesk.Instance
---@param gen integer
function Engine:watch_stop(inst, gen)
    hlx.timer(function()
        if self.detached or inst.gen ~= gen or inst.state ~= "stopping" then
            return
        end
        local alive = self:alive(inst)
        local layer = not shared(inst) and self:find_layer(inst, hlx.layers())
        -- the last panel of a kitty profile: wait until kitty itself is gone, or the next
        -- `kitten panel --single-instance` could hand its window to the exiting process
        local host = false
        if inst.host_pid and inst.spec.profile and not self:profile_live(inst.spec.profile.id, inst) then
            local hs = state.proc_stat(inst.host_pid)
            host = hs ~= nil and hs.state ~= "Z"
        end
        if not alive and not layer and not host then
            inst.pid, inst.starttime, inst.expect_close = nil, nil, nil
            inst.host_pid = nil
            self.dirty = true
            self:set_state(inst, inst.after_stop or "stopped")
            self:poke(0)
            return
        end
        if state.now() >= inst.stop_deadline then
            if alive and not inst.killed then
                inst.killed = true
                inst.stop_deadline = state.now() + 1000
                log.warn("%s: did not stop in time, SIGKILL", inst.id)
                self:flush({ proc.signal_group(inst.pid --[[@as integer]], "KILL") })
            else
                log.warn("%s: stop timed out (process %s, layer %s)", inst.id, alive and "alive" or "gone",
                    layer and "present" or "gone")
                inst.pid, inst.starttime, inst.expect_close = nil, nil, nil
                self.dirty = true
                self:set_state(inst, inst.after_stop or "stopped")
                self:poke(0)
                return
            end
        end
        self:watch_stop(inst, gen)
    end, 100)
end

---@param inst hyprdesk.Instance
---@param why string
function Engine:crashed(inst, why)
    -- leave nothing behind: the known process, or one that wrote its pid file meanwhile
    if inst.pid then
        if self:alive(inst) then
            self:flush({ proc.terminate_group(inst.pid --[[@as integer]]) })
        end
    else
        local info = state.probe(inst.id, state.read_pid(inst.id))
        if info then
            self:flush({ proc.terminate_group(info.pid) })
        end
    end
    inst.pid, inst.starttime, inst.expect_close, inst.expect_open = nil, nil, nil, nil
    inst.needs_restart, inst.needs_move, inst.host_pid = nil, nil, nil
    self.dirty = true
    inst.gen = (inst.gen or 0) + 1
    local p = inst.spec.profile
    if p and self.profile_starting[p.id] == inst.id then
        self.profile_starting[p.id] = nil
    end
    if self.suspended then
        -- no monitor: not the element's fault; it starts again when the monitor is back
        self:set_state(inst, "stopped", why .. "; waiting for the monitor")
        self:save()
        return
    end
    local now = state.now()
    -- consecutive crashes grow the delay; a stable run resets it
    if inst.running_since and now - inst.running_since >= M.STABLE_MS then
        inst.streak = 0
    end
    inst.streak = (inst.streak or 0) + 1
    inst.running_since = nil
    local list = {}
    for _, t in ipairs(self.crashes[inst.id] or {}) do
        if now - t < M.CRASH_WINDOW_MS then
            list[#list + 1] = t
        end
    end
    list[#list + 1] = now
    self.crashes[inst.id] = list
    self.dirty = true
    if inst.spec.restart == "never" then
        self:set_state(inst, "failed", why)
        log.error("%s stopped: %s (restart = \"never\")", inst.id, why)
    elseif #list >= M.CRASH_LIMIT then
        self:set_state(inst, "failed", why)
        log.error("%s failed %d times in 2 minutes (%s); gave up. `hyprdesk restart %s` to retry", inst.id, #list, why, inst.element)
    else
        local delay = M.BACKOFF_MS[math.min(inst.streak, #M.BACKOFF_MS)]
        self:set_state(inst, "crashed", ("%s; restart in %.0f s"):format(why, delay / 1000))
        local gen = inst.gen
        hlx.timer(function()
            if inst.gen == gen and inst.state == "crashed" then
                self:set_state(inst, "stopped")
                self:tick()
            end
        end, delay)
    end
    self:save()
    self:poke(0)
end

-- layer events -------------------------------------------------------------------------------

---@param inst hyprdesk.Instance
---@param attempt integer
function Engine:learn_pid(inst, attempt)
    if inst.pid or not LIVE[inst.state] then
        return
    end
    local info = state.probe(inst.id, state.read_pid(inst.id))
    if info then
        inst.pid, inst.starttime = info.pid, info.starttime
        self.dirty = true
        log.debug("%s: pid %d", inst.id, info.pid)
        local cmd = inst.driver.ready and inst.driver.ready(inst)
        if cmd then
            self:flush({ cmd })
        end
        self:poke(0)
        return
    end
    local delay = M.PID_RETRY_MS[attempt]
    if not delay then
        self:crashed(inst, "no pid file")
        return
    end
    local gen = inst.gen
    hlx.timer(function()
        if inst.gen == gen then
            self:learn_pid(inst, attempt + 1)
        end
    end, delay)
end

---@param l hyprdesk.Layer
function Engine:on_layer_opened(l)
    if not self.started then
        return
    end
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if inst.namespace == l.namespace then
            local mine = true
            if shared(inst) then
                local pid = inst.pid or state.read_pid(inst.id)
                mine = pid ~= nil and pid == l.pid
            end
            if mine then
                if inst.state == "starting" or (inst.state == "crashed" and not shared(inst)) then
                    -- "crashed": a start we gave up on came up late; take it instead of
                    -- starting another copy (the pending restart is cancelled by gen)
                    local p = inst.spec.profile
                    if p and self.profile_starting[p.id] == inst.id then
                        self.profile_starting[p.id] = nil
                    end
                    self:set_state(inst, "running", inst.state == "crashed" and "late layer" or "layer opened")
                    inst.gen = (inst.gen or 0) + 1 -- cancels the start timeout / restart
                    inst.host_pid = not shared(inst) and l.pid or nil
                    inst.running_since = state.now()
                    self:learn_pid(inst, 1)
                    self:poke(0)
                elseif inst.expect_open then
                    inst.expect_open = nil
                    self:poke(0)
                end
                return
            end
        end
    end
    self:poke_relayout()
end

---@param l hyprdesk.Layer
function Engine:on_layer_closed(l)
    if not self.started then
        return
    end
    local ours = false
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if inst.namespace == l.namespace then
            ours = true
            if inst.expect_close then
                inst.expect_close = nil
                if not shared(inst) then
                    return
                end
            elseif inst.state == "running" or inst.state == "paused" then
                local gen = inst.gen
                hlx.timer(function()
                    if inst.gen == gen then
                        self:check_alive(inst)
                    end
                end, M.LIVENESS_DELAY_MS)
                if not shared(inst) then
                    return
                end
            end
        end
    end
    if not ours then
        self:poke_relayout()
    end
end

---After an unexpected layer.closed: crash unless the process and its layer are still there
---(a shared namespace closes for other programs too).
---@param inst hyprdesk.Instance
function Engine:check_alive(inst)
    if inst.state ~= "running" and inst.state ~= "paused" then
        return
    end
    if not inst.pid then
        return -- learn_pid decides (it gives up with a crash if no process shows up)
    end
    local alive = self:alive(inst)
    local layer = self:find_layer(inst, hlx.layers())
    if alive and layer and layer.mapped then
        return
    end
    self:crashed(inst, alive and "its layer closed" or "process exited")
end

-- manual control -------------------------------------------------------------------------------

---@param target any
---@return hyprdesk.Instance[]
function Engine:select(target)
    local warnings = {}
    local f = policy_mod.compile_targets(target, setmetatable({}, { __index = function() return true end }), "target", warnings)
    local list = {}
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if not inst.parent and f(inst) then -- a card follows its element
            list[#list + 1] = inst
        end
    end
    if #list == 0 then
        error(("no element matches %s"):format(tostring(target)), 0)
    end
    return list
end

---@param target any
---@param mode "auto"|"paused"|"running"|"stopped"
---@return integer count
function Engine:set_mode(target, mode)
    local list = self:select(target)
    for _, inst in ipairs(list) do
        self.modes[inst.id] = mode ~= "auto" and mode or nil
        self.dirty = true
        if mode ~= "stopped" and inst.state == "failed" then
            self.crashes[inst.id] = nil
            self.dirty = true
            self:set_state(inst, "stopped", "manual start")
        end
    end
    self:poke(0)
    return #list
end

---@param target any
---@return integer
function Engine:toggle(target)
    local list = self:select(target)
    for _, inst in ipairs(list) do
        self.modes[inst.id] = self.modes[inst.id] ~= "paused" and "paused" or nil
        self.dirty = true
    end
    self:poke(0)
    return #list
end

---@param target any
---@return integer
function Engine:restart(target)
    local list = self:select(target)
    for _, inst in ipairs(list) do
        self.crashes[inst.id] = nil
        self.dirty = true
        if inst.state == "failed" or inst.state == "crashed" then
            inst.gen = (inst.gen or 0) + 1
            self:set_state(inst, "stopped", "manual restart")
        elseif LIVE[inst.state] then
            inst.needs_restart = true
        end
    end
    self:poke(0)
    return #list
end

---Choose a scene by hand ("auto": back to scene_rules / default_scene).
---@param name string
---@return string scene name or "auto"
function Engine:set_scene(name)
    if name == "auto" then
        self.manual_scene = nil
    elseif not self.scenes:has(name) then
        error(("no scene %s (scenes: %s)"):format(tostring(name), table.concat(self.scenes.names, ", ")), 0)
    else
        self.manual_scene = name
    end
    self.scene_now = true
    self.dirty = true
    self:poke(0)
    return self.manual_scene or "auto"
end

---@param name string
---@param on boolean
function Engine:set_flag(name, on)
    self.flags[name] = on and true or nil
    self.dirty = true
    self:poke(0)
end

-- persistence and teardown ----------------------------------------------------------------------

function Engine:save()
    if not self.dirty then
        return
    end
    local inst_t = {}
    for id, inst in pairs(self.instances) do
        local starting = inst.state == "starting"
        inst_t[id] = {
            pid = inst.pid, starttime = inst.starttime, hash = inst.hash, state = inst.state,
            geo = inst.box and layout.geo(inst.box) or nil,
            -- a start under way: the next setup() waits for it instead of a second copy
            since = starting and inst.start_at or nil, token = starting and inst.token or nil,
        }
    end
    local t = {
        version = 1, instances = inst_t, modes = self.modes, flags = self.flags, crashes = self.crashes,
        scene = { active = self.scene, manual = self.manual_scene },
    }
    local text = state.serialize(t, 0)
    if text == self.last_saved then
        return
    end
    if state.save(t) then
        self.last_saved = text
        self.dirty = false
    end
end

---Stop listening; leave processes running (they are adopted by the next setup).
function Engine:detach()
    if self.detached then
        return
    end
    self:save()
    self.detached = true
    hlx.release()
end

---Stop every element and detach.
function Engine:shutdown()
    local out = {}
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        if inst.pid and self:alive(inst) then
            out[#out + 1] = inst.driver.stop(inst)
        end
        inst.pid, inst.starttime = nil, nil
        self.dirty = true
        inst.state = "stopped"
    end
    self:flush(out)
    self:save()
    self.detached = true
    hlx.release()
end

-- status -----------------------------------------------------------------------------------------

---@return table
function Engine:status()
    local list = {}
    for _, id in ipairs(self.order) do
        local inst = self.instances[id]
        list[#list + 1] = {
            id = inst.id, kind = inst.spec.kind, state = inst.state, want = inst.want, pid = inst.pid,
            box = inst.box, mode = self.modes[id] or "auto", active_rules = inst.active_rules,
            in_scene = inst.in_scene ~= false, held = inst.held,
        }
    end
    local flags = {}
    for k, v in pairs(self.flags) do
        if v then
            flags[#flags + 1] = k
        end
    end
    table.sort(flags)
    return {
        monitor = self.mon and self.mon.name, started = self.started, instances = list, flags = flags,
        on_battery = self.battery, palette = self.palette.source, palette_known = self.colors ~= nil,
        scene = self.scene, scene_why = self.scene_why, manual_scene = self.manual_scene,
        scenes = self.scenes.names, implicit_scene = self.scenes.implicit,
    }
end

---@return string
function Engine:status_text()
    local s = self:status()
    local lines = {}
    lines[#lines + 1] = ("hyprdesk — %s, %d element(s)%s"):format(s.monitor or "no monitor", #s.instances,
        s.started and "" or " (waiting for a monitor)")
    if not s.implicit_scene then
        lines[#lines + 1] = ("  scene: %s (%s) · scenes: %s"):format(s.scene or "-", s.scene_why or "not chosen yet",
            table.concat(s.scenes, ", "))
    end
    for _, i in ipairs(s.instances) do
        local extra = {}
        if not i.in_scene then
            extra[#extra + 1] = i.held and "old scene, held until the new wallpaper is up" or "not in the scene"
        end
        if i.mode ~= "auto" then
            extra[#extra + 1] = "mode " .. i.mode
        end
        if i.want and i.want ~= "run" and i.in_scene then
            extra[#extra + 1] = "want " .. i.want
        end
        if i.active_rules and #i.active_rules > 0 then
            local r = {}
            for _, n in ipairs(i.active_rules) do
                r[#r + 1] = "#" .. n
            end
            extra[#extra + 1] = "rules " .. table.concat(r, ",")
        end
        lines[#lines + 1] = ("  %-22s %-9s %-9s %-8s %-18s %s"):format(i.id, i.kind, i.state,
            i.pid and tostring(i.pid) or "-", i.box and layout.geo(i.box) or "-", table.concat(extra, "; "))
    end
    for _, r in ipairs(self.policy.rules) do
        lines[#lines + 1] = ("  rule #%d: %s"):format(r.index, r.desc)
    end
    lines[#lines + 1] = ("  flags: %s; power: %s; palette: %s%s"):format(#s.flags > 0 and table.concat(s.flags, ", ") or "none",
        s.on_battery and "battery" or "AC", s.palette, s.palette_known and "" or " (colors not read yet)")
    return table.concat(lines, "\n")
end

M.Engine = Engine

return M
