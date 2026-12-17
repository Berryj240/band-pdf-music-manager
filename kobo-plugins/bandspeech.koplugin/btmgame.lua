--[[--
Band Speech Timer's screen (in Band Tools & Games' game frame): a plain stopwatch.

Landscape:                                  Portrait:
    ┌────────────────┬───────────────────┐      ( stopwatch )
    │  ( stopwatch ) │ "a cheesy message"│      "a cheesy message"
    │                │ [START] / [STOP]  │      [START] / [STOP]
    └────────────────┴───────────────────┘

Everything that moves (the hands, the readout) is black and white and refreshed with a quick "fast"
refresh once a second, only the stopwatch's square; the message changes every 8 seconds and the
stopwatch then gets a clean "ui" refresh. Nothing is recorded or sent.

The stopwatch runs on the device's clock: closing the screen, going back to the music or the Kobo
sleeping doesn't stop it (btmstore `running`).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Core = require("btmcore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local Size = require("ui/size")
local Store = require("btmstore")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Screen = Device.screen
local _ = require("gettext")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local function keepAwake(on)
    local okd, is_kobo = pcall(function() return Device:isKobo() or Device:isCervantes() end)
    if okd and is_kobo then
        pcall(function() require("pluginshare").pause_auto_suspend = on end)
    end
    pcall(function()
        if on then UIManager:preventStandby() else UIManager:allowStandby() end
    end)
end

---------------------------------------------------------------------------
-- Drawing helpers (paintRect only: paintCircle draws in the wrong place on some Kobos)
---------------------------------------------------------------------------

local function disc(bb, cx, cy, r, color)
    r = math.floor(r)
    for dy = -r, r do
        local hw = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        bb:paintRect(cx - hw, cy + dy, 2 * hw + 1, 1, color)
    end
end

local function line(bb, x1, y1, x2, y2, t, color)
    t = math.max(1, math.floor(t))
    local len = math.sqrt((x2 - x1) ^ 2 + (y2 - y1) ^ 2)
    local n = math.max(1, math.ceil(len / math.max(1, t / 2)))
    for i = 0, n do
        local x = x1 + (x2 - x1) * i / n
        local y = y1 + (y2 - y1) * i / n
        bb:paintRect(math.floor(x - t / 2), math.floor(y - t / 2), t, t, color)
    end
end

-- a point at `deg` degrees clockwise from 12 o'clock, `r` from the centre
local function at(cx, cy, deg, r)
    local a = math.rad(deg)
    return cx + math.sin(a) * r, cy - math.cos(a) * r
end

local function fitFace(text, max_w, start, bold)
    local size = start
    while size > 10 do
        local tw = TextWidget:new{ text = text, face = Font:getFace("cfont", size), bold = bold }
        local w = tw:getSize().w
        tw:free()
        if w <= max_w then break end
        size = size - 2
    end
    return Font:getFace("cfont", size)
end

local function paintText(bb, text, face, bold, cx, cy)
    local tw = TextWidget:new{ text = text, face = face, bold = bold, fgcolor = BLACK }
    local sz = tw:getSize()
    tw:paintTo(bb, math.floor(cx - sz.w / 2), math.floor(cy - sz.h / 2))
    tw:free()
    return sz
end

---------------------------------------------------------------------------
-- The stopwatch
---------------------------------------------------------------------------

local Dial = Widget:extend{ size = 400, game = nil }

function Dial:getSize() return Geom:new{ w = self.size, h = self.size } end

function Dial:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.size, h = self.size }
    local S = self.size
    bb:paintRect(x, y, S, S, WHITE)
    local R = math.floor(S * 0.43)
    local cx, cy = x + math.floor(S / 2), y + math.floor(S * 0.55)
    -- crown and the two side buttons
    local cw = math.floor(S * 0.12)
    bb:paintRect(cx - math.floor(cw / 2), y + math.floor(S * 0.02), cw, math.floor(S * 0.05), BLACK)
    bb:paintRect(cx - math.floor(cw / 5), y + math.floor(S * 0.07), math.floor(cw * 2 / 5), cy - R - y - math.floor(S * 0.07) + 2, BLACK)
    for _i, deg in ipairs({ -42, 42 }) do
        local x1, y1 = at(cx, cy, deg, R - 2)
        local x2, y2 = at(cx, cy, deg, R + S * 0.06)
        line(bb, x1, y1, x2, y2, S * 0.05, BLACK)
    end
    -- the case
    local ring = math.max(4, math.floor(S * 0.035))
    disc(bb, cx, cy, R, BLACK)
    disc(bb, cx, cy, R - ring, WHITE)
    -- ticks and numbers
    local r1 = R - ring - math.max(3, math.floor(S * 0.012))
    for i = 0, 59 do
        local major = i % 5 == 0
        local len = major and S * 0.06 or S * 0.025
        local x1, y1 = at(cx, cy, i * 6, r1)
        local x2, y2 = at(cx, cy, i * 6, r1 - len)
        line(bb, x1, y1, x2, y2, major and math.max(3, S * 0.012) or math.max(1, S * 0.005), BLACK)
    end
    local nface = Font:getFace("cfont", math.max(10, math.floor(S * 0.045)))
    -- (no 30: the readout window sits there)
    for _i, n in ipairs({ { 60, 0 }, { 15, 90 }, { 45, 270 } }) do
        local nx, ny = at(cx, cy, n[2], r1 - S * 0.11)
        paintText(bb, tostring(n[1]), nface, true, nx, ny)
    end
    -- what it shows
    local g = self.game
    local elapsed = g:shownTime()
    -- small words above the centre
    -- the readout in a window below the centre (drawn before the hands: they pass over it, as on a real one)
    local text = Core.fmt(elapsed)
    local face = fitFace("0:00:00", R * 0.95, math.max(14, math.floor(S * 0.11)), true)
    local tw = TextWidget:new{ text = text, face = face, bold = true }
    local tsz = tw:getSize()
    tw:free()
    local bw, bh = math.floor(R * 1.0), tsz.h + math.floor(S * 0.02)
    local bx, by = cx - math.floor(bw / 2), math.floor(cy + R * 0.42 - bh / 2)
    bb:paintRect(bx, by, bw, bh, BLACK)
    bb:paintRect(bx + 3, by + 3, bw - 6, bh - 6, WHITE)
    paintText(bb, text, face, true, cx, by + bh / 2)
    -- hands: minutes (short, thick; once round in an hour) and seconds (long, thin)
    local mdeg = (elapsed / 60) * 6
    local mx, my = at(cx, cy, mdeg, R * 0.42)
    line(bb, cx, cy, mx, my, math.max(5, S * 0.03), BLACK)
    local sdeg = (math.floor(elapsed) % 60) * 6
    local sx, sy = at(cx, cy, sdeg, R * 0.8)
    local tx, ty = at(cx, cy, sdeg + 180, R * 0.16)
    line(bb, tx, ty, sx, sy, math.max(2, S * 0.01), BLACK)
    disc(bb, cx, cy, math.max(5, S * 0.03), BLACK)
    disc(bb, cx, cy, math.max(2, S * 0.012), WHITE)
    -- small words above the centre, on white so the hands never hide them
    local top = g:dialCaption()
    if top then
        local sface = Font:getFace("cfont", math.max(10, math.floor(S * 0.04)))
        local cw2 = TextWidget:new{ text = top, face = sface }
        local csz = cw2:getSize()
        cw2:free()
        local py = math.floor(cy - R * 0.36)
        bb:paintRect(cx - math.floor(csz.w / 2) - 6, py - math.floor(csz.h / 2), csz.w + 12, csz.h, WHITE)
        paintText(bb, top, sface, false, cx, py)
    end
end

---------------------------------------------------------------------------
-- The message under it (redrawn on its own every 8 seconds)
---------------------------------------------------------------------------

local Msg = Widget:extend{ width = 400, height = 80, game = nil }

function Msg:getSize() return Geom:new{ w = self.width, h = self.height } end

function Msg:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    bb:paintRect(x, y, self.width, self.height, WHITE)
    local text = self.game:messageText()
    if not text or text == "" then return end
    local size = 22
    local tb
    while true do
        tb = TextBoxWidget:new{ text = text, face = Font:getFace("cfont", size), width = self.width,
            alignment = "center", fgcolor = BLACK, bold = self.game:running() }
        if tb:getSize().h <= self.height or size <= 12 then break end
        tb:free()
        size = size - 2
    end
    local h = math.min(tb:getSize().h, self.height)
    tb:paintTo(bb, x, y + math.floor((self.height - h) / 2))
    tb:free()
end

---------------------------------------------------------------------------
-- The game
---------------------------------------------------------------------------

local Game = {}
Game.__index = Game

Game.rules = _([[Speech Timer

A stopwatch for the speeches at a gig. Tap START when the speech begins and STOP when it ends; RESET puts it back to 0:00. Guess how long it will be out loud, with your neighbours.

You don't need Wi-Fi, and nothing is recorded or sent. The stopwatch keeps going if you close this screen or the Kobo sleeps.]])

function Game.new(settings, _opts)
    local g = setmetatable({ settings = settings }, Game)
    g.start_at = Store.running()
    g.stopped = nil               -- seconds, after STOP until RESET
    g.tick_fn = function() g:onTick() end
    return g
end

function Game:running() return self.start_at ~= nil end

--- seconds shown on the stopwatch
function Game:shownTime()
    if self.start_at then return math.max(0, Store.now() - self.start_at) end
    return self.stopped or 0
end

function Game:dialCaption()
    if self.start_at then return nil end
    if self.stopped then return _("Stopped") end
end

function Game:messageText()
    if self.start_at then return Core.message(Store.now() - self.start_at, self.start_at) end
    if self.stopped then return _("Speech over! Tap RESET for the next one.") end
    return _("Tap START as soon as the speech begins.")
end

-------------------------------------------------------------------- building

local function button(text, width, cb, opts)
    opts = opts or {}
    return Button:new{
        text = text, width = width, callback = cb, radius = Size.radius.button,
        text_font_size = opts.size or 20, text_font_bold = opts.bold ~= false,
        bordersize = opts.border or Size.border.button, padding_v = opts.pad,
        show_parent = opts.parent,
    }
end

function Game:controls(width)
    local pad = Screen:scaleBySize(16)
    local label, cb = _("START"), function() self:startWatch() end
    if self.start_at then label, cb = _("STOP"), function() self:stopWatch() end
    elseif self.stopped then label, cb = _("RESET"), function() self:reset() end end
    return button(label, width, cb, { size = 34, border = Size.border.thick * 2, pad = pad, parent = self.frame })
end

function Game:build(width, height, frame)
    self.frame = frame
    self.start_at = Store.running() or self.start_at
    local pad = Screen:scaleBySize(16)
    local gap = Screen:scaleBySize(12)
    local landscape = width > height
    local dial_size, inner, msg_h
    if landscape then
        dial_size = math.min(math.floor(width * 0.5) - pad * 2, height - pad * 2)
        inner = width - dial_size - pad * 4
        msg_h = Screen:scaleBySize(150)
    else
        inner = width - pad * 2
        dial_size = math.min(inner, math.floor(height * 0.5))
        msg_h = Screen:scaleBySize(110)
    end
    dial_size = math.max(Screen:scaleBySize(150), dial_size)
    self.dial = Dial:new{ size = dial_size, game = self }
    self.msg = Msg:new{ width = inner, height = msg_h, game = self }
    local controls = self:controls(inner)
    local right = VerticalGroup:new{ align = "center", self.msg, VerticalSpan:new{ width = gap }, controls }
    if landscape then
        return CenterContainer:new{ dimen = Geom:new{ w = width, h = height },
            HorizontalGroup:new{ align = "center", self.dial, HorizontalSpan:new{ width = pad * 2 }, right } }
    end
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = height },
        VerticalGroup:new{ align = "center", self.dial, VerticalSpan:new{ width = gap }, right } }
end

-------------------------------------------------------------------- the clock

function Game:schedule()
    UIManager:unschedule(self.tick_fn)
    if not self.start_at then return end
    local elapsed = Store.now() - self.start_at
    UIManager:scheduleIn(1 - (elapsed % 1) + 0.02, self.tick_fn)
end

function Game:onTick()
    if not (self.frame and self.start_at) or self.frame.closing then return end
    local elapsed = Store.now() - self.start_at
    local slot = math.floor(elapsed / Core.MESSAGE_SECONDS)
    if slot ~= self.slot then
        self.slot = slot
        -- a new message, and a clean (non-flashing) refresh of the stopwatch to clear what the quick ones leave
        UIManager:setDirty(self.frame, function() return "ui", self.msg.dimen end)
        UIManager:setDirty(self.frame, function() return "ui", self.dial.dimen end)
    else
        UIManager:setDirty(self.frame, function() return "fast", self.dial.dimen end)
    end
    self:schedule()
end

function Game:start(frame)
    self.frame = frame or self.frame
    if self.start_at then
        keepAwake(true)
        self.awake = true
        self.slot = math.floor((Store.now() - self.start_at) / Core.MESSAGE_SECONDS)
        self:schedule()
    end
end

function Game:stop()
    UIManager:unschedule(self.tick_fn)
    if self.awake then keepAwake(false) self.awake = false end
end

-------------------------------------------------------------------- actions

--- the screen is rebuilt so the button changes
function Game:rebuild()
    if self.frame and self.frame.refresh then self.frame:refresh("ui") end
end

function Game:save() end   -- nothing to keep (the frame asks)

function Game:startWatch()
    self.start_at = Store.now()
    self.stopped = nil
    Store.setRunning(self.start_at)
    self:rebuild()
    self:start(self.frame)
end

function Game:stopWatch()
    if not self.start_at then return end
    self.stopped = math.max(0, Store.now() - self.start_at)
    self.start_at = nil
    Store.setRunning(nil)
    self:stop()
    self:rebuild()
end

function Game:reset()
    self.stopped = nil
    self:rebuild()
end

return Game
