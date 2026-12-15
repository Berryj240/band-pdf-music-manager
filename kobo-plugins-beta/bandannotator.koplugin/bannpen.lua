--[[--
Band PDF Annotator: extra pen signals on Android e-readers (Onyx Boox and the like).

KOReader on Android passes pen touches on (from its August 2026 nightlies: tip and
eraser end told apart from a finger), but drops two things this plugin wants:
  * the pen hovering just above the screen ("in range"), used to open draw mode
    as the pen comes near the music;
  * the pen's side button, which Boox's own apps use as "hold to rub out".

Both are read here by wrapping KOReader's Android motion-event handler: the local
function `motionEventHandler` in koreader-base's ffi/input_android.lua, reached as
an upvalue of `input.waitForEvent` (the same technique KOReader's user patches
use, see frontend/userpatch.lua). The wrapper only looks at each event and then
hands it to KOReader's handler unchanged, so KOReader's own input is untouched.
If a KOReader version renames or restructures that function, install() just
returns false and nothing changes (the pen still works as KOReader allows).

Only ever installed on Android: Kobos never load the hook.
]]

local Device = require("device")
local logger = require("logger")

local okt, ktime = pcall(require, "ui/time")
local function now_s()
    if okt and ktime and ktime.now and ktime.to_s then return ktime.to_s(ktime.now()) end
    return os.time()
end

-- Android NDK constants (android/input.h).
local ACTION_MASK = 0xff
local ACTION_DOWN, ACTION_UP, ACTION_MOVE = 0, 1, 2
local ACTION_POINTER_DOWN, ACTION_POINTER_UP = 5, 6
local ACTION_HOVER_MOVE, ACTION_HOVER_ENTER, ACTION_HOVER_EXIT = 7, 9, 10
local TOOL_STYLUS, TOOL_ERASER = 2, 4
-- Side buttons: BUTTON_SECONDARY / TERTIARY (older drivers report the pen button
-- this way) and BUTTON_STYLUS_PRIMARY / SECONDARY (Android 6+).
local SIDE_BUTTONS = 0x02 + 0x04 + 0x20 + 0x40

-- The pen must have been out of range this long before coming near counts as
-- "came near" (a tap goes hover-exit → down → up → hover-enter in a few ms).
local NEAR_GAP = 0.6

local Pen = {
    installed = false,
    side_button = false,  -- the side button is held (read when a pen stroke starts)
    in_range = false,     -- pen hovering or touching
    out_since = nil,      -- when it last went out of range
    listener = nil,       -- object with :onPenNear(), set by the open reader
}

local band = (bit or require("bit")).band

--- Pure state step (tested without Android): returns true when this event means
-- "the pen has just come near the screen".
function Pen.step(action, is_pen, buttons, t)
    if not is_pen then return false end
    if buttons then Pen.side_button = band(buttons, SIDE_BUTTONS) ~= 0 end
    if action == ACTION_HOVER_EXIT then
        Pen.in_range = false
        Pen.out_since = t
        Pen.side_button = false
    elseif action == ACTION_HOVER_ENTER or action == ACTION_HOVER_MOVE then
        if not Pen.in_range then
            Pen.in_range = true
            local fresh = Pen.out_since == nil or (t - Pen.out_since) >= NEAR_GAP
            Pen.out_since = nil
            return fresh
        end
    elseif action == ACTION_DOWN or action == ACTION_MOVE or action == ACTION_UP
        or action == ACTION_POINTER_DOWN or action == ACTION_POINTER_UP then
        -- Touching (or just lifted, so hovering again): in range, but not "came near".
        Pen.in_range = true
        Pen.out_since = nil
    end
    return false
end

local function notifyNear()
    local l = Pen.listener
    if not (l and l.onPenNear) then return end
    local UIManager = require("ui/uimanager")
    -- Never open anything from inside KOReader's input loop.
    UIManager:nextTick(function()
        if Pen.listener ~= l then return end
        local ok, err = pcall(l.onPenNear, l)
        if not ok then logger.warn("Band PDF Annotator: pen near:", err) end
    end)
end

--- Find a named upvalue of a function: index, value.
local function findUpvalue(fn, name)
    if type(fn) ~= "function" or not debug or not debug.getupvalue then return nil end
    for i = 1, 60 do
        local n, v = debug.getupvalue(fn, i)
        if n == nil then return nil end
        if n == name then return i, v end
    end
end

--- Wrap KOReader's Android motion handler once. True if the hook is in place.
function Pen.install()
    if Pen.installed then return true end
    if not (Device.isAndroid and Device:isAndroid()) then return false end

    local ok_a, android = pcall(require, "android")
    local ok_i, input_android = pcall(require, "ffi/input_android")
    if not (ok_a and android and android.lib and ok_i and type(input_android) == "table") then
        logger.info("Band PDF Annotator: Android pen hook: input module not found")
        return false
    end
    local wait = input_android.waitForEvent
    local idx, orig = findUpvalue(wait, "motionEventHandler")
    if not idx or type(orig) ~= "function" then
        logger.info("Band PDF Annotator: Android pen hook: motion handler not found (KOReader changed?)")
        return false
    end

    local ffi = require("ffi")
    pcall(ffi.cdef, "int32_t AMotionEvent_getButtonState(const AInputEvent* motion_event);")
    local lib = android.lib
    local has_buttons = pcall(function() return lib.AMotionEvent_getButtonState end)

    local function observe(ev)
        if android.isTouchscreenIgnored and android.isTouchscreenIgnored() then return end
        local action = band(tonumber(lib.AMotionEvent_getAction(ev)), ACTION_MASK)
        local n = tonumber(lib.AMotionEvent_getPointerCount(ev)) or 0
        local is_pen = false
        for i = 0, n - 1 do
            local tool = tonumber(lib.AMotionEvent_getToolType(ev, i))
            if tool == TOOL_STYLUS or tool == TOOL_ERASER then
                is_pen = true
                break
            end
        end
        local buttons = has_buttons and tonumber(lib.AMotionEvent_getButtonState(ev)) or nil
        if Pen.step(action, is_pen, buttons, now_s()) then notifyNear() end
    end

    local function wrapped(ev, ...)
        local ok, err = pcall(observe, ev)
        if not ok and not Pen.warned then
            Pen.warned = true
            logger.warn("Band PDF Annotator: Android pen hook:", err)
        end
        return orig(ev, ...)
    end

    debug.setupvalue(wait, idx, wrapped)
    Pen.installed = true
    logger.info("Band PDF Annotator: Android pen hook installed (hover, side button)")
    return true
end

return Pen
