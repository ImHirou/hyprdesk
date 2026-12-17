-- SPDX-License-Identifier: GPL-3.0-or-later
-- card: the card under a kitty-hosted element (term, ascii, image on kitty), drawn by
-- hyprdesk-card on its own surface. Not a kind for the config: the engine adds one per such
-- element with `card = …` (instance "<element>:card@<monitor>") and drives it after its
-- element: shown, hidden and stopped with it. The kitty panel sits inside the card's border
-- and padding.

local proc = require("hyprdesk.proc")
local card = require("hyprdesk.card")
local drivers = require("hyprdesk.drivers")

---@class hyprdesk.CardDriver: hyprdesk.Driver
local M = { kind = "card", static = true }

-- below its element in the same layer (Hyprland sorts by order, higher first = lower)
M.ORDER = 1

---@param id string element id
---@return string
function M.element_id(id)
    return id .. ":card"
end

function M.validate(spec, _cfg)
    return spec
end

---The engine adds the resolved card and its margin to the key (they depend on the palette).
function M.restart_key(spec, box)
    return proc.hash(proc.canon({ kind = "card", layer = spec.layer, box = { box.x, box.y, box.w, box.h } }))
end

---@param inst hyprdesk.Instance
---@return string
function M.spawn(inst)
    local b = inst.box
    local argv = {
        drivers.bin(inst, "hyprdesk-card"),
        "--output", inst.monitor,
        "--layer", inst.spec.layer or "bottom",
        "--namespace", inst.namespace,
        "--box", ("%d,%d,%d,%d"):format(b.x, b.y, b.w, b.h),
    }
    for _, a in ipairs(card.args(inst.card --[[@as hyprdesk.Card]], inst.card_margin or { 0, 0, 0, 0 }, false)) do
        argv[#argv + 1] = a
    end
    -- setsid: own session and process group, so a group TERM reaches only the card
    return "setsid -f " .. proc.argv(drivers.run_argv(inst, argv))
end

function M.hide(inst)
    return proc.signal(inst.pid, "RTMIN")
end

function M.show(inst)
    return proc.signal(inst.pid, "RTMIN+1")
end

function M.stop(inst)
    return proc.terminate_group(inst.pid)
end

return M
