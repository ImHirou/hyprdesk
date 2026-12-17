-- SPDX-License-Identifier: GPL-3.0-or-later
-- Validation and normalization of desk.setup(opts). Bad parts are reported and skipped;
-- the valid rest still runs.

local drivers = require("hyprdesk.drivers")
local palette = require("hyprdesk.palette")
local card = require("hyprdesk.card")

local M = {}

---@class hyprdesk.Config
---@field monitor string|nil
---@field elements table<string, table>  id → normalized spec (spec.kind, spec.id, spec.seq)
---@field order string[]                 ids in declaration order
---@field rules table[]
---@field scenes table<string, {ids: string[], wallpaper: string|false|nil}>|nil  nil → one scene with everything
---@field default_scene any
---@field scene_rules any
---@field failed table<string, boolean>  element ids that did not validate (already reported)
---@field kitty {config: string}
---@field palette hyprdesk.Palette
---@field debug boolean
---@field bin string|nil
---@field errors string[]
---@field warnings string[]

local KIND_KEY = "__hyprdesk_kind"
local SEQ_KEY = "__hyprdesk_seq"
M.KIND_KEY = KIND_KEY

local seq = 0

---Stamp a user table as an element of `kind`. Remembers declaration order.
---@param kind string
---@param spec table
---@return table
function M.element(kind, spec)
    if type(spec) ~= "table" then
        error(("desk.%s expects a table"):format(kind), 3)
    end
    seq = seq + 1
    local e = {}
    for k, v in pairs(spec) do
        e[k] = v
    end
    e[KIND_KEY] = kind
    e[SEQ_KEY] = seq
    return e
end

local TOP_KEYS = {
    elements = true, wallpaper = true, scenes = true, default_scene = true, scene_rules = true,
    rules = true, palette = true, monitor = true, defaults = true, kitty = true, debug = true, bin = true,
}

local COMMON = {
    layer = { "bottom", "background" },
    animation = { "fade", "slide", "popin", "none" },
    inactive = { "hide", "stop" },
    restart = { "on-failure", "always", "never" },
}

---`glass = true | { tint = "#RRGGBB", alpha = 0.25 }` → { tint?, alpha } or false (SPEC §9.1).
---@param g any
---@return {tint: string|nil, alpha: number}|false
function M.glass(g)
    if g == nil or g == false then
        return false
    end
    if g == true then
        return { alpha = 0.25 }
    end
    if type(g) ~= "table" then
        error("glass must be true or { tint = \"#RRGGBB\", alpha = 0.25 }", 0)
    end
    for k in pairs(g) do
        if k ~= "tint" and k ~= "alpha" then
            error("glass: unknown field " .. tostring(k), 0)
        end
    end
    local alpha = g.alpha == nil and 0.25 or g.alpha
    if type(alpha) ~= "number" or alpha < 0 or alpha > 1 then
        error("glass.alpha must be a number 0–1", 0)
    end
    local tint = g.tint
    if tint ~= nil and (type(tint) ~= "string" or not tint:match("^#%x%x%x%x%x%x$")) then
        error("glass.tint must be a color \"#RRGGBB\"", 0)
    end
    return { tint = tint and tint:upper() or nil, alpha = alpha }
end

local function copy(t)
    local c = {}
    for k, v in pairs(t) do
        c[k] = v
    end
    return c
end

---@param spec table
---@param defaults table
---@param kind string
---@return table
local function with_defaults(spec, defaults, kind)
    local out = {}
    for k, v in pairs(defaults) do
        if type(k) == "string" and not drivers.get(k) then
            out[k] = v
        end
    end
    if type(defaults[kind]) == "table" then
        for k, v in pairs(defaults[kind]) do
            out[k] = v
        end
    end
    for k, v in pairs(spec) do
        out[k] = v
    end
    return out
end

---@param spec table
---@param id string
---@param cfg hyprdesk.Config
local function normalize_common(spec, id, cfg)
    spec.id = id
    for field, allowed in pairs(COMMON) do
        spec[field] = drivers.enum(spec, field, allowed, allowed[1])
    end
    if spec.kind == "wallpaper" then
        spec.layer = "background"
    elseif spec.box == nil then
        error("box is required", 0)
    end
    local tags = {}
    if spec.tags ~= nil then
        if type(spec.tags) ~= "table" then
            error("tags must be an array of strings", 0)
        end
        for _, t in ipairs(spec.tags) do
            if type(t) ~= "string" or not t:match("^[%w_%-]+$") then
                error("tags: bad tag " .. tostring(t), 0)
            end
            tags[t] = true
        end
    end
    spec.tags = tags
    if spec.rules == nil then
        spec.rules = true
    end
    if spec.enabled == nil then
        spec.enabled = true
    end
    if spec.prestart == nil then
        -- a frozen wallpaper beats an empty background behind translucent windows
        spec.prestart = spec.kind == "wallpaper"
    end
    spec.prestart = spec.prestart and true or false
    spec.glass = M.glass(spec.glass)
    if spec.glass and spec.kind == "wallpaper" then
        cfg.warnings[#cfg.warnings + 1] = ("%s: glass has no effect on a wallpaper"):format(id)
        spec.glass = false
    end
    if spec.z ~= nil and math.type(spec.z) ~= "integer" then
        error("z must be an integer", 0)
    end
    spec.card = card.validate(spec.card)
    if spec.card and spec.kind == "wallpaper" then
        cfg.warnings[#cfg.warnings + 1] = ("%s: card has no effect on a wallpaper"):format(id)
        spec.card = false
    end
end

---Structure of `scenes`: member ids and wallpapers. Names, rules and the default scene are
---checked by scenes.lua. A scene's own wallpaper becomes the element "wallpaper.<scene>".
---@param opts table
---@param cfg hyprdesk.Config
---@param found {id: string, e: table}[]
---@param walls table<table, string>
function M.scenes(opts, cfg, found, walls)
    cfg.default_scene, cfg.scene_rules = opts.default_scene, opts.scene_rules
    if opts.scenes == nil then
        return
    end
    if type(opts.scenes) ~= "table" then
        cfg.errors[#cfg.errors + 1] = "scenes must be a table { name = { \"id\", … }, … }"
        return
    end
    cfg.scenes = {}
    local names = {}
    for name in pairs(opts.scenes) do
        names[#names + 1] = name
    end
    table.sort(names, function(a, b)
        return tostring(a) < tostring(b)
    end)
    for _, name in ipairs(names) do
        local s = opts.scenes[name]
        local what = "scene " .. tostring(name)
        if type(name) ~= "string" or not name:match("^[a-z0-9_%-]+$") then
            cfg.errors[#cfg.errors + 1] = what .. ": use lowercase letters, digits, _ and - in scene names"
        elseif name == "auto" then
            cfg.errors[#cfg.errors + 1] = "scene name \"auto\" is reserved (desk.scene(\"auto\") returns to automatic choice)"
        elseif type(s) ~= "table" then
            cfg.errors[#cfg.errors + 1] = what .. ": expected a list of element ids { \"clip\", \"matrix\", … }"
        else
            local sc = { ids = {} }
            local n = #s
            for k, v in pairs(s) do
                if math.type(k) == "integer" and k >= 1 and k <= n then
                    if type(v) ~= "string" then
                        cfg.errors[#cfg.errors + 1] = ("%s: element ids are strings, got %s"):format(what, type(v))
                    end
                elseif k == "wallpaper" then
                    if v == false then
                        sc.wallpaper = false
                    elseif type(v) == "table" and v[KIND_KEY] == "wallpaper" then
                        local wid = walls[v]
                        if not wid then
                            wid = "wallpaper." .. name
                            walls[v] = wid
                            found[#found + 1] = { id = wid, e = v }
                        end
                        sc.wallpaper = wid
                    else
                        cfg.errors[#cfg.errors + 1] = what .. ": wallpaper must be desk.wallpaper{ … } or false"
                    end
                else
                    cfg.warnings[#cfg.warnings + 1] = ("%s: unknown field %s"):format(what, tostring(k))
                end
            end
            for _, v in ipairs(s) do
                if type(v) == "string" then
                    sc.ids[#sc.ids + 1] = v
                end
            end
            cfg.scenes[name] = sc
        end
    end
end

---@param opts any
---@return hyprdesk.Config
function M.normalize(opts)
    ---@type hyprdesk.Config
    local cfg = {
        elements = {}, order = {}, rules = {}, kitty = { config = "user" }, palette = palette.normalize("kitty"),
        debug = false, errors = {}, warnings = {}, failed = {},
    }
    if type(opts) ~= "table" then
        cfg.errors[1] = "setup() expects a table"
        return cfg
    end
    for k in pairs(opts) do
        if not TOP_KEYS[k] then
            cfg.warnings[#cfg.warnings + 1] = ("unknown option %s"):format(tostring(k))
        end
    end
    if opts.monitor ~= nil and type(opts.monitor) ~= "string" then
        cfg.errors[#cfg.errors + 1] = "monitor must be a name or \"desc:…\""
    else
        cfg.monitor = opts.monitor
    end
    cfg.debug = opts.debug and true or false
    if opts.bin ~= nil then
        cfg.bin = tostring(opts.bin)
    end
    if opts.kitty ~= nil then
        if type(opts.kitty) ~= "table" or (opts.kitty.config ~= nil and type(opts.kitty.config) ~= "string") then
            cfg.errors[#cfg.errors + 1] = "kitty must be { config = \"user\" | \"none\" | path }"
        else
            cfg.kitty.config = opts.kitty.config or "user"
        end
    end
    local pok, p = pcall(palette.normalize, opts.palette)
    if pok then
        cfg.palette = p
    else
        cfg.errors[#cfg.errors + 1] = tostring(p) .. "; using \"kitty\""
    end
    local defaults = opts.defaults or {}
    if type(defaults) ~= "table" then
        cfg.errors[#cfg.errors + 1] = "defaults must be a table"
        defaults = {}
    end

    local found = {}
    local elements = opts.elements or {}
    if type(elements) ~= "table" then
        cfg.errors[#cfg.errors + 1] = "elements must be a table { id = desk.term{…}, … }"
        elements = {}
    end
    for id, e in pairs(elements) do
        if type(id) ~= "string" or not id:match("^[a-z0-9_%-]+$") then
            cfg.errors[#cfg.errors + 1] = ("element id %s: use lowercase letters, digits, _ and -"):format(tostring(id))
        elseif id == "all" or id == "wallpaper" then
            cfg.errors[#cfg.errors + 1] = ("element id %q is reserved"):format(id)
        elseif type(e) ~= "table" or not e[KIND_KEY] then
            cfg.errors[#cfg.errors + 1] = ("element %s: build it with desk.term/ascii/image/video{…}"):format(id)
        elseif e[KIND_KEY] == "wallpaper" then
            cfg.errors[#cfg.errors + 1] = ("element %s: the wallpaper goes into setup{ wallpaper = … }"):format(id)
        else
            found[#found + 1] = { id = id, e = e }
        end
    end
    -- wallpaper table → element id; a table used by several scenes is one element
    local walls = {}
    if opts.wallpaper ~= nil then
        local w = opts.wallpaper
        if type(w) ~= "table" or w[KIND_KEY] ~= "wallpaper" then
            cfg.errors[#cfg.errors + 1] = "wallpaper: build it with desk.wallpaper{ src = … }"
        else
            found[#found + 1] = { id = "wallpaper", e = w }
            walls[w] = "wallpaper"
        end
    end
    M.scenes(opts, cfg, found, walls)
    table.sort(found, function(a, b)
        return (a.e[SEQ_KEY] or 0) < (b.e[SEQ_KEY] or 0)
    end)

    for _, f in ipairs(found) do
        local kind = f.e[KIND_KEY]
        local driver = drivers.get(kind)
        local raw = copy(f.e)
        raw[KIND_KEY], raw[SEQ_KEY] = nil, nil
        local spec = with_defaults(raw, defaults, kind)
        spec.kind = kind
        spec.seq = f.e[SEQ_KEY] or 0
        local ok, err = pcall(function()
            if not driver then
                error("unknown kind " .. tostring(kind), 0)
            end
            normalize_common(spec, f.id, cfg)
            spec = driver.validate(spec, cfg) or spec
        end)
        if ok then
            cfg.elements[f.id] = spec
            cfg.order[#cfg.order + 1] = f.id
        else
            cfg.failed[f.id] = true
            cfg.errors[#cfg.errors + 1] = ("element %s: %s"):format(f.id, tostring(err))
        end
    end
    -- explicit z first, then declaration order
    table.sort(cfg.order, function(a, b)
        local ea, eb = cfg.elements[a], cfg.elements[b]
        local za, zb = ea.z or 0, eb.z or 0
        if za ~= zb then
            return za < zb
        end
        return ea.seq < eb.seq
    end)

    if opts.rules ~= nil and type(opts.rules) ~= "table" then
        cfg.errors[#cfg.errors + 1] = "rules must be an array"
    else
        cfg.rules = opts.rules or {}
    end
    return cfg
end

return M
