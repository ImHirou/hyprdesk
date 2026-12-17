-- SPDX-License-Identifier: GPL-3.0-or-later
-- Commands for hyprdesk-media (SPEC §6.6): libmpv on a layer-shell surface of the exact box.
-- Shared by video, wallpaper and image. Signals go to the host process only (not its
-- group: mpv may run yt-dlp as a child, and SIGUSR1 would kill it).

local proc = require("hyprdesk.proc")
local state = require("hyprdesk.state")
local drivers = require("hyprdesk.drivers")
local card = require("hyprdesk.card")

local M = {}

-- Links (yt-dlp): never AV1, the UHD 630 has no hardware decoder for it (SPEC §6.4, §18.5).
-- The format sort picks the quality: the smallest standard height that covers the box,
-- at most 1080p, ≤30 fps, H.264 first.
M.YTDL_VIDEO = "bv[vcodec!^=av01]"
M.YTDL_FALLBACK = "b[vcodec!^=av01]"
M.HEIGHTS = { 144, 240, 360, 480, 720, 1080 }

---@param sound boolean
---@return string
function M.ytdl_format(sound)
    return M.YTDL_VIDEO .. (sound and "+ba/" or "/") .. M.YTDL_FALLBACK
end

---yt-dlp --format-sort for a box `h` physical pixels high.
---@param h number
---@return string
function M.ytdl_sort(h)
    local res = M.HEIGHTS[#M.HEIGHTS]
    for _, v in ipairs(M.HEIGHTS) do
        if v >= h then
            res = v
            break
        end
    end
    return ("res:%d,fps:30,+vcodec:avc"):format(res)
end

---Common checks of media fields for the hyprdesk-media host.
---@param spec table
function M.validate(spec)
    if spec.fps ~= nil and (math.type(spec.fps) ~= "integer" or spec.fps <= 0) then
        error("fps must be a positive whole number", 0)
    end
    if spec.ytdl_format ~= nil and type(spec.ytdl_format) ~= "string" then
        error("ytdl_format must be a string (a yt-dlp format)", 0)
    end
    spec.interactive = spec.interactive and true or false
end

---@param v any
---@return string
local function mpv_value(v)
    if v == true then
        return "yes"
    elseif v == false then
        return "no"
    end
    return tostring(v)
end

---Arguments of hyprdesk-media for an instance.
---@param inst hyprdesk.Instance
---@param o {layer: string, opaque?: boolean}
---@return string[]
function M.argv(inst, o)
    local spec, b = inst.spec, inst.box
    local argv = {
        drivers.bin(inst, "hyprdesk-media"),
        "--output", inst.monitor,
        "--layer", o.layer,
        "--namespace", inst.namespace,
        "--box", ("%d,%d,%d,%d"):format(b.x, b.y, b.w, b.h),
        "--fit", spec.fit or "cover",
        "--hwdec", spec.hwdec or "vaapi",
        "--ipc", state.sockfile(inst.id),
    }
    local function add(...)
        for _, a in ipairs({ ... }) do
            argv[#argv + 1] = tostring(a)
        end
    end
    if inst.card then
        -- rounded card around the picture (SPEC §9.2); its fill is the glass underlay
        add("--card", table.unpack(card.args(inst.card, inst.card_margin or { 0, 0, 0, 0 }, true)))
    elseif spec.glass then
        -- underlay where the picture leaves the box transparent; blur comes from the layer rule
        add("--fill", ("%s:%g"):format(spec.glass.tint or "#000000", spec.glass.alpha))
    elseif o.opaque then
        add("--opaque")
    end
    if spec.sound then
        add("--sound", "--volume", spec.volume or 50)
    end
    if spec.loop == false then
        add("--no-loop")
    end
    if spec.speed then
        add("--speed", spec.speed)
    end
    if spec.fps then
        add("--fps", spec.fps)
    end
    if drivers.is_url(spec.src) then
        if spec.ytdl_format then
            add("--ytdl-format", spec.ytdl_format) -- the user's choice, no sort of ours
        else
            local scale = inst.mon and inst.mon.scale or 1
            add("--ytdl-format", M.ytdl_format(spec.sound), "--ytdl-sort", M.ytdl_sort(math.ceil(b.h * scale)))
        end
    end
    if spec.interactive then
        -- a click toggles the element's manual pause in hyprdesk (SPEC §8.6), which signals back
        add("--interactive", "--on-click", proc.argv({ drivers.bin(inst, "hyprdesk"), "toggle", inst.element }))
    end
    if spec.mpv then
        local keys = {}
        for k in pairs(spec.mpv) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        for _, k in ipairs(keys) do
            add("--mpv", k .. "=" .. mpv_value(spec.mpv[k]))
        end
    end
    add("--", spec.src)
    return argv
end

---@param inst hyprdesk.Instance
---@param o {layer: string, opaque?: boolean}
---@return string
function M.spawn(inst, o)
    -- setsid: own session and process group, so a group TERM reaches only this element
    return "setsid -f " .. proc.argv(drivers.run_argv(inst, M.argv(inst, o)))
end

function M.pause(inst)
    return proc.signal(inst.pid, "USR1")
end

function M.resume(inst)
    return proc.signal(inst.pid, "USR2")
end

---Pause and remove the surface; show brings it back still paused.
function M.hide(inst)
    return proc.signal(inst.pid, "RTMIN")
end

function M.show(inst)
    return proc.signal(inst.pid, "RTMIN+1")
end

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
