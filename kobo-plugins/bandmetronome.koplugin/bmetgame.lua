--[[--
Band Metronome's game module, shown in Band Tools & Games' game screen (bcframe.lua: the band top bar
with Home, Back to music and ⋯ is the frame's; this draws everything under it).

Landscape:
    ┏━━━┓ ┌───┐ ┌───┐ ┌───┐       beat boxes: the beat now is black,
    ┃ 1 ┃ │ 2 │ │ 3 │ │ 4 │       the first of the bar has a thick border
    ┗━━━┛ └───┘ └───┘ └───┘
        [ 120 ]                 [        START        ]
     beats a minute · Allegro   [ Beats in a bar: 4   ]
    [-5] [-1] [+1] [+5]         [ Light on beat 1: On ]
Portrait: the same three blocks stacked.

E-ink can't show beats exactly on time (a quick refresh takes roughly 0.1–0.25 s and varies), so:
- each beat redraws only the two boxes that changed, straight onto the screen, with KOReader's
  "fast" (black and white) refresh: nothing else is repainted, nothing is grey;
- beats are timed from the start (bmetcore), so late drawing never makes the tempo drift;
- or, instead of the boxes, the frontlight flashes on every beat (bmetpulse; longer on beat 1), with
  nothing redrawn on the screen while it runs (John, 7 Dec: the flash and the boxes together didn't look
  in step, so it's one or the other: "Show the beat: On the screen / With the light");
- the screen gets a clean refresh when it stops.

It stops when the game screen closes (game:stop), the Kobo goes to sleep (onSuspend on the content
widget) or KOReader quits, and keeps the Kobo awake while it runs. The tempo, beats in a bar and the
light setting are kept in the plugin's settings (settings/bandmetronome.lua, given by Band Tools & Games).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Core = require("bmetcore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local Pulse = require("bmetpulse")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

---------------------------------------------------------------------------
-- Clock and staying awake
---------------------------------------------------------------------------

--- Seconds, as precisely as this KOReader allows (a steady clock where there is one).
local clock
do
    local ok, time = pcall(require, "ui/time")
    if ok and type(time) == "table" and type(time.to_s) == "function" then
        local src = type(time.monotonic) == "function" and time.monotonic or time.now
        clock = function() return time.to_s(src()) end
    else
        local util = require("ffi/util")
        clock = function()
            local s, us = util.gettime()
            return s + us / 1e6
        end
    end
end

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
-- The beat boxes
---------------------------------------------------------------------------

local Row = Widget:extend{ width = 600, height = 200, game = nil }

function Row:getSize() return Geom:new{ w = self.width, h = self.height } end

--- Each box's place (relative to the row), worked out once per layout.
function Row:layout()
    local n = self.game:beats()
    local gap = Screen:scaleBySize(n > 8 and 8 or 14)
    local bh = self.height
    local bw = math.floor((self.width - gap * (n - 1)) / n)
    bw = math.min(bw, math.floor(bh * 1.6))
    local total = bw * n + gap * (n - 1)
    local x0 = math.floor((self.width - total) / 2)
    self.boxes = {}
    for i = 1, n do
        self.boxes[i] = { x = x0 + (i - 1) * (bw + gap), y = 0, w = bw, h = bh }
    end
    self.font = Font:getFace("cfont", math.max(14, math.min(math.floor(bh * 0.4), math.floor(bw * 0.6))))
end

function Row:paintBox(bb, i, on)
    local b = self.boxes and self.boxes[i]
    if not (b and self.dimen) then return end
    local x, y = self.dimen.x + b.x, self.dimen.y + b.y
    local t = math.max(3, math.floor(math.min(b.w, b.h) * 0.035))
    if i == 1 and #self.boxes > 1 then t = math.max(t + 4, math.floor(t * 2.6)) end   -- the bar's first beat
    bb:paintRect(x, y, b.w, b.h, BLACK)
    if not on then bb:paintRect(x + t, y + t, b.w - 2 * t, b.h - 2 * t, WHITE) end
    local tw = TextWidget:new{ text = tostring(i), face = self.font, bold = true, fgcolor = on and WHITE or BLACK }
    local sz = tw:getSize()
    tw:paintTo(bb, x + math.floor((b.w - sz.w) / 2), y + math.floor((b.h - sz.h) / 2))
    tw:free()
end

function Row:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    if not self.boxes then self:layout() end
    bb:paintRect(x, y, self.width, self.height, WHITE)
    local cur = self.game:current()
    for i = 1, #self.boxes do self:paintBox(bb, i, i == cur) end
end

--- The screen area of box i (for a refresh), or nil.
function Row:boxArea(i)
    local b = self.boxes and self.boxes[i]
    if not (b and self.dimen) then return nil end
    return Geom:new{ x = self.dimen.x + b.x, y = self.dimen.y + b.y, w = b.w, h = b.h }
end

--- What build() returns: the content under the bar. It's in the frame's widget tree, so it hears
-- KOReader's Suspend (the Kobo going to sleep) and stops the beat then.
local Content = WidgetContainer:extend{ game = nil }

function Content:onSuspend()
    if self.game then self.game:stopBeats() end
end

---------------------------------------------------------------------------
-- The game
---------------------------------------------------------------------------

local Game = {}
Game.__index = Game

Game.rules = _([[Metronome

Tap START and the beat boxes fill in turn; the first beat of each bar has the thick border. Change the speed with –5 –1 +1 +5, or tap the number to type it. Beats in a bar: 1 to 12 (1 = every beat the same).

Show the beat: On the screen (the boxes) or With the light (the light flashes on every beat, a longer flash on the first beat of the bar, and the screen stays still).

An e-ink screen takes a moment to change, so use the metronome to set the tempo or count in, not to play exactly in time with.

It stops when you leave this screen or the Kobo goes to sleep, and keeps the Kobo awake while it runs.]])

function Game.new(settings, _opts)
    local g = setmetatable({ settings = settings, shown = 0 }, Game)
    g.tick_fn = function() g:onTick() end
    g.off_fn = function() if g.running and g.shown > 0 then g:showBox(0) end end
    return g
end

-------------------------------------------------------------------- settings

function Game:get(key, default)
    local v = self.settings and self.settings:readSetting(key)
    if v == nil then return default end
    return v
end

function Game:set(key, value)
    if not self.settings then return end
    self.settings:saveSetting(key, value)
    self.settings:flush()
end

function Game:bpm() return Core.clampBpm(self:get("bpm", Core.DEFAULT_BPM)) end
function Game:beats() return Core.clampBeats(self:get("beats", Core.DEFAULT_BEATS)) end
--- How the beat is shown: "screen" (the boxes) or "light" (frontlight flashes, where there's a light).
function Game:mode()
    if Pulse.available() and self:get("show") == "light" then return "light" end
    return "screen"
end

--- The box to fill: the beat now while running, none when stopped.
function Game:current() return self.running and self.shown or 0 end

function Game:save() end   -- every change is saved as it's made

-------------------------------------------------------------------- building

local function button(text, width, cb, opts)
    opts = opts or {}
    return Button:new{
        text = text, width = width, callback = cb, radius = Size.radius.button,
        text_font_size = opts.size or 22, text_font_bold = opts.bold ~= false,
        bordersize = opts.border or Size.border.button, padding_v = opts.pad,
        show_parent = opts.parent,
    }
end

--- The tempo block: the number (tap to type one), its name, −5 −1 +1 +5.
function Game:tempoBlock(width)
    local gap = Screen:scaleBySize(10)
    local bpm = self:bpm()
    local parent = self.frame
    local number = Button:new{
        text = tostring(bpm), width = math.min(width, Screen:scaleBySize(360)),
        text_font_size = 84, text_font_bold = true, bordersize = Size.border.button,
        radius = Size.radius.button, callback = function() self:typeTempo() end, show_parent = parent,
    }
    local name = TextWidget:new{
        text = T(_("beats a minute · %1"), Core.tempoName(bpm)),
        face = Font:getFace("cfont", 22), max_width = width,
    }
    local step_w = math.floor((width - 3 * gap) / 4)
    local steps = HorizontalGroup:new{ align = "center" }
    for i, d in ipairs({ -5, -1, 1, 5 }) do
        if i > 1 then table.insert(steps, HorizontalSpan:new{ width = gap }) end
        table.insert(steps, button(d > 0 and ("+" .. d) or ("–" .. -d), step_w,
            function() self:changeTempo(d) end, { size = 30, parent = parent, pad = Screen:scaleBySize(10) }))
    end
    return VerticalGroup:new{ align = "center",
        number, VerticalSpan:new{ width = gap }, name, VerticalSpan:new{ width = gap * 2 }, steps }
end

--- START / STOP and the two settings.
function Game:controlBlock(width)
    local gap = Screen:scaleBySize(14)
    local parent = self.frame
    local group = VerticalGroup:new{ align = "center" }
    table.insert(group, button(self.running and _("STOP") or _("START"), width,
        function() if self.running then self:stopBeats() else self:startBeats() end end,
        { size = 36, border = Size.border.thick, pad = Screen:scaleBySize(22), parent = parent }))
    table.insert(group, VerticalSpan:new{ width = gap })
    table.insert(group, button(T(_("Beats in a bar: %1"), self:beats()), width,
        function() self:chooseBeats() end, { size = 22, bold = false, parent = parent }))
    if Pulse.available() then
        table.insert(group, VerticalSpan:new{ width = gap })
        table.insert(group, button(self:mode() == "light" and _("Show the beat: With the light")
            or _("Show the beat: On the screen"),
            width, function() self:chooseMode() end, { size = 22, bold = false, parent = parent }))
    end
    return group
end

function Game:build(width, height, frame)
    self.frame = frame
    local pad = Screen:scaleBySize(24)
    local content
    if width > height then
        local row_h = math.floor(height * 0.33)
        self.row = self:beatArea(width - 2 * pad, row_h)
        local half = math.floor((width - 3 * pad) / 2)
        local lower_h = height - row_h - 3 * pad
        content = VerticalGroup:new{ align = "center",
            VerticalSpan:new{ width = pad }, self.row, VerticalSpan:new{ width = pad },
            HorizontalGroup:new{ align = "center",
                CenterContainer:new{ dimen = Geom:new{ w = half, h = lower_h }, self:tempoBlock(half) },
                HorizontalSpan:new{ width = pad },
                CenterContainer:new{ dimen = Geom:new{ w = half, h = lower_h },
                    self:controlBlock(math.min(half, Screen:scaleBySize(520))) },
            },
        }
    else
        local inner = width - 2 * pad
        local tempo = self:tempoBlock(math.min(inner, Screen:scaleBySize(560)))
        local controls = self:controlBlock(math.min(inner, Screen:scaleBySize(520)))
        -- the boxes get what's left once the buttons fit (at most a quarter of the height)
        local rest = height - tempo:getSize().h - controls:getSize().h - 4 * pad
        local row_h = math.max(Screen:scaleBySize(60), math.min(math.floor(height * 0.25), rest))
        self.row = self:beatArea(inner, row_h)
        content = VerticalGroup:new{ align = "center",
            self.row, VerticalSpan:new{ width = pad }, tempo, VerticalSpan:new{ width = pad }, controls }
    end
    return Content:new{ game = self, dimen = Geom:new{ w = width, h = height },
        CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, content } }
end

--- The top of the screen: the beat boxes, or (light mode) a note to watch the light.
function Game:beatArea(width, height)
    if self:mode() == "screen" then
        return Row:new{ width = width, height = height, game = self }
    end
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local note = VerticalGroup:new{ align = "center",
        TextWidget:new{ text = _("Watch the light"), face = Font:getFace("cfont", 40), bold = true,
            max_width = width },
        VerticalSpan:new{ width = Screen:scaleBySize(10) },
        TextBoxWidget:new{ text = _("It flashes on every beat, with a longer flash on the first beat of the bar."),
            face = Font:getFace("cfont", 22), width = math.min(width, Screen:scaleBySize(600)), alignment = "center" },
    }
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, note }
end

--- Lay out and redraw everything (after a button changed something).
function Game:rebuild(mode)
    if self.frame and self.frame.refresh then self.frame:refresh(mode or "ui") end
end

-------------------------------------------------------------------- the beat

--- Is the game screen on top (nothing open over it)? Then a beat may be painted straight onto the screen.
function Game:onTop()
    local ok, top = pcall(function()
        local stack = UIManager._window_stack
        return stack and stack[#stack] and stack[#stack].widget
    end)
    if ok and top then return top == self.frame end
    return true
end

--- Show box `i` instead of the one showing now, refreshing only those two boxes.
function Game:showBox(i)
    local was = self.shown
    self.shown = i
    local row = self.row
    if not (row and row.boxes and row.dimen) then return end
    local area
    for _k, j in ipairs({ was, i }) do
        local a = j > 0 and row:boxArea(j)
        if a then area = area and area:combine(a) or a end
    end
    if not area then return end
    if self:onTop() then
        row:paintBox(Screen.bb, was, false)
        row:paintBox(Screen.bb, i, true)
        UIManager:setDirty(nil, "fast", area)
    elseif self.frame then
        UIManager:setDirty(self.frame, function() return "fast", area end)
    end
end

function Game:schedule(wait)
    UIManager:unschedule(self.tick_fn)
    if self.running then UIManager:scheduleIn(wait, self.tick_fn) end
end

function Game:onTick()
    if not self.running then return end
    local now = clock()
    local n = Core.beatAt(self.t0, self.iv, now)
    if n <= self.last_n then
        -- woken a little early: wait for the beat
        self:schedule(Core.waitAfter(self.t0, self.iv, self.last_n, now))
        return
    end
    self:playBeat(n, now)
end

function Game:playBeat(n, now)
    self.last_n = n
    self.last_time = Core.timeOf(self.t0, self.iv, n)
    local in_bar = Core.inBar(n, self:beats())
    if self.light then
        -- light mode: a flash on every beat, longer on the bar's first; nothing drawn on the screen
        local long = in_bar == 1 and self:beats() > 1
        Pulse.flash(Core.flashSeconds(self.iv, long))
    else
        self:showBox(in_bar)
    end
    if not self.light and self:beats() == 1 then
        -- one box only: it goes white again halfway to the next beat, or it would just stay black
        UIManager:unschedule(self.off_fn)
        UIManager:scheduleIn(self.iv / 2, self.off_fn)
    end
    -- how late the timer woke for this beat, for the log (the screen adds its own delay on top)
    self.late_max = math.max(self.late_max or 0, now - self.last_time)
    self:schedule(Core.waitAfter(self.t0, self.iv, n, clock()))
end

function Game:startBeats()
    if self.running then return end
    self.running = true
    self.iv = Core.interval(self:bpm())
    self.light = self:mode() == "light"
    self.t0 = clock()
    self.last_n = -1
    self.late_max = 0
    keepAwake(true)
    self:rebuild("ui")          -- the button says STOP
    -- the first beat once that drawing is out of the way
    UIManager:nextTick(function()
        if not self.running then return end
        self.t0 = clock()
        self:playBeat(0, self.t0)
    end)
end

--- Stop the beat. quiet: don't redraw (the screen is closing).
function Game:stopBeats(quiet)
    if not self.running then return end
    self.running = false
    UIManager:unschedule(self.tick_fn)
    UIManager:unschedule(self.off_fn)
    Pulse.stop()
    keepAwake(false)
    logger.info("Band Metronome: stopped after", self.last_n + 1, "beats; latest timer",
        string.format("%.3f s", self.late_max or 0))
    self.shown = 0
    if not quiet then self:rebuild("ui") end   -- a clean refresh clears what the quick ones left
end

--- The game screen is closing (Back to music, Home, Other games, ✕, KOReader quitting).
function Game:stop() self:stopBeats(true) end

-------------------------------------------------------------------- buttons

function Game:setTempo(bpm)
    bpm = Core.clampBpm(bpm)
    self:set("bpm", bpm)
    if self.running then
        -- carry on from the last beat at the new speed, keeping the place in the bar
        local iv = Core.interval(bpm)
        self.t0 = Core.rebase(self.last_time, self.last_n, iv)
        self.iv = iv
        self:schedule(Core.waitAfter(self.t0, self.iv, self.last_n, clock()))
    end
    self:rebuild("ui")
end

function Game:changeTempo(d) self:setTempo(self:bpm() + d) end

function Game:typeTempo()
    local InputDialog = require("ui/widget/inputdialog")
    local dialog
    dialog = InputDialog:new{
        title = T(_("Beats a minute (%1 to %2)"), Core.MIN_BPM, Core.MAX_BPM),
        input = tostring(self:bpm()),
        input_type = "number",
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Set"), is_enter_default = true, callback = function()
                local v = tonumber(dialog:getInputText())
                UIManager:close(dialog)
                if v then self:setTempo(v) end
            end },
        } },
    }
    UIManager:show(dialog)
    pcall(function() dialog:onShowKeyboard() end)
end

function Game:chooseBeats()
    local dialog
    local rows, row = {}, {}
    for n = Core.MIN_BEATS, Core.MAX_BEATS do
        table.insert(row, {
            text = (n == self:beats() and "✓ " or "") .. tostring(n),
            callback = function()
                UIManager:close(dialog)
                self:set("beats", n)
                self.shown = 0
                self:rebuild("ui")
            end,
        })
        if #row == 4 then table.insert(rows, row); row = {} end
    end
    if #row > 0 then table.insert(rows, row) end
    dialog = ButtonDialog:new{ title = _("Beats in a bar"), title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

function Game:chooseMode()
    local dialog
    local function choice(text, value)
        return { {
            text = (self:mode() == value and "✓ " or "") .. text,
            callback = function()
                UIManager:close(dialog)
                if self:mode() == value then return end
                self:stopBeats(true)
                self:set("show", value)
                self.shown = 0
                self:rebuild("ui")
            end,
        } }
    end
    dialog = ButtonDialog:new{
        title = _("Show the beat"), title_align = "center",
        buttons = {
            choice(_("On the screen (the boxes)"), "screen"),
            choice(_("With the light (flashes, longer on beat 1)"), "light"),
        },
    }
    UIManager:show(dialog)
end

return Game
