-- SPDX-License-Identifier: GPL-3.0-or-later
-- Scenes (SPEC §7): named sets of elements, each with the base wallpaper or its own.
-- Which scene is active: manual choice → scene_rules top to bottom → default_scene.
-- Pure logic: the context snapshot comes from the engine.

local policy = require("hyprdesk.policy")

local M = {}

M.IMPLICIT = "default"

---@class hyprdesk.SceneRule
---@field index integer
---@field cond hyprdesk.Cond
---@field scene string
---@field desc string

---@class hyprdesk.Scenes
---@field names string[]                              sorted
---@field members table<string, table<string, boolean>>  scene → element ids (with its wallpaper)
---@field wallpaper table<string, string|false>       scene → wallpaper element id, false = none
---@field default string
---@field rules hyprdesk.SceneRule[]
---@field needs table<string, boolean>               what the scene rules look at (time, battery…)
---@field implicit boolean                           no `scenes` in the config: one scene with everything
local Scenes = {}
Scenes.__index = Scenes

local function describe(v)
    if type(v) == "string" then
        return v
    elseif type(v) == "function" then
        return "<function>"
    elseif type(v) == "table" then
        local k, x = next(v)
        if math.type(k) == "integer" then
            local parts = {}
            for _, e in ipairs(v) do
                parts[#parts + 1] = describe(e)
            end
            return "{" .. table.concat(parts, ", ") .. "}"
        end
        return "{" .. tostring(k) .. "=" .. describe(x) .. "}"
    end
    return tostring(v)
end

---@param cfg hyprdesk.Config
---@return hyprdesk.Scenes, string[] errors, string[] warnings
function M.new(cfg)
    local self = setmetatable({
        names = {}, members = {}, wallpaper = {}, rules = {}, needs = {}, implicit = cfg.scenes == nil,
    }, Scenes)
    local errors, warnings = {}, {}
    local base = cfg.elements.wallpaper and "wallpaper" or false

    if self.implicit then
        local set = {}
        for _, id in ipairs(cfg.order) do
            set[id] = true
        end
        self.names[1] = M.IMPLICIT
        self.members[M.IMPLICIT] = set
        self.wallpaper[M.IMPLICIT] = base
        self.default = M.IMPLICIT
        for _, k in ipairs({ "default_scene", "scene_rules" }) do
            if cfg[k] ~= nil then
                warnings[#warnings + 1] = k .. ": there are no scenes (setup{ scenes = … }), ignored"
            end
        end
        return self, errors, warnings
    end

    local used = {}
    for name, sc in pairs(cfg.scenes --[[@as table]]) do
        self.names[#self.names + 1] = name
        local set = {}
        for _, id in ipairs(sc.ids) do
            if id == "wallpaper" or id:match("^wallpaper%.") then
                warnings[#warnings + 1] = ("scene %s: the wallpaper goes into { wallpaper = desk.wallpaper{…} }, not the list"):format(name)
            elseif cfg.elements[id] then
                set[id] = true
                used[id] = true
            elseif not cfg.failed[id] then
                warnings[#warnings + 1] = ("scene %s: no element %q"):format(name, id)
            end
        end
        local wall = sc.wallpaper
        if wall == nil then
            wall = base
        elseif wall and not cfg.elements[wall] then
            wall = false -- its validation failed (reported already)
        end
        if wall then
            set[wall] = true
            used[wall] = true
        end
        self.members[name] = set
        self.wallpaper[name] = wall
    end
    table.sort(self.names)
    if #self.names == 0 then
        errors[#errors + 1] = "scenes: no valid scene; showing all elements"
        self.implicit = true
        local set = {}
        for _, id in ipairs(cfg.order) do
            set[id] = true
        end
        self.names[1] = M.IMPLICIT
        self.members[M.IMPLICIT] = set
        self.wallpaper[M.IMPLICIT] = base
        self.default = M.IMPLICIT
        return self, errors, warnings
    end
    for _, id in ipairs(cfg.order) do
        if not used[id] then
            warnings[#warnings + 1] = id == "wallpaper" and "the base wallpaper is in no scene (every scene has its own)"
                or ("element %s is in no scene and never shows"):format(id)
        end
    end

    local d = cfg.default_scene
    if d == nil then
        self.default = self.names[1]
    elseif type(d) == "string" and self.members[d] then
        self.default = d
    else
        errors[#errors + 1] = ("default_scene: no scene %s (scenes: %s)"):format(describe(d), table.concat(self.names, ", "))
        self.default = self.names[1]
    end

    local rules = cfg.scene_rules
    if rules ~= nil and type(rules) ~= "table" then
        errors[#errors + 1] = "scene_rules must be a list { { when = …, scene = \"name\" }, … }"
        rules = {}
    end
    for i, r in ipairs(rules or {}) do
        local what = "scene_rules[" .. i .. "]"
        local ok, err = pcall(function()
            if type(r) ~= "table" then
                error(what .. ": expected { when = …, scene = \"name\" }", 0)
            end
            for k in pairs(r) do
                if k ~= "when" and k ~= "scene" then
                    error(what .. ": unknown field " .. tostring(k), 0)
                end
            end
            if r.when == nil then
                error(what .. ": missing when", 0)
            end
            if type(r.scene) ~= "string" or not self.members[r.scene] then
                error(("%s: no scene %s (scenes: %s)"):format(what, describe(r.scene), table.concat(self.names, ", ")), 0)
            end
            local needs = {}
            local cond = policy.compile_cond(r.when, needs, what .. ".when")
            if needs.covered then
                error(what .. ": \"covered\" looks at one element and cannot choose a scene", 0)
            end
            for k in pairs(needs) do
                self.needs[k] = true
            end
            self.rules[#self.rules + 1] = {
                index = i, cond = cond, scene = r.scene, desc = describe(r.when) .. " → " .. r.scene,
            }
        end)
        if not ok then
            errors[#errors + 1] = tostring(err)
        end
    end
    return self, errors, warnings
end

---@param name any
---@return boolean
function Scenes:has(name)
    return type(name) == "string" and self.members[name] ~= nil
end

---The scene that should be active now, and why ("manual", "rule #2", "default").
---@param ctx hyprdesk.Ctx
---@param manual string|nil
---@return string scene, string why
function Scenes:choose(ctx, manual)
    if manual and self.members[manual] then
        return manual, "manual"
    end
    for _, r in ipairs(self.rules) do
        ---@diagnostic disable-next-line: param-type-mismatch
        if r.cond(ctx, nil) then -- scene rules look at no element
            return r.scene, "rule #" .. r.index
        end
    end
    return self.default, "default"
end

---@param scene string
---@param element string
---@return boolean
function Scenes:contains(scene, element)
    local set = self.members[scene]
    return set ~= nil and set[element] == true
end

return M
