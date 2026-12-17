-- SPDX-License-Identifier: GPL-3.0-or-later
-- End-to-end tests of the engine against the fake Hyprland and simulated processes.
local T = require("t")
local F = require("fake_hl")

local function desk()
    return require("hyprdesk")
end

local function window(o)
    o = o or {}
    return {
        class = o.class or "kitty", title = o.title or "zsh",
        at = { x = o.x or 0, y = o.y or 34 }, size = { x = o.w or 1920, y = o.h or 1046 },
        workspace = { id = o.ws or 1 }, monitor = { name = "eDP-1" },
        mapped = true, hidden = false, floating = false, fullscreen = o.fullscreen or 0, pinned = false,
    }
end

local function focus(fake, w)
    fake.windows = w and { w } or {}
    fake.active = w
    fake.emit("window.active", w)
end

local function scene(extra)
    local d = desk()
    local opts = {
        elements = {
            matrix = d.term({ cmd = d.preset.cmatrix(), box = { x = "55%", y = "10%", w = "35%", h = "35%" }, tags = { "ambient" } }),
            bonsai = d.term({ cmd = d.preset.cbonsai(), box = { x = "55%", y = "50%", w = "20%", h = "40%" }, tags = { "ambient" } }),
            clock = d.term({ cmd = { "tty-clock", "-c" }, box = { x = 0, y = 0, w = 300, h = 200 } }),
        },
        rules = { { when = "window_focused", pause = "all" } },
        bin = "/opt/hd/bin",
    }
    for k, v in pairs(extra or {}) do
        opts[k] = v
    end
    return opts
end

local function start(opts, fake)
    fake = fake or F.install()
    desk().setup(opts)
    fake.emit("hyprland.start")
    fake.settle(1500)
    return fake
end

local function st(id)
    local s = desk().status()
    for _, i in ipairs(s.instances) do
        if i.id == id or i.id == id .. "@eDP-1" then
            return i
        end
    end
end

local function pstate(fake, id)
    local _, p = fake.proc_of(id .. "@eDP-1")
    return p and p.state
end

T.test("start: one kitty profile starts with one panel, the rest after its layer", function()
    local fake = F.install()
    desk().setup(scene())
    fake.emit("hyprland.start")
    fake.run()
    local spawns = 0
    for _ in fake.all_execs():gmatch("kitten panel") do
        spawns = spawns + 1
    end
    T.eq(spawns, 1, "first batch starts only one panel of the profile")
    fake.settle(1500)
    for _, id in ipairs({ "matrix", "bonsai", "clock" }) do
        T.eq(st(id).state, "running", id)
        T.ok(st(id).pid, id .. " pid learned")
    end
    local n = 0
    for _ in fake.all_execs():gmatch("kitten panel") do
        n = n + 1
    end
    T.eq(n, 3)
    T.eq(#fake.layer_rules, 3)
    T.eq(fake.layer_rules[1].animation, "fade")
end)

T.test("focus pauses everything within the debounce, unfocus resumes after resume_delay", function()
    local fake = start(scene())
    focus(fake, window())
    fake.advance(60)
    T.eq(pstate(fake, "matrix"), "T")
    T.eq(pstate(fake, "bonsai"), "T")
    T.eq(st("clock").state, "paused")
    local before = #fake.execs
    focus(fake, nil)
    fake.advance(200)
    T.eq(pstate(fake, "matrix"), "T", "still paused inside resume_delay")
    fake.advance(200)
    T.eq(pstate(fake, "matrix"), "S")
    T.eq(st("matrix").state, "running")
    T.eq(#fake.execs - before, 1, "all transitions of one evaluation go out as one exec")
end)

T.test("one exec per evaluation, events are debounced", function()
    local fake = start(scene())
    local before = #fake.execs
    for _ = 1, 10 do
        fake.emit("window.open")
    end
    focus(fake, window())
    fake.advance(60)
    T.eq(#fake.execs - before, 1)
end)

T.test("targets: pause = { 'clock', '@ambient' }", function()
    local fake = start(scene({ rules = { { when = "window_focused", pause = { "clock" } }, { when = "windows_present", pause = "@ambient" } } }))
    focus(fake, window())
    fake.advance(60)
    T.eq(st("clock").state, "paused")
    T.eq(st("matrix").state, "paused")
    T.eq(st("bonsai").state, "paused")
    fake.active = nil -- focus gone, window still there
    fake.emit("window.active")
    fake.advance(400)
    T.eq(st("clock").state, "running")
    T.eq(st("matrix").state, "paused")
end)

T.test("config reload adopts running processes: same PIDs, no new spawns", function()
    local fake = start(scene())
    local pids = {}
    for _, id in ipairs({ "matrix", "bonsai", "clock" }) do
        pids[id] = st(id).pid
    end
    focus(fake, window())
    fake.advance(60)
    -- reload: Lua state is gone (we only keep the fake world), setup() runs again
    local before = #fake.execs
    desk().setup(scene())
    fake.settle(500)
    for _, id in ipairs({ "matrix", "bonsai", "clock" }) do
        T.eq(st(id).pid, pids[id], id .. " keeps its pid")
        T.eq(st(id).state, "paused", id .. " stays paused")
    end
    T.not_contains(table.concat(fake.execs, "\n", before + 1), "kitten panel", "nothing restarted")
end)

T.test("changed box moves only that element; changed cmd restarts only that one", function()
    local fake = start(scene())
    local pids = { matrix = st("matrix").pid, bonsai = st("bonsai").pid, clock = st("clock").pid }
    local opts = scene()
    opts.elements.clock.box = { x = 10, y = 10, w = 400, h = 300 }
    local before = #fake.execs
    desk().setup(opts)
    fake.settle(500)
    local out = table.concat(fake.execs, "\n", before + 1)
    T.contains(out, "--match pid:" .. pids.clock .. " --action=os-panel --incremental margin-top=10 margin-left=10")
    T.not_contains(out, "kitten panel")
    T.eq(st("clock").pid, pids.clock)
    T.eq(st("clock").box, { x = 10, y = 10, w = 400, h = 300 })
    local l = fake.layer_of("hyprdesk:clock@eDP-1")
    T.eq({ l.x, l.y, l.w, l.h }, { 10, 10, 400, 300 })

    opts = scene()
    opts.elements.clock.box = { x = 10, y = 10, w = 400, h = 300 }
    opts.elements.matrix.cmd = { "cmatrix", "-r" }
    before = #fake.execs
    desk().setup(opts)
    fake.settle(1500)
    out = table.concat(fake.execs, "\n", before + 1)
    T.contains(out, "kill -TERM -- -" .. pids.matrix)
    T.ok(st("matrix").pid ~= pids.matrix, "matrix restarted")
    T.eq(st("matrix").state, "running")
    T.eq(st("bonsai").pid, pids.bonsai)
    T.eq(st("clock").pid, pids.clock)
end)

T.test("crash → restart after 1 s; five crashes in two minutes → failed + notification", function()
    local fake = start(scene())
    local pid = st("matrix").pid
    fake.kill(pid)
    fake.advance(400)
    T.eq(st("matrix").state, "crashed")
    fake.advance(700)
    fake.settle(500)
    T.eq(st("matrix").state, "running")
    T.ok(st("matrix").pid ~= pid)
    for _ = 1, 4 do
        fake.kill(st("matrix").pid)
        fake.settle(1000)
        fake.settle(16000)
    end
    T.eq(st("matrix").state, "failed")
    local note = fake.notifications[#fake.notifications]
    T.contains(note.text, "matrix@eDP-1 failed 5 times")
    -- manual restart clears it
    desk().restart("matrix")
    fake.settle(1500)
    T.eq(st("matrix").state, "running")
end)

T.test("lazy start: paused elements start only when they may run", function()
    local fake = F.install()
    fake.windows = { window() }
    fake.active = fake.windows[1]
    start(scene(), fake)
    T.eq(st("matrix").state, "deferred")
    T.not_contains(fake.all_execs(), "kitten panel")
    focus(fake, nil)
    fake.settle(1500)
    T.eq(st("matrix").state, "running")
end)

T.test("prestart starts and then pauses", function()
    local fake = F.install()
    fake.windows = { window() }
    fake.active = fake.windows[1]
    local opts = scene()
    opts.elements.clock.prestart = true
    start(opts, fake)
    T.eq(st("clock").state, "paused")
    T.eq(pstate(fake, "clock"), "T")
    T.eq(st("matrix").state, "deferred")
end)

T.test("manual pause / resume / toggle / force / stop / start", function()
    local fake = start(scene())
    T.eq(desk().pause("@ambient"), 2)
    fake.advance(10)
    T.eq(st("matrix").state, "paused")
    T.eq(st("clock").state, "running")
    desk().resume("all")
    fake.advance(10)
    T.eq(st("matrix").state, "running")
    desk().toggle("clock")
    fake.advance(10)
    T.eq(st("clock").state, "paused")
    T.eq(st("clock").mode, "paused")
    desk().toggle("clock")
    desk().force("bonsai")
    fake.advance(10)
    focus(fake, window())
    fake.advance(60)
    T.eq(st("bonsai").state, "running", "forced ignores rules")
    T.eq(st("clock").state, "paused", "rules still apply to auto")
    desk().stop("bonsai")
    fake.settle(500)
    T.eq(st("bonsai").state, "stopped")
    T.eq(fake.proc_of("bonsai@eDP-1"), nil)
    desk().start("bonsai")
    focus(fake, nil)
    fake.settle(1500)
    T.eq(st("bonsai").state, "running")
    local n, err = desk().pause("nope")
    T.eq(n, nil)
    T.contains(err, "no element matches nope")
end)

T.test("modes survive a reload", function()
    local fake = start(scene())
    desk().pause("clock")
    fake.advance(10)
    desk().setup(scene())
    fake.settle(500)
    T.eq(st("clock").mode, "paused")
    T.eq(st("clock").state, "paused")
end)

T.test("hide rule: freeze + kitty hide; show + resume when released; no crash on layer.closed", function()
    local fake = start(scene({ rules = { { when = "fullscreen", hide = "@ambient", resume_delay = 0 } } }))
    local pid = st("matrix").pid
    fake.monitors[1].active_workspace.has_fullscreen = true
    fake.emit("window.fullscreen")
    fake.settle(600)
    T.eq(st("matrix").state, "hidden")
    T.eq(pstate(fake, "matrix"), "T")
    T.eq(fake.layer_of("hyprdesk:matrix@eDP-1"), nil)
    fake.monitors[1].active_workspace.has_fullscreen = false
    fake.emit("window.fullscreen")
    fake.settle(600)
    T.eq(st("matrix").state, "running")
    T.eq(st("matrix").pid, pid)
    T.ok(fake.layer_of("hyprdesk:matrix@eDP-1"))
    T.eq(pstate(fake, "matrix"), "S")
end)

T.test("stop rule stops, then starts again", function()
    local fake = start(scene({ rules = { { when = "fullscreen", stop = "clock", resume_delay = 0 } } }))
    fake.monitors[1].active_workspace.has_fullscreen = true
    fake.emit("window.fullscreen")
    fake.settle(600)
    T.eq(st("clock").state, "stopped")
    T.eq(fake.proc_of("clock@eDP-1"), nil)
    fake.monitors[1].active_workspace.has_fullscreen = false
    fake.emit("window.fullscreen")
    fake.settle(1500)
    T.eq(st("clock").state, "running")
end)

T.test("frozen process gets SIGCONT with SIGTERM; SIGKILL after the timeout", function()
    local fake = start(scene())
    focus(fake, window())
    fake.advance(60)
    local pid = st("clock").pid
    desk().stop("clock")
    fake.settle(500)
    T.eq(fake.procs[pid], nil, "TERM + CONT stops a frozen process")
    desk().start("clock")
    focus(fake, nil)
    fake.settle(1500)
    pid = st("clock").pid
    fake.procs[pid].ignore_term = true
    desk().stop("clock")
    fake.settle(5000)
    T.contains(fake.all_execs(), "kill -KILL -- -" .. pid)
    T.eq(st("clock").state, "stopped")
end)

T.test("orphans: elements gone from the config are stopped", function()
    local fake = start(scene())
    local pid = st("clock").pid
    local opts = scene()
    opts.elements.clock = nil
    desk().setup(opts)
    fake.settle(500)
    T.contains(fake.all_execs(), "kill -TERM -- -" .. pid)
    T.eq(fake.procs[pid], nil)
    T.eq(st("clock"), nil)
    local state = require("hyprdesk.state")
    T.contains(fake.all_execs(), "rm -f " .. state.path("clock@eDP-1.pid") .. " " .. state.path("clock@eDP-1.sock")
        .. " " .. state.path("clock@eDP-1.token") .. " " .. state.path("clock@eDP-1.pause"), "its files go too")
end)

T.test("a layer that never appears counts as a crash", function()
    local fake = F.install()
    fake.fail_spawn["clock@eDP-1"] = true
    start(scene(), fake)
    fake.settle(4000)
    T.eq(st("clock").state, "crashed")
end)

T.test("shutdown stops everything", function()
    local fake = start(scene())
    fake.emit("hyprland.shutdown")
    fake.run()
    T.eq(next(fake.procs), nil)
end)

T.test("video through mpvpaper: shared namespace, IPC pause, crash by liveness", function()
    local d = desk()
    local fake = start({
        elements = { clip = d.video({ src = "/v/clip.mp4", host = "mpvpaper", box = d.region.left({ padding = { "10%", 0, "10%", "10%" } }) }) },
        rules = { { when = "window_focused", pause = "all" } },
        bin = "/opt/hd/bin",
    })
    T.eq(st("clip").state, "running")
    local pid = st("clip").pid
    focus(fake, window())
    fake.advance(60)
    T.eq(st("clip").state, "paused")
    T.contains(fake.log[#fake.log], "ipc pause yes")
    -- someone else's mpvpaper closes: not ours
    fake.emit("layer.closed", { namespace = "mpvpaper", pid = -1 })
    fake.advance(400)
    T.eq(st("clip").state, "paused")
    fake.kill(pid)
    fake.advance(400)
    T.eq(st("clip").state, "crashed")
end)

T.test("wallpaper picture: static, starts even while rules pause it", function()
    local d = desk()
    local fake = F.install()
    fake.windows = { window() }
    fake.active = fake.windows[1]
    start({ wallpaper = d.wallpaper({ src = "/w/x.png" }), rules = { { when = "window_focused", pause = "all" } }, bin = "/b" }, fake)
    T.eq(st("wallpaper").state, "paused")
    T.ok(fake.layer_of("awww-daemon.hyprdesk-eDP-1"))
end)

T.test("config errors are notified but valid elements still run", function()
    local d = desk()
    local fake = start({
        elements = {
            ok = d.term({ cmd = { "x" }, box = { x = 0, y = 0, w = 10, h = 10 } }),
            bad = d.term({ cmd = { "x" } }),
        },
        rules = { { when = "nonsense", pause = "all" } },
        bin = "/b",
    })
    T.eq(st("ok").state, "running")
    T.eq(st("bad"), nil)
    T.contains(fake.notifications[1].text, "2 config error(s)")
end)

T.test("flags drive rules", function()
    local fake = start(scene({ rules = { { when = { any = { "flag:idle", "flag:locked" } }, pause = "all", resume_delay = 0 } } }))
    desk().flag("idle", true)
    fake.advance(10)
    T.eq(st("matrix").state, "paused")
    desk().flag("idle", false)
    fake.advance(10)
    T.eq(st("matrix").state, "running")
    T.eq(desk().cli("flag", "locked", "on"), "flag locked on")
    fake.advance(10)
    T.eq(st("matrix").state, "paused")
end)

T.test("cli returns readable lines", function()
    start(scene())
    T.eq(desk().cli("pause", "matrix,clock"), "paused: 2 element(s)")
    T.eq(desk().cli("box", "matrix"), "672x378")
    T.contains(desk().cli("pause", "zzz"), "error: no element matches zzz")
    T.contains(desk().cli("status"), "matrix@eDP-1")
    T.contains(desk().cli("status"), "rule #1: window_focused → pause all")
end)

T.test("battery rule polls power", function()
    local fake = start(scene({ rules = { { when = "on_battery", stop = "@ambient", resume_delay = 0 } } }))
    T.contains(fake.all_execs(), "/sys/class/power_supply")
    fake.on_battery = true
    fake.settle(31000)
    T.eq(st("matrix").state, "stopped")
    T.eq(st("clock").state, "running")
end)

T.test("glass: the layer rule blurs under the element", function()
    local d = desk()
    local fake = start({
        elements = {
            g = d.term({ cmd = { "cmatrix" }, box = { x = 0, y = 0, w = 300, h = 200 }, glass = { alpha = 0.3 } }),
            p = d.term({ cmd = { "cbonsai" }, box = { x = 400, y = 0, w = 300, h = 200 }, animation = "none" }),
        },
        bin = "/b",
    })
    local by = {}
    for _, r in ipairs(fake.layer_rules) do
        by[r.match.namespace] = r
    end
    T.eq(by["hyprdesk:g@eDP-1"], { match = { namespace = "hyprdesk:g@eDP-1" }, animation = "fade", blur = true, ignore_alpha = 0.24 })
    T.eq(by["hyprdesk:p@eDP-1"], { match = { namespace = "hyprdesk:p@eDP-1" }, no_anim = true })
    T.contains(fake.all_execs(), "set-background-opacity --match pid:" .. st("g").pid .. " 0.3")
end)
