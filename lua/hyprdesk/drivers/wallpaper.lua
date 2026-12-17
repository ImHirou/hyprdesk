-- SPDX-License-Identifier: GPL-3.0-or-later
-- wallpaper: full-screen base layer under all elements. Pictures go to awww (with its
-- transitions), videos to the video host (hyprdesk-media or mpvpaper) on the background layer.

local proc = require("hyprdesk.proc")
local drivers = require("hyprdesk.drivers")
local video = require("hyprdesk.drivers.video")

---@class hyprdesk.WallpaperDriver: hyprdesk.Driver
local M = { kind = "wallpaper", start_timeout = 8000 }

local TRANSITIONS = {
    "none", "simple", "fade", "left", "right", "top", "bottom", "wipe", "wave", "grow", "center",
    "any", "outer", "random",
}

function M.validate(spec, _cfg)
    video.validate_media(spec)
    local media = drivers.media(spec.src)
    if media == "anim" then
        media = "image" -- awww plays GIFs itself
    end
    if media ~= "image" and media ~= "video" then
        error("src: unknown file type (expected a picture or a video): " .. spec.src, 0)
    end
    spec.media = media
    spec.static = media == "image"
    if media == "image" then
        spec.shared_namespace, spec.pause_file = false, false
    end
    spec.layer = "background"
    spec.transition = drivers.enum(spec, "transition", TRANSITIONS, "fade")
    if spec.transition_duration ~= nil and type(spec.transition_duration) ~= "number" then
        error("transition_duration must be a number of seconds", 0)
    end
    return spec
end

function M.restart_key(spec, box)
    return proc.hash(proc.canon({
        -- fields new in v0.2 only when set: a v0.1 wallpaper keeps its key and is adopted
        kind = "wallpaper", host = spec.media == "video" and spec.host ~= "mpvpaper" and spec.host or nil,
        src = spec.src, fit = spec.fit,
        media = spec.media, loop = spec.loop, fps = spec.fps, ytdl_format = spec.ytdl_format,
        sound = spec.sound, volume = spec.volume, speed = spec.speed, hwdec = spec.hwdec, mpv = spec.mpv,
        transition = spec.transition, transition_duration = spec.transition_duration,
        size = { box.w, box.h },
    }))
end

---awww-daemon namespace suffix: the layer is "awww-daemon" .. suffix. Every wallpaper
---element (the base one, those of scenes) has its own daemon.
---@param inst hyprdesk.Instance
---@return string
function M.awww_suffix(inst)
    if inst.element == "wallpaper" then
        return ".hyprdesk-" .. inst.monitor
    end
    return ".hyprdesk-" .. inst.element .. "-" .. inst.monitor
end

function M.namespace(inst)
    if inst.spec.media == "image" then
        return "awww-daemon" .. M.awww_suffix(inst)
    end
    return video.namespace(inst)
end

local RESIZE = { cover = "crop", contain = "fit", fill = "stretch" }

---@param inst hyprdesk.Instance
---@return string
function M.awww_img(inst)
    local spec = inst.spec
    local argv = {
        "awww", "img", "--namespace", M.awww_suffix(inst), "--outputs", inst.monitor,
        "--resize", RESIZE[spec.fit], "--transition-type", spec.transition,
    }
    if spec.transition_duration then
        argv[#argv + 1] = "--transition-duration"
        argv[#argv + 1] = tostring(spec.transition_duration)
    end
    argv[#argv + 1] = spec.src
    return proc.argv(argv)
end

function M.spawn(inst)
    if inst.spec.media == "video" then
        return video.spawn_on(inst, "background", true)
    end
    local suffix = M.awww_suffix(inst)
    local daemon = "setsid -f " .. proc.argv(drivers.run_argv(inst, {
        "awww-daemon", "--namespace", suffix, "--layer", "background", "--no-cache", "--quiet",
    }))
    -- the daemon needs a moment before it accepts commands; retry in the background
    local img = "( i=0; until " .. M.awww_img(inst) .. " 2>/dev/null; do i=$((i+1)); [ $i -ge 50 ] && break; sleep 0.1; done ) &"
    return daemon .. "\n" .. img
end

function M.pause(inst)
    if inst.spec.media == "video" then
        return video.pause(inst)
    end
    return nil
end

function M.resume(inst)
    if inst.spec.media == "video" then
        return video.resume(inst)
    end
    return nil
end

---Video through hyprdesk-media hides by signal; awww and mpvpaper cannot (→ stop).
function M.hide(inst)
    return inst.spec.media == "video" and video.hide(inst) or nil
end

function M.show(inst)
    return inst.spec.media == "video" and video.show(inst) or nil
end

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
