-- SPDX-License-Identifier: GPL-3.0-or-later
-- Scenes (SPEC §7): structure, choice, switching, inactive elements, wallpapers of scenes.
local T = require("t")
local F = require("fake_hl")
local config = require("hyprdesk.config")
local scenes_mod = require("hyprdesk.scenes")

local function desk()
    return require("hyprdesk")
end

local function opts(extra)
    local d = desk()
    local o = {
        elements = {
            clip = d.term({ cmd = { "clip" }, box = { x = 0, y = 40, w = 300, h = 200 } }),
            matrix = d.term({ cmd = d.preset.cmatrix(), box = { x = "55%", y = "10%", w = "35%", h = "35%" } }),
            bonsai = d.term({ cmd = d.preset.cbonsai(), box = { x = "55%", y = "50%", w = "20%", h = "40%" } }),
            sysmon = d.term({ cmd = { "btop" }, box = { x = 0, y = 300, w = 400, h = 300 }, inactive = "stop" }),
        },
        scenes = {
            day = { "clip", "matrix", "bonsai" },
            work = { "sysmon", "bonsai" },
        },
        default_scene = "day",
        scene_rules = { { when = { workspace = 4 }, scene = "work" } },
        bin = "/b",
    }
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    return o
end

local function start(o, fake)
    fake = fake or F.install()
    desk().setup(o)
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

local function scene()
    return desk().status().scene
end

local function since(fake, n)
    return table.concat(fake.execs, "\n", n + 1)
end

T.test("config: a scene's wallpaper becomes an element; a shared table is one element", function()
    local d = desk()
    local night = d.wallpaper({ src = "/n.png" })
    local cfg = config.normalize({
        wallpaper = d.wallpaper({ src = "/w.mp4" }),
        elements = { a = d.term({ cmd = "a", box = { x = 0, y = 0, w = 10, h = 10 } }) },
        scenes = { day = { "a" }, night = { "a", wallpaper = night }, late = { wallpaper = night }, dark = { wallpaper = false } },
    })
    T.eq(cfg.errors, {})
    T.eq(cfg.elements["wallpaper.late"].kind, "wallpaper", "named after the first scene in alphabetical order")
    T.eq(cfg.elements["wallpaper.night"], nil)
    T.eq(cfg.scenes.night.wallpaper, "wallpaper.late")
    T.eq(cfg.scenes.dark.wallpaper, false)
    T.eq(cfg.scenes.day.wallpaper, nil, "nil → the base wallpaper")
    local sc = scenes_mod.new(cfg)
    T.ok(sc.members.day.wallpaper and sc.members.day.a)
    T.ok(sc.members.night["wallpaper.late"] and not sc.members.night.wallpaper)
    T.eq(sc.wallpaper.dark, false)
    T.eq(sc.default, "dark", "default_scene: the first by name")
end)

T.test("config: names, members, default_scene and scene_rules are checked", function()
    local d = desk()
    local cfg = config.normalize({
        elements = {
            a = d.term({ cmd = "a", box = { x = 0, y = 0, w = 10, h = 10 } }),
            b = d.term({ cmd = "b", box = { x = 0, y = 0, w = 10, h = 10 } }),
            bad = d.term({ box = { x = 0, y = 0, w = 10, h = 10 } }),
        },
        scenes = { day = { "a", "ghost", "bad" }, auto = { "a" }, ["Bad Name"] = { "a" }, x = { "a", colour = 1 } },
        default_scene = "nope",
        scene_rules = {
            { when = { workspace = 2 }, scene = "zzz" },
            { when = "covered", scene = "day" },
            { when = "on_battery", scene = "x", pause = "all" },
            { when = { time = "22:00-07:00" }, scene = "x" },
        },
    })
    local sc, errors, warnings = scenes_mod.new(cfg)
    local all = table.concat(cfg.errors, "\n") .. "\n" .. table.concat(errors, "\n")
    T.contains(all, "\"auto\" is reserved")
    T.contains(all, "scene Bad Name: use lowercase")
    T.contains(all, "default_scene: no scene nope (scenes: day, x)")
    T.contains(all, "scene_rules[1]: no scene zzz")
    T.contains(all, "\"covered\" looks at one element")
    T.contains(all, "scene_rules[3]: unknown field pause")
    local w = table.concat(cfg.warnings, "\n") .. "\n" .. table.concat(warnings, "\n")
    T.contains(w, "scene day: no element \"ghost\"")
    T.not_contains(w, "\"bad\"", "a broken element is reported once, by its own error")
    T.contains(w, "scene x: unknown field colour")
    T.contains(w, "element b is in no scene")
    T.eq(#sc.rules, 1)
    T.ok(sc.needs.time)
    T.eq(sc.default, "day")
end)

T.test("choice: manual → scene_rules top to bottom → default_scene", function()
    local d = desk()
    local cfg = config.normalize({
        elements = { a = d.term({ cmd = "a", box = { x = 0, y = 0, w = 10, h = 10 } }) },
        scenes = { day = { "a" }, night = { "a" }, light = { "a" }, work = { "a" } },
        default_scene = "day",
        scene_rules = {
            { when = "on_battery", scene = "light" },
            { when = { workspace = { 4, 5 } }, scene = "work" },
            { when = { time = "22:00-07:00" }, scene = "night" },
        },
    })
    local sc, errors = scenes_mod.new(cfg)
    T.eq(errors, {})
    local function ctx(o)
        return { monitor = { workspace = o.ws or 1 }, on_battery = o.battery or false, time = o.time or 720, flags = {}, windows = {} }
    end
    T.eq({ sc:choose(ctx({}), nil) }, { "day", "default" })
    T.eq({ sc:choose(ctx({ ws = 5 }), nil) }, { "work", "rule #2" })
    T.eq({ sc:choose(ctx({ ws = 5, time = 23 * 60 }), nil) }, { "work", "rule #2" }, "the first matching rule wins")
    T.eq({ sc:choose(ctx({ time = 3 * 60 }), nil) }, { "night", "rule #3" }, "across midnight")
    T.eq({ sc:choose(ctx({ ws = 4, battery = true }), nil) }, { "light", "rule #1" })
    T.eq({ sc:choose(ctx({ ws = 4, battery = true }), "night") }, { "night", "manual" })
    T.eq({ sc:choose(ctx({}), "gone") }, { "day", "default" }, "an unknown manual choice is ignored")
end)

T.test("no scenes: one implicit scene with everything (v0.1 behaviour)", function()
    local d = desk()
    local fake = start({
        elements = { a = d.term({ cmd = { "a" }, box = { x = 0, y = 0, w = 10, h = 10 } }) },
        default_scene = "x",
        bin = "/b",
    })
    T.eq(st("a").state, "running")
    T.eq(scene(), "default")
    T.not_contains(desk().status_text(), "scene:")
    T.ok(fake)
end)

T.test("lazy start: only the active scene's elements start", function()
    local fake = start(opts())
    T.eq(scene(), "day")
    for _, id in ipairs({ "clip", "matrix", "bonsai" }) do
        T.eq(st(id).state, "running", id)
    end
    T.eq(st("sysmon").state, "stopped", "inactive = \"stop\": not even deferred")
    T.not_contains(fake.all_execs(), "btop")
    T.contains(desk().status_text(), "scene: day (default) · scenes: day, work")
end)

T.test("workspace switch: within 200 ms; shared elements untouched; others hide or start", function()
    local fake = start(opts())
    local bonsai_pid = st("bonsai").pid
    local clip_pid = st("clip").pid
    local n = #fake.execs
    fake.workspace(4)
    fake.advance(140)
    T.eq(scene(), "day", "the new choice must hold first")
    T.eq(#fake.execs, n, "nothing sent yet")
    fake.advance(60)
    T.eq(scene(), "work", "switched ≤ 200 ms after the event")
    local batch = since(fake, n)
    T.contains(batch, "--match pid:" .. clip_pid .. " --action=hide")
    T.contains(batch, "btop", "sysmon starts in the same batch")
    T.not_contains(batch, tostring(bonsai_pid), "shared element: no command at all")
    fake.settle(1500)
    T.eq(st("clip").state, "hidden")
    T.eq(st("matrix").state, "hidden")
    T.eq(st("bonsai").state, "running")
    T.eq(st("bonsai").pid, bonsai_pid)
    T.eq(st("sysmon").state, "running")
    -- back: hidden elements return without a restart; sysmon (inactive = "stop") stops
    fake.workspace(1)
    fake.settle(1500)
    T.eq(scene(), "day")
    T.eq(st("clip").state, "running")
    T.eq(st("clip").pid, clip_pid, "shown, not restarted")
    T.eq(st("sysmon").state, "stopped")
    T.eq(fake.proc_of("sysmon@eDP-1"), nil, "inactive = \"stop\" ends the process")
end)

T.test("flipping through workspaces does not jerk the scene", function()
    local fake = start(opts())
    local n = #fake.execs
    fake.workspace(4)
    fake.advance(80)
    fake.workspace(1)
    fake.advance(500)
    T.eq(scene(), "day")
    T.eq(#fake.execs, n, "no command")
end)

T.test("manual scene: at once, survives a config reload, \"auto\" gives the choice back", function()
    local fake = start(opts())
    T.eq(desk().scene("work"), "work")
    fake.advance(10)
    T.eq(scene(), "work", "no hold for a manual choice")
    T.eq(desk().status().scene_why, "manual")
    fake.settle(1500)
    local sysmon_pid = st("sysmon").pid
    desk().setup(opts()) -- config reload
    fake.settle(500)
    T.eq(scene(), "work")
    T.eq(desk().status().manual_scene, "work")
    T.eq(st("sysmon").pid, sysmon_pid, "adopted")
    T.eq(desk().cli("scene"), "work (manual) · scenes: day, work")
    T.eq(desk().cli("scene", "auto"), "scene: auto")
    fake.advance(10)
    T.eq(scene(), "day")
    T.contains(desk().cli("scene", "nope"), "error: no scene nope (scenes: day, work)")
end)

T.test("config reload while a kitty element is hidden: adopted hidden, back with its scene", function()
    local fake = start(opts())
    fake.workspace(4) -- scene "work": matrix is hidden (kitty unmaps its surface)
    fake.settle(500)
    T.eq(st("matrix").state, "hidden")
    local pid = st("matrix").pid
    T.eq(fake.layer_of("hyprdesk:matrix@eDP-1"), nil, "unmapped")
    local n = #fake.execs
    desk().setup(opts()) -- the unmapped surface is still in get_layers()
    fake.settle(500)
    T.eq(st("matrix").state, "hidden")
    T.ok(not since(fake, n):find("action=hide", 1, true), "no second hide: it could overtake the next show")
    fake.workspace(1)
    fake.settle(800)
    T.eq(st("matrix").state, "running")
    T.eq(st("matrix").pid, pid, "the same process")
    T.ok(fake.layer_of("hyprdesk:matrix@eDP-1") ~= nil, "shown again")
end)

T.test("a scene by time switches right after the minute boundary", function()
    local fake = F.install({ daytime = 21 * 3600 + 59 * 60 + 30 }) -- 21:59:30
    start(opts({ scene_rules = { { when = { time = "22:00-07:00" }, scene = "work" } } }), fake)
    T.eq(scene(), "day")
    fake.advance(28000 - 1500) -- 21:59:58 (start() already advanced 1.5 s)
    T.eq(scene(), "day")
    fake.advance(2500) -- 22:00:00.5
    T.eq(scene(), "work", "within a second of 22:00")
end)

T.test("scene wallpaper: the old wallpaper stays until the new one is up", function()
    local d = desk()
    local fake = F.install()
    fake.slow["wallpaper.night@eDP-1"] = true
    start(opts({
        wallpaper = d.wallpaper({ src = "/w.mp4", host = "mpvpaper" }),
        scenes = { day = { "clip" }, night = { "clip", wallpaper = d.wallpaper({ src = "/n.png" }) } },
        scene_rules = {},
    }), fake)
    T.eq(st("wallpaper").state, "running")
    T.eq(st("wallpaper.night").state, "deferred")
    local old_pid = st("wallpaper").pid
    desk().scene("night")
    fake.settle(300)
    T.eq(st("wallpaper.night").state, "starting")
    T.eq(st("wallpaper").state, "running", "held")
    T.ok(st("wallpaper").held)
    T.ok(fake.procs[old_pid], "still alive")
    T.contains(desk().status_text(), "held until the new wallpaper is up")
    fake.open_layer_of("wallpaper.night@eDP-1")
    fake.settle(1500)
    T.eq(st("wallpaper.night").state, "running")
    T.eq(fake.procs[old_pid], nil, "mpvpaper cannot hide: stopped once the new one is up")
    T.eq(st("wallpaper").state, "deferred")
    T.ok(fake.layer_of("awww-daemon.hyprdesk-wallpaper.night-eDP-1"), "own awww namespace")
    -- back to day: the picture is held until the video is up again
    desk().scene("day")
    fake.settle(1500)
    T.eq(st("wallpaper").state, "running")
    T.eq(st("wallpaper.night").state, "deferred")
end)

T.test("\"wallpaper\" targets every wallpaper; rule functions see ctx.scene", function()
    local d = desk()
    local fake = start(opts({
        wallpaper = d.wallpaper({ src = "/w.png" }),
        scenes = { day = { "clip", "bonsai" }, work = { "bonsai", wallpaper = d.wallpaper({ src = "/n.png" }) } },
        rules = {
            { when = "fullscreen", stop = "wallpaper" },
            { when = function(ctx) return ctx.scene == "work" end, pause = "all" },
        },
    }))
    T.eq(st("bonsai").state, "running")
    fake.workspace(4)
    fake.settle(1500)
    T.eq(scene(), "work")
    T.eq(st("bonsai").state, "paused", "function condition sees the new scene")
    T.eq(st("wallpaper.work").state, "paused", "picture wallpaper: static, starts while paused")
    fake.monitors[1].active_workspace = { id = 4, has_fullscreen = true }
    fake.emit("window.fullscreen")
    fake.settle(1500)
    T.eq(st("wallpaper.work").state, "stopped")
end)

T.test("video through hyprdesk-media: hidden by signal off-scene, same PID back; pause by signal", function()
    local d = desk()
    local fake = start(opts({
        elements = {
            clip = d.video({ src = "/v/clip.mp4", host = "media", box = { x = 192, y = 108, w = 768, h = 864 } }),
            bonsai = d.term({ cmd = d.preset.cbonsai(), box = { x = "55%", y = "50%", w = "20%", h = "40%" } }),
        },
        scenes = { day = { "clip", "bonsai" }, work = { "bonsai" } },
        rules = { { when = "window_focused", pause = "all", resume_delay = 0 } },
    }))
    local pid, p = fake.proc_of("clip@eDP-1")
    T.eq(st("clip").state, "running")
    T.eq(fake.layer_of("hyprdesk:clip@eDP-1").w, 768, "exact box")
    fake.workspace(4)
    fake.settle(1500)
    T.eq(st("clip").state, "hidden")
    T.ok(p.media_paused and not fake.layer_of("hyprdesk:clip@eDP-1"))
    fake.workspace(1)
    fake.settle(1500)
    T.eq(st("clip").state, "running")
    T.eq(st("clip").pid, pid, "shown, not restarted")
    T.ok(not p.media_paused and fake.layer_of("hyprdesk:clip@eDP-1"))
    fake.windows = { { class = "kitty", title = "zsh", at = { x = 0, y = 34 }, size = { x = 900, y = 600 }, workspace = { id = 1 }, monitor = { name = "eDP-1" }, mapped = true } }
    fake.active = fake.windows[1]
    fake.emit("window.active", fake.active)
    fake.advance(60)
    T.eq(st("clip").state, "paused")
    T.ok(p.media_paused)
    T.contains(table.concat(fake.log, "\n"), "signal USR1 clip@eDP-1")
end)
