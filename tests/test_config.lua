-- SPDX-License-Identifier: GPL-3.0-or-later
local T = require("t")
local desk = require("hyprdesk")
local config = require("hyprdesk.config")

local BOX = { x = 0, y = 0, w = 10, h = 10 }

T.test("declaration order and z", function()
    local cfg = config.normalize({ elements = {
        c = desk.term({ cmd = "c", box = BOX }),
        a = desk.term({ cmd = "a", box = BOX, z = 5 }),
        b = desk.term({ cmd = "b", box = BOX }),
    }, wallpaper = desk.wallpaper({ src = "/w.png" }) })
    T.eq(cfg.errors, {})
    -- constructors run in source order: c, a, b, then the wallpaper; explicit z sorts last
    T.eq(cfg.order, { "c", "b", "wallpaper", "a" })
end)

T.test("defaults: common and per kind; element fields win", function()
    local cfg = config.normalize({
        defaults = { restart = "always", term = { font_size = 9 } },
        elements = {
            a = desk.term({ cmd = "a", box = BOX }),
            b = desk.term({ cmd = "b", box = BOX, restart = "never", font_size = 12 }),
        },
    })
    T.eq(cfg.errors, {})
    T.eq(cfg.elements.a.restart, "always")
    T.eq(cfg.elements.b.restart, "never")
    T.contains(table.concat(cfg.elements.a.profile.overrides, " "), "font_size=9")
    T.contains(table.concat(cfg.elements.b.profile.overrides, " "), "font_size=12")
end)

T.test("common fields get defaults", function()
    local cfg = config.normalize({ elements = { a = desk.term({ cmd = "a", box = BOX, tags = { "x" } }) } })
    local s = cfg.elements.a
    T.eq({ s.layer, s.animation, s.inactive, s.restart, s.rules, s.enabled, s.prestart },
        { "bottom", "fade", "hide", "on-failure", true, true, false })
    T.eq(s.tags, { x = true })
end)

T.test("bad ids, raw tables, reserved names, wallpaper misplaced", function()
    local cfg = config.normalize({ elements = {
        ["Bad Id"] = desk.term({ cmd = "a", box = BOX }),
        raw = { cmd = "a", box = BOX },
        all = desk.term({ cmd = "a", box = BOX }),
        wp = desk.wallpaper({ src = "/a.png" }),
    } })
    table.sort(cfg.errors)
    T.eq(#cfg.errors, 4)
    T.contains(cfg.errors[1], "element id \"all\" is reserved")
    T.contains(cfg.errors[2], "element id Bad Id")
    T.contains(cfg.errors[3], "element raw: build it with desk.term")
    T.contains(cfg.errors[4], "element wp: the wallpaper goes into")
end)

T.test("later features warn, unknown options warn", function()
    local cfg = config.normalize({
        elements = { a = desk.term({ cmd = "a", box = BOX, glass = true }) },
        scenes = { day = { "a" } },
        colour = "red",
    })
    T.eq(cfg.errors, {})
    local w = table.concat(cfg.warnings, "\n")
    T.contains(w, "glass arrives in v0.2")
    T.contains(w, "scenes arrive in v0.2")
    T.contains(w, "unknown option colour")
end)

T.test("constructors copy the table", function()
    local t = { cmd = "a", box = BOX }
    local e = desk.term(t)
    e.cmd = "b"
    T.eq(t.cmd, "a")
end)

T.test("register_kind adds a kind", function()
    local make = desk.register_kind("clockface", {
        validate = function(spec) return spec end,
        restart_key = function() return "k" end,
        spawn = function() return "true" end,
        stop = function() return "true" end,
    })
    local cfg = config.normalize({ elements = { c = make({ box = BOX }) } })
    T.eq(cfg.errors, {})
    T.eq(cfg.elements.c.kind, "clockface")
    T.raises(function() desk.register_kind("x y", {}) end, "bad kind name")
    T.raises(function() desk.register_kind("broken", { validate = function() end }) end, "restart_key must be a function")
end)
