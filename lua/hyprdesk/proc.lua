-- SPDX-License-Identifier: GPL-3.0-or-later
-- Shell quoting, command assembly and small string helpers.
-- Every value that ends up in a shell command goes through M.quote / M.argv.

local M = {}

local SAFE = "^[%w%-%./_=:@,+%%]+$"

---Quote a value for POSIX sh.
---@param s string|number
---@return string
function M.quote(s)
    s = tostring(s)
    if s:match(SAFE) and s:sub(1, 1) ~= "=" then
        return s
    end
    return "'" .. (s:gsub("'", [['\'']])) .. "'"
end

---Join an argv array into a shell-safe command line.
---@param argv (string|number)[]
---@return string
function M.argv(argv)
    local out = {}
    for i, a in ipairs(argv) do
        out[i] = M.quote(a)
    end
    return table.concat(out, " ")
end

---Expand a leading "~" with $HOME.
---@param path string
---@return string
function M.expand(path)
    if path == "~" or path:sub(1, 2) == "~/" then
        return (os.getenv("HOME") or "~") .. path:sub(2)
    end
    return path
end

---Join command fragments into one sh script. Fragments run in order, one per line, so a
---fragment may end with "&". Output of the whole script is appended to `log`.
---@param fragments string[]
---@param dir string runtime directory, created if missing
---@param log string
---@return string
function M.script(fragments, dir, log)
    -- The directory must exist before the redirection below is opened. Do not start the
    -- script with "[": hl.exec_cmd takes a leading "[…]" for exec rules and eats it.
    local lines = { "test -d " .. M.quote(dir) .. " || mkdir -p " .. M.quote(dir), "{" }
    for _, f in ipairs(fragments) do
        lines[#lines + 1] = f
    end
    lines[#lines + 1] = "} >>" .. M.quote(log) .. " 2>&1"
    return table.concat(lines, "\n")
end

---FNV-1a 32-bit hash as 8 hex digits. Stable across runs; used for restart keys and profiles.
---@param s string
---@return string
function M.hash(s)
    local h = 0x811c9dc5
    for i = 1, #s do
        h = ((h ~ s:byte(i)) * 0x01000193) & 0xffffffff
    end
    return string.format("%08x", h)
end

---Deterministic text form of a value (sorted keys). Used for hashing specs.
---@param v any
---@return string
function M.canon(v)
    local t = type(v)
    if t == "table" then
        local keys = {}
        for k in pairs(v) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)
        local parts = {}
        for _, k in ipairs(keys) do
            parts[#parts + 1] = tostring(k) .. "=" .. M.canon(v[k])
        end
        return "{" .. table.concat(parts, ",") .. "}"
    elseif t == "string" then
        return string.format("%q", v)
    elseif t == "function" then
        return "<fn>"
    end
    return tostring(v)
end

---Signal a whole process group (our programs are session leaders: pgid = pid).
---@param pid integer
---@param sig string "STOP" | "CONT" | "TERM" | "KILL"
---@return string
function M.signal_group(pid, sig)
    return ("kill -%s -- -%d"):format(sig, pid)
end

---Signal one process (not its group). `sig` is a name kill(1) knows: USR1, RTMIN+1…
---@param pid integer
---@param sig string
---@return string
function M.signal(pid, sig)
    return ("kill -s %s %d"):format(sig, pid)
end

---Stop a process group, waking it first if it is frozen (a stopped process would not act
---on SIGTERM until SIGCONT).
---@param pid integer
---@return string
function M.terminate_group(pid)
    return M.signal_group(pid, "TERM") .. "; " .. M.signal_group(pid, "CONT")
end

---Lower-case file extension without the dot ("" if none).
---@param path string
---@return string
function M.ext(path)
    local e = path:match("%.([%w]+)$")
    return e and e:lower() or ""
end

return M
