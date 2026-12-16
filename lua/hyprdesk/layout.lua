-- SPDX-License-Identifier: GPL-3.0-or-later
-- Layout: units ("10%", "120px", "50% - 20px", functions), regions, anchors, grids and
-- aspect ratio → a box in logical pixels relative to the monitor's top-left corner.

local M = {}

---@class hyprdesk.Box
---@field x integer
---@field y integer
---@field w integer
---@field h integer

---@class hyprdesk.Area
---@field x number
---@field y number
---@field w number
---@field h number

---What layout functions receive: logical monitor size and reserved area.
---@class hyprdesk.LayoutMonitor
---@field name string
---@field w number
---@field h number
---@field scale number
---@field reserved hyprdesk.Reserved

---A computed box spec produced by region(), place() and grid().
---@class hyprdesk.BoxSpec
---@field __box fun(m: hyprdesk.LayoutMonitor): hyprdesk.Area
---@field desc string

local function fail(what, msg)
    error((what and (what .. ": ") or "") .. msg, 0)
end

---Evaluate a length against `base` (the size that 100% refers to).
---@param v any number | "10%" | "120px" | "50% - 20px" | function(m)
---@param base number
---@param m hyprdesk.LayoutMonitor
---@param what? string field name for error messages
---@return number
function M.length(v, base, m, what)
    local t = type(v)
    if t == "number" then
        return v
    elseif t == "function" then
        local r = v(m)
        if type(r) ~= "number" then
            fail(what, "function must return a number, got " .. type(r))
        end
        return r
    elseif t ~= "string" then
        fail(what, "expected a number or a string like \"10%\", got " .. t)
    end
    local s = v:gsub("%s+", "")
    if s == "" then
        fail(what, "empty length")
    end
    local total, pos, first = 0, 1, true
    while pos <= #s do
        local op = s:sub(pos, pos)
        if op == "+" or op == "-" then
            pos = pos + 1
        elseif first then
            op = "+"
        else
            fail(what, ("cannot parse %q"):format(v))
        end
        local n, unit, nxt = s:match("^(%d*%.?%d+)([%a%%]*)()", pos)
        if not n then
            fail(what, ("cannot parse %q"):format(v))
        end
        local value = tonumber(n) --[[@as number]]
        if unit == "%" then
            value = value * base / 100
        elseif unit ~= "" and unit ~= "px" then
            fail(what, ("unknown unit %q in %q (use %% or px)"):format(unit, v))
        end
        total = total + (op == "-" and -value or value)
        pos = nxt
        first = false
    end
    return total
end

---Whole monitor or the usable area (minus reserved space such as a bar).
---@param m hyprdesk.LayoutMonitor
---@param relative_to? "monitor"|"usable"
---@return hyprdesk.Area
function M.area(m, relative_to)
    if relative_to == nil or relative_to == "monitor" then
        return { x = 0, y = 0, w = m.w, h = m.h }
    elseif relative_to == "usable" then
        local r = m.reserved
        return { x = r.left, y = r.top, w = m.w - r.left - r.right, h = m.h - r.top - r.bottom }
    end
    fail("relative_to", ("expected \"monitor\" or \"usable\", got %s"):format(tostring(relative_to)))
    error("unreachable")
end

---CSS shorthand → top, right, bottom, left (lengths, percentages of the whole monitor).
---@param v any
---@param m hyprdesk.LayoutMonitor
---@param what string
---@return number, number, number, number
function M.css4(v, m, what)
    local t, r, b, l
    if v == nil then
        return 0, 0, 0, 0
    elseif type(v) ~= "table" then
        t, r, b, l = v, v, v, v
    else
        local n = #v
        if n == 1 then
            t, r, b, l = v[1], v[1], v[1], v[1]
        elseif n == 2 then
            t, r, b, l = v[1], v[2], v[1], v[2]
        elseif n == 3 then
            t, r, b, l = v[1], v[2], v[3], v[2]
        elseif n == 4 then
            t, r, b, l = v[1], v[2], v[3], v[4]
        else
            fail(what, "expected 1–4 values like CSS (top right bottom left)")
        end
    end
    return M.length(t, m.h, m, what .. ".top"), M.length(r, m.w, m, what .. ".right"),
        M.length(b, m.h, m, what .. ".bottom"), M.length(l, m.w, m, what .. ".left")
end

local REGIONS = {
    full = { 0, 0, 1, 1 },
    left = { 0, 0, 0.5, 1 },
    right = { 0.5, 0, 0.5, 1 },
    top = { 0, 0, 1, 0.5 },
    bottom = { 0, 0.5, 1, 0.5 },
    top_left = { 0, 0, 0.5, 0.5 },
    top_right = { 0.5, 0, 0.5, 0.5 },
    bottom_left = { 0, 0.5, 0.5, 0.5 },
    bottom_right = { 0.5, 0.5, 0.5, 0.5 },
}

---Named region with CSS padding.
---@param name string
---@param opts? {padding?: any, relative_to?: string, w?: any, h?: any}
---@return hyprdesk.BoxSpec
function M.region(name, opts)
    opts = opts or {}
    if name ~= "center" and not REGIONS[name] then
        fail("region", ("unknown region %q"):format(tostring(name)))
    end
    if name == "center" and (opts.w == nil or opts.h == nil) then
        fail("region.center", "needs w and h")
    end
    return {
        desc = "region." .. name,
        __box = function(m)
            local a = M.area(m, opts.relative_to)
            local x, y, w, h
            if name == "center" then
                w = M.length(opts.w, a.w, m, "region.center.w")
                h = M.length(opts.h, a.h, m, "region.center.h")
                x, y = a.x + (a.w - w) / 2, a.y + (a.h - h) / 2
            else
                local f = REGIONS[name]
                x, y, w, h = a.x + f[1] * a.w, a.y + f[2] * a.h, f[3] * a.w, f[4] * a.h
            end
            local pt, pr, pb, pl = M.css4(opts.padding, m, "padding")
            return { x = x + pl, y = y + pt, w = w - pl - pr, h = h - pt - pb }
        end,
    }
end

local function parse_anchor(anchor)
    anchor = anchor or "center"
    local v, h = anchor:match("^(%a+)%-(%a+)$")
    if not v then
        if anchor == "top" or anchor == "bottom" then
            v, h = anchor, "center"
        elseif anchor == "left" or anchor == "right" then
            v, h = "center", anchor
        elseif anchor == "center" then
            v, h = "center", "center"
        end
    end
    if not (v == "top" or v == "center" or v == "bottom") or not (h == "left" or h == "center" or h == "right") then
        fail("anchor", ("unknown anchor %q (top-left, top, top-right, left, center, right, bottom-left, bottom, bottom-right)"):format(tostring(anchor)))
    end
    return v, h
end

---Box of size w×h pinned to an anchor of the area, with CSS margins.
---@param opts {anchor?: string, w: any, h: any, margin?: any, relative_to?: string}
---@return hyprdesk.BoxSpec
function M.place(opts)
    if type(opts) ~= "table" or opts.w == nil or opts.h == nil then
        fail("place", "needs w and h")
    end
    local v, hz = parse_anchor(opts.anchor)
    return {
        desc = "place." .. (opts.anchor or "center"),
        __box = function(m)
            local a = M.area(m, opts.relative_to)
            local w = M.length(opts.w, a.w, m, "place.w")
            local h = M.length(opts.h, a.h, m, "place.h")
            local mt, mr, mb, ml = M.css4(opts.margin, m, "margin")
            local x, y
            if hz == "left" then
                x = a.x + ml
            elseif hz == "right" then
                x = a.x + a.w - w - mr
            else
                x = a.x + (a.w - w) / 2 + (ml - mr) / 2
            end
            if v == "top" then
                y = a.y + mt
            elseif v == "bottom" then
                y = a.y + a.h - h - mb
            else
                y = a.y + (a.h - h) / 2 + (mt - mb) / 2
            end
            return { x = x, y = y, w = w, h = h }
        end,
    }
end

---Grid over an area; returns cell(col, row, colspan?, rowspan?).
---@param opts {area?: any, cols: integer, rows: integer, gap?: any}
---@return fun(col: integer, row: integer, colspan?: integer, rowspan?: integer): hyprdesk.BoxSpec
function M.grid(opts)
    if type(opts) ~= "table" then
        fail("grid", "expects a table")
    end
    local cols, rows = opts.cols, opts.rows
    if math.type(cols) ~= "integer" or cols < 1 or math.type(rows) ~= "integer" or rows < 1 then
        fail("grid", "cols and rows must be positive integers")
    end
    return function(col, row, colspan, rowspan)
        colspan, rowspan = colspan or 1, rowspan or 1
        if col < 1 or row < 1 or col + colspan - 1 > cols or row + rowspan - 1 > rows then
            fail("grid", ("cell(%d, %d, %d, %d) is outside a %dx%d grid"):format(col, row, colspan, rowspan, cols, rows))
        end
        return {
            desc = ("grid.cell(%d,%d)"):format(col, row),
            __box = function(m)
                local a = opts.area and M.raw(opts.area, m) or M.area(m)
                local gx = M.length(opts.gap or 0, m.w, m, "gap")
                local gy = M.length(opts.gap or 0, m.h, m, "gap")
                local cw = (a.w - gx * (cols - 1)) / cols
                local ch = (a.h - gy * (rows - 1)) / rows
                return {
                    x = a.x + (col - 1) * (cw + gx),
                    y = a.y + (row - 1) * (ch + gy),
                    w = cw * colspan + gx * (colspan - 1),
                    h = ch * rowspan + gy * (rowspan - 1),
                }
            end,
        }
    end
end

---Unrounded area of any box spec.
---@param spec any {x,y,w,h[,relative_to]} | BoxSpec | function(m) → spec
---@param m hyprdesk.LayoutMonitor
---@param depth? integer
---@return hyprdesk.Area
function M.raw(spec, m, depth)
    depth = depth or 0
    if depth > 4 then
        fail("box", "box function returns functions too deeply")
    end
    local t = type(spec)
    if t == "function" then
        return M.raw(spec(m), m, depth + 1)
    elseif t ~= "table" then
        fail("box", "expected a table {x, y, w, h}, a region or a function, got " .. t)
    end
    if spec.__box then
        return spec.__box(m)
    end
    for _, k in ipairs({ "x", "y", "w", "h" }) do
        if spec[k] == nil then
            fail("box", "missing field " .. k)
        end
    end
    local a = M.area(m, spec.relative_to)
    return {
        x = a.x + M.length(spec.x, a.w, m, "box.x"),
        y = a.y + M.length(spec.y, a.h, m, "box.y"),
        w = M.length(spec.w, a.w, m, "box.w"),
        h = M.length(spec.h, a.h, m, "box.h"),
    }
end

---Shrink an area to an aspect ratio ("16:9" or a number), aligned inside it.
---@param a hyprdesk.Area
---@param aspect string|number
---@param align? string
---@return hyprdesk.Area
function M.apply_aspect(a, aspect, align)
    local ratio
    if type(aspect) == "number" then
        ratio = aspect
    elseif type(aspect) == "string" then
        local w, h = aspect:match("^%s*([%d.]+)%s*[:/x]%s*([%d.]+)%s*$")
        ratio = w and tonumber(w) / tonumber(h) or nil
    end
    if not ratio or ratio <= 0 or ratio ~= ratio then
        fail("aspect", ("expected \"16:9\" or a positive number, got %s"):format(tostring(aspect)))
    end
    local v, hz = parse_anchor(align or "center")
    local w, h = a.w, a.h
    if w / h > ratio then
        w = h * ratio
    else
        h = w / ratio
    end
    local x = hz == "left" and a.x or hz == "right" and (a.x + a.w - w) or (a.x + (a.w - w) / 2)
    local y = v == "top" and a.y or v == "bottom" and (a.y + a.h - h) or (a.y + (a.h - h) / 2)
    return { x = x, y = y, w = w, h = h }
end

---Round edges to whole pixels and clip to the monitor.
---@param a hyprdesk.Area
---@param m hyprdesk.LayoutMonitor
---@return hyprdesk.Box
function M.finalize(a, m)
    local W, H = math.floor(m.w + 0.5), math.floor(m.h + 0.5)
    local x1 = math.max(0, math.floor(a.x + 0.5))
    local y1 = math.max(0, math.floor(a.y + 0.5))
    local x2 = math.min(W, math.floor(a.x + a.w + 0.5))
    local y2 = math.min(H, math.floor(a.y + a.h + 0.5))
    if x2 - x1 < 1 or y2 - y1 < 1 then
        fail("box", ("empty or outside the monitor (%.0f,%.0f %.0fx%.0f)"):format(a.x, a.y, a.w, a.h))
    end
    return { x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end

---Full pipeline for an element: box spec → (aspect) → rounded, clipped box.
---@param spec any
---@param m hyprdesk.LayoutMonitor
---@param aspect? string|number
---@param align? string
---@return hyprdesk.Box
function M.resolve(spec, m, aspect, align)
    local a = M.raw(spec, m)
    if aspect ~= nil then
        a = M.apply_aspect(a, aspect, align)
    end
    return M.finalize(a, m)
end

---Margins for a layer-shell surface anchored to all edges.
---@param b hyprdesk.Box
---@param m hyprdesk.LayoutMonitor
---@return {top: integer, left: integer, right: integer, bottom: integer}
function M.margins(b, m)
    local W, H = math.floor(m.w + 0.5), math.floor(m.h + 0.5)
    return { top = b.y, left = b.x, right = W - b.x - b.w, bottom = H - b.y - b.h }
end

---@param b hyprdesk.Box
---@return string
function M.geo(b)
    return ("%d,%d %dx%d"):format(b.x, b.y, b.w, b.h)
end

return M
