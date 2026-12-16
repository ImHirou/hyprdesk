-- SPDX-License-Identifier: GPL-3.0-or-later
-- Test runner: lua tests/run.lua [pattern]
-- Runs on plain Lua 5.5 (the same version Hyprland embeds) with a fake `hl`.

local root = (arg and arg[0] or ""):match("^(.*)/tests/run%.lua$") or "."
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. root .. "/tests/?.lua;" .. package.path

local T = require("t")

-- isolated runtime dir for state.lua and the log
local tmp = os.tmpname()
os.remove(tmp)
os.execute("mkdir -p " .. tmp)
require("hyprdesk.state").dir = tmp

local filter = arg[1]
local files = {}
local p = io.popen("ls " .. root .. "/tests/test_*.lua")
for f in (p --[[@as file*]]):lines() do
    files[#files + 1] = f
end
p:close()

for _, f in ipairs(files) do
    T.file = f:match("([^/]+)%.lua$")
    dofile(f)
end

local passed, failed = 0, 0
for _, t in ipairs(T.tests) do
    local name = t.file .. ": " .. t.name
    if not filter or name:find(filter, 1, true) then
        -- fresh runtime dir contents for every test
        os.execute("rm -f " .. tmp .. "/*")
        local ok, err = xpcall(t.fn, debug.traceback)
        if ok then
            passed = passed + 1
        else
            failed = failed + 1
            io.write("FAIL ", name, "\n  ", tostring(err):gsub("\n", "\n  "), "\n")
        end
    end
end
os.execute("rm -rf " .. tmp)
io.write(("%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
