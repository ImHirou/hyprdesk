-- SPDX-License-Identifier: GPL-3.0-or-later
-- Log file in the runtime directory (rotated at 256 KiB) and rate-limited Hyprland
-- notifications for errors.

local state = require("hyprdesk.state")

local M = {}

local MAX_SIZE = 256 * 1024
local NOTIFY_EVERY_MS = 10000
local BUFFER_MAX = 200

M.debug_enabled = false

---@type fun(text: string, level: string)|nil
local notifier = nil
local last_notify = nil
---@type string[]
local pending = {}

---@param fn fun(text: string, level: string)|nil
function M.set_notifier(fn)
    notifier = fn
end

---@return string
function M.path()
    return state.path("log")
end

local function write(line)
    local path = M.path()
    local f = io.open(path, "a")
    if not f then
        -- runtime dir not created yet (mkdir runs asynchronously): keep the line for later
        if #pending < BUFFER_MAX then
            pending[#pending + 1] = line
        end
        return
    end
    local size = f:seek("end")
    if size and size > MAX_SIZE then
        f:close()
        os.rename(path, path .. ".1")
        f = io.open(path, "a")
        if not f then
            return
        end
    end
    if #pending > 0 then
        f:write(table.concat(pending, "\n"), "\n")
        pending = {}
    end
    f:write(line, "\n")
    f:close()
end

local function fmt(msg, ...)
    if select("#", ...) > 0 then
        local ok, s = pcall(string.format, msg, ...)
        return ok and s or (tostring(msg) .. " [format error]")
    end
    return tostring(msg)
end

local function emit(level, msg, ...)
    write(os.date("%Y-%m-%d %H:%M:%S ") .. level .. " " .. fmt(msg, ...))
end

function M.debug(msg, ...)
    if M.debug_enabled then
        emit("DEBUG", msg, ...)
    end
end

function M.info(msg, ...)
    emit("INFO ", msg, ...)
end

function M.warn(msg, ...)
    emit("WARN ", msg, ...)
end

---Log an error and show a Hyprland notification (at most once per 10 s).
function M.error(msg, ...)
    local text = fmt(msg, ...)
    emit("ERROR", text)
    M.notify(text, "error")
end

---@param text string
---@param level? "error"|"warn"|"info"
---@param force? boolean bypass the rate limit
function M.notify(text, level, force)
    if not notifier then
        return
    end
    local now = state.now()
    if not force and last_notify and now - last_notify < NOTIFY_EVERY_MS then
        return
    end
    last_notify = now
    pcall(notifier, "hyprdesk: " .. text, level or "error")
end

---Drop buffered lines and the rate-limit memory (tests).
function M.reset()
    pending = {}
    last_notify = nil
end

return M
