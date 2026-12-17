-- SPDX-License-Identifier: GPL-3.0-or-later
local T = require("t")
local policy = require("hyprdesk.policy")

local KNOWN = { clip = true, matrix = true, bonsai = true, wallpaper = true }

local function inst(element, tags, box)
    local t = {}
    for _, x in ipairs(tags or {}) do
        t[x] = true
    end
    return {
        id = element .. "@eDP-1", element = element,
        box = box or { x = 0, y = 0, w = 100, h = 100 },
        spec = { tags = t, enabled = true, rules = true, kind = element:match("^wallpaper") and "wallpaper" or "term" },
    }
end

local function ctx(o)
    o = o or {}
    return {
        monitor = { name = "eDP-1", workspace = o.workspace or 1, fullscreen = o.fullscreen or false },
        active_window = o.active,
        windows = o.windows or {},
        flags = o.flags or {},
        on_battery = o.on_battery or false,
        time = o.time or 12 * 60,
        scene = "default",
    }
end

local function new(rules)
    local p, errors, warnings = policy.new(rules, KNOWN)
    T.eq(errors, {}, "no rule errors")
    return p, warnings
end

local W = { class = "kitty", title = "zsh", x = 0, y = 0, w = 1920, h = 1080, fullscreen = false }

T.test("window_focused pauses all", function()
    local p = new({ { when = "window_focused", pause = "all" } })
    T.eq(p:decide(ctx(), inst("clip"), "auto", 0), "run")
    T.eq(p:decide(ctx({ active = W, windows = { W } }), inst("matrix"), "auto", 0), "pause")
end)

T.test("targets: id, @tag, wallpaper, list, function", function()
    local p = new({ { when = "window_focused", pause = { "clip", "@ambient" } } })
    local c = ctx({ active = W })
    T.eq(p:decide(c, inst("clip"), "auto", 0), "pause")
    T.eq(p:decide(c, inst("bonsai", { "ambient" }), "auto", 0), "pause")
    T.eq(p:decide(c, inst("matrix"), "auto", 0), "run")
    local q = new({ { when = "window_focused", pause = "wallpaper" } })
    T.eq(q:decide(c, inst("wallpaper"), "auto", 0), "pause")
    T.eq(q:decide(c, inst("wallpaper.night"), "auto", 0), "pause", "\"wallpaper\" covers the wallpapers of scenes")
    T.eq(q:decide(c, inst("clip"), "auto", 0), "run")
    local f = new({ { when = "window_focused", stop = function(i) return i.element:sub(1, 1) == "b" end } })
    T.eq(f:decide(c, inst("bonsai"), "auto", 0), "stop")
    T.eq(f:decide(c, inst("clip"), "auto", 0), "run")
end)

T.test("unknown target ids give a warning", function()
    local _, warnings = new({ { when = "window_focused", pause = "nope" } })
    T.eq(#warnings, 1)
    T.contains(warnings[1], "no element \"nope\"")
end)

T.test("strongest action wins: stop > hide > pause", function()
    local p = new({
        { when = "window_focused", pause = "all" },
        { when = "fullscreen", stop = { "clip" } },
        { when = "windows_present", hide = { "clip", "matrix" } },
    })
    local c = ctx({ active = W, windows = { W }, fullscreen = true })
    T.eq(p:decide(c, inst("clip"), "auto", 0), "stop")
    T.eq(p:decide(c, inst("matrix"), "auto", 0), "hide")
    T.eq(p:decide(c, inst("bonsai"), "auto", 0), "pause")
end)

T.test("window_focused with class and title patterns", function()
    local p = new({ { when = { window_focused = { class = { "^mpv$", "^steam_app_%d+$" } } }, pause = "all" } })
    T.eq(p:decide(ctx({ active = W }), inst("clip"), "auto", 0), "run")
    T.eq(p:decide(ctx({ active = { class = "mpv", title = "" } }), inst("clip"), "auto", 0), "pause")
    T.eq(p:decide(ctx({ active = { class = "steam_app_42", title = "" } }), inst("clip"), "auto", 0), "pause")
    local q = new({ { when = { window_focused = { title = "YouTube" } }, pause = "all" } })
    T.eq(q:decide(ctx({ active = { class = "firefox", title = "Cats - YouTube" } }), inst("clip"), "auto", 0), "pause")
end)

T.test("bad patterns and conditions are reported", function()
    local _, errors = policy.new({
        { when = { window_focused = { class = "[" } }, pause = "all" },
        { when = "sunny", pause = "all" },
        { when = "window_focused" },
        { when = "window_focused", pause = "all", stop = "all" },
        { when = { fullscreen = true, covered = true }, pause = "all" },
        { when = "window_focused", pause = "all", delay = -1 },
        { when = { time = "25:00-07:00" }, pause = "all" },
        { when = "window_focused", pause = "all", extra = 1 },
    }, KNOWN)
    T.eq(#errors, 8)
    T.contains(errors[1], "bad Lua pattern")
    T.contains(errors[2], "unknown condition \"sunny\"")
    T.contains(errors[3], "needs pause")
    T.contains(errors[4], "only one of")
    T.contains(errors[5], "one condition per table")
    T.contains(errors[6], "milliseconds")
    T.contains(errors[7], "bad time")
    T.contains(errors[8], "unknown field extra")
end)

T.test("combinators any / all / not", function()
    local p = new({ { when = { any = { "flag:idle", "flag:locked" } }, pause = "all" } })
    T.eq(p:decide(ctx(), inst("clip"), "auto", 0), "run")
    T.eq(p:decide(ctx({ flags = { locked = true } }), inst("clip"), "auto", 0), "pause")
    local q = new({ { when = { all = { "windows_present", { ["not"] = "fullscreen" } } }, pause = "all" } })
    T.eq(q:decide(ctx({ windows = { W } }), inst("clip"), "auto", 0), "pause")
    T.eq(q:decide(ctx({ windows = { W }, fullscreen = true }), inst("matrix"), "auto", 0), "run")
end)

T.test("covered uses the 16x9 sample grid", function()
    local box = { x = 0, y = 0, w = 160, h = 90 }
    local half = { x = 0, y = 0, w = 80, h = 90 }
    T.eq(policy.covered_fraction(box, { half }), 0.5)
    T.eq(policy.covered_fraction(box, { half, { x = 70, y = 0, w = 100, h = 90 } }), 1.0)
    local p = new({ { when = { covered = { threshold = 0.5 } }, pause = "all" } })
    T.eq(p:decide(ctx({ windows = { half } }), inst("clip", nil, box), "auto", 0), "pause")
    local q = new({ { when = "covered", pause = "all" } })
    T.eq(q:decide(ctx({ windows = { half } }), inst("clip", nil, box), "auto", 0), "run")
    T.ok(q.needs.covered)
end)

T.test("workspace and time conditions", function()
    local p = new({ { when = { workspace = { 4, 5 } }, pause = "all" } })
    T.eq(p:decide(ctx({ workspace = 4 }), inst("clip"), "auto", 0), "pause")
    T.eq(p:decide(ctx({ workspace = 1 }), inst("matrix"), "auto", 0), "run")
    local q = new({ { when = { time = "22:00-07:00" }, pause = "all" } })
    T.ok(q.needs.time)
    T.eq(q:decide(ctx({ time = 23 * 60 }), inst("clip"), "auto", 0), "pause")
    T.eq(q:decide(ctx({ time = 6 * 60 + 59 }), inst("clip"), "auto", 0), "pause")
    T.eq(q:decide(ctx({ time = 7 * 60 }), inst("clip"), "auto", 1000), "pause", "within resume_delay")
    T.eq(q:decide(ctx({ time = 7 * 60 }), inst("clip"), "auto", 1300), "run", "after resume_delay")
    T.ok(policy.in_time_range(600, 540, 1020))
    T.ok(not policy.in_time_range(1020, 540, 1020))
end)

T.test("on_battery marks the battery poll as needed", function()
    local p = new({ { when = "on_battery", stop = "@heavy" } })
    T.ok(p.needs.battery)
    T.eq(p:decide(ctx({ on_battery = true }), inst("clip", { "heavy" }), "auto", 0), "stop")
end)

T.test("function conditions get ctx and inst; errors count as false", function()
    local p = new({ { when = function(c, i) return c.monitor.workspace == 3 and i.element == "clip" end, pause = "all" } })
    T.eq(p:decide(ctx({ workspace = 3 }), inst("clip"), "auto", 0), "pause")
    T.eq(p:decide(ctx({ workspace = 3 }), inst("matrix"), "auto", 0), "run")
    local q = new({ { when = function() error("boom") end, pause = "all" } })
    T.eq(q:decide(ctx(), inst("clip"), "auto", 0), "run")
end)

T.test("resume_delay keeps elements paused for a while", function()
    local p = new({ { when = "window_focused", pause = "all" } })
    local i = inst("clip")
    T.eq(p:decide(ctx({ active = W }), i, "auto", 1000), "pause")
    local a, wake = p:decide(ctx(), i, "auto", 1100)
    T.eq(a, "pause")
    T.eq(wake, 1400)
    T.eq(p:decide(ctx(), i, "auto", 1399), "pause")
    T.eq(p:decide(ctx(), i, "auto", 1400), "run")
    -- focus comes back during the delay: stays paused without a gap
    T.eq(p:decide(ctx({ active = W }), i, "auto", 2000), "pause")
    T.eq(p:decide(ctx(), i, "auto", 2100), "pause")
    T.eq(p:decide(ctx({ active = W }), i, "auto", 2200), "pause")
    T.eq(p:decide(ctx(), i, "auto", 2600), "pause")
    T.eq(p:decide(ctx(), i, "auto", 2900), "run")
end)

T.test("delay waits before acting", function()
    local p = new({ { when = "windows_present", stop = "all", delay = 5000, resume_delay = 0 } })
    local i = inst("clip")
    local a, wake = p:decide(ctx({ windows = { W } }), i, "auto", 0)
    T.eq(a, "run")
    T.eq(wake, 5000)
    T.eq(p:decide(ctx({ windows = { W } }), i, "auto", 4999), "run")
    T.eq(p:decide(ctx({ windows = { W } }), i, "auto", 5000), "stop")
    T.eq(p:decide(ctx(), i, "auto", 5001), "run")
end)

T.test("manual modes and per-element switches", function()
    local p = new({ { when = "window_focused", stop = "all" } })
    local c = ctx({ active = W })
    T.eq(p:decide(ctx(), inst("clip"), "paused", 0), "pause")
    T.eq(p:decide(c, inst("clip"), "paused", 0), "stop", "rules can still make it stronger")
    T.eq(p:decide(c, inst("clip"), "running", 0), "run")
    T.eq(p:decide(ctx(), inst("clip"), "stopped", 0), "stop")
    local norules = inst("matrix")
    norules.spec.rules = false
    T.eq(p:decide(c, norules, "auto", 0), "run")
    local disabled = inst("bonsai")
    disabled.spec.enabled = false
    T.eq(p:decide(ctx(), disabled, "auto", 0), "stop")
end)
