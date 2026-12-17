-- SPDX-License-Identifier: GPL-3.0-or-later
-- image: a picture. Two hosts:
--   host = "kitty" (v0.1) — `kitten icat` on a transparent kitty panel; bin/hyprdesk-ascii
--                           --icat scales it to the box first. It lies on the cell grid, so
--                           a gap under one cell may stay at the edges;
--   host = "media"        — hyprdesk-media: exactly the box; a GIF plays and pauses.

local proc = require("hyprdesk.proc")
local kitty = require("hyprdesk.kitty")
local drivers = require("hyprdesk.drivers")
local term = require("hyprdesk.drivers.term")
local media = require("hyprdesk.drivers.media")

---@class hyprdesk.ImageDriver: hyprdesk.Driver
local M = { kind = "image" }

M.HOSTS = { "kitty", "media" }

function M.validate(spec, cfg)
    spec.host = drivers.enum(spec, "host", M.HOSTS, "kitty")
    local src = proc.expand(drivers.need_string(spec.src, "src"))
    if drivers.is_url(src) then
        error("src: links are not supported for images", 0)
    end
    spec.src = src
    spec.fit = drivers.enum(spec, "fit", { "cover", "contain", "fill" }, "cover")
    if spec.host == "media" then
        spec.hwdec = "no"
        spec.static = drivers.media(src) ~= "anim" -- a GIF plays: pause means something
        media.validate(spec)
    else
        spec.static = true
        term.validate_common(spec, cfg)
    end
    return spec
end

function M.restart_key(spec, box)
    if spec.host == "media" then
        return proc.hash(proc.canon({
            kind = "image", host = "media", src = spec.src, fit = spec.fit, layer = spec.layer,
            box = { box.x, box.y, box.w, box.h }, glass = spec.glass or nil, interactive = spec.interactive or nil,
        }))
    end
    -- the picture is scaled for the box once, so a new size needs a new process
    return proc.hash(proc.canon({
        kind = "image", src = spec.src, fit = spec.fit, w = box.w, h = box.h,
        profile = spec.profile.id, layer = spec.layer, glass = spec.glass or nil,
        recolor = spec.recolor, -- new in v0.3, only when set
    }))
end

---@param inst hyprdesk.Instance
---@return string[]
function M.program(inst)
    local spec = inst.spec
    return drivers.run_argv(inst, {
        drivers.bin(inst, "hyprdesk-ascii"), "--icat", "--fit", spec.fit,
        "--px", ("%dx%d"):format(inst.box.w, inst.box.h), "--", spec.src,
    })
end

local function on_media(inst)
    return inst.spec.host == "media"
end

function M.spawn(inst)
    if on_media(inst) then
        return media.spawn(inst, { layer = inst.spec.layer or "bottom" }) -- pictures may have alpha
    end
    return kitty.panel(inst, inst.spec.profile, M.program(inst))
end

-- kitty: pause is skipped (static); hide freezes the holder process, resume wakes it after show
function M.pause(inst)
    return on_media(inst) and media.pause(inst) or nil
end

function M.resume(inst)
    return on_media(inst) and media.resume(inst) or term.resume(inst)
end

function M.hide(inst)
    return on_media(inst) and media.hide(inst) or term.hide(inst)
end

function M.show(inst)
    return on_media(inst) and media.show(inst) or term.show(inst)
end

function M.ready(inst)
    return not on_media(inst) and term.ready(inst) or nil
end

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
