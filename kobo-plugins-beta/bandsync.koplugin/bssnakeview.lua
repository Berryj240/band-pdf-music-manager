--[[--
Band Sync Tool: the waiting screen with the snake (used by bswait).

The message, a small playing field like an old phone's snake game, and a score from 0 to 100
(100 = about when the wait should be over). Only this box is redrawn, with a quick e-ink refresh
each time and a clean one now and then (quick ones leave faint trails). A tap anywhere stops the
wait (on_tap).

new{text, cols, rows, seed, on_tap} -> widget;  widget:advance(steps, score);  widget:finish()
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local _ = require("gettext")
local Screen = Device.screen

local Snake = require("bssnake")

local CLEAN_EVERY = 20

local function T_score(n)
    return string.format(_("Score: %d"), n)
end          -- a clean (non-quick) redraw every this many moves

-- The playing field: drawn square by square.
local Board = Widget:extend{ game = nil, cell = 16 }

function Board:getSize()
    local b = Size.border.thick
    return Geom:new{ w = self.game.cols * self.cell + 2 * b, h = self.game.rows * self.cell + 2 * b }
end

function Board:paintTo(bb, x, y)
    local size = self:getSize()
    self.dimen = Geom:new{ x = x, y = y, w = size.w, h = size.h }
    local b, c = Size.border.thick, self.cell
    bb:paintRect(x, y, size.w, size.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x, y, size.w, size.h, b, Blitbuffer.COLOR_BLACK)
    local gap = math.max(1, math.floor(c / 8))
    for i, sq in ipairs(Snake.cells(self.game)) do
        local px, py = x + b + sq[1] * c, y + b + sq[2] * c
        if i == 1 then
            bb:paintRect(px, py, c, c, Blitbuffer.COLOR_BLACK)                  -- the head, a little bigger
        else
            bb:paintRect(px + gap, py + gap, c - 2 * gap, c - 2 * gap, Blitbuffer.COLOR_BLACK)
        end
    end
    local f = self.game.food
    if f then
        local px, py, s = x + b + f[1] * c, y + b + f[2] * c, math.floor(c / 3)
        bb:paintRect(px + s, py + s, c - 2 * s, c - 2 * s, Blitbuffer.COLOR_BLACK)   -- a small dot
    end
end

local View = InputContainer:extend{
    text = "",
    cols = 16,
    rows = 6,
    seed = 1,
    on_tap = nil,
}

function View:init()
    self.game = Snake.new(self.cols, self.rows, self.seed)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- squares sized to the screen: the field about a third of the shorter side wide
    local cell = math.max(8, math.floor(math.min(sw, sh) * 0.36 / self.cols))
    self.board = Board:new{ game = self.game, cell = cell }
    local width = math.max(self.board:getSize().w, math.floor(math.min(sw, sh) * 0.75))
    self.score_widget = TextWidget:new{ text = T_score(0), face = Font:getFace("infofont") }
    self.frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        radius = Size.radius.window,
        bordersize = Size.border.window,
        padding = Size.padding.large,
        VerticalGroup:new{
            align = "center",
            TextBoxWidget:new{ text = self.text, face = Font:getFace("infofont"), width = width,
                               alignment = "center" },
            VerticalSpan:new{ width = Size.span.vertical_large },
            self.board,
            VerticalSpan:new{ width = Size.span.vertical_default },
            self.score_widget,
            VerticalSpan:new{ width = Size.span.vertical_default },
            TextWidget:new{ text = _("(Tap to stop)"), face = Font:getFace("smallinfofont") },
        },
    }
    self[1] = CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, self.frame }
    if Device:isTouchDevice() then
        self.ges_events.TapClose = {
            GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = 0, w = sw, h = sh } },
        }
    end
    self.moves = 0
end

function View:onShow()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
    return true
end

function View:onCloseWidget()
    UIManager:setDirty(nil, function() return "ui", self.frame.dimen end)
end

function View:onTapClose()
    if self.closed then return true end
    self.closed = true
    UIManager:close(self)
    if self.on_tap then self.on_tap() end
    return true
end

--- Move the snake on and show the new score. Only the box is redrawn.
function View:advance(steps, score)
    for _i = 1, steps or 1 do Snake.step(self.game) end
    self.moves = self.moves + 1
    if score then self.score_widget:setText(T_score(score)) end
    local clean = self.moves % CLEAN_EVERY == 0
    UIManager:setDirty(self, function() return clean and "ui" or "fast", self.frame.dimen end)
end

--- Score 100, drawn at once, then the box goes.
function View:finish()
    if self.closed then return end
    self.closed = true
    self.score_widget:setText(T_score(100))
    UIManager:setDirty(self, function() return "fast", self.frame.dimen end)
    pcall(UIManager.forceRePaint, UIManager)
    UIManager:close(self)
end

return View
