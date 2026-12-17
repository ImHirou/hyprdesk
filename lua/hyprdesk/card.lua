-- SPDX-License-Identifier: GPL-3.0-or-later
-- Cards (SPEC §9.2): a rounded box with a fill, a border and a shadow around an element.
--   validate — the config's `card = …` → a spec whose colors may still be palette names;
--   resolve  — palette colors → concrete values (nil while the palette is not known yet);
--   args     — command-line arguments of hyprdesk-media --card and hyprdesk-card.
-- The element's box is the card. The content (video, picture, terminal) sits inside the
-- border and the padding; the shadow lies outside the box and does not take layout space.

local palette = require("hyprdesk.palette")
local proc = require("hyprdesk.proc")

local M = {}

M.RADIUS = 12
M.BORDER = { 1, "accent" }
M.SHADOW_COLOR = "#00000080"
M.FILL = "background"
M.ALPHA = 0.35
-- text must not touch the border; a video or a picture fills the card
M.PADDING = { kitty = 8, media = 0 }

---@class hyprdesk.CardSpec
---@field radius number
---@field padding number|nil                   nil → per host (M.PADDING)
---@field border {[1]: number, [2]: string}|false
---@field shadow {[1]: number, [2]: string}|false
---@field fill string|nil                      nil → glass tint, else M.FILL
---@field alpha number|nil                     nil → glass alpha, else M.ALPHA

---@class hyprdesk.Card
---@field radius number
---@field padding number
---@field border number         width, 0: none
---@field border_color? string  "#RRGGBBAA"
---@field shadow number         size, 0: none
---@field shadow_color? string
---@field fill? string          "#RRGGBBAA"
---@field alpha number          of the fill
---@field pending? boolean      a palette color is not known yet: colors are missing

local FIELDS = { radius = true, padding = true, border = true, shadow = true, fill = true, alpha = true }

---@param v any
---@param what string
---@return number
local function size(v, what)
    if type(v) ~= "number" or v < 0 or v > 200 then
        error(what .. " must be a number 0–200", 0)
    end
    return v
end

---@param v any
---@param what string
---@return string
local function color(v, what)
    if palette.is_color(v) then
        return v:upper()
    end
    if palette.is_name(v) then
        return v
    end
    error(what .. " must be \"#RRGGBB\", \"#RRGGBBAA\" or a palette color (accent, background, color5…)", 0)
end

---false | size | { size, color }
---@param v any
---@param what string
---@param default_color string
---@return {[1]: number, [2]: string}|false
local function size_color(v, what, default_color)
    if v == nil or v == false then
        return false
    end
    local s, c
    if type(v) == "number" then
        s, c = v, default_color
    elseif type(v) == "table" then
        s, c = v[1], v[2] or default_color
    else
        error(what .. " must be false, a size or { size, color }", 0)
    end
    s = size(s, what)
    if s == 0 then
        return false
    end
    return { s, color(c, what .. " color") }
end

---`card = true | { radius, padding, border, shadow, fill, alpha }` → hyprdesk.CardSpec or false.
---@param c any
---@return hyprdesk.CardSpec|false
function M.validate(c)
    if c == nil or c == false then
        return false
    end
    if c == true then
        c = {}
    end
    if type(c) ~= "table" then
        error("card must be true or { radius, padding, border, shadow, fill, alpha }", 0)
    end
    for k in pairs(c) do
        if not FIELDS[k] then
            error("card: unknown field " .. tostring(k), 0)
        end
    end
    if c.alpha ~= nil and (type(c.alpha) ~= "number" or c.alpha < 0 or c.alpha > 1) then
        error("card.alpha must be a number 0–1", 0)
    end
    return {
        radius = c.radius == nil and M.RADIUS or size(c.radius, "card.radius"),
        padding = c.padding ~= nil and size(c.padding, "card.padding") or nil,
        border = c.border == nil and { M.BORDER[1], M.BORDER[2] } or size_color(c.border, "card.border", M.BORDER[2]),
        shadow = size_color(c.shadow, "card.shadow", M.SHADOW_COLOR),
        fill = c.fill ~= nil and color(c.fill, "card.fill") or nil,
        alpha = c.alpha,
    }
end

---Concrete card for a host. Geometry is always known; while a palette color is needed but
---not known yet, the colors are missing and `pending` is set (the card cannot be drawn).
---@param c hyprdesk.CardSpec
---@param colors table<string, string>|nil palette colors
---@param host "kitty"|"media"
---@param glass {tint: string|nil, alpha: number}|false|nil  defaults for the fill
---@return hyprdesk.Card
function M.resolve(c, colors, host, glass)
    local missing = false
    local function col(name)
        local v, need = palette.color(name, colors)
        missing = missing or need
        return v
    end
    local alpha = c.alpha or (glass and glass.alpha) or M.ALPHA
    local fill = col(c.fill or (glass and glass.tint) or M.FILL)
    local border = c.border and col(c.border[2])
    local shadow = c.shadow and col(c.shadow[2])
    return {
        radius = c.radius,
        padding = c.padding or M.PADDING[host],
        border = c.border and c.border[1] or 0,
        border_color = border and palette.rgba(border) or nil,
        shadow = c.shadow and c.shadow[1] or 0,
        shadow_color = shadow and palette.rgba(shadow) or nil,
        fill = fill and palette.rgba(fill, alpha) or nil,
        alpha = alpha,
        pending = missing or nil,
    }
end

---Surface around the box for the shadow: { top, right, bottom, left }, kept on the monitor.
---@param r hyprdesk.Card
---@param box hyprdesk.Box
---@param mon hyprdesk.LayoutMonitor
---@return integer[]
function M.margin(r, box, mon)
    local m = math.ceil(r.shadow)
    local W, H = math.floor(mon.w + 0.5), math.floor(mon.h + 0.5)
    local function clamp(v)
        return math.max(0, math.min(m, v))
    end
    return { clamp(box.y), clamp(W - box.x - box.w), clamp(H - box.y - box.h), clamp(box.x) }
end

---Where the content goes: the box inside the border and the padding (whole px, at least 1).
---@param box hyprdesk.Box
---@param r hyprdesk.Card
---@return hyprdesk.Box
function M.inset(box, r)
    local k = math.floor(r.border + r.padding + 0.5)
    return {
        x = box.x + k, y = box.y + k,
        w = math.max(1, box.w - 2 * k), h = math.max(1, box.h - 2 * k),
    }
end

---@param n number
---@return string
local function num(n)
    return ("%g"):format(n)
end

---Arguments shared by hyprdesk-media --card and hyprdesk-card.
---@param r hyprdesk.Card
---@param margin integer[]
---@param with_padding boolean hyprdesk-media places the content itself
---@return string[]
function M.args(r, margin, with_padding)
    local a = { "--radius", num(r.radius) }
    if with_padding then
        a[#a + 1] = "--padding"
        a[#a + 1] = num(r.padding)
    end
    if r.border > 0 then
        a[#a + 1] = "--border"
        a[#a + 1] = num(r.border) .. ":" .. r.border_color
    end
    if r.shadow > 0 then
        a[#a + 1] = "--shadow"
        a[#a + 1] = num(r.shadow) .. ":" .. r.shadow_color
        a[#a + 1] = "--margin"
        a[#a + 1] = table.concat(margin, ",")
    end
    a[#a + 1] = "--fill"
    a[#a + 1] = r.fill or "#00000000"
    return a
end

---Part of the restart key: the card is drawn at start.
---@param r hyprdesk.Card
---@param margin integer[]
---@return string
function M.key(r, margin)
    return proc.hash(proc.canon({ card = r, margin = margin }))
end

---Layer rule blur threshold for a card under glass: blur follows the fill.
---@param r hyprdesk.Card
---@return number
function M.ignore_alpha(r)
    return math.floor(r.alpha * 80) / 100
end

return M
