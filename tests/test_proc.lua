-- SPDX-License-Identifier: GPL-3.0-or-later
local T = require("t")
local proc = require("hyprdesk.proc")
local state = require("hyprdesk.state")

T.test("quote leaves safe words alone and escapes the rest", function()
    T.eq(proc.quote("cmatrix"), "cmatrix")
    T.eq(proc.quote("--margin-top=108"), "--margin-top=108")
    T.eq(proc.quote("hyprdesk:clip@eDP-1"), "hyprdesk:clip@eDP-1")
    T.eq(proc.quote(42), "42")
    T.eq(proc.quote(""), "''")
    T.eq(proc.quote("a b"), "'a b'")
    T.eq(proc.quote("it's"), [['it'\''s']])
    T.eq(proc.quote("$HOME"), "'$HOME'")
    T.eq(proc.quote("~/x"), "'~/x'")
    T.eq(proc.quote("a;rm -rf /"), "'a;rm -rf /'")
    T.eq(proc.quote("=x"), "'=x'")
end)

T.test("quoted strings survive sh unchanged", function()
    local nasty = { "a b", "it's", "$(id)", "`id`", "a\nb", "\\", "\"", "*", "-n" }
    for _, s in ipairs(nasty) do
        local p = io.popen("printf '%s' " .. proc.quote(s))
        local got = (p --[[@as file*]]):read("a")
        p:close()
        T.eq(got, s, "round trip of " .. s)
    end
end)

T.test("argv and script", function()
    T.eq(proc.argv({ "kill", "-STOP", "--", "-12" }), "kill -STOP -- -12")
    local s = proc.script({ "a", "b &" }, "/run/x", "/run/x/log")
    T.eq(s, "test -d /run/x || mkdir -p /run/x\n{\na\nb &\n} >>/run/x/log 2>&1")
end)

T.test("hash is stable fnv-1a", function()
    T.eq(proc.hash(""), "811c9dc5")
    T.eq(proc.hash("a"), "e40c292c")
    T.eq(proc.hash("foobar"), "bf9cf968")
end)

T.test("canon sorts keys", function()
    T.eq(proc.canon({ b = 1, a = { 2, "x" } }), '{a={1=2,2="x"},b=1}')
end)

T.test("signals", function()
    T.eq(proc.signal_group(1234, "STOP"), "kill -STOP -- -1234")
    T.eq(proc.terminate_group(7), "kill -TERM -- -7; kill -CONT -- -7")
end)

T.test("state.lua round trip", function()
    local t = { version = 1, instances = { ["a@eDP-1"] = { pid = 5, state = "paused", geo = "1,2 3x4" } }, flags = { idle = true }, list = { 1, 2 } }
    T.ok(state.save(t))
    T.eq(state.load(), t)
end)

T.test("state.lua is loaded without access to globals", function()
    local f = assert(io.open(state.path("state.lua"), "w"))
    f:write("return { x = os and 1 or 2 }")
    f:close()
    T.eq(state.load(), { x = 2 }, "no os in the environment")
    f = assert(io.open(state.path("state.lua"), "w"))
    f:write("return { x = os.getenv('HOME') }")
    f:close()
    T.eq(state.load(), {}, "a chunk that fails yields {}")
end)

T.test("proc_stat parses comm with spaces and parens", function()
    local orig = state.read_file
    state.read_file = function()
        return "42 (my (odd) prog) S 1 42 42 0 -1 4194560 100 0 0 0 5 6 0 0 20 0 1 0 98765 1000 10 18446744073709551615"
    end
    local st = state.proc_stat(42)
    state.read_file = orig
    T.eq(st, { state = "S", pgrp = 42, starttime = 98765 })
end)

T.test("proc_stat and probe on a real process", function()
    -- the test runner itself: alive, but without the HYPRDESK mark
    local f = assert(io.open("/proc/self/stat"))
    local pid = tonumber(f:read("a"):match("^(%d+)"))
    f:close()
    local st = state.proc_stat(pid)
    T.ok(st and st.starttime and st.starttime > 0)
    -- probe/alive may be replaced by the fake in other tests; use the module's file reader
    T.eq(state.proc_env(pid).HYPRDESK_INSTANCE, nil)
end)
