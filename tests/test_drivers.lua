-- SPDX-License-Identifier: GPL-3.0-or-later
-- Reference command lines of the drivers (SPEC §6.7: drivers are pure functions).
local T = require("t")
local desk = require("hyprdesk")
local config = require("hyprdesk.config")
local drivers = require("hyprdesk.drivers")
local layout = require("hyprdesk.layout")
local state = require("hyprdesk.state")
local media = require("hyprdesk.drivers.media")

local MON = { name = "eDP-1", w = 1920, h = 1080, scale = 1, reserved = { top = 34, bottom = 0, left = 0, right = 0 } }

---Normalize one element the way setup() does and make an instance of it.
local function make(id, element, opts)
    local o = opts or {}
    local cfg
    if id == "wallpaper" then
        cfg = config.normalize({ wallpaper = element })
    else
        cfg = config.normalize({ elements = { [id] = element }, kitty = o.kitty })
    end
    T.eq(cfg.errors, {}, "config errors")
    local spec = cfg.elements[id]
    local d = drivers.get(spec.kind)
    local box = layout.resolve(id == "wallpaper" and layout.region("full") or spec.box, MON)
    local inst = { id = id .. "@eDP-1", element = id, monitor = "eDP-1", mon = MON, box = box, spec = spec, driver = d, bin = "/opt/hd/bin", state = "running", pid = o.pid }
    inst.hash = d.restart_key(spec, box)
    inst.namespace = d.namespace and d.namespace(inst) or ("hyprdesk:" .. inst.id)
    return inst, d
end

local function rt(name)
    return state.path(name)
end

T.test("term: kitten panel line with exact geometry", function()
    local inst, d = make("matrix", desk.term({
        cmd = desk.preset.cmatrix({ color = "magenta", speed = 6 }),
        box = { x = "55%", y = "10%", w = "35%", h = "35%" },
    }))
    local p = inst.spec.profile
    T.eq(#p.id, 6)
    local want = "kitten panel --edge=center --layer=bottom --output-name=eDP-1"
        .. " --margin-top=108 --margin-left=1056 --margin-right=192 --margin-bottom=594"
        .. " --app-id=hyprdesk:matrix@eDP-1 --focus-policy=not-allowed --single-instance"
        .. " --instance-group=hyprdesk-" .. p.id
        .. " --listen-on=unix:" .. rt("kitty-" .. p.id .. ".sock") .. " --detach"
        .. " --detached-log=" .. rt("kitty-" .. p.id .. ".log")
        .. " -o allow_remote_control=socket-only -o background_opacity=0 -o clear_all_mouse_actions=yes"
        .. " -o confirm_os_window_close=0 -o cursor_blink_interval=0 -o cursor_trail=0"
        .. " -o default_pointer_shape=arrow -o dynamic_background_opacity=yes -o scrollback_lines=0 -o window_padding_width=0"
        .. " /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " matrix@eDP-1 --"
        .. " cmatrix -b -u 6 -C magenta"
    T.eq(d.spawn(inst), want)
end)

T.test("term: string cmd goes to sh -c; env, cwd, once", function()
    local inst, d = make("hello", desk.term({
        cmd = "figlet 'hi there' | lolcat", box = { x = 0, y = 0, w = 100, h = 100 },
        env = { B = "2", A = "1 2" }, cwd = "/tmp", once = true,
    }))
    T.contains(d.spawn(inst), " /opt/hd/bin/hyprdesk-run --hash " .. inst.hash
        .. " --once --cwd /tmp hello@eDP-1 -- env 'A=1 2' B=2 sh -c 'figlet '\\''hi there'\\'' | lolcat'")
end)

T.test("term: pause, resume, hide, show, move, stop", function()
    local inst, d = make("bonsai", desk.term({ cmd = desk.preset.cbonsai(), box = desk.region.right({ padding = "10%" }) }), { pid = 4242 })
    local sock = rt("kitty-" .. inst.spec.profile.id .. ".sock")
    T.eq(d.pause(inst), "kill -STOP -- -4242")
    T.eq(d.resume(inst), "kill -CONT -- -4242")
    T.eq(d.hide(inst), "kill -STOP -- -4242\nkitten @ --to unix:" .. sock .. " resize-os-window --match pid:4242 --action=hide")
    T.eq(d.show(inst), "kitten @ --to unix:" .. sock .. " resize-os-window --match pid:4242 --action=show")
    T.eq(d.move(inst), "kitten @ --to unix:" .. sock .. " resize-os-window --match pid:4242 --action=os-panel --incremental"
        .. " margin-top=108 margin-left=1152 margin-right=192 margin-bottom=108")
    T.eq(d.stop(inst), "kill -TERM -- -4242; kill -CONT -- -4242")
    T.eq(d.ready(inst), "( c0=$(kitten @ --to unix:" .. sock .. " get-colors --match pid:4242 | awk '$1 == \"color0\" {print $2}')"
        .. " && [ -n \"$c0\" ] && kitten @ --to unix:" .. sock .. " set-colors --match pid:4242"
        .. " \"transparent_background_colors=$c0@0\" ) &")
    inst.spec.transparent_black = false
    T.eq(d.ready(inst), nil)
end)

T.test("term: presets", function()
    T.eq(desk.preset.cbonsai(), { "cbonsai", "--live", "--infinite", "--time=0.08", "--wait=8" })
    T.eq(desk.preset.cbonsai({ wait = 3, life = 40, message = "hi" }),
        { "cbonsai", "--live", "--infinite", "--time=0.08", "--wait=3", "--life=40", "--message=hi" })
    T.eq(desk.preset.cmatrix(), { "cmatrix", "-b", "-u", "6" })
    T.eq(desk.preset.cmatrix({ rainbow = true, bold = false, speed = 3 }), { "cmatrix", "-u", "3", "-r" })
    local ff = desk.preset.fastfetch()
    T.eq(ff[1], "fastfetch")
    T.ok(ff.once)
    T.eq(desk.preset.cava({ config = "/x" }), { "cava", "-p", "/x" })
end)

T.test("term: different fonts make different kitty profiles", function()
    local a = make("a", desk.term({ cmd = { "x" }, box = { x = 0, y = 0, w = 10, h = 10 } }))
    local b = make("b", desk.term({ cmd = { "y" }, box = { x = 0, y = 0, w = 10, h = 10 } }))
    local c = make("c", desk.term({ cmd = { "x" }, box = { x = 0, y = 0, w = 10, h = 10 }, font_size = 8 }))
    T.eq(a.spec.profile.id, b.spec.profile.id)
    T.ok(a.spec.profile.id ~= c.spec.profile.id)
    T.contains(table.concat(c.spec.profile.overrides, " "), "font_size=8")
end)

T.test("term: restart key ignores geometry, tags and rules", function()
    local a = make("a", desk.term({ cmd = { "x" }, box = { x = 0, y = 0, w = 10, h = 10 }, tags = { "t" } }))
    local b = make("a", desk.term({ cmd = { "x" }, box = { x = 5, y = 5, w = 20, h = 20 }, rules = false }))
    local c = make("a", desk.term({ cmd = { "x", "-v" }, box = { x = 0, y = 0, w = 10, h = 10 } }))
    T.eq(a.hash, b.hash)
    T.ok(a.hash ~= c.hash)
end)

T.test("term: validation messages", function()
    local cfg = config.normalize({ elements = {
        a = desk.term({ box = { x = 0, y = 0, w = 1, h = 1 } }),
        b = desk.term({ cmd = "x" }),
        c = desk.term({ cmd = {}, box = { x = 0, y = 0, w = 1, h = 1 } }),
        d = desk.term({ cmd = "x", box = { x = 0, y = 0, w = 1, h = 1 }, env = { ["1x"] = "a" } }),
        e = desk.term({ cmd = "x", box = { x = 0, y = 0, w = 1, h = 1 }, layer = "top" }),
    } })
    table.sort(cfg.errors)
    T.eq(#cfg.errors, 5)
    T.contains(cfg.errors[1], "element a: cmd is required")
    T.contains(cfg.errors[2], "element b: box is required")
    T.contains(cfg.errors[3], "element c: cmd is an empty array")
    T.contains(cfg.errors[4], "element d: env: bad variable name")
    T.contains(cfg.errors[5], "element e: layer must be one of bottom, background")
end)

T.test("ascii: characters by default", function()
    local inst, d = make("a", desk.ascii({ src = "/p.png", box = { x = 0, y = 0, w = 10, h = 10 } }))
    T.contains(d.spawn(inst), "/opt/hd/bin/hyprdesk-ascii --colors full --fit contain --symbols ascii --tool chafa -- /p.png")
end)

T.test("ascii: hyprdesk-ascii with options", function()
    local inst, d = make("logo", desk.ascii({
        src = "/pics/arch.png", box = { x = "77%", y = "50%", w = "13%", h = "40%" }, symbols = "braille", colors = "palette",
    }))
    T.ok(inst.spec.static, "a still picture is static")
    T.contains(d.spawn(inst), " /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " logo@eDP-1 --"
        .. " /opt/hd/bin/hyprdesk-ascii --colors palette --fit contain --symbols braille --tool chafa -- /pics/arch.png")
    local gif = make("anim", desk.ascii({ src = "/x/cat.GIF", box = { x = 0, y = 0, w = 10, h = 10 }, fps = 12 }))
    T.ok(not gif.spec.static, "a GIF animates")
    T.eq(gif.spec.media, "anim")
end)

T.test("ascii: a link is a video drawn as characters", function()
    local url = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"
    local inst, d = make("bunny", desk.ascii({ src = url, box = { x = 0, y = 0, w = 800, h = 600 }, fps = 12 }))
    T.eq(inst.spec.media, "video")
    T.ok(not inst.spec.static, "a link animates")
    T.contains(d.spawn(inst), "/opt/hd/bin/hyprdesk-ascii --colors full --fit contain --symbols ascii --fps 12 --tool chafa -- '" .. url .. "'")
    local cfg = config.normalize({ elements = { x = desk.ascii({ src = "ftp://h/a.mp4", box = { x = 0, y = 0, w = 1, h = 1 } }) } })
    T.contains(cfg.errors[1], "only http(s) links")
end)

T.test("ascii: tool function gets placeholders for the panel size", function()
    local inst, d = make("j", desk.ascii({
        src = "/p.jpg", box = { x = 0, y = 0, w = 10, h = 10 },
        tool = function(src, cols, rows) return "jp2a --width=" .. cols .. " --height=" .. rows .. " " .. src end,
    }))
    T.contains(d.spawn(inst), "--command 'jp2a --width=${COLUMNS} --height=${LINES} /p.jpg'")
end)

T.test("image: icat with the box in pixels; geometry is in the restart key", function()
    local inst, d = make("pic", desk.image({ src = "/p/a b.png", box = desk.region.center({ w = 400, h = 300 }), fit = "contain" }))
    T.ok(inst.spec.static)
    T.contains(d.spawn(inst), "/opt/hd/bin/hyprdesk-ascii --icat --fit contain --px 400x300 -- '/p/a b.png'")
    T.eq(d.pause(inst), nil)
    T.ok(d.move == nil, "re-scaling needs a restart")
end)

T.test("video: mpvpaper with margins in ratios and IPC pause", function()
    local inst, d = make("clip", desk.video({
        src = "/v/clip.mp4", host = "mpvpaper", box = desk.region.left({ padding = { "10%", 0, "10%", "10%" } }),
    }), { pid = 77 })
    T.eq(inst.namespace, "mpvpaper")
    T.ok(inst.spec.shared_namespace)
    local sock = state.sockfile("clip@eDP-1")
    local opts = "profile=fast input-ipc-server=" .. sock .. " hwdec=vaapi msg-level=all=warn input-terminal=no osc=no osd-level=0"
        .. " no-audio loop-file=inf panscan=1.0"
        .. " video-margin-ratio-left=0.100000 video-margin-ratio-right=0.500000"
        .. " video-margin-ratio-top=0.100000 video-margin-ratio-bottom=0.100000"
    T.eq(d.spawn(inst), "setsid -f /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " clip@eDP-1 --"
        .. " mpvpaper --layer bottom --mpv-options '" .. opts .. "' eDP-1 /v/clip.mp4")
    local sync = "/opt/hd/bin/hyprdesk-ipc " .. sock .. " sync-pause " .. state.path("clip@eDP-1.pause") .. " &"
    T.eq(d.pause(inst), sync)
    T.eq(d.resume(inst), sync, "the same command: the wanted state is in the file")
    T.ok(inst.spec.pause_file)
    T.eq(d.stop(inst), "kill -TERM -- -77; kill -CONT -- -77")
    T.eq(d.hide(inst), nil, "hide falls back to stop")
end)

T.test("video: mpvpaper with sound, fill, raw mpv options; spaces are refused", function()
    local inst, d = make("v", desk.video({
        src = "/v.mkv", host = "mpvpaper", box = { x = 0, y = 0, w = 10, h = 10 }, fit = "fill", sound = true, volume = 30,
        mpv = { ["video-sync"] = "display-resample", deband = false },
    }))
    local s = d.spawn(inst)
    T.contains(s, " volume=30 loop-file=inf keepaspect=no ")
    T.contains(s, " no-deband video-sync=display-resample'")
    T.not_contains(s, "no-audio")
    local cfg = config.normalize({ elements = { x = desk.video({ src = "/v", host = "mpvpaper", box = { x = 0, y = 0, w = 1, h = 1 }, mpv = { title = "a b" } }) } })
    T.contains(cfg.errors[1], "values with spaces")
    cfg = config.normalize({ elements = { x = desk.video({ src = "https://youtu.be/x", host = "mpvpaper", box = { x = 0, y = 0, w = 1, h = 1 } }) } })
    T.contains(cfg.errors[1], "links need host = \"media\"")
end)

T.test("video through hyprdesk-media: exact box, signals to the PID only, hide/show", function()
    local inst, d = make("clip", desk.video({
        src = "/v/clip.mp4", host = "media", box = desk.region.left({ padding = { "10%", 0, "10%", "10%" } }),
    }), { pid = 77 })
    T.eq(inst.namespace, "hyprdesk:clip@eDP-1")
    T.ok(not inst.spec.shared_namespace and not inst.spec.pause_file)
    T.eq(d.spawn(inst), "setsid -f /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " clip@eDP-1 --"
        .. " /opt/hd/bin/hyprdesk-media --output eDP-1 --layer bottom --namespace hyprdesk:clip@eDP-1"
        .. " --box 192,108,768,864 --fit cover --hwdec vaapi --ipc " .. state.sockfile("clip@eDP-1")
        .. " --opaque -- /v/clip.mp4")
    T.eq(d.pause(inst), "kill -s USR1 77")
    T.eq(d.resume(inst), "kill -s USR2 77")
    T.eq(d.hide(inst), "kill -s RTMIN 77")
    T.eq(d.show(inst), "kill -s RTMIN+1 77")
    T.eq(d.stop(inst), "kill -TERM -- -77; kill -CONT -- -77")
end)

T.test("video through hyprdesk-media: link, sound, clicks, raw options with spaces", function()
    local inst, d = make("yt", desk.video({
        src = "https://youtu.be/x", host = "media", box = { x = 0, y = 0, w = 640, h = 360 }, fit = "contain",
        sound = true, volume = 30, loop = false, speed = 1.5, fps = 24, interactive = true,
        mpv = { title = "a b", deband = false },
    }))
    local s = d.spawn(inst)
    T.not_contains(s, "--opaque", "contain leaves transparent margins")
    T.contains(s, " --sound --volume 30 --no-loop --speed 1.5 --fps 24"
        .. " --ytdl-format 'bv[vcodec!^=av01]+ba/b[vcodec!^=av01]' --ytdl-sort res:360,fps:30,+vcodec:avc")
    T.contains(s, " --interactive --on-click '/opt/hd/bin/hyprdesk toggle yt'")
    T.contains(s, " --mpv deband=no --mpv 'title=a b' -- https://youtu.be/x")
    local quiet = make("q", desk.video({ src = "https://youtu.be/x", host = "media", box = { x = 0, y = 0, w = 700, h = 400 } }))
    T.contains(d.spawn(quiet), "--ytdl-format 'bv[vcodec!^=av01]/b[vcodec!^=av01]' --ytdl-sort res:480,fps:30,+vcodec:avc")
    T.eq(media.ytdl_sort(1080), "res:1080,fps:30,+vcodec:avc")
    T.eq(media.ytdl_sort(1600), "res:1080,fps:30,+vcodec:avc", "at most 1080p")
    local own = make("o", desk.video({ src = "https://youtu.be/x", host = "media", ytdl_format = "best", box = { x = 0, y = 0, w = 1, h = 1 } }))
    T.contains(d.spawn(own), "--ytdl-format best -- ")
    T.not_contains(d.spawn(own), "--ytdl-sort")
    local cfg = config.normalize({ elements = { x = desk.video({ src = "/v", host = "mpvpaper", box = { x = 0, y = 0, w = 1, h = 1 }, interactive = true }) } })
    T.contains(cfg.errors[1], "interactive needs host = \"media\"")
    cfg = config.normalize({ elements = { x = desk.video({ src = "/v", host = "vlc", box = { x = 0, y = 0, w = 1, h = 1 } }) } })
    T.contains(cfg.errors[1], "host must be one of mpvpaper, media")
end)

T.test("default host is hyprdesk-media; host = \"mpvpaper\" keeps the v0.1 key", function()
    local v = make("c", desk.video({ src = "/v.mp4", box = { x = 0, y = 0, w = 10, h = 10 } }))
    T.eq(v.spec.host, "media")
    T.eq(v.namespace, "hyprdesk:c@eDP-1")
    local w, wd = make("wallpaper", desk.wallpaper({ src = "/w.mp4" }))
    T.eq(w.spec.host, "media")
    T.contains(wd.spawn(w), "/opt/hd/bin/hyprdesk-media --output eDP-1 --layer background")
    local old, od = make("wallpaper", desk.wallpaper({ src = "/w.mp4", host = "mpvpaper" }))
    T.ok(old.hash ~= w.hash, "moving to hyprdesk-media restarts the wallpaper once")
    local key = od.restart_key(old.spec, old.box)
    old.spec.host = nil
    T.eq(od.restart_key(old.spec, old.box), key, "the v0.1 key had no host field")
end)

T.test("wallpaper: picture through awww, video through mpvpaper", function()
    local inst, d = make("wallpaper", desk.wallpaper({ src = "/w/night.png" }), { pid = 9 })
    T.eq(inst.namespace, "awww-daemon.hyprdesk-eDP-1")
    T.ok(inst.spec.static)
    local s = d.spawn(inst)
    T.contains(s, "setsid -f /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " wallpaper@eDP-1 -- awww-daemon"
        .. " --namespace .hyprdesk-eDP-1 --layer background --no-cache --quiet\n")
    T.contains(s, "until awww img --namespace .hyprdesk-eDP-1 --outputs eDP-1 --resize crop --transition-type fade /w/night.png")
    T.eq(d.pause(inst), nil)
    local v, vd = make("wallpaper", desk.wallpaper({ src = "/w/furina.mp4", host = "mpvpaper" }))
    T.eq(v.namespace, "mpvpaper")
    T.ok(v.spec.shared_namespace)
    local vs = vd.spawn(v)
    T.contains(vs, "mpvpaper --layer background --mpv-options")
    T.not_contains(vs, "video-margin-ratio")
    T.eq(vd.hide(v), nil, "mpvpaper: hide by stopping")
    local m = make("wallpaper", desk.wallpaper({ src = "/w/furina.mp4", host = "media" }), { pid = 5 })
    T.eq(m.namespace, "hyprdesk:wallpaper@eDP-1")
    T.contains(vd.spawn(m), " --layer background --namespace hyprdesk:wallpaper@eDP-1 --box 0,0,1920,1080 --fit cover")
    T.contains(vd.spawn(m), " --opaque -- /w/furina.mp4")
    T.eq(vd.hide(m), "kill -s RTMIN 5")
    T.eq(vd.pause(m), "kill -s USR1 5")
    T.eq(d.hide(inst), nil, "awww: hide by stopping")
end)

T.test("image through hyprdesk-media: exact box, no --opaque; a GIF is not static", function()
    local inst, d = make("pic", desk.image({ src = "/p/a.png", host = "media", box = { x = 10, y = 20, w = 300, h = 200 } }), { pid = 8 })
    T.ok(inst.spec.static)
    T.eq(inst.namespace, "hyprdesk:pic@eDP-1")
    T.eq(d.spawn(inst), "setsid -f /opt/hd/bin/hyprdesk-run --hash " .. inst.hash .. " pic@eDP-1 --"
        .. " /opt/hd/bin/hyprdesk-media --output eDP-1 --layer bottom --namespace hyprdesk:pic@eDP-1"
        .. " --box 10,20,300,200 --fit cover --hwdec no --ipc " .. state.sockfile("pic@eDP-1") .. " -- /p/a.png")
    T.eq(d.hide(inst), "kill -s RTMIN 8")
    T.eq(d.ready(inst), nil)
    local gif = make("anim", desk.image({ src = "/p/a.gif", host = "media", box = { x = 0, y = 0, w = 1, h = 1 } }), { pid = 9 })
    T.ok(not gif.spec.static)
    T.eq(d.pause(gif), "kill -s USR1 9")
end)

T.test("glass: kitty underlay at run time, blur by layer rule; media fill", function()
    local inst, d = make("m", desk.term({ cmd = { "cmatrix" }, box = { x = 0, y = 0, w = 100, h = 100 },
        glass = { tint = "#0e0819", alpha = 0.3 } }), { pid = 42 })
    T.eq(inst.spec.glass, { tint = "#0E0819", alpha = 0.3 })
    local plain = make("p", desk.term({ cmd = { "cmatrix" }, box = { x = 0, y = 0, w = 100, h = 100 } }))
    T.eq(inst.spec.profile.id, plain.spec.profile.id, "glass and plain panels share one kitty")
    T.ok(inst.hash ~= plain.hash, "glass is in the restart key")
    local r = d.ready(inst)
    local sock = "unix:" .. state.path("kitty-" .. inst.spec.profile.id .. ".sock")
    T.contains(r, "( kitten @ --to " .. sock .. " set-colors --match pid:42 'background=#0E0819' && kitten @ --to "
        .. sock .. " set-background-opacity --match pid:42 0.3; c0=$(", "glass first, then color0 (one job, in order)")
    T.contains(r, "transparent_background_colors=$c0@0.3")
    T.contains(d.ready(plain and make("q", desk.term({ cmd = { "x" }, box = { x = 0, y = 0, w = 1, h = 1 } }), { pid = 1 })), "$c0@0\"")
    local v, vd = make("v", desk.video({ src = "/v.mp4", host = "media", fit = "contain", box = { x = 0, y = 0, w = 10, h = 10 }, glass = true }))
    T.contains(vd.spawn(v), " --fill '#000000:0.25' ")
    T.not_contains(vd.spawn(v), "--opaque")
    local function err(el)
        return config.normalize({ elements = { x = el } }).errors[1] or ""
    end
    T.contains(err(desk.video({ src = "/v", host = "media", box = { x = 0, y = 0, w = 1, h = 1 }, glass = true })), "fit = \"cover\" fills its box")
    T.contains(err(desk.video({ src = "/v", host = "mpvpaper", fit = "contain", box = { x = 0, y = 0, w = 1, h = 1 }, glass = true })), "glass needs host = \"media\"")
    T.contains(err(desk.term({ cmd = "x", box = { x = 0, y = 0, w = 1, h = 1 }, glass = { alpha = 2 } })), "glass.alpha must be")
    T.contains(err(desk.term({ cmd = "x", box = { x = 0, y = 0, w = 1, h = 1 }, glass = { tint = "violet" } })), "glass.tint must be")
end)
