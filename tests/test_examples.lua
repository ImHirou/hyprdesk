-- SPDX-License-Identifier: GPL-3.0-or-later
-- The examples must load without config errors.
local T = require("t")
local F = require("fake_hl")

local root = (arg and arg[0] or ""):match("^(.*)/tests/run%.lua$") or "."

for _, name in ipairs({ "minimal", "desk", "dev-scene", "scenes" }) do
    T.test("examples/" .. name .. ".lua loads cleanly", function()
        local fake = F.install()
        local r = dofile(root .. "/examples/" .. name .. ".lua")
        if type(r) == "table" then
            require("hyprdesk").setup(r)
        end
        local f = io.open(require("hyprdesk.state").path("log"))
        local log = f and f:read("a") or ""
        if f then
            f:close()
        end
        T.not_contains(log, "config error", "no config errors")
        T.not_contains(log, "WARN", "no warnings")
        T.eq(fake.notifications, {})
    end)
end
