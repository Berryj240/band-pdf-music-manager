--[[--
Band Metronome: a quick flash of the frontlight on the first beat of each bar.

The light's LEDs react in milliseconds, unlike the e-ink screen, so this is the metronome's
most accurate signal. The light is driven straight through the power device's setIntensityHW:
on Kobos that writes the level at once (no fade) and doesn't save it as the person's setting
or tell the rest of KOReader. Afterwards the light goes back to the level KOReader has stored
(its own idea of the person's setting), so a brightness gesture in between is kept.

A dim or off light flashes bright; a bright one blinks dark (bmetcore.flashLevel).
Everything is in pcall: a device without a light, or one whose light can't be driven this way,
just doesn't flash.
]]

local Core = require("bmetcore")
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local M = {}

M.FLASH_SECONDS = 0.09

local function powerd()
    local ok, p = pcall(function()
        if not Device:hasFrontlight() then return nil end
        return Device:getPowerDevice()
    end)
    if ok and type(p) == "table" and type(p.setIntensityHW) == "function" then return p end
    return nil
end

--- Can this device flash its light?
function M.available()
    return powerd() ~= nil
end

--- The level the light should be at (0 / fl_min when it's off).
local function settled(p)
    local on = true
    if type(p.isFrontlightOn) == "function" then
        local ok, v = pcall(p.isFrontlightOn, p)
        if ok then on = v and true or false end
    end
    local min = tonumber(p.fl_min) or 0
    if not on then return min end
    return tonumber(p.fl_intensity) or min
end

local pending = nil   -- the scheduled "back to normal", if a flash is showing

local function restore()
    if pending then UIManager:unschedule(pending) end
    pending = nil
    local p = powerd()
    if not p then return end
    local ok, err = pcall(function() p:setIntensityHW(settled(p)) end)
    if not ok then logger.warn("Band Metronome: couldn't put the light back:", err) end
end

--- Flash now; back to normal after FLASH_SECONDS (or sooner, if the next beat comes first).
function M.flash(seconds)
    local p = powerd()
    if not p then return false end
    if pending then restore() end
    local ok, err = pcall(function()
        local min, max = tonumber(p.fl_min) or 0, tonumber(p.fl_max) or 100
        p:setIntensityHW(Core.flashLevel(settled(p), min, max))
    end)
    if not ok then
        logger.warn("Band Metronome: couldn't flash the light:", err)
        return false
    end
    pending = function() pending = nil; restore() end
    UIManager:scheduleIn(seconds or M.FLASH_SECONDS, pending)
    return true
end

--- Put the light back straight away (stopping, closing, going to sleep).
function M.stop()
    if pending then restore() end
end

return M
