--[[--
Band Chat & Games: the screen every game sits in, so they all look and behave the same.

    ┌──────────────────────────────────────────────────────────┐
    │ [◀ Back to music]           Hangman                  [⋯] │  top bar
    ├──────────────────────────────────────────────────────────┤
    │                    (the game draws here)                 │
    └──────────────────────────────────────────────────────────┘

- Back to music: saves the game (a tiny settings file, no network, ever) and
  closes this screen. Opened from a piece of music, the music is still open
  underneath, so it's back instantly on the same page. Opened from the file
  browser, main.lua then reopens the last piece read.
- The device's Back key does the same.
- ⋯ : the game's own items (e.g. New word), How to play, Other games, Back to music and,
  last, Exit game (0.4.0): saves and closes without reopening any music.
- Every stray tap, swipe or hold is swallowed, so nothing reaches the music underneath.
- Screen turning (0.3.0): a game never turns the screen itself. The motion sensor is ignored
  while a game is open (most Kobos have auto-rotate off anyway). The screen is laid out fresh,
  for the screen as it is, every time a game opens, so a game left in landscape and reopened
  after the music was turned to portrait (or the other way) fits the new shape.

A game module provides:
    game:build(width, height, frame) → widget for the area under the bar
    game:save()                      → store progress (called on the way out; must be quick)
    game:menuItems(frame)            → { {text=, callback=}, ... } for the ⋯ menu (optional)
    game.rules                       → "How to play" text (optional)
    game:start(frame)                → called once the screen is showing (optional; e.g. go online)
    game:stop()                      → called when the screen closes, however it closes (optional;
                                       must be instant: cancel network work, never wait for it)
    game:beforeBack(frame, go)       → optional: return true to hold Back to music briefly (Band chat:
                                       up to 5 s to finish sending); call go() to close. A second tap
                                       on Back to music always closes at once.
and calls frame:refresh() after a move.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local logger = require("logger")
local Screen = Device.screen
local _ = require("gettext")

local Frame = InputContainer:extend{
    name = "bandchat_frame",
    title = "",
    game = nil,
    on_back = nil,         -- called (next tick) after Back to music closed the screen
    on_other_games = nil,  -- called after "Other games" closed the screen
    on_switch = nil,       -- 0.5.0: called after "Play the computer / a band member instead" closed it
    switch_label = nil,
    switches = nil,        -- 1.3.0: several of those: { { label = "...", on_switch = fn }, ... }
    covers_fullscreen = true,
    ui = nil,              -- the reader or file browser underneath (for the light gestures)
}

function Frame:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    -- Swallow everything the game itself doesn't use, so nothing reaches the music underneath.
    local everywhere = GestureRange:new{ ges = "tap", range = self.dimen }
    self.ges_events = {
        AnyTap = { everywhere },
        AnySwipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        AnyHold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        AnyPan = { GestureRange:new{ ges = "pan", range = self.dimen } },
    }
    self:rebuild()
end

-- (1.0.4) Taps and swipes the game didn't use: the light gestures (bclight.lua) still work here.
function Frame:onAnyTap(_arg, ges)
    pcall(function() require("bclight").handle(self.ui, ges) end)
    return true
end
function Frame:onAnySwipe(_arg, ges)
    pcall(function() require("bclight").handle(self.ui, ges) end)
    return true
end
function Frame:onAnyHold() return true end
function Frame:onAnyPan() return true end

function Frame:barHeight()
    return Screen:scaleBySize(60)
end

--- (1.0.7) One bar for every band screen (bcbar.lua, the same file as the setlist builders' bsbar.lua): the
-- clef (Band Home) at the left, Back to music beside ⋯ at the right.
function Frame:topBar()
    local home = self.ui and self.ui.bandhome
    local has_home = type(home) == "table" and type(home.show) == "function"
    return require("bcbar"):new{
        width = self.dimen.w, title = self.title,
        on_back = function() self:backToMusic() end,
        on_home = has_home and function() self:backToMusic(function() pcall(function() home:show() end) end) end or nil,
        home_icon = has_home and type(home.barIcon) == "function" and home:barIcon() or nil,
        on_more = function() self:showMore() end,
        show_parent = self,
    }
end

function Frame:rebuild()
    local w, h = self.dimen.w, self.dimen.h
    local bar = self:topBar()
    local line_h = Size.line.thick
    local content_h = h - bar:getHeight()
    local ok, content = xpcall(function() return self.game:build(w, content_h, self) end, debug.traceback)
    if not ok then
        logger.warn("Band Chat & Games: couldn't draw the game:", content)
        content = CenterContainer:new{
            dimen = Geom:new{ w = w, h = content_h },
            TextWidget:new{ text = _("Something went wrong drawing this game."), face = Font:getFace("cfont", 22) },
        }
    end
    self[1] = FrameContainer:new{
        padding = 0, margin = 0, bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = w, height = h,
        VerticalGroup:new{
            align = "left",
            bar,
            content,
        },
    }
end

--- Redraw after a move. mode: "ui" (default, quick) or "full" (clears e-ink ghosting).
function Frame:refresh(mode)
    self:rebuild()
    UIManager:setDirty(self, mode or "ui")
end

function Frame:saveGame()
    local ok, err = pcall(function() self.game:save() end)
    if not ok then logger.warn("Band Chat & Games: couldn't save:", err) end
end

--- Called by main.lua once the screen is showing.
function Frame:start()
    if self.game.start then
        UIManager:nextTick(function()
            if self.closing then return end
            local ok, err = xpcall(function() self.game:start(self) end, debug.traceback)
            if not ok then logger.warn("Band Chat & Games: couldn't start the game:", err) end
        end)
    end
end

function Frame:stopGame()
    if self.stopped then return end
    self.stopped = true
    if self.game.stop then
        local ok, err = pcall(function() self.game:stop() end)
        if not ok then logger.warn("Band Chat & Games: couldn't stop the game:", err) end
    end
end

--- Save (instant: a small local file) and close. Nothing here waits for the network.
function Frame:close(after)
    if self.closing then return end
    self.closing = true
    self:stopGame()
    self:saveGame()
    UIManager:close(self, "full")
    if after then UIManager:nextTick(after) end
end

function Frame:backToMusic(after)
    after = after or self.on_back
    -- A game may hold the screen a moment (Band chat finishing a send); a second tap goes at once.
    if not self.holding_back and self.game.beforeBack then
        local went = false
        local function go()
            if went then return end
            went = true
            self:close(after)
        end
        local ok, held = pcall(function() return self.game:beforeBack(self, go) end)
        if ok and held then
            self.holding_back = true
            return
        end
        if not ok then logger.warn("Band Chat & Games: beforeBack failed:", held) end
    end
    self:close(after)
end

function Frame:onClose()
    self:backToMusic()
    return true
end

--- The motion sensor wants to turn the screen while a game is open: ignore it (John's rule:
-- games don't follow the motion sensor; the screen is turned from the music, and a game opened
-- afterwards is laid out for whatever shape the screen then has).
function Frame:onSetRotationMode()
    return true
end

--- Re-measure the screen and draw everything again. Only for a real change of window size
-- that KOReader reports (e.g. Android resizing its window); never from the motion sensor.
function Frame:relayout()
    local w, h = Screen:getWidth(), Screen:getHeight()
    -- The gesture ranges point at self.dimen, so updating it in place moves them too.
    self.dimen.w, self.dimen.h = w, h
    self:rebuild()
    UIManager:setDirty("all", "full")
end

--- Opening: a flashing refresh of the whole screen, so no music is left behind on e-ink
-- (UIManager:show without a refresh type only repaints; nothing reached the screen but the bits
-- the closing menu refreshed).
function Frame:onShow()
    UIManager:setDirty(self, "full")
end

function Frame:onScreenResize()
    if not self.closing then self:relayout() end
end

function Frame:onCloseWidget()
    -- Closed some other way (e.g. KOReader quitting): still keep the progress.
    if not self.closing then
        self:stopGame()
        self:saveGame()
    end
end

function Frame:showMore()
    local dialog
    local rows = {}
    local items = self.game.menuItems and self.game:menuItems(self) or {}
    for _i, item in ipairs(items) do
        table.insert(rows, { {
            text = item.text,
            callback = function() UIManager:close(dialog) item.callback() end,
        } })
    end
    if self.game.rules then
        table.insert(rows, { {
            text = _("How to play"),
            callback = function()
                UIManager:close(dialog)
                UIManager:show(InfoMessage:new{ text = self.game.rules })
            end,
        } })
    end
    local switches = self.switches or (self.on_switch and { { label = self.switch_label, on_switch = self.on_switch } }) or {}
    for _i, sw in ipairs(switches) do
        table.insert(rows, { {
            text = sw.label,
            callback = function()
                UIManager:close(dialog)
                self:close(sw.on_switch)
            end,
        } })
    end
    if self.on_other_games then
        table.insert(rows, { {
            text = _("Other games"),
            callback = function()
                UIManager:close(dialog)
                self:close(self.on_other_games)
            end,
        } })
    end
    table.insert(rows, { {
        text = "◀  " .. _("Back to music"),
        callback = function()
            UIManager:close(dialog)
            self:backToMusic()
        end,
    } })
    -- Just close the game: whatever was showing before it opened (file browser or music)
    -- is there again; the last piece of music is not reopened.
    table.insert(rows, { {
        text = "✕  " .. _("Exit game"),
        callback = function()
            UIManager:close(dialog)
            self:close(nil)
        end,
    } })
    dialog = ButtonDialog:new{
        buttons = rows,
        width_factor = 0.5,
    }
    UIManager:show(dialog)
end

return Frame
