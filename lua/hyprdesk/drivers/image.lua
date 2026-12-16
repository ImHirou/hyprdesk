-- SPDX-License-Identifier: GPL-3.0-or-later
-- image (v0.1): a picture shown with `kitten icat` on a transparent kitty panel.
-- bin/hyprdesk-ascii --icat scales it to the box (cover/contain/fill) first.

local proc = require("hyprdesk.proc")
local kitty = require("hyprdesk.kitty")
local drivers = require("hyprdesk.drivers")
local term = require("hyprdesk.drivers.term")

---@class hyprdesk.ImageDriver: hyprdesk.Driver
local M = { kind = "image", static = true }

function M.validate(spec, cfg)
    local src = proc.expand(drivers.need_string(spec.src, "src"))
    if drivers.is_url(src) then
        error("src: links are not supported for images", 0)
    end
    spec.src = src
    spec.fit = drivers.enum(spec, "fit", { "cover", "contain", "fill" }, "cover")
    term.validate_common(spec, cfg)
    return spec
end

-- the picture is scaled for the box once, so a new size needs a new process
function M.restart_key(spec, box)
    return proc.hash(proc.canon({
        kind = "image", src = spec.src, fit = spec.fit, w = box.w, h = box.h,
        profile = spec.profile.id, layer = spec.layer,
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

function M.spawn(inst)
    return kitty.panel(inst, inst.spec.profile, M.program(inst))
end

M.hide = term.hide -- freezes the holder process
M.show = term.show
M.resume = term.resume -- wakes it after show (pause is skipped: the element is static)
M.stop = term.stop

return M
