-- SPDX-License-Identifier: GPL-3.0-or-later
-- Regressions found in the review of 2026-12-16 (state machine edge cases).
local T = require("t")
local F = require("fake_hl")

local function desk()
    return require("hyprdesk")
end

local function st(id)
    for _, i in ipairs(desk().status().instances) do
        if i.id == id or i.id:match("^(.-)@") == id then
            return i
        end
    end
end

local function count(s, pat)
    local n = 0
    for _ in s:gmatch(pat) do
        n = n + 1
    end
    return n
end

local function term(box)
    return desk().term({ cmd = { "tty-clock" }, box = box or { x = 0, y = 0, w = 300, h = 200 } })
end

local function fullscreen(fake, on)
    fake.monitors[1].active_workspace.has_fullscreen = on
    fake.emit("window.fullscreen")
end

T.test("hide on an element that cannot hide stops it once, no start/stop loop", function()
    local d = desk()
    local fake = F.install()
    d.setup({ wallpaper = d.wallpaper({ src = "/w.png" }), rules = { { when = "fullscreen", hide = "all", resume_delay = 0 } }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    T.eq(st("wallpaper").state, "running")
    local before = #fake.execs
    fullscreen(fake, true)
    fake.settle(20000)
    T.eq(st("wallpaper").state, "deferred")
    T.eq(count(table.concat(fake.execs, "\n", before + 1), "awww%-daemon %-%-namespace"), 0, "no respawns")
    fullscreen(fake, false)
    fake.settle(1500)
    T.eq(st("wallpaper").state, "running")
end)

T.test("start timeout kills a slow process found through its pid file", function()
    local fake = F.install()
    fake.fail_spawn["clock@eDP-1"] = true
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.run()
    fake.procs[5000] = { id = "clock@eDP-1", hash = "x", starttime = fake.now, state = "S", ns = "hyprdesk:clock@eDP-1", box = { x = 0, y = 0, w = 300, h = 200 }, pid = 5000 }
    fake.pidfiles["clock@eDP-1"] = 5000
    fake.advance(5100)
    T.eq(st("clock").state, "crashed")
    T.contains(fake.all_execs(), "kill -TERM -- -5000")
end)

T.test("a layer that comes up after the start timeout is taken, not doubled", function()
    local fake = F.install()
    fake.fail_spawn["clock@eDP-1"] = true
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.run()
    fake.advance(5100)
    T.eq(st("clock").state, "crashed")
    -- kitty finally starts the program and maps the panel during the 1 s backoff
    local p = { id = "clock@eDP-1", hash = "x", starttime = fake.now, state = "S", ns = "hyprdesk:clock@eDP-1", box = { x = 0, y = 0, w = 300, h = 200 }, pid = 6000 }
    fake.procs[6000] = p
    fake.pidfiles["clock@eDP-1"] = 6000
    local l = { namespace = p.ns, pid = 999, layer = 1, x = 0, y = 0, w = 300, h = 200 }
    p.layer = l
    fake.layers[#fake.layers + 1] = l
    fake.emit("layer.opened", l)
    fake.fail_spawn["clock@eDP-1"] = nil
    local before = #fake.execs
    fake.settle(3000)
    T.eq(st("clock").state, "running")
    T.eq(st("clock").pid, 6000)
    T.eq(count(table.concat(fake.execs, "\n", before + 1), "kitten panel"), 0, "no second panel")
end)

T.test("spawn writes a token; hyprdesk-run gets it", function()
    local fake = F.install()
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local s = fake.all_execs()
    local token = s:match("printf '%%s' (%S+) > %S+/clock@eDP%-1%.token")
    T.ok(token, "token written")
    T.contains(s, "hyprdesk-run --hash")
    T.contains(s, " --token " .. token .. " clock@eDP-1 --")
end)

T.test("monitor change stops the instances of the old monitor", function()
    local fake = F.install()
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local pid = st("clock").pid
    table.insert(fake.monitors, 1, {
        name = "HDMI-A-1", description = "", x = 1920, y = 0, width = 1920, height = 1080, scale = 1, transform = 0,
        reserved = { top = 0, bottom = 0, left = 0, right = 0 }, active_workspace = { id = 2, has_fullscreen = false },
    })
    fake.emit("monitor.added")
    fake.settle(1500)
    T.eq(fake.procs[pid], nil, "old instance stopped")
    T.eq(st("clock").id, "clock@HDMI-A-1")
    T.eq(st("clock").state, "running")
    T.eq(#fake.layer_rules, 2, "the new namespace gets its layer rule")
end)

T.test("no monitor for minutes: elements wait instead of failing", function()
    local fake = F.install()
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local mon = table.remove(fake.monitors, 1)
    fake.emit("monitor.removed")
    fake.kill(st("clock").pid)
    fake.settle(180000)
    T.eq(st("clock").state, "stopped")
    T.eq(fake.notifications, {}, "no failure notification")
    fake.monitors[1] = mon
    fake.emit("monitor.added")
    fake.settle(1500)
    T.eq(st("clock").state, "running")
end)

T.test("namespace change across a reload: the old process is stopped at once", function()
    local d = desk()
    local fake = F.install()
    d.setup({ wallpaper = d.wallpaper({ src = "/w.png" }), bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local pid = st("wallpaper").pid
    d.setup({ wallpaper = d.wallpaper({ src = "/w.mp4" }), bin = "/b" })
    fake.settle(1000)
    T.eq(fake.procs[pid], nil)
    T.eq(st("wallpaper").state, "running")
    T.ok(st("wallpaper").pid ~= pid)
    T.eq(fake.notifications, {})
end)

T.test("a process flagged for restart that crashes is started once", function()
    local fake = F.install()
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local e = debug.getregistry()["hyprdesk.runtime"].engine
    e.instances["clock@eDP-1"].needs_restart = true
    fake.kill(st("clock").pid)
    local before = #fake.execs
    fake.settle(5000)
    T.eq(count(table.concat(fake.execs, "\n", before + 1), "kitten panel"), 1)
    T.eq(st("clock").state, "running")
end)

T.test("box change while hidden is applied when shown", function()
    local d = desk()
    local fake = F.install()
    local function opts(x)
        return { elements = { m = term({ x = x, y = 0, w = 300, h = 200 }) }, rules = { { when = "fullscreen", hide = "all", resume_delay = 0 } }, bin = "/b" }
    end
    d.setup(opts(0))
    fake.emit("hyprland.start")
    fake.settle(1500)
    fullscreen(fake, true)
    fake.settle(200)
    T.eq(st("m").state, "hidden")
    d.setup(opts(160))
    fake.settle(200)
    fullscreen(fake, false)
    fake.settle(500)
    T.eq(st("m").state, "running")
    local l = fake.layer_of("hyprdesk:m@eDP-1")
    T.eq(l.x, 160)
end)

T.test("monitor size change re-places panels whose box stayed the same", function()
    local fake = F.install()
    desk().setup({ elements = { m = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    fake.monitors[1].width = 1900
    fake.emit("monitor.layout_changed")
    fake.settle(500)
    T.contains(fake.all_execs(), "--action=os-panel --incremental margin-top=0 margin-left=0 margin-right=1600")
end)

T.test("backoff keeps growing for an element that crashes every 35 s", function()
    local fake = F.install()
    desk().setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local delays = {}
    for _ = 1, 6 do
        fake.settle(35000)
        fake.kill(st("clock").pid)
        fake.advance(400)
        delays[#delays + 1] = desk().status().instances[1].state
    end
    local e = debug.getregistry()["hyprdesk.runtime"].engine
    T.ok(e.instances["clock@eDP-1"].streak >= 5, "streak grows: " .. tostring(e.instances["clock@eDP-1"].streak))
end)

T.test("title rules re-evaluate on window.title", function()
    local fake = F.install()
    desk().setup({ elements = { m = term() }, rules = { { when = { window_focused = { title = "YouTube" } }, pause = "all", resume_delay = 0 } }, bin = "/b" })
    fake.emit("hyprland.start")
    fake.settle(1500)
    local w = { class = "firefox", title = "news", at = { x = 0, y = 34 }, size = { x = 1920, y = 1046 }, workspace = { id = 1 }, monitor = { name = "eDP-1" }, mapped = true, hidden = false, fullscreen = 0 }
    fake.windows = { w }
    fake.active = w
    fake.emit("window.active", w)
    fake.settle(100)
    T.eq(st("m").state, "running")
    w.title = "Cats - YouTube"
    fake.emit("window.title", w)
    fake.settle(100)
    T.eq(st("m").state, "paused")
end)

-- 2026-12-17, showcase tour: setup() again before the first start wrote its pid file
local function live_procs(fake, id)
    local out = {}
    for _, p in pairs(fake.procs) do
        if p.id == id then
            out[#out + 1] = p
        end
    end
    return out
end

T.test("setup() twice while an element is starting: one process, not two", function()
    local d = desk()
    local fake = F.install()
    d.setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start") -- the start is queued: no pid file yet
    d.setup({ elements = { clock = term() }, bin = "/b" }) -- a config saved twice, a dev reload
    fake.settle(1500)
    T.eq(#live_procs(fake, "clock@eDP-1"), 1, "one process")
    T.eq(st("clock").state, "running")
    T.eq(st("clock").pid, live_procs(fake, "clock@eDP-1")[1].pid, "the engine knows it")
end)

T.test("setup() with a new config while the old one is starting: restarted once it is up", function()
    local d = desk()
    local fake = F.install()
    d.setup({ elements = { clock = term() }, bin = "/b" })
    fake.emit("hyprland.start")
    d.setup({ elements = { clock = d.term({ cmd = { "tty-clock", "-s" }, box = { x = 0, y = 0, w = 300, h = 200 } }) }, bin = "/b" })
    fake.settle(3000)
    local procs = live_procs(fake, "clock@eDP-1")
    T.eq(#procs, 1, "the old start is stopped, not left behind")
    T.eq(st("clock").state, "running")
    T.eq(procs[1].pid, st("clock").pid)
end)
