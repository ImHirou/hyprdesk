-- SPDX-License-Identifier: GPL-3.0-or-later
-- video: a video in a region. Two hosts:
--   host = "media"    — hyprdesk-media (SPEC §6.6): a surface of exactly the box, pause and
--                       hide by signals, sound, clicks, links through yt-dlp;
--   host = "mpvpaper" — v0.1: a surface over the whole monitor, the picture placed into the
--                       box with video-margin-ratio-*; pause over mpv's JSON IPC
--                       (bin/hyprdesk-ipc); shared namespace "mpvpaper"; hide = stop.

local proc = require("hyprdesk.proc")
local state = require("hyprdesk.state")
local drivers = require("hyprdesk.drivers")
local media = require("hyprdesk.drivers.media")

---@class hyprdesk.VideoDriver: hyprdesk.Driver
local M = { kind = "video", start_timeout = 8000 }

M.HOSTS = { "mpvpaper", "media" }
-- media since the live check of 2026-12-17 (SPEC §16.3, §18); mpvpaper stays as an option
M.DEFAULT_HOST = "media"

local function no_space(v, field)
    if tostring(v):find("%s") then
        -- mpvpaper turns every space of -o into a new config line
        error(field .. ": values with spaces cannot be passed to mpvpaper", 0)
    end
end

---Shared by video and wallpaper.
---@param spec table
function M.validate_media(spec)
    spec.host = drivers.enum(spec, "host", M.HOSTS, M.DEFAULT_HOST)
    local mpvpaper = spec.host == "mpvpaper"
    local src = proc.expand(drivers.need_string(spec.src, "src"))
    if drivers.is_url(src) and mpvpaper then
        error("src: links need host = \"media\" (or download once: `hyprdesk prepare <url>`)", 0)
    end
    spec.src = src
    spec.fit = drivers.enum(spec, "fit", { "cover", "contain", "fill" }, "cover")
    if spec.loop == nil then
        spec.loop = true
    end
    spec.sound = spec.sound and true or false
    if spec.volume ~= nil and (type(spec.volume) ~= "number" or spec.volume < 0 or spec.volume > 130) then
        error("volume must be a number 0–130", 0)
    end
    if spec.speed ~= nil and (type(spec.speed) ~= "number" or spec.speed <= 0) then
        error("speed must be a positive number", 0)
    end
    spec.hwdec = spec.hwdec or "vaapi"
    if spec.mpv ~= nil then
        if type(spec.mpv) ~= "table" then
            error("mpv must be a table of mpv options { name = value }", 0)
        end
        for k, v in pairs(spec.mpv) do
            if type(k) ~= "string" or not k:match("^[%w%-]+$") then
                error("mpv: bad option name " .. tostring(k), 0)
            end
            if mpvpaper then
                no_space(v, "mpv." .. k)
            end
        end
    end
    if spec.glass and spec.fit == "cover" and spec.kind == "video" and not spec.card then
        error("glass: a video with fit = \"cover\" fills its box, nothing would show the glass; use fit = \"contain\"", 0)
    end
    if mpvpaper then
        no_space(spec.hwdec, "hwdec")
        if spec.glass then
            error("glass needs host = \"media\"", 0)
        end
        if spec.card then
            error("card needs host = \"media\"", 0)
        end
        if spec.interactive then
            error("interactive needs host = \"media\"", 0)
        end
        if spec.fps ~= nil then
            error("fps needs host = \"media\"", 0)
        end
    else
        media.validate(spec)
    end
    spec.shared_namespace = mpvpaper
    spec.pause_file = mpvpaper
end

function M.validate(spec, _cfg)
    M.validate_media(spec)
    if spec.layer == "background" then
        error("video on the background layer: use desk.wallpaper", 0)
    end
    return spec
end

function M.restart_key(spec, box)
    return proc.hash(proc.canon({
        -- fields new in v0.2 only when set: host = "mpvpaper" keeps the v0.1 key and is adopted
        kind = spec.kind, host = spec.host ~= "mpvpaper" and spec.host or nil, src = spec.src, fit = spec.fit,
        loop = spec.loop, sound = spec.sound, volume = spec.volume, speed = spec.speed, hwdec = spec.hwdec,
        mpv = spec.mpv, fps = spec.fps, ytdl_format = spec.ytdl_format, interactive = spec.interactive or nil,
        glass = spec.glass or nil,
        layer = spec.layer, box = { box.x, box.y, box.w, box.h },
    }))
end

function M.namespace(inst)
    if inst.spec.host == "mpvpaper" then
        return "mpvpaper"
    end
    return nil -- "hyprdesk:<id>@<monitor>"
end

---mpv options for mpvpaper -o (space separated, no spaces inside values).
---@param inst hyprdesk.Instance
---@param full? boolean whole monitor (wallpaper) instead of the box
---@return string
function M.mpv_options(inst, full)
    local spec = inst.spec
    local opts = {
        -- mpv's default scalers cost ~16% of the UHD 630 per 1080p30 video, "fast" ~1% (SPEC §13);
        -- the user's `mpv` options come later and can bring them back
        "profile=fast",
        "input-ipc-server=" .. state.sockfile(inst.id),
        "hwdec=" .. spec.hwdec,
        "msg-level=all=warn",
        "input-terminal=no",
        "osc=no",
        "osd-level=0",
    }
    if spec.sound then
        opts[#opts + 1] = "volume=" .. (spec.volume or 50)
    else
        opts[#opts + 1] = "no-audio"
    end
    if spec.loop then
        opts[#opts + 1] = "loop-file=inf"
    end
    if spec.speed then
        opts[#opts + 1] = "speed=" .. spec.speed
    end
    if spec.fit == "cover" then
        opts[#opts + 1] = "panscan=1.0"
    elseif spec.fit == "fill" then
        opts[#opts + 1] = "keepaspect=no"
    end
    if not full then
        local W, H = math.floor(inst.mon.w + 0.5), math.floor(inst.mon.h + 0.5)
        local b = inst.box
        local function r(v, base)
            return ("%.6f"):format(v / base)
        end
        opts[#opts + 1] = "video-margin-ratio-left=" .. r(b.x, W)
        opts[#opts + 1] = "video-margin-ratio-right=" .. r(W - b.x - b.w, W)
        opts[#opts + 1] = "video-margin-ratio-top=" .. r(b.y, H)
        opts[#opts + 1] = "video-margin-ratio-bottom=" .. r(H - b.y - b.h, H)
    end
    if spec.mpv then
        local keys = {}
        for k in pairs(spec.mpv) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        for _, k in ipairs(keys) do
            local v = spec.mpv[k]
            if v == true then
                opts[#opts + 1] = k
            elseif v == false then
                opts[#opts + 1] = "no-" .. k
            else
                opts[#opts + 1] = k .. "=" .. tostring(v)
            end
        end
    end
    return table.concat(opts, " ")
end

---@param inst hyprdesk.Instance
---@param layer string
---@param full boolean
---@return string
function M.mpvpaper(inst, layer, full)
    local program = { "mpvpaper", "--layer", layer, "--mpv-options", M.mpv_options(inst, full), inst.monitor, inst.spec.src }
    -- setsid: own session and process group, so group signals reach only this program
    return "setsid -f " .. proc.argv(drivers.run_argv(inst, program))
end

---Start command on `layer`; `full`: the whole monitor (wallpaper).
---@param inst hyprdesk.Instance
---@param layer string
---@param full boolean
---@return string
function M.spawn_on(inst, layer, full)
    if inst.spec.host == "mpvpaper" then
        return M.mpvpaper(inst, layer, full)
    end
    -- the picture covers the whole box: the compositor may skip what lies under it
    return media.spawn(inst, { layer = layer, opaque = inst.spec.fit ~= "contain" })
end

function M.spawn(inst)
    return M.spawn_on(inst, inst.spec.layer or "bottom", false)
end

-- mpvpaper: pause and resume send the same command; the helper reads the wanted state
-- from the file the engine keeps current, so a late call cannot undo a newer decision.
-- It runs in the background: python starts in ~50 ms and would hold up the signals later
-- in the batch.
local function sync(inst)
    return proc.argv({ drivers.bin(inst, "hyprdesk-ipc"), state.sockfile(inst.id), "sync-pause", state.path(inst.id .. ".pause") }) .. " &"
end

function M.pause(inst)
    return inst.spec.host == "mpvpaper" and sync(inst) or media.pause(inst)
end

function M.resume(inst)
    return inst.spec.host == "mpvpaper" and sync(inst) or media.resume(inst)
end

---mpvpaper cannot hide: nil → the engine stops it instead.
function M.hide(inst)
    return inst.spec.host == "media" and media.hide(inst) or nil
end

function M.show(inst)
    return inst.spec.host == "media" and media.show(inst) or nil
end

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
