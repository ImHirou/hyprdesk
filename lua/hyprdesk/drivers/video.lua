-- SPDX-License-Identifier: GPL-3.0-or-later
-- video (v0.1): mpvpaper on the bottom layer. Its surface covers the whole monitor; the
-- picture is placed into the box with video-margin-ratio-*; outside the box it is
-- transparent and clicks pass through. Pause goes over mpv's JSON IPC (bin/hyprdesk-ipc).
-- Limits until hyprdesk-media (v0.2): shared namespace "mpvpaper", full-screen redraws,
-- hide = stop.

local proc = require("hyprdesk.proc")
local state = require("hyprdesk.state")
local drivers = require("hyprdesk.drivers")

---@class hyprdesk.VideoDriver: hyprdesk.Driver
local M = { kind = "video", shared_namespace = true, start_timeout = 8000, pause_file = true }

local function no_space(v, field)
    if tostring(v):find("%s") then
        -- mpvpaper turns every space of -o into a new config line
        error(field .. ": values with spaces cannot be passed to mpvpaper", 0)
    end
end

---Shared by video and wallpaper.
---@param spec table
function M.validate_media(spec)
    local src = proc.expand(drivers.need_string(spec.src, "src"))
    if drivers.is_url(src) then
        error("src: links arrive in v0.2; for now run `hyprdesk prepare <url>` and use the file", 0)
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
    no_space(spec.hwdec, "hwdec")
    if spec.mpv ~= nil then
        if type(spec.mpv) ~= "table" then
            error("mpv must be a table of mpv options { name = value }", 0)
        end
        for k, v in pairs(spec.mpv) do
            if type(k) ~= "string" or not k:match("^[%w%-]+$") then
                error("mpv: bad option name " .. tostring(k), 0)
            end
            no_space(v, "mpv." .. k)
        end
    end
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
        kind = spec.kind, src = spec.src, fit = spec.fit, loop = spec.loop, sound = spec.sound,
        volume = spec.volume, speed = spec.speed, hwdec = spec.hwdec, mpv = spec.mpv,
        layer = spec.layer, box = { box.x, box.y, box.w, box.h },
    }))
end

function M.namespace(_inst)
    return "mpvpaper"
end

---mpv options for mpvpaper -o (space separated, no spaces inside values).
---@param inst hyprdesk.Instance
---@param full? boolean whole monitor (wallpaper) instead of the box
---@return string
function M.mpv_options(inst, full)
    local spec = inst.spec
    local opts = {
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

function M.spawn(inst)
    return M.mpvpaper(inst, inst.spec.layer or "bottom", false)
end

-- Pause and resume send the same command: the helper reads the wanted state from the file
-- the engine keeps current, so a late call cannot undo a newer decision. It runs in the
-- background: python starts in ~50 ms and would hold up the signals later in the batch.
local function sync(inst)
    return proc.argv({ drivers.bin(inst, "hyprdesk-ipc"), state.sockfile(inst.id), "sync-pause", state.path(inst.id .. ".pause") }) .. " &"
end

M.pause = sync
M.resume = sync

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
