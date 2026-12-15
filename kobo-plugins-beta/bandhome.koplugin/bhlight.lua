--[[--
The light gestures on our own full-screen screens (John, 13 Nov 2026): swipe up / down the left
edge for brightness, the right edge for warmth, tap the bottom-left corner for the light on / off.

KOReader's Gestures plugin only listens on the reader and the file browser, so a screen on top
of them (Band Home, a game) used to swallow those gestures. A screen calls handle(ui, ges) for a
tap or swipe that nothing on it used; it passes the gesture on to the Gestures plugin, but only
when the device's own setting for that gesture is light actions alone (whatever the person has
set: their brightness steps, or nothing if they turned it off). A gesture set to anything else
(say "previous document") is left alone, so nothing happens behind the screen.

The same file is in each plugin that uses it, under that plugin's prefix (bhlight, bclight).
]]

local Device = require("device")
local Screen = Device.screen

local M = {}

local FALLBACK = {
    DSWIPE_ZONE_LEFT_EDGE = { x = 0, y = 0, w = 1 / 8, h = 1 },
    DSWIPE_ZONE_RIGHT_EDGE = { x = 7 / 8, y = 0, w = 1 / 8, h = 1 },
    DTAP_ZONE_BOTTOM_LEFT = { x = 0, y = 7 / 8, w = 1 / 8, h = 1 / 8 },
}

local function zone(name)
    local ok, z = pcall(function() return G_defaults:readSetting(name) end)
    if ok and type(z) == "table" and z.x and z.w then return z end
    return FALLBACK[name]
end

local function inZone(name, pos)
    local z = zone(name)
    local W, H = Screen:getWidth(), Screen:getHeight()
    return pos.x >= z.x * W and pos.x < (z.x + z.w) * W and pos.y >= z.y * H and pos.y < (z.y + z.h) * H
end

--- The Gestures plugin's name for this gesture, when it's one of the light ones.
function M.gestureName(ges)
    if type(ges) ~= "table" or type(ges.pos) ~= "table" then return nil end
    if ges.ges == "tap" then
        if inZone("DTAP_ZONE_BOTTOM_LEFT", ges.pos) then return "tap_left_bottom_corner" end
    elseif ges.ges == "swipe" and (ges.direction == "north" or ges.direction == "south") then
        local way = ges.direction == "north" and "up" or "down"
        if inZone("DSWIPE_ZONE_LEFT_EDGE", ges.pos) then return "one_finger_swipe_left_edge_" .. way end
        if inZone("DSWIPE_ZONE_RIGHT_EDGE", ges.pos) then return "one_finger_swipe_right_edge_" .. way end
    end
    return nil
end

--- Only light actions (brightness, warmth, light on / off, the light dialog)?
function M.lightOnly(list)
    if type(list) ~= "table" then return false end
    local any = false
    for k, _v in pairs(list) do
        if k ~= "settings" then
            if type(k) ~= "string" or not k:find("frontlight", 1, true) then return false end
            any = true
        end
    end
    return any
end

--- Pass a light gesture on. Returns true when it was one (and was passed on).
function M.handle(ui, ges)
    local name = M.gestureName(ges)
    if not name then return false end
    local g = type(ui) == "table" and ui.gestures
    if type(g) ~= "table" or type(g.gestureAction) ~= "function" or type(g.gestures) ~= "table" then return false end
    if not M.lightOnly(g.gestures[name]) then return false end
    local ok, err = pcall(g.gestureAction, g, name, ges)
    if not ok then require("logger").warn("Band light gesture failed:", err) end
    return true
end

return M
