-- SPDX-License-Identifier: GPL-3.0-or-later
-- Runtime directory ($XDG_RUNTIME_DIR/hyprdesk), pid files, /proc probes, the monotonic
-- clock and state.lua persistence. Only small reads/writes in tmpfs, /proc and /sys.

local M = {}

---@type string
-- same fallback as the shell helpers in bin/
M.dir = (os.getenv("XDG_RUNTIME_DIR") or "/tmp") .. "/hyprdesk"

---@param name string
---@return string
function M.path(name)
    return M.dir .. "/" .. name
end

---@param id string instance id
---@return string
function M.pidfile(id)
    return M.path(id .. ".pid")
end

---@param id string
---@return string
function M.sockfile(id)
    return M.path(id .. ".sock")
end

---@param path string
---@param mode? string
---@return string|nil
function M.read_file(path, mode)
    local f = io.open(path, mode or "r")
    if not f then
        return nil
    end
    local s = f:read("a")
    f:close()
    return s
end

---Small file in the runtime directory (false if the directory is not there yet).
---@param path string
---@param text string
---@return boolean
function M.write_file(path, text)
    local f = io.open(path, "w")
    if not f then
        return false
    end
    f:write(text)
    f:close()
    return true
end

---Milliseconds since boot (/proc/uptime, 10 ms resolution). Survives config reloads.
---Tests replace this function.
---@return integer
function M.now()
    local s = M.read_file("/proc/uptime")
    local up = s and tonumber(s:match("^(%S+)"))
    return math.floor((up or os.time()) * 1000)
end

---Seconds since local midnight (scene and rule clocks). Tests replace this function.
---@return integer
function M.daytime()
    local t = os.date("*t") --[[@as osdate]]
    return t.hour * 3600 + t.min * 60 + t.sec
end

---CPU time of the calling thread in nanoseconds (/proc/thread-self/schedstat). os.clock()
---would count all threads of Hyprland. Used to time evaluations in debug mode.
---@return integer|nil
function M.thread_ns()
    local s = M.read_file("/proc/thread-self/schedstat")
    return s and math.tointeger(tonumber(s:match("^(%d+)")))
end

---@class hyprdesk.ProcStat
---@field state string  one letter: R S D T Z …
---@field pgrp integer
---@field starttime integer

---@param pid integer
---@return hyprdesk.ProcStat|nil
function M.proc_stat(pid)
    local s = M.read_file("/proc/" .. pid .. "/stat")
    if not s then
        return nil
    end
    local rest = s:match("^.*%)%s+(.*)$")
    if not rest then
        return nil
    end
    local f = {}
    for w in rest:gmatch("%S+") do
        f[#f + 1] = w
    end
    -- rest starts at field 3 (state): field N is f[N - 2]
    return { state = f[1], pgrp = tonumber(f[3]), starttime = tonumber(f[20]) }
end

---HYPRDESK_* variables from /proc/<pid>/environ.
---@param pid integer
---@return table<string, string>|nil
function M.proc_env(pid)
    local s = M.read_file("/proc/" .. pid .. "/environ", "rb")
    if not s then
        return nil
    end
    local env = {}
    for kv in s:gmatch("[^\0]+") do
        local k, v = kv:match("^(HYPRDESK_[%w_]+)=(.*)$")
        if k then
            env[k] = v
        end
    end
    return env
end

---@class hyprdesk.ProcInfo
---@field pid integer
---@field starttime integer
---@field state string
---@field hash? string

---Is `pid` alive and started by hyprdesk-run for instance `id`? Checks the HYPRDESK_INSTANCE
---mark in its environment, so a reused PID never matches. With `starttime`, also requires
---the same start time.
---A program with file capabilities (btop: cap_perfmon) is not dumpable: its environ belongs
---to root and cannot be read. Then the pid file decides: hyprdesk-run wrote the PID with
---its start time there, and the same PID with the same start time is that very process.
---@param id string
---@param pid integer|nil
---@param starttime? integer
---@return hyprdesk.ProcInfo|nil
function M.probe(id, pid, starttime)
    if not pid or pid <= 1 then
        return nil
    end
    local st = M.proc_stat(pid)
    if not st or st.state == "Z" or st.state == "X" then
        return nil
    end
    if starttime and st.starttime ~= starttime then
        return nil
    end
    local env = M.proc_env(pid)
    if env then
        if env.HYPRDESK_INSTANCE ~= id then
            return nil
        end
        return { pid = pid, starttime = st.starttime, state = st.state, hash = env.HYPRDESK_HASH }
    end
    local rec = M.read_pidfile(id)
    if rec and rec.pid == pid and rec.starttime == st.starttime then
        return { pid = pid, starttime = st.starttime, state = st.state, hash = rec.hash }
    end
    return nil
end

---Cheap liveness check for a process we already verified once: same PID and start time.
---@param pid integer
---@param starttime integer
---@return boolean
function M.alive(pid, starttime)
    local st = M.proc_stat(pid)
    return st ~= nil and st.state ~= "Z" and st.state ~= "X" and st.starttime == starttime
end

---Record of a pid file: "<pid> <starttime> <hash>" (written by hyprdesk-run; before v0.3
---only "<pid>").
---@param id string
---@return {pid: integer, starttime: integer|nil, hash: string|nil}|nil
function M.read_pidfile(id)
    local s = M.read_file(M.pidfile(id))
    local pid, st, hash = (s or ""):match("^%s*(%d+)[ \t]*(%d*)[ \t]*(%S*)")
    if not pid then
        return nil
    end
    return { pid = tonumber(pid) --[[@as integer]], starttime = tonumber(st), hash = hash ~= "" and hash or nil }
end

---@param id string
---@return integer|nil
function M.read_pid(id)
    local r = M.read_pidfile(id)
    return r and r.pid
end

---On battery: a Mains supply exists and is offline. The .../online files are listed in
---<dir>/mains by the discovery command (see M.discover_power_cmd).
---@return boolean
function M.on_battery()
    local list = M.read_file(M.path("mains"))
    if not list then
        return false
    end
    local any = false
    for p in list:gmatch("[^\n]+") do
        local v = M.read_file(p)
        if v then
            any = true
            if v:match("1") then
                return false
            end
        end
    end
    return any
end

---Shell fragment that lists Mains "online" files into <dir>/mains (Lua cannot list
---directories without blocking helpers).
---@param quote fun(s: string): string
---@return string
function M.discover_power_cmd(quote)
    return "for d in /sys/class/power_supply/*; do [ \"$(cat \"$d/type\" 2>/dev/null)\" = Mains ] && echo \"$d/online\"; done > "
        .. quote(M.path("mains"))
end

-- state.lua ------------------------------------------------------------------------------

local function serialize(v, indent)
    local t = type(v)
    if t == "table" then
        local keys = {}
        for k in pairs(v) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)
        local pad = string.rep("  ", indent + 1)
        local parts = {}
        for _, k in ipairs(keys) do
            local key
            if type(k) == "string" and k:match("^[%a_][%w_]*$") then
                key = k
            else
                key = "[" .. serialize(k, 0) .. "]"
            end
            parts[#parts + 1] = pad .. key .. " = " .. serialize(v[k], indent + 1)
        end
        if #parts == 0 then
            return "{}"
        end
        return "{\n" .. table.concat(parts, ",\n") .. ",\n" .. string.rep("  ", indent) .. "}"
    elseif t == "string" then
        return string.format("%q", v)
    elseif t == "number" or t == "boolean" then
        return tostring(v)
    end
    return "nil"
end
M.serialize = serialize

---@return table
function M.load()
    local chunk = loadfile(M.path("state.lua"), "t", {})
    if not chunk then
        return {}
    end
    local ok, t = pcall(chunk)
    if ok and type(t) == "table" then
        return t
    end
    return {}
end

---Atomic write (tmp + rename). Returns false if the directory does not exist yet.
---@param t table
---@return boolean
function M.save(t)
    local tmp = M.path("state.lua.tmp")
    local f = io.open(tmp, "w")
    if not f then
        return false
    end
    f:write("-- hyprdesk runtime state, rewritten on every change\nreturn ", serialize(t, 0), "\n")
    f:close()
    return os.rename(tmp, M.path("state.lua")) and true or false
end

return M
