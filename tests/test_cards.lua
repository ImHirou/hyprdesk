-- SPDX-License-Identifier: GPL-3.0-or-later
-- v0.3: cards (SPEC §9.2), palettes (§9.4), interactive terminal elements (§10).
local T = require("t")
local F = require("fake_hl")
local config = require("hyprdesk.config")
local drivers = require("hyprdesk.drivers")
local layout = require("hyprdesk.layout")
local state = require("hyprdesk.state")
local proc = require("hyprdesk.proc")
local card = require("hyprdesk.card")
local palette = require("hyprdesk.palette")
local reconcile = require("hyprdesk.reconcile")

local function desk()
    return require("hyprdesk")
end

local MON = { name = "eDP-1", w = 1920, h = 1080, scale = 1, reserved = { top = 34, bottom = 0, left = 0, right = 0 } }
local NEON = { foreground = "#ECE2FF", background = "#0E0819", color5 = "#A855F7", color0 = "#1A0F2E" }

---One element normalized like setup() does, as an instance on MON (no engine).
local function make(id, element, o)
    o = o or {}
    local cfg = config.normalize({ elements = { [id] = element }, palette = o.palette })
    T.eq(cfg.errors, {}, "config errors")
    local spec = cfg.elements[id]
    local d = drivers.get(spec.kind)
    local box = layout.resolve(spec.box, MON)
    local inst = { id = id .. "@eDP-1", element = id, monitor = "eDP-1", mon = MON, box = box, spec = spec, driver = d, bin = "/opt/hd/bin", state = "running", pid = o.pid }
    inst.hash = d.restart_key(spec, box)
    inst.namespace = d.namespace and d.namespace(inst) or ("hyprdesk:" .. inst.id)
    return inst, d
end

-- the real /proc probe (tests that install the fake Hyprland replace state.probe)
local real_probe = state.probe

T.test("probe: a process with a closed environ (file capabilities) is known by its pid file", function()
    local self_stat = state.read_file("/proc/self/stat") --[[@as string]]
    local pid = tonumber(self_stat:match("^(%d+)")) --[[@as integer]]
    local st = state.proc_stat(pid) --[[@as hyprdesk.ProcStat]]
    local id = "top@eDP-1"
    local env = state.proc_env
    state.proc_env = function()
        return nil -- like btop (cap_perfmon): /proc/<pid>/environ belongs to root
    end
    local ok, err = pcall(function()
        state.write_file(state.pidfile(id), ("%d %d h1\n"):format(pid, st.starttime))
        local info = real_probe(id, pid)
        T.eq(info and info.hash, "h1", "same pid and start time: ours")
        T.eq(state.read_pid(id), pid)
        state.write_file(state.pidfile(id), ("%d %d h1\n"):format(pid, st.starttime + 1))
        T.eq(real_probe(id, pid), nil, "another start time: a reused pid")
        state.write_file(state.pidfile(id), pid .. "\n")
        T.eq(real_probe(id, pid), nil, "a v0.2 pid file has no start time")
    end)
    state.proc_env = env
    assert(ok, err)
    state.write_file(state.pidfile(id), ("%d %d h1\n"):format(pid, st.starttime))
    T.eq(real_probe(id, pid), nil, "a readable environ without the mark is not ours")
end)

-- card module ----------------------------------------------------------------------------------

T.test("card: palette names resolve; without the palette the card is pending", function()
    local spec = card.validate({ radius = 16, shadow = 24 })
    local r = card.resolve(spec --[[@as hyprdesk.CardSpec]], NEON, "media", false)
    T.eq(r, {
        radius = 16, padding = 0, border = 1, border_color = "#A855F7FF", shadow = 24, shadow_color = "#00000080",
        fill = "#0E081959", alpha = 0.35,
    })
    local k = card.resolve(spec --[[@as hyprdesk.CardSpec]], NEON, "kitty", false)
    T.eq(k.padding, 8, "text keeps away from the border")
    local p = card.resolve(spec --[[@as hyprdesk.CardSpec]], nil, "media", false)
    T.ok(p.pending, "palette colors not known yet")
    T.eq(p.radius, 16, "geometry is known all the same")
    local lit = card.resolve(card.validate({ border = { 2, "#FF0000" }, fill = "#000000" }) --[[@as hyprdesk.CardSpec]], nil, "media", false)
    T.ok(not lit.pending, "literal colors need no palette")
    T.eq(lit.fill, "#00000059")
    -- glass gives the fill its defaults
    local g = card.resolve(card.validate(true) --[[@as hyprdesk.CardSpec]], NEON, "media", { tint = "#112233", alpha = 0.5 })
    T.eq({ g.fill, g.alpha }, { "#11223380", 0.5 })
    -- a palette without the name: accent → color5, others → foreground, background → black
    T.eq(palette.color("accent", { foreground = "#FFFFFF" }), "#FFFFFF")
    T.eq(palette.color("background", {}), "#000000")
end)

T.test("card: margin for the shadow stays on the monitor; inset for the content", function()
    local r = { radius = 12, padding = 8, border = 1, shadow = 24, alpha = 0.35 } ---@type hyprdesk.Card
    T.eq(card.margin(r, { x = 100, y = 10, w = 300, h = 200 }, MON), { 10, 24, 24, 24 })
    T.eq(card.margin(r, { x = 0, y = 0, w = 1920, h = 1080 }, MON), { 0, 0, 0, 0 })
    T.eq(card.margin({ radius = 0, padding = 0, border = 0, shadow = 0, alpha = 1 }, { x = 5, y = 5, w = 5, h = 5 }, MON), { 0, 0, 0, 0 })
    T.eq(card.inset({ x = 100, y = 100, w = 300, h = 200 }, r), { x = 109, y = 109, w = 282, h = 182 })
end)

-- drivers ------------------------------------------------------------------------------------------

T.test("video with a card: hyprdesk-media --card with the resolved colors, no --opaque", function()
    local inst, d = make("clip", desk().video({ src = "/v.mp4", box = { x = 192, y = 108, w = 768, h = 864 },
        card = { radius = 16, shadow = { 24, "#00000080" } } }))
    inst.card = card.resolve(inst.spec.card, NEON, "media", inst.spec.glass)
    inst.card_margin = card.margin(inst.card, inst.box, MON)
    local cmd = d.spawn(inst)
    T.contains(cmd, " --box 192,108,768,864 --fit cover --hwdec vaapi --ipc " .. state.sockfile("clip@eDP-1")
        .. " --card --radius 16 --padding 0 --border '1:#A855F7FF' --shadow '24:#00000080' --margin 24,24,24,24"
        .. " --fill '#0E081959' -- /v.mp4")
    T.not_contains(cmd, "--opaque")
end)

T.test("card driver: hyprdesk-card for the card of a kitty element; hide/show by signal", function()
    local d = require("hyprdesk.drivers.card")
    local r = card.resolve(card.validate({ shadow = 16 }) --[[@as hyprdesk.CardSpec]], NEON, "kitty", false)
    local box = { x = 100, y = 100, w = 400, h = 300 }
    local spec = { kind = "card", layer = "bottom" }
    local inst = {
        id = "m:card@eDP-1", element = "m:card", monitor = "eDP-1", mon = MON, box = box, spec = spec, driver = d,
        bin = "/opt/hd/bin", state = "running", pid = 77, card = r, card_margin = card.margin(r, box, MON),
    }
    inst.hash = d.restart_key(spec, box)
    inst.namespace = "hyprdesk:m:card@eDP-1"
    T.eq(d.spawn(inst), "setsid -f /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " m:card@eDP-1 --"
        .. " /opt/hd/bin/hyprdesk-card --output eDP-1 --layer bottom --namespace hyprdesk:m:card@eDP-1"
        .. " --box 100,100,400,300 --radius 12 --border '1:#A855F7FF' --shadow '16:#00000080' --margin 16,16,16,16"
        .. " --fill '#0E081959'")
    T.eq(d.hide(inst), "kill -s RTMIN 77")
    T.eq(d.show(inst), "kill -s RTMIN+1 77")
    T.eq(d.pause, nil, "a card is still: nothing to pause")
    T.ok(d.static)
end)

T.test("interactive term: on-demand focus, in the restart key; v0.2 keys stay the same", function()
    local inst, d = make("top", desk().term({ cmd = { "btop" }, box = { x = 0, y = 0, w = 400, h = 300 }, interactive = true }))
    T.contains(d.spawn(inst), " --focus-policy=on-demand ")
    local plain = make("top", desk().term({ cmd = { "btop" }, box = { x = 0, y = 0, w = 400, h = 300 } }))
    T.contains(d.spawn(plain), " --focus-policy=not-allowed ")
    T.ok(inst.hash ~= plain.hash)
    -- the key of a plain v0.2 panel (fields of v0.2 only)
    local s = plain.spec
    T.eq(plain.hash, proc.hash(proc.canon({
        kind = "term", cmd = { "btop" }, once = false, cwd = s.cwd, env = s.env, profile = s.profile.id, layer = "bottom",
    })))
    local cfg = config.normalize({ elements = { a = desk().ascii({ src = "/a.png", box = { x = 0, y = 0, w = 9, h = 9 }, interactive = true }) } })
    T.contains(table.concat(cfg.warnings, "\n"), "a: interactive works for term")
    T.eq(cfg.elements.a.interactive, false)
end)

T.test("palette on panels: set-colors from the runtime file first, then glass, then color0", function()
    local inst, d = make("m", desk().term({ cmd = { "cmatrix" }, box = { x = 0, y = 0, w = 100, h = 100 }, glass = true }),
        { pid = 42, palette = { accent = "#A855F7" } })
    T.eq(inst.spec.recolor, "table")
    local sock = "unix:" .. state.path("kitty-" .. inst.spec.profile.id .. ".sock")
    local file = palette.file()
    local r = d.ready(inst) --[[@as string]]
    T.eq(r:sub(1, #("( { test ! -f " .. file)), "( { test ! -f " .. file)
    T.contains(r, "|| kitten @ --to " .. sock .. " set-colors --match pid:42 " .. file .. "; }; kitten @")
    T.contains(r, "set-background-opacity --match pid:42 0.25; c0=$(")
    local k = make("m", desk().term({ cmd = { "cmatrix" }, box = { x = 0, y = 0, w = 100, h = 100 } }), { pid = 42 })
    T.eq(k.spec.recolor, nil, "palette \"kitty\": the theme stays")
    T.not_contains(k.driver.ready(k), "test ! -f")
    -- with a card the card is the underlay: the panel stays clear even with glass
    local c = make("m", desk().term({ cmd = { "cmatrix" }, box = { x = 0, y = 0, w = 100, h = 100 }, glass = true, card = true }), { pid = 42 })
    T.not_contains(c.driver.ready(c), "set-background-opacity")
    T.contains(c.driver.ready(c), "$c0@0\"")
end)

-- engine -------------------------------------------------------------------------------------------

local function start(o, fake)
    fake = fake or F.install()
    desk().setup(o)
    fake.emit("hyprland.start")
    fake.settle(1500)
    return fake
end

local function st(id)
    for _, i in ipairs(desk().status().instances) do
        if i.id == id or i.id == id .. "@eDP-1" then
            return i
        end
    end
end

---Write the runtime palette as bin/hyprdesk-palette would, then call back.
local function deliver_palette(fake, id, colors)
    state.write_file(palette.file(), id .. "\n" .. palette.render(colors))
    desk().palette("loaded")
    fake.settle(1500)
end

local KITTY_ID = "# hyprdesk palette: kitty user"

local function card_scene(extra)
    local d = desk()
    local o = {
        elements = {
            matrix = d.term({ cmd = d.preset.cmatrix(), box = { x = 100, y = 100, w = 400, h = 300 }, card = { shadow = 16 } }),
            clip = d.video({ src = "/v.mp4", box = { x = 600, y = 100, w = 384, h = 216 }, card = { radius = 16 } }),
            plain = d.term({ cmd = { "cbonsai" }, box = { x = 1000, y = 500, w = 300, h = 200 } }),
        },
        rules = { { when = "window_focused", pause = "all" } },
        bin = "/b",
    }
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    return o
end

T.test("engine: kitty palette — cards wait for its colors, then the card goes under the panel", function()
    local fake = start(card_scene())
    T.contains(fake.all_execs(), "/b/hyprdesk-palette kitty user '" .. KITTY_ID .. "' &")
    T.eq(st("matrix").state, "running", "the panel does not wait")
    T.eq(st("plain").state, "running")
    T.eq(st("matrix:card").state, "deferred", "the card waits for the palette")
    T.eq(st("clip").state, "deferred", "a video with a card waits too")
    deliver_palette(fake, KITTY_ID, NEON)
    T.eq(st("matrix:card").state, "running")
    T.eq(st("clip").state, "running")
    -- the panel sits inside the card's border and padding; the card has the whole box
    T.eq(st("matrix").box, { x = 109, y = 109, w = 382, h = 282 })
    T.eq(st("matrix:card").box, { x = 100, y = 100, w = 400, h = 300 })
    T.eq(desk().cli("box", "clip"), "382x214", "prepare sizes the video for the content inside the border")
    T.eq(desk().cli("box", "matrix"), "382x282")
    local l = fake.layer_of("hyprdesk:matrix:card@eDP-1")
    T.eq({ l.x, l.y, l.w, l.h }, { 100, 100, 400, 300 })
    T.contains(fake.all_execs(), "hyprdesk-card --output eDP-1 --layer bottom --namespace hyprdesk:matrix:card@eDP-1")
    T.contains(fake.all_execs(), "--card --radius 16 --padding 0 --border '1:#A855F7FF' --fill '#0E081959' -- /v.mp4")
    -- below its element (Hyprland: higher order, lower in the layer)
    local by = {}
    for _, r in ipairs(fake.layer_rules) do
        by[r.match.namespace] = r
    end
    T.eq(by["hyprdesk:matrix:card@eDP-1"], { match = { namespace = "hyprdesk:matrix:card@eDP-1" }, animation = "fade", order = 1 })
    T.eq(by["hyprdesk:matrix@eDP-1"], { match = { namespace = "hyprdesk:matrix@eDP-1" }, animation = "fade" })
end)

T.test("engine: the card follows its element — pause, hide, stop; targets skip cards", function()
    local fake = F.install()
    state.write_file(palette.file(), KITTY_ID .. "\n" .. palette.render(NEON)) -- known from an earlier setup
    start(card_scene({ scenes = { day = { "matrix", "clip", "plain" }, night = { "plain" } }, default_scene = "day" }), fake)
    T.eq(st("matrix:card").state, "running", "palette file of this source already there: no wait")
    T.eq(desk().cli("pause", "all"), "paused: 3 element(s)", "cards are not elements of their own")
    fake.advance(60)
    T.eq(st("matrix").state, "paused")
    T.eq(st("matrix:card").state, "running", "a card has nothing to pause")
    desk().resume("all")
    fake.advance(60)
    desk().scene("night")
    fake.settle(500)
    T.eq(st("matrix").state, "hidden")
    T.eq(st("matrix:card").state, "hidden")
    T.eq(fake.layer_of("hyprdesk:matrix:card@eDP-1"), nil)
    desk().scene("day")
    fake.settle(500)
    T.eq(st("matrix:card").state, "running")
    T.ok(fake.layer_of("hyprdesk:matrix:card@eDP-1"))
    desk().stop("matrix")
    fake.settle(1500)
    T.eq(st("matrix").state, "stopped")
    T.eq(st("matrix:card").state, "stopped")
    desk().start("matrix")
    fake.settle(1500)
    T.eq(st("matrix").state, "running")
    T.eq(st("matrix:card").state, "running")
end)

T.test("engine: reload adopts the card; removing the card stops it", function()
    local fake = F.install()
    state.write_file(palette.file(), KITTY_ID .. "\n" .. palette.render(NEON))
    start(card_scene(), fake)
    local pids = { m = st("matrix").pid, c = st("matrix:card").pid, v = st("clip").pid }
    desk().setup(card_scene())
    fake.settle(1500)
    T.eq({ st("matrix").pid, st("matrix:card").pid, st("clip").pid }, { pids.m, pids.c, pids.v }, "same pids after a reload")
    local o = card_scene()
    o.elements.matrix = desk().term({ cmd = desk().preset.cmatrix(), box = { x = 100, y = 100, w = 400, h = 300 } })
    desk().setup(o)
    fake.settle(1500)
    T.eq(st("matrix:card"), nil)
    T.eq(fake.layer_of("hyprdesk:matrix:card@eDP-1"), nil, "the card is gone")
    T.eq(fake.procs[pids.c], nil)
    T.eq(st("matrix").pid, pids.m, "the panel only moved")
    T.eq(st("matrix").box, { x = 100, y = 100, w = 400, h = 300 })
end)

T.test("engine: new palette colors redraw the cards and recolor the panels", function()
    local fake = F.install()
    local WID = reconcile.palette_id({ source = "wallust", file = "/w.conf", apply = true }, "user")
    state.write_file(palette.file(), WID .. "\n" .. palette.render(NEON))
    start(card_scene({ palette = { wallust = "/w.conf" } }), fake)
    local pids = { m = st("matrix").pid, c = st("matrix:card").pid, v = st("clip").pid }
    T.contains(fake.all_execs(), "/b/hyprdesk-palette file /w.conf '" .. WID .. "' &")
    -- wallust is looked at every 10 s, in sh
    local before = #fake.execs
    fake.advance(10000)
    T.contains(table.concat(fake.execs, "\n", before + 1), "{ test ! -r /w.conf || test " .. palette.file() .. " -nt /w.conf || ")
    before = #fake.execs
    deliver_palette(fake, WID, { foreground = "#F6DED7", background = "#221F23", color5 = "#9B4A74", color0 = "#49454A" })
    local out = table.concat(fake.execs, "\n", before + 1)
    T.contains(out, "set-colors --match pid:" .. pids.m .. " " .. palette.file(), "the panel takes the new colors")
    T.eq(st("matrix").pid, pids.m, "the panel is not restarted")
    T.ok(st("matrix:card").pid ~= pids.c, "the card is drawn again")
    T.ok(st("clip").pid ~= pids.v, "so is the video's card")
    T.contains(out, "--border '1:#9B4A74FF'")
    -- the same colors once more: nothing happens
    before = #fake.execs
    deliver_palette(fake, WID, { foreground = "#F6DED7", background = "#221F23", color5 = "#9B4A74", color0 = "#49454A" })
    T.eq(#fake.execs, before)
end)

T.test("engine: a table palette is written once, before the panels need it", function()
    local fake = start(card_scene({ palette = NEON }))
    local first = fake.execs[1]
    T.contains(first, "printf '%s' '# hyprdesk palette: table\nforeground #ECE2FF\nbackground #0E0819\ncolor0 #1A0F2E\ncolor5 #A855F7\n' > " .. palette.file())
    T.not_contains(fake.all_execs(), "hyprdesk-palette", "no helper for a table")
    T.eq(st("matrix:card").state, "running", "colors known at once")
    T.contains(desk().cli("palette"), "palette: table, 4 colors")
end)

T.test("engine: an interactive panel gives the keyboard back when the pointer leaves it", function()
    local d = desk()
    local fake = start({
        elements = {
            top = d.term({ cmd = { "btop" }, box = { x = 100, y = 100, w = 400, h = 300 }, interactive = true }),
            other = d.term({ cmd = { "cbonsai" }, box = { x = 600, y = 100, w = 300, h = 200 } }),
        },
        bin = "/b",
    })
    local pid = st("top").pid
    local function moves(x, y, ms)
        fake.cursor = { x = x, y = y }
        local before = #fake.execs
        fake.advance(ms)
        return table.concat(fake.execs, "\n", before + 1)
    end
    T.eq(moves(10, 10, 600), "", "pointer elsewhere: nothing")
    T.eq(moves(200, 200, 100), "", "passing over the panel (one poll)")
    T.eq(moves(10, 10, 300), "", "…is not a visit")
    T.eq(moves(200, 200, 600), "", "resting on the panel: nothing yet")
    local out = moves(700, 150, 300)
    T.contains(out, "resize-os-window --match pid:" .. pid .. " --action=os-panel --incremental focus-policy=not-allowed && ")
    T.contains(out, "focus-policy=on-demand ) &")
    T.eq(moves(800, 150, 1000), "", "once")
    desk().pause("top")
    fake.advance(60)
    T.eq(moves(200, 200, 600), "")
    T.contains(moves(10, 10, 300), "focus-policy=not-allowed", "a paused panel can hold the keyboard too")
end)

T.test("engine: no pointer watching without an interactive panel", function()
    local fake = start(card_scene())
    local n = #fake.timers
    fake.cursor = { x = 200, y = 200 }
    local before = #fake.execs
    fake.advance(2000)
    T.eq(#fake.execs, before)
    T.ok(#fake.timers == n)
end)
