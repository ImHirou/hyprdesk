-- SPDX-License-Identifier: GPL-3.0-or-later
-- Tiny test helpers: T.test(name, fn), T.eq, T.ok, T.raises, T.contains.

local T = { tests = {}, file = "?" }

function T.test(name, fn)
    T.tests[#T.tests + 1] = { name = name, fn = fn, file = T.file }
end

local function show(v, depth)
    depth = depth or 0
    if type(v) == "table" and depth < 3 then
        local keys = {}
        for k in pairs(v) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)
        local parts = {}
        for _, k in ipairs(keys) do
            parts[#parts + 1] = tostring(k) .. "=" .. show(v[k], depth + 1)
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    elseif type(v) == "string" then
        return string.format("%q", v)
    end
    return tostring(v)
end
T.show = show

local function deep_eq(a, b)
    if type(a) ~= type(b) then
        return false
    end
    if type(a) ~= "table" then
        return a == b
    end
    for k, v in pairs(a) do
        if not deep_eq(v, b[k]) then
            return false
        end
    end
    for k in pairs(b) do
        if a[k] == nil then
            return false
        end
    end
    return true
end

function T.eq(got, want, msg)
    if not deep_eq(got, want) then
        error(("%s\n  want: %s\n  got:  %s"):format(msg or "not equal", show(want), show(got)), 2)
    end
end

function T.ok(v, msg)
    if not v then
        error(msg or "expected a true value", 2)
    end
end

function T.raises(fn, pattern)
    local ok, err = pcall(fn)
    if ok then
        error("expected an error" .. (pattern and (" matching " .. pattern) or ""), 2)
    end
    if pattern and not tostring(err):find(pattern) then
        error(("error %q does not match %q"):format(tostring(err), pattern), 2)
    end
end

function T.contains(s, needle, msg)
    if type(s) ~= "string" or not s:find(needle, 1, true) then
        error(("%s\n  %s\n  does not contain %s"):format(msg or "missing substring", show(s), show(needle)), 2)
    end
end

function T.not_contains(s, needle, msg)
    if type(s) == "string" and s:find(needle, 1, true) then
        error(("%s\n  %s\n  contains %s"):format(msg or "unexpected substring", show(s), show(needle)), 2)
    end
end

return T
