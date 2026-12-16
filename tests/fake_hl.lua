-- SPDX-License-Identifier: GPL-3.0-or-later
-- Fake Hyprland for unit tests: records hl.exec_cmd, delivers events, runs timers on a
-- virtual clock, and simulates what the shell scripts would do (start processes, open
-- and close layers, freeze processes) so the engine can be tested end to end.

local F = {}

local state = require("hyprdesk.state")

---@param opts? {monitors?: table[], windows?: table[]}
function F.install(opts)
    opts = opts or {}
    -- the engine of the previous test would save its state into this test's directory
    require("hyprdesk").detach()
    os.remove(state.path("state.lua"))
    require("hyprdesk.log").reset()
    local fake = {
        now = 100000,
        execs = {},     -- every script passed to exec_cmd
        queue = {},     -- scripts not yet "run" by the simulator
        subs = {},
        timers = {},
        notifications = {},
        layer_rules = {},
        monitors = opts.monitors or {
            {
                name = "eDP-1", description = "Laptop panel", x = 0, y = 0, width = 1920, height = 1080, scale = 1.0,
                transform = 0, reserved = { top = 34, bottom = 0, left = 0, right = 0 },
                active_workspace = { id = 1, has_fullscreen = false },
            },
        },
        windows = opts.windows or {},
        active = nil,
        layers = {},
        procs = {},
        pidfiles = {},
        next_pid = 1000,
        fail_spawn = {},
        log = {},
    }

    local function layer_list()
        local out = {}
        for _, l in ipairs(fake.layers) do
            out[#out + 1] = l
        end
        return out
    end

    _G.hl = {
        version = function()
            return "0.57.2"
        end,
        get_monitors = function()
            return fake.monitors
        end,
        get_windows = function()
            return fake.windows
        end,
        get_active_window = function()
            return fake.active
        end,
        get_layers = function()
            return layer_list()
        end,
        exec_cmd = function(cmd)
            fake.execs[#fake.execs + 1] = cmd
            fake.queue[#fake.queue + 1] = cmd
        end,
        on = function(ev, cb)
            local sub = { ev = ev, cb = cb, active = true }
            function sub:remove()
                self.active = false
            end
            fake.subs[#fake.subs + 1] = sub
            return sub
        end,
        timer = function(cb, o)
            local t = { cb = cb, at = fake.now + o.timeout, every = o.type == "repeat" and o.timeout or nil, enabled = true }
            function t:set_enabled(v)
                self.enabled = v
            end
            fake.timers[#fake.timers + 1] = t
            return t
        end,
        layer_rule = function(spec)
            fake.layer_rules[#fake.layer_rules + 1] = spec
            return { set_enabled = function() end }
        end,
        bind = function(keys, fn)
            fake.binds = fake.binds or {}
            fake.binds[keys] = fn
            return {}
        end,
        notification = {
            create = function(o)
                fake.notifications[#fake.notifications + 1] = o
            end,
        },
    }

    -- clock and /proc live in the fake
    state.now = function()
        return fake.now
    end
    state.read_pid = function(id)
        return fake.pidfiles[id]
    end
    state.probe = function(id, pid, starttime)
        local p = pid and fake.procs[pid]
        if not p or p.id ~= id or (starttime and p.starttime ~= starttime) then
            return nil
        end
        return { pid = pid, starttime = p.starttime, state = p.state, hash = p.hash }
    end
    state.alive = function(pid, starttime)
        local p = fake.procs[pid]
        return p ~= nil and p.starttime == starttime
    end
    state.on_battery = function()
        return fake.on_battery == true
    end

    function fake.emit(ev, ...)
        for _, s in ipairs(fake.subs) do
            if s.active and s.ev == ev then
                s.cb(...)
            end
        end
    end

    local function open_layer(p)
        local l = { namespace = p.ns, pid = p.layer_pid or p.pid, layer = 1, x = p.box.x, y = p.box.y, w = p.box.w, h = p.box.h }
        p.layer = l
        fake.layers[#fake.layers + 1] = l
        fake.emit("layer.opened", l)
    end

    local function close_layer(p)
        if not p.layer then
            return
        end
        for i, l in ipairs(fake.layers) do
            if l == p.layer then
                table.remove(fake.layers, i)
                break
            end
        end
        p.layer = nil
        fake.emit("layer.closed", { namespace = p.ns, pid = -1, layer = 1, x = 0, y = 0, w = 0, h = 0 })
    end

    ---Simulate the death of a process (crash or after SIGTERM).
    function fake.kill(pid)
        local p = fake.procs[pid]
        if not p then
            return
        end
        fake.procs[pid] = nil
        close_layer(p)
    end

    function fake.proc_of(id)
        for pid, p in pairs(fake.procs) do
            if p.id == id then
                return pid, p
            end
        end
        return nil
    end

    function fake.layer_of(ns)
        for _, l in ipairs(fake.layers) do
            if l.namespace == ns then
                return l
            end
        end
        return nil
    end

    local function spawn(line)
        local hash, id = line:match("hyprdesk%-run %-%-hash (%S+) [^\n]-([%w_%-]+@[%w_%-]+) %-%-")
        if not id or fake.fail_spawn[id] then
            return
        end
        local W, H = 1920, 1080
        local box = { x = 0, y = 0, w = W, h = H }
        local ns = line:match("%-%-app%-id=(%S+)")
        if ns then
            local t = tonumber(line:match("%-%-margin%-top=(%d+)"))
            local l = tonumber(line:match("%-%-margin%-left=(%d+)"))
            local r = tonumber(line:match("%-%-margin%-right=(%d+)"))
            local b = tonumber(line:match("%-%-margin%-bottom=(%d+)"))
            box = { x = l, y = t, w = W - l - r, h = H - t - b }
        elseif line:find("mpvpaper", 1, true) then
            ns = "mpvpaper"
        elseif line:find("awww-daemon", 1, true) then
            ns = "awww-daemon" .. line:match("%-%-namespace (%S+)")
        end
        fake.next_pid = fake.next_pid + 1
        local pid = fake.next_pid
        local p = { id = id, hash = hash, starttime = fake.now, state = "S", ns = ns, box = box, pid = pid }
        if ns and ns:match("^hyprdesk:") then
            p.layer_pid = 999 -- the shared kitty process
        end
        fake.procs[pid] = p
        fake.pidfiles[id] = pid
        open_layer(p)
    end

    ---Run queued scripts the way sh would (line by line).
    function fake.run()
        while #fake.queue > 0 do
            local script = table.remove(fake.queue, 1)
            for line in script:gmatch("[^\n]+") do
                local rm = line:match("^rm %-f .-/([^/]+)%.pid$") or line:match("^rm %-f '.-/([^/]+)%.pid'$")
                if rm then
                    fake.pidfiles[rm] = nil
                elseif line:find("hyprdesk-run --hash", 1, true) then
                    spawn(line)
                else
                    for sig, pid in line:gmatch("kill %-(%u+) %-%- %-(%d+)") do
                        pid = tonumber(pid)
                        local p = fake.procs[pid]
                        if p then
                            if sig == "STOP" then
                                p.state = "T"
                            elseif sig == "CONT" then
                                if p.state == "T" then
                                    p.state = "S"
                                end
                                if p.dying then
                                    fake.kill(pid)
                                end
                            elseif sig == "TERM" then
                                if p.state == "T" then
                                    p.dying = true
                                elseif not p.ignore_term then
                                    fake.kill(pid)
                                end
                            elseif sig == "KILL" then
                                fake.kill(pid)
                            end
                        end
                    end
                    local pid, action = line:match("%-%-match pid:(%d+) %-%-action=(%S+)")
                    if pid then
                        local p = fake.procs[tonumber(pid)]
                        if p and action == "hide" then
                            close_layer(p)
                        elseif p and action == "show" and not p.layer then
                            open_layer(p)
                        elseif p and action == "os-panel" then
                            local t = tonumber(line:match("margin%-top=(%d+)"))
                            local l = tonumber(line:match("margin%-left=(%d+)"))
                            local r = tonumber(line:match("margin%-right=(%d+)"))
                            local b = tonumber(line:match("margin%-bottom=(%d+)"))
                            p.box = { x = l, y = t, w = 1920 - l - r, h = 1080 - t - b }
                            if p.layer then
                                p.layer.x, p.layer.y, p.layer.w, p.layer.h = p.box.x, p.box.y, p.box.w, p.box.h
                            end
                        end
                    end
                    local sock, file = line:match("hyprdesk%-ipc (%S+) sync%-pause (%S+)")
                    if sock then
                        local f = io.open(file)
                        local val = f and f:read("a") or "?"
                        if f then
                            f:close()
                        end
                        fake.log[#fake.log + 1] = "ipc pause " .. val .. " " .. sock
                    end
                end
            end
        end
    end

    ---Advance the virtual clock, running due timers in order.
    function fake.advance(ms)
        local target = fake.now + ms
        while true do
            local best
            for _, t in ipairs(fake.timers) do
                if t.enabled and t.at <= target and (not best or t.at < best.at) then
                    best = t
                end
            end
            if not best then
                break
            end
            fake.now = math.max(fake.now, best.at)
            if best.every then
                best.at = best.at + best.every
            else
                best.enabled = false
            end
            best.cb()
            fake.run()
        end
        fake.now = target
    end

    ---Run scripts and timers until things settle (or `ms` of virtual time pass).
    function fake.settle(ms)
        fake.run()
        local step = 10
        local left = ms or 2000
        while left > 0 do
            fake.advance(step)
            left = left - step
        end
        fake.run()
    end

    function fake.last_exec()
        return fake.execs[#fake.execs] or ""
    end

    function fake.all_execs()
        return table.concat(fake.execs, "\n")
    end

    return fake
end

return F
