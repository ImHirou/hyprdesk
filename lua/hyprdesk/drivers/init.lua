-- SPDX-License-Identifier: GPL-3.0-or-later
-- Driver registry and the driver contract (SPEC §6.7). Drivers are pure functions:
-- spec → validated spec, instance → shell command strings.

---@class hyprdesk.Driver
---@field kind? string
---@field static? boolean            after the first frame it costs no CPU; pause does nothing
---@field shared_namespace? boolean  the layer namespace is not unique: match layers by PID
---@field start_timeout? integer     ms to wait for the layer (default 5000)
---@field pause_file? boolean        the engine keeps <id>.pause ("yes"/"no") current for pause/resume
---                                  (spec.shared_namespace / spec.pause_file: the same per element)
---@field validate fun(spec: table, cfg: hyprdesk.Config): table  normalized spec or error("message")
---@field restart_key fun(spec: table, box: hyprdesk.Box): string  change → new process
---@field namespace? fun(inst: hyprdesk.Instance): string           default "hyprdesk:<id>@<mon>"
---@field spawn fun(inst: hyprdesk.Instance): string                 shell command for hl.exec_cmd
---@field pause? fun(inst: hyprdesk.Instance): string|nil            shell fragment for the batch
---@field resume? fun(inst: hyprdesk.Instance): string|nil
---@field hide? fun(inst: hyprdesk.Instance): string|nil             nil → hide by stopping
---@field show? fun(inst: hyprdesk.Instance): string|nil
---@field move? fun(inst: hyprdesk.Instance): string|nil             new geometry without a restart
---@field ready? fun(inst: hyprdesk.Instance): string|nil            once the PID of a new process is known
---@field release? fun(inst: hyprdesk.Instance): string|nil          interactive: give the keyboard back
---@field stop fun(inst: hyprdesk.Instance): string

---@alias hyprdesk.InstanceState "deferred"|"starting"|"running"|"paused"|"hidden"|"stopping"|"stopped"|"crashed"|"failed"

---@class hyprdesk.Instance
---@field id string                 "matrix@eDP-1"
---@field element string
---@field monitor string
---@field mon hyprdesk.LayoutMonitor
---@field box hyprdesk.Box          logical px from the monitor's corner
---@field namespace string
---@field spec table
---@field driver hyprdesk.Driver
---@field hash string               restart key
---@field bin string                directory with hyprdesk-run & co ("" → $PATH)
---@field state hyprdesk.InstanceState
---@field pid? integer
---@field starttime? integer
---@field seq integer               declaration order
---engine bookkeeping (reconcile.lua)
---@field want? string              last wanted action
---@field rules_want? string        what the pause rules alone want (before the scene)
---@field in_scene? boolean         member of the active scene
---@field held? boolean             old scene's wallpaper, kept until the new one is up
---@field active_rules? integer[]
---@field gen? integer              bumps to cancel pending timers of this instance
---@field waiting? boolean          waits for the first panel of its kitty profile
---@field expect_close? boolean     we closed the layer ourselves (hide/stop)
---@field expect_open? boolean
---@field after_stop? hyprdesk.InstanceState
---@field killed? boolean
---@field stop_deadline? integer
---@field needs_restart? boolean
---@field needs_move? boolean
---@field host_pid? integer          PID that owns the layer (the shared kitty process)
---@field token? string              this start attempt (hyprdesk-run --token)
---@field streak? integer            consecutive crashes (backoff step)
---@field running_since? integer
---@field start_at? integer          state.now() of the last spawn (kept while starting, for the next setup)
---cards (SPEC §9.2)
---@field card? hyprdesk.Card        drawn by this instance's process (hyprdesk-media --card, hyprdesk-card)
---@field card_margin? integer[]     surface around the box for the shadow: top, right, bottom, left
---@field companion? string         id of the card instance under this kitty element
---@field parent? string            a card instance: id of its element
---@field pointer_n? integer        interactive: polls in a row with the pointer over the panel

local M = {}

---@type table<string, hyprdesk.Driver>
local registry = {}

---@param name string
---@param driver hyprdesk.Driver
function M.register(name, driver)
    if type(name) ~= "string" or not name:match("^[%a_][%w_]*$") then
        error("register_kind: bad kind name " .. tostring(name), 2)
    end
    for _, f in ipairs({ "validate", "restart_key", "spawn", "stop" }) do
        if type(driver[f]) ~= "function" then
            error(("register_kind(%q): driver.%s must be a function"):format(name, f), 2)
        end
    end
    driver.kind = driver.kind or name
    registry[name] = driver
end

---@param name string
---@return hyprdesk.Driver|nil
function M.get(name)
    return registry[name]
end

---Path of a helper script in bin/ (bare name when installed in $PATH).
---@param inst hyprdesk.Instance
---@param name string
---@return string
function M.bin(inst, name)
    if inst.bin and inst.bin ~= "" then
        return inst.bin .. "/" .. name
    end
    return name
end

---argv that runs `program` under hyprdesk-run (pid file + HYPRDESK_INSTANCE mark).
---@param inst hyprdesk.Instance
---@param program string[]
---@param opts? {once?: boolean, cwd?: string, env?: table<string, string>}
---@return string[]
function M.run_argv(inst, program, opts)
    opts = opts or {}
    local argv = { M.bin(inst, "hyprdesk-run"), "--hash", inst.hash }
    if inst.token then
        argv[#argv + 1] = "--token"
        argv[#argv + 1] = inst.token
    end
    if opts.once then
        argv[#argv + 1] = "--once"
    end
    if opts.cwd then
        argv[#argv + 1] = "--cwd"
        argv[#argv + 1] = opts.cwd
    end
    argv[#argv + 1] = inst.id
    argv[#argv + 1] = "--"
    if opts.env and next(opts.env) then
        argv[#argv + 1] = "env"
        local keys = {}
        for k in pairs(opts.env) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        for _, k in ipairs(keys) do
            argv[#argv + 1] = k .. "=" .. tostring(opts.env[k])
        end
    end
    for _, a in ipairs(program) do
        argv[#argv + 1] = tostring(a)
    end
    return argv
end

-- shared validation helpers ------------------------------------------------------------------

---@param spec table
---@param field string
---@param allowed string[]
---@param default? string
---@return string|nil
function M.enum(spec, field, allowed, default)
    local v = spec[field]
    if v == nil then
        return default
    end
    for _, a in ipairs(allowed) do
        if v == a then
            return v
        end
    end
    error(("%s must be one of %s, got %s"):format(field, table.concat(allowed, ", "), tostring(v)), 0)
end

---@param v any
---@param field string
---@return string
function M.need_string(v, field)
    if type(v) ~= "string" or v == "" then
        error(field .. " is required (a non-empty string)", 0)
    end
    return v
end

M.IMAGE_EXT = {
    png = true, jpg = true, jpeg = true, webp = true, bmp = true, tif = true, tiff = true,
    qoi = true, jxl = true, avif = true, heif = true, heic = true, svg = true, xwd = true,
}
M.ANIM_EXT = { gif = true }
M.VIDEO_EXT = {
    mp4 = true, mkv = true, webm = true, mov = true, avi = true, m4v = true, ogv = true,
}

---"image" | "anim" | "video" by file extension.
---@param path string
---@return "image"|"anim"|"video"|nil
function M.media(path)
    local e = path:match("%.([%w]+)$")
    e = e and e:lower() or ""
    if M.IMAGE_EXT[e] then
        return "image"
    elseif M.ANIM_EXT[e] then
        return "anim"
    elseif M.VIDEO_EXT[e] then
        return "video"
    end
    return nil
end

---@param s string
---@return boolean
function M.is_url(s)
    return s:match("^%a[%w+.-]*://") ~= nil
end

return M
