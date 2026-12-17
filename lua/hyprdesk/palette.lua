-- SPDX-License-Identifier: GPL-3.0-or-later
-- Palettes (SPEC §9.4): where the colors of terminal elements and cards come from.
--   "kitty"   — the user's kitty theme as is; its colors are read once (bin/hyprdesk-palette)
--               only for the cards;
--   "wallust" — a file wallust renders from a template (kitty.conf syntax), watched and
--               applied on the fly with `kitten @ set-colors`;
--   table     — { foreground, background, accent, color0 … color15 } given in the config.
-- The resolved colors live in $XDG_RUNTIME_DIR/hyprdesk/palette.conf (kitty.conf syntax):
-- kitty reads it with set-colors, the engine with M.parse. Lua never reads files elsewhere.

local proc = require("hyprdesk.proc")
local state = require("hyprdesk.state")

local M = {}

M.KEYS = { "foreground", "background" }
for i = 0, 15 do
    M.KEYS[#M.KEYS + 1] = "color" .. i
end
local KNOWN = { accent = true }
for _, k in ipairs(M.KEYS) do
    KNOWN[k] = true
end

-- wallust renders examples/wallust/hyprdesk.conf here (how: the header of that template)
M.WALLUST_FILE = "~/.cache/hyprdesk/wallust.conf"

---@class hyprdesk.Palette
---@field source "kitty"|"wallust"|"table"
---@field file? string                  wallust: the rendered template
---@field colors? table<string, string> table: the colors given in the config
---@field apply boolean                 recolor kitty panels (not for "kitty": they have its theme)

---@param c any
---@return boolean
function M.is_color(c)
    return type(c) == "string" and (c:match("^#%x%x%x%x%x%x$") ~= nil or c:match("^#%x%x%x%x%x%x%x%x$") ~= nil)
end

---@param name any
---@return boolean
function M.is_name(name)
    return type(name) == "string" and KNOWN[name] == true
end

---`palette =` → hyprdesk.Palette, or error("message").
---@param p any
---@return hyprdesk.Palette
function M.normalize(p)
    if p == nil or p == "kitty" then
        return { source = "kitty", apply = false }
    end
    if p == "wallust" then
        return { source = "wallust", file = proc.expand(M.WALLUST_FILE), apply = true }
    end
    if type(p) ~= "table" then
        error("palette must be \"kitty\", \"wallust\" or a table { foreground = \"#RRGGBB\", … }", 0)
    end
    if p.wallust ~= nil then
        for k in pairs(p) do
            if k ~= "wallust" then
                error("palette: { wallust = \"<file wallust renders>\" } takes no other fields", 0)
            end
        end
        if type(p.wallust) ~= "string" or p.wallust == "" then
            error("palette.wallust must be the path of the file wallust renders", 0)
        end
        return { source = "wallust", file = proc.expand(p.wallust), apply = true }
    end
    local colors = {}
    for k, v in pairs(p) do
        if not KNOWN[k] then
            error("palette: unknown color " .. tostring(k) .. " (foreground, background, accent, color0 … color15)", 0)
        end
        if not M.is_color(v) or #v ~= 7 then
            error(("palette.%s must be a color \"#RRGGBB\""):format(k), 0)
        end
        colors[k] = v:upper()
    end
    return { source = "table", colors = colors, apply = true }
end

---Colors from kitty.conf syntax ("color5 #A855F7"); comments and other keys are skipped.
---@param text string|nil
---@return table<string, string>|nil
function M.parse(text)
    if not text then
        return nil
    end
    local colors = {}
    for line in text:gmatch("[^\n]+") do
        local k, v = line:match("^%s*([%w_]+)%s+(#%x%x%x%x%x%x)%s*$")
        if k and KNOWN[k] then
            colors[k] = v:upper()
        end
    end
    return next(colors) and colors or nil
end

---kitty.conf text of a palette (what set-colors reads). accent is not a kitty color.
---@param colors table<string, string>
---@return string
function M.render(colors)
    local lines = {}
    for _, k in ipairs(M.KEYS) do
        if colors[k] then
            lines[#lines + 1] = k .. " " .. colors[k]
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

---The runtime palette file.
---@return string
function M.file()
    return state.path("palette.conf")
end

---A color by name: "#RRGGBB[AA]" as is, palette names through `colors`. accent falls back
---to color5 (magenta: the accent of most themes); a name the palette lacks, to foreground
---(background: black).
---@param c string
---@param colors table<string, string>|nil
---@return string|nil color nil: the palette is not known yet
---@return boolean needs_palette
function M.color(c, colors)
    if M.is_color(c) then
        return c:upper(), false
    end
    if not colors then
        return nil, true
    end
    local v = colors[c]
    if not v and c == "accent" then
        v = colors.color5
    end
    if not v then
        v = c == "background" and "#000000" or colors.foreground or "#FFFFFF"
    end
    return v, false
end

---"#RRGGBB" + alpha → "#RRGGBBAA"; "#RRGGBBAA" keeps its alpha, multiplied by `alpha`.
---@param c string
---@param alpha? number 0..1
---@return string
function M.rgba(c, alpha)
    local a = 255
    if #c == 9 then
        a = tonumber(c:sub(8, 9), 16) --[[@as integer]]
    end
    a = math.floor(a * (alpha or 1) + 0.5)
    return ("%s%02X"):format(c:sub(1, 7):upper(), math.max(0, math.min(255, a)))
end

return M
