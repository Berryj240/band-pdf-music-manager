--[[--
Band 80s Games: the console screen (inside Band Tools & Games' frame, bcframe.lua) that every
80s game plays on, and the "80s Games" dropdown that picks the game.

    landscape
    ┌──────────────┬────────────────────────┬──────────────────┐
    │              │                        │ [80s Games: ▼  ] │
    │     ┌───┐    │                        │  Score 4 Best 9  │
    │ ┌───┼ ▲ ┼───┐│        field           │    [ START ]     │
    │ │ ◀ │ ● │ ▶ ││       (square)         │                  │
    │ └───┼ ▼ ┼───┘│                        │  (𝄢 B)   (𝄡 A)   │
    │     └───┘    │                        │                  │
    └──────────────┴────────────────────────┴──────────────────┘

    portrait: the dropdown, the field, the score, then the arrows (left) and START, B, A (right)
    below it (John: the controls never above the field).

START sits above B and A (John, 13 Nov). A shows an alto clef and B a bass clef (icons/, from
Noto Music, OFL), drawn straight from the plugin's folder; the letters if they can't be drawn.

A game module (GAMES below) gives:
    id, name, rules, aliases = { a = "start", ... } (buttons that act as another; optional)
    new(saved, console)    → a game; saved = its table in settings/band80s.lua (may be empty)
    g:interval()           → seconds between moves
    g:step()               → nil | "status" (the score line changed) | "clean" (the score line changed and the
                             field changed a lot: rows cleared, a new wave; a clean refresh) | "end" (game over)
    g:paint(bb, x, y, size) (only black and white for anything that moves: e-ink's quick refresh shows no
                           greys, so a grey thing vanishes; a game may call console:noteCells(cells) from
                           paint so only the squares that changed are refreshed, see Console:noteCells)
    g:press(what, running) → true when the field changed, "status" when the score line did too, "clean" as step
                             (what: up/down/left/right/a/b)
    g:starts(what)         → does this button start a paused game (and restart a finished one)?
    g:isOver(), g:newGame(), g:finish() (scores at the end), g:data() (table to save)
    g:statusText(running)  → score line, hint
    g:captions(running)    → { a = "...", b = "...", start = "..." } shown under the buttons
    g:menuItems(console)   → extra ⋯ items (optional)

Battery (e-ink), as Band Snake 0.1.0: only the field is redrawn each move ("fast", a clean "ui"
every CLEAN_EVERY moves); the clock runs only while running and on screen (pause, ⋯, the
dropdown, Back to music, Exit game and the device going to sleep stop it); standby is held off
only while it runs.

Saved in koreader/settings/band80s.lua: game = "<id>" (the last game played) and one table per
game under its id. Band Snake's saved game and scores (settings/bandsnake.lua) are taken over
the first time.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local GAMES = {
    { id = "snake", module = "b80snake" },
    { id = "invaders", module = "b80invaders" },
    { id = "blocks", module = "b80blocks" },
}
local CLEAN_EVERY = 30

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local LIGHT = Blitbuffer.COLOR_LIGHT_GRAY

-- A filled triangle pointing `dir`, centred on (cx, cy), `size` across.
local function triangle(bb, cx, cy, size, dir, c)
    local half = math.floor(size / 2)
    for i = 0, half do
        local len = math.floor(size * i / half / 2) * 2 + 1
        local a = math.floor(len / 2)
        if dir == "up" then
            bb:paintRect(cx - a, cy - half + i, len, 1, c)
        elseif dir == "down" then
            bb:paintRect(cx - a, cy + half - i, len, 1, c)
        elseif dir == "left" then
            bb:paintRect(cx - half + i, cy - a, 1, len, c)
        else
            bb:paintRect(cx + half - i, cy - a, 1, len, c)
        end
    end
end

-- Text centred on (cx, top). With `shrink`, a smaller font (down to 12) rather than cutting it short.
local function text(bb, str, cx, top, size, bold, max_w, shrink)
    if not str or str == "" then return end
    if shrink and max_w then
        while size > 12 do
            local probe = TextWidget:new{ text = str, face = Font:getFace("cfont", size), bold = bold }
            local fits = probe:getSize().w <= max_w
            probe:free()
            if fits then break end
            size = size - 1
        end
    end
    local w = TextWidget:new{ text = str, face = Font:getFace("cfont", size), bold = bold, max_width = max_w }
    local sz = w:getSize()
    w:paintTo(bb, cx - math.floor(sz.w / 2), top)
    w:free()
end

---------------------------------------------------------------------------
-- The field (the game draws it)
---------------------------------------------------------------------------

local Field = InputContainer:extend{ size = 300, console = nil }

function Field:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.size, h = self.size }
    local range = function() return self.dimen end
    self.ges_events = {
        SwipeField = { GestureRange:new{ ges = "swipe", range = range } },
        TapField = { GestureRange:new{ ges = "tap", range = range } },
    }
end

function Field:getSize() return Geom:new{ w = self.size, h = self.size } end

local SWIPES = { north = "up", south = "down", west = "left", east = "right" }

function Field:onSwipeField(_arg, ges)
    local dir = ges and SWIPES[ges.direction]
    if dir then self.console:press(dir) end
    return true
end

-- A tap on the field pauses or goes on, like Start.
function Field:onTapField()
    self.console:press("start")
    return true
end

-- Going to sleep stops the clock (it stays paused on waking).
function Field:onSuspend()
    self.console:pause()
end

function Field:paintTo(bb, x, y)
    if self.dimen.x ~= x or self.dimen.y ~= y then self.console.prev_cells = nil end
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.size, self.size, WHITE)
    local ok, err = pcall(self.console.game.paint, self.console.game, bb, x, y, self.size)
    if not ok then logger.warn("Band 80s Games: drawing failed:", err) end
end

---------------------------------------------------------------------------
-- The arrows: ▲ / ◀ ● ▶ / ▼ in a 3 × 3 square (the middle does nothing, as on a real pad)
---------------------------------------------------------------------------

local Pad = InputContainer:extend{ size = 300, console = nil }

local CELLS = { [2] = "up", [4] = "left", [6] = "right", [8] = "down" }

function Pad:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.size, h = self.size }
    local range = function() return self.dimen end
    self.ges_events = {
        TapPad = { GestureRange:new{ ges = "tap", range = range } },
        HoldPad = { GestureRange:new{ ges = "hold", range = range } },
        SwipePad = { GestureRange:new{ ges = "swipe", range = range } },
    }
end

function Pad:getSize() return Geom:new{ w = self.size, h = self.size } end

function Pad:buttonAt(px, py)
    local c = self.size / 3
    local col = math.floor((px - self.dimen.x) / c)
    local row = math.floor((py - self.dimen.y) / c)
    if col < 0 or col > 2 or row < 0 or row > 2 then return nil end
    return CELLS[row * 3 + col + 1]
end

--- Centre of a button (for tests).
function Pad:centreOf(name)
    for i, v in pairs(CELLS) do
        if v == name then
            local c = self.size / 3
            local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
            return math.floor(self.dimen.x + (col + 0.5) * c), math.floor(self.dimen.y + (row + 0.5) * c)
        end
    end
end

function Pad:onTapPad(_arg, ges)
    local b = ges and ges.pos and self:buttonAt(ges.pos.x, ges.pos.y)
    if b then self.console:press(b) end
    return true
end
-- A press held a little too long still counts.
Pad.onHoldPad = Pad.onTapPad
-- A quick flick on a button (fingers slide when hurrying) counts as a press of where it started.
function Pad:onSwipePad(_arg, ges) return self:onTapPad(_arg, ges) end

function Pad:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local c = math.floor(self.size / 3)
    local m = math.max(4, math.floor(c / 14))
    local border = math.max(3, math.floor(c / 30))
    local r = math.floor(c / 8)
    bb:paintRect(x, y, self.size, self.size, WHITE)
    -- the hub in the middle
    local hub = math.floor(c * 0.3)
    bb:paintCircle(x + c + math.floor(c / 2), y + c + math.floor(c / 2), hub, LIGHT, hub)
    for i, name in pairs(CELLS) do
        local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
        local bx, by = x + col * c + m, y + row * c + m
        local bw = c - 2 * m
        bb:paintBorder(bx, by, bw, bw, border, BLACK, r)
        triangle(bb, bx + math.floor(bw / 2), by + math.floor(bw / 2), math.floor(bw * 0.5), name, BLACK)
    end
end

---------------------------------------------------------------------------
-- A, B and Start
---------------------------------------------------------------------------

local Keys = InputContainer:extend{ width = 300, height = 300, console = nil }

function Keys:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    local range = function() return self.dimen end
    self.ges_events = {
        TapKeys = { GestureRange:new{ ges = "tap", range = range } },
        HoldKeys = { GestureRange:new{ ges = "hold", range = range } },
        SwipeKeys = { GestureRange:new{ ges = "swipe", range = range } },
    }
    self:measure()
end

function Keys:getSize() return Geom:new{ w = self.width, h = self.height } end

--- Where the buttons go (relative to the widget's top left): START on top (John, 13 Nov), then B and A.
function Keys:measure()
    local w, h = self.width, self.height
    local m = Screen:scaleBySize(10)
    self.cap_h = Screen:scaleBySize(30)
    local gap = Screen:scaleBySize(20)
    local start_w = math.min(w - 2 * m, math.max(math.floor(w * 0.6), Screen:scaleBySize(140)))
    local start_h = Screen:scaleBySize(56)
    local d = math.min(math.floor((w - 3 * m) / 2), h - start_h - 2 * self.cap_h - gap, Screen:scaleBySize(200))
    d = math.max(d, Screen:scaleBySize(40))
    start_h = math.max(start_h, math.floor(d * 0.42))
    local total = start_h + self.cap_h + gap + d + self.cap_h
    local top = math.max(0, math.floor((h - total) / 2))
    self.d = d
    self.start = { math.floor((w - start_w) / 2), top, start_w, start_h }
    local cy = top + start_h + self.cap_h + gap + math.floor(d / 2)
    -- B on the left, A on the right (as on the consoles)
    self.b_c = { math.floor(w / 4) + math.floor(m / 2), cy }
    self.a_c = { w - math.floor(w / 4) - math.floor(m / 2), cy }
    if self.a_c[1] - self.b_c[1] < d + m then
        self.b_c[1] = math.floor(w / 2 - (d + m) / 2)
        self.a_c[1] = math.floor(w / 2 + (d + m) / 2)
    end
    self.split_y = top + start_h + self.cap_h + math.floor(gap / 2)
end

function Keys:buttonAt(px, py)
    local x, y = px - self.dimen.x, py - self.dimen.y
    if x < 0 or y < 0 or x > self.width or y > self.height then return nil end
    if y < self.split_y then return "start" end
    return x < (self.a_c[1] + self.b_c[1]) / 2 and "b" or "a"
end

--- Centre of a button (for tests).
function Keys:centreOf(name)
    if name == "a" then return self.dimen.x + self.a_c[1], self.dimen.y + self.a_c[2] end
    if name == "b" then return self.dimen.x + self.b_c[1], self.dimen.y + self.b_c[2] end
    local s = self.start
    return self.dimen.x + s[1] + math.floor(s[3] / 2), self.dimen.y + s[2] + math.floor(s[4] / 2)
end

--- The clef for button "a" (alto) or "b" (bass), `size` square, from the plugin's icons folder
-- (Noto Music, OFL). Drawn by this widget, so unlike a menu-bar icon it needn't go into
-- KOReader's icons folder or wait for a restart. nil when it can't be loaded.
local CLEF_FILES = { a = "band80s.alto.svg", b = "band80s.bass.svg" }

function Keys:clef(which, size)
    self.clefs = self.clefs or {}
    local key = which .. size
    if self.clefs[key] == nil then
        self.clefs[key] = false
        local dir = self.console and self.console.dir
        if dir and CLEF_FILES[which] then
            local ok, w = pcall(function()
                local ImageWidget = require("ui/widget/imagewidget")
                local img = ImageWidget:new{
                    file = dir .. "/icons/" .. CLEF_FILES[which],
                    width = size, height = size, alpha = true, is_icon = true,
                }
                img:_render()
                return img
            end)
            if ok and w then self.clefs[key] = w else logger.warn("Band 80s Games: no clef picture:", w) end
        end
    end
    return self.clefs[key] or nil
end

function Keys:onCloseWidget()
    for _k, w in pairs(self.clefs or {}) do
        if w then pcall(function() w:free() end) end
    end
    self.clefs = nil
end

function Keys:onTapKeys(_arg, ges)
    local b = ges and ges.pos and self:buttonAt(ges.pos.x, ges.pos.y)
    if b then self.console:press(b) end
    return true
end
Keys.onHoldKeys = Keys.onTapKeys
function Keys:onSwipeKeys(_arg, ges) return self:onTapKeys(_arg, ges) end

function Keys:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, WHITE)
    local con = self.console
    local caps = con.game:captions(con.running) or {}
    local r = math.floor(self.d / 2)
    local border = math.max(3, math.floor(self.d / 30))
    local cap_w = math.floor(self.width / 2) - Screen:scaleBySize(4)
    for _i, k in ipairs({ { "b", self.b_c }, { "a", self.a_c } }) do
        local cx, cy = x + k[2][1], y + k[2][2]
        bb:paintCircle(cx, cy, r, BLACK, border)
        -- A = an alto clef, B = a bass clef (John, 13 Nov); the letter if the picture can't be drawn
        local pic = self:clef(k[1], math.floor(self.d * 0.62))
        if pic then
            local sz = pic:getSize()
            pic:paintTo(bb, cx - math.floor(sz.w / 2), cy - math.floor(sz.h / 2))
        else
            -- (font sizes are given before KOReader scales them for the screen)
            local face_size = math.max(16, math.floor(self.d * 0.32 * 1000 / Screen:scaleBySize(1000)))
            local tw = TextWidget:new{ text = k[1]:upper(), face = Font:getFace("tfont", face_size), bold = true }
            local sz = tw:getSize()
            tw:paintTo(bb, cx - math.floor(sz.w / 2), cy - math.floor(sz.h / 2))
            tw:free()
        end
        -- (each caption gets the room between the buttons' centres, so neighbours never touch)
        text(bb, caps[k[1]], cx, cy + r + Screen:scaleBySize(4), 18, false,
            math.min(cap_w, self.a_c[1] - self.b_c[1] - Screen:scaleBySize(6)), true)
    end
    local s = self.start
    local sx, sy = x + s[1], y + s[2]
    local rr = math.floor(s[4] / 2)
    bb:paintRoundedRect(sx, sy, s[3], s[4], LIGHT, rr)
    bb:paintBorder(sx, sy, s[3], s[4], border, BLACK, rr)
    local tw = TextWidget:new{ text = _("START"), face = Font:getFace("tfont", 22), bold = true }
    local sz = tw:getSize()
    tw:paintTo(bb, sx + math.floor((s[3] - sz.w) / 2), sy + math.floor((s[4] - sz.h) / 2))
    tw:free()
    text(bb, caps.start, sx + math.floor(s[3] / 2), sy + s[4] + Screen:scaleBySize(4), 18, false, self.width)
end

---------------------------------------------------------------------------
-- The battery (13 Nov, John: games can drain it, so a big gauge in the spare space)
---------------------------------------------------------------------------

--- { pct = 0..100, charging = bool } from KOReader's power device, or nil when there's no battery to show.
-- (KOReader reads the hardware at most once a minute, so asking often is cheap.) A Kobo Sage's power cover
-- counts too: its charge is added, as the cover tops the Kobo up.
local function batteryState()
    local ok, st = pcall(function()
        if Device.hasBattery and not Device:hasBattery() then return nil end
        local pd = Device:getPowerDevice()
        if not pd or not pd.getCapacity then return nil end
        local pct = tonumber(pd:getCapacity())
        if not pct then return nil end
        local out = { pct = math.max(0, math.min(100, math.floor(pct + 0.5))), charging = pd:isCharging() == true }
        if pd.isAuxBatteryConnected and pd:isAuxBatteryConnected() and pd.getAuxCapacity then
            out.aux = tonumber(pd:getAuxCapacity())
        end
        return out
    end)
    return ok and st or nil
end

local Battery = WidgetContainer:extend{ width = 300, height = 200, console = nil }

function Battery:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.state = batteryState()
end

function Battery:getSize() return Geom:new{ w = self.width, h = self.height } end

--- Read it again; true when what's shown would change.
function Battery:check()
    local st = batteryState()
    local a, b = self.state, st
    local same = (a == nil and b == nil) or (a and b and a.pct == b.pct and a.charging == b.charging and a.aux == b.aux)
    self.state = st
    return not same
end

function Battery:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, WHITE)
    local st = self.state
    if not st then return end
    local wide = self.width >= self.height * 2.2   -- portrait: beside the dropdown, words to the right
    local line = math.max(3, Screen:scaleBySize(3))
    local bw, bh, bx, by
    if wide then
        bh = math.floor(self.height * 0.62)
        bw = math.floor(bh * 2)
        bx, by = x + Screen:scaleBySize(4), y + math.floor((self.height - bh) / 2)
    else
        bw = math.min(math.floor(self.width * 0.62), Screen:scaleBySize(190))
        bh = math.floor(bw * 0.48)
        bx = x + math.floor((self.width - bw) / 2)
        by = y + math.max(0, math.floor(self.height / 2) - bh)
    end
    local nub_w, nub_h = math.max(4, math.floor(bw / 14)), math.floor(bh * 0.42)
    -- outline and nub
    bb:paintBorder(bx, by, bw, bh, line, BLACK, math.floor(bh / 8))
    bb:paintRect(bx + bw, by + math.floor((bh - nub_h) / 2), nub_w, nub_h, BLACK)
    -- the charge left, as a bar inside; black when there's plenty, grey when it's low
    local inner = line + math.max(2, math.floor(line / 2))
    local full_w = bw - 2 * inner
    local fill = math.floor(full_w * st.pct / 100 + 0.5)
    if st.pct > 0 and fill < 2 then fill = 2 end
    if fill > 0 then
        bb:paintRect(bx + inner, by + inner, fill, bh - 2 * inner, st.pct <= 20 and Blitbuffer.COLOR_GRAY or BLACK)
    end
    -- words
    local big = T(_("%1%"), st.pct)
    local small
    if st.charging then small = _("charging")
    elseif st.pct <= 10 then small = _("very low: charge soon")
    elseif st.pct <= 20 then small = _("low")
    end
    if st.aux then small = (small and (small .. " · ") or "") .. T(_("cover %1%"), st.aux) end
    if wide then
        local tx = bx + bw + nub_w + Screen:scaleBySize(10)
        local tw = TextWidget:new{ text = big, face = Font:getFace("tfont", 22), bold = true,
            max_width = x + self.width - tx }
        local th = tw:getSize().h
        local sh = small and Screen:scaleBySize(20) or 0
        local ty = y + math.floor((self.height - th - sh) / 2)
        tw:paintTo(bb, tx, ty)
        tw:free()
        if small then
            local sw = TextWidget:new{ text = small, face = Font:getFace("cfont", 14), max_width = x + self.width - tx }
            sw:paintTo(bb, tx, ty + th)
            sw:free()
        end
    else
        text(bb, big, x + math.floor(self.width / 2), by + bh + Screen:scaleBySize(6), 30, true, self.width)
        if small then
            text(bb, small, x + math.floor(self.width / 2), by + bh + Screen:scaleBySize(50), 18, false, self.width)
        end
    end
end

---------------------------------------------------------------------------
-- The score line (redrawn on its own when it changes)
---------------------------------------------------------------------------

local Status = WidgetContainer:extend{ width = 300, height = 100, console = nil }

function Status:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self:update()
end

function Status:getSize() return Geom:new{ w = self.width, h = self.height } end

function Status:update()
    if self[1] then self[1]:free() end
    local score, hint = self.console.game:statusText(self.console.running)
    self[1] = CenterContainer:new{
        dimen = Geom:new{ w = self.width, h = self.height },
        VerticalGroup:new{
            align = "center",
            -- (wraps rather than cutting "Best" off in a narrow column)
            TextBoxWidget:new{ text = score, face = Font:getFace("tfont", 22), bold = true, width = self.width, alignment = "center" },
            VerticalSpan:new{ width = Screen:scaleBySize(4) },
            TextBoxWidget:new{ text = hint, face = Font:getFace("cfont", 18), width = self.width, alignment = "center" },
        },
    }
end

function Status:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    bb:paintRect(x, y, self.width, self.height, WHITE)
    self[1]:paintTo(bb, x, y)
end

---------------------------------------------------------------------------
-- The console
---------------------------------------------------------------------------

local Console = {}
Console.__index = Console
Console.GAMES = GAMES

local function gameEntry(id)
    for _i, g in ipairs(GAMES) do
        if g.id == id then return g end
    end
    return GAMES[1]
end

--- Band Snake's (0.1.0) saved game and scores, once.
local function takeOverSnake(settings)
    if settings:readSetting("snake") ~= nil or settings:isTrue("took_over_snake") then return end
    pcall(function()
        local DataStorage = require("datastorage")
        local lfs = require("libs/libkoreader-lfs")
        local path = DataStorage:getSettingsDir() .. "/bandsnake.lua"
        if lfs.attributes(path, "mode") == "file" then
            local old = require("luasettings"):open(path):readSetting("snake")
            if type(old) == "table" then settings:saveSetting("snake", old) end
        end
    end)
    settings:makeTrue("took_over_snake")
end

function Console.new(settings, opts)
    local self = setmetatable({ settings = settings }, Console)
    -- the plugin's folder (for the clef pictures): Band Tools & Games passes it; else where this file is
    self.dir = type(opts) == "table" and opts.dir
    if not self.dir then
        local src = debug.getinfo(1, "S").source or ""
        self.dir = src:match("^@(.*)/[^/]*$")
    end
    takeOverSnake(settings)
    self.running = false
    self.moves = 0
    self.tick = function() self:onTick() end
    self:load(settings:readSetting("game"))
    return self
end

--- Load a game by id (the current one, if any, should be paused and saved first).
function Console:load(id)
    local entry = gameEntry(id)
    local mod = require(entry.module)
    local saved = self.settings:readSetting(entry.id)
    self.entry, self.mod = entry, mod
    self.game = mod.new(type(saved) == "table" and saved or {}, self)
    self.rules = mod.rules
    self.moves = 0
    self.prev_cells, self.area, self.uses_cells = nil, nil, false
end

function Console:gameName()
    return self.mod.name
end

function Console:build(width, height, frame)
    self.frame = frame
    local gap = Screen:scaleBySize(16)
    local drop_h = Screen:scaleBySize(70)
    local status_h = Screen:scaleBySize(160)
    local content
    if width >= height then
        -- landscape: arrows | field | dropdown, score, A B, Start
        local field = math.min(height - 2 * gap, math.floor(width * 0.5))
        local side = math.floor((width - field - 4 * gap) / 2)
        local pad = math.min(side, height - 2 * gap)
        self.field = Field:new{ size = field, console = self }
        self.pad = Pad:new{ size = pad, console = self }
        -- the arrows sit in the middle of the lower part; the battery fills the space above them
        local above = math.max(0, math.floor((height - pad) * 0.62))
        self.battery = Battery:new{ width = side, height = above, console = self }
        self.status = Status:new{ width = side, height = status_h, console = self }
        self.drop = self:dropButton(side, drop_h, true)
        local keys_h = height - 2 * gap - self.drop:getSize().h - status_h - gap
        self.keys = Keys:new{ width = side, height = keys_h, console = self }
        content = HorizontalGroup:new{
            align = "center",
            HorizontalSpan:new{ width = gap },
            -- the battery in the space above the arrows
            VerticalGroup:new{
                align = "center",
                self.battery,
                CenterContainer:new{ dimen = Geom:new{ w = side, h = pad }, self.pad },
                VerticalSpan:new{ width = math.max(0, height - self.battery.height - pad) },
            },
            HorizontalSpan:new{ width = gap },
            self.field,
            HorizontalSpan:new{ width = gap },
            VerticalGroup:new{
                align = "center",
                self.drop,
                VerticalSpan:new{ width = gap },
                self.status,
                self.keys,
            },
        }
    else
        -- portrait: dropdown, field, score, then arrows | A B Start
        status_h = Screen:scaleBySize(100)
        local inner = width - 2 * gap
        local bat_w = math.min(Screen:scaleBySize(260), math.floor(inner * 0.36))
        self.drop = self:dropButton(math.min(inner - bat_w - gap, Screen:scaleBySize(420)), Screen:scaleBySize(50), false)
        local drop = self.drop:getSize().h
        self.battery = Battery:new{ width = bat_w, height = drop, console = self }
        local half = math.floor((inner - gap) / 2)
        -- the controls get at least a third of the height; the field what's left (square)
        local below = math.max(math.floor(height / 3), Screen:scaleBySize(220))
        local field = math.min(inner, height - drop - status_h - below - 4 * gap)
        below = height - drop - field - status_h - 4 * gap
        local pad = math.min(half, below)
        self.field = Field:new{ size = field, console = self }
        self.pad = Pad:new{ size = pad, console = self }
        self.status = Status:new{ width = inner, height = status_h, console = self }
        self.keys = Keys:new{ width = half, height = below, console = self }
        content = VerticalGroup:new{
            align = "center",
            VerticalSpan:new{ width = gap },
            -- the dropdown with the battery beside it
            HorizontalGroup:new{ align = "center", self.drop, HorizontalSpan:new{ width = gap }, self.battery },
            VerticalSpan:new{ width = gap },
            self.field,
            self.status,
            HorizontalGroup:new{
                align = "center",
                CenterContainer:new{ dimen = Geom:new{ w = half, h = below }, self.pad },
                HorizontalSpan:new{ width = gap },
                self.keys,
            },
        }
    end
    return CenterContainer:new{ dimen = Geom:new{ w = width, h = height }, content }
end

--- The "80s Games" dropdown: shows the game being played; a tap lists them all.
function Console:dropButton(width, height, two_lines)
    return Button:new{
        -- two lines in the narrow landscape column, so a long game name fits
        text = two_lines and (_("80s Games") .. "  ▼\n" .. self:gameName())
            or T(_("80s Games: %1  ▼"), self:gameName()),
        text_font_size = 18,
        width = width,
        height = height,
        bordersize = Screen:scaleBySize(2),
        radius = Screen:scaleBySize(8),
        callback = function() self:showGames() end,
        show_parent = self.frame,
    }
end

function Console:showGames()
    self:pause()
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local rows = {}
    for _i, g in ipairs(GAMES) do
        local ok, mod = pcall(require, g.module)
        if ok then
            table.insert(rows, { {
                text = (g.id == self.entry.id and "✓  " or "") .. mod.name,
                callback = function()
                    UIManager:close(dialog)
                    self:switchTo(g.id)
                end,
            } })
        end
    end
    dialog = ButtonDialog:new{ title = _("80s Games"), title_align = "center", buttons = rows, width_factor = 0.5 }
    UIManager:show(dialog)
end

function Console:switchTo(id)
    if id == self.entry.id then return end
    self:pause()
    self:save()
    self.settings:saveSetting("game", id)
    self.settings:flush()
    self:load(id)
    if self.frame then self.frame:refresh("full") end
end

--- (0.4.0) From a game's paint: cells = { [key] = { sig, x, y, w, h } } for everything it drew that can
-- change (screen pixels). Squares whose sig differs from the last paint (or that appeared or went) are
-- added to the area waiting to be refreshed, so a quick refresh covers only what moved: quicker on e-ink
-- and fewer ghostly trails than refreshing the whole field every move.
function Console:noteCells(cells)
    self.uses_cells = true
    local prev = self.prev_cells or {}
    local x0, y0, x1, y1
    local function add(r)
        if not r then return end
        local rx, ry, rx1, ry1 = r[2], r[3], r[2] + r[4], r[3] + r[5]
        x0 = x0 and math.min(x0, rx) or rx
        y0 = y0 and math.min(y0, ry) or ry
        x1 = x1 and math.max(x1, rx1) or rx1
        y1 = y1 and math.max(y1, ry1) or ry1
    end
    for k, r in pairs(cells) do
        local o = prev[k]
        if not o or o[1] ~= r[1] or o[2] ~= r[2] or o[3] ~= r[3] or o[4] ~= r[4] or o[5] ~= r[5] then
            add(o)
            add(r)
        end
    end
    for k, o in pairs(prev) do
        if not cells[k] then add(o) end
    end
    self.prev_cells = cells
    if x0 then
        local a = self.area
        if a then
            local ax1, ay1 = math.max(a.x + a.w, x1), math.max(a.y + a.h, y1)
            a.x, a.y = math.min(a.x, x0), math.min(a.y, y0)
            a.w, a.h = ax1 - a.x, ay1 - a.y
        else
            self.area = Geom:new{ x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
        end
    end
end

--- The part of the field to refresh quickly: what changed since the last refresh, or the whole field
-- when the game doesn't say (or after a clean refresh).
function Console:fieldArea(mode)
    local d = self.field and self.field.dimen
    if mode ~= "fast" or not self.uses_cells then
        self.area = nil
        return d
    end
    local a = self.area
    self.area = nil
    if not a then return Geom:new{ x = d.x, y = d.y, w = 1, h = 1 } end
    -- a pixel or two of margin, and never outside the field
    local x0, y0 = math.max(d.x, a.x - 2), math.max(d.y, a.y - 2)
    local x1, y1 = math.min(d.x + d.w, a.x + a.w + 2), math.min(d.y + d.h, a.y + a.h + 2)
    if x1 <= x0 or y1 <= y0 then return Geom:new{ x = d.x, y = d.y, w = 1, h = 1 } end
    return Geom:new{ x = x0, y = y0, w = x1 - x0, h = y1 - y0 }
end

--- Redraw one part of the screen (repainting goes through the frame, so anything on top stays on top).
function Console:redraw(widget, mode)
    if not (self.frame and widget and widget.dimen) or self.frame.closing then return end
    if widget == self.field then
        UIManager:setDirty(self.frame, function()
            mode = mode or "fast"
            return mode, self:fieldArea(mode)
        end)
        return
    end
    UIManager:setDirty(self.frame, function() return mode or "fast", widget.dimen end)
end

function Console:updateStatus()
    if self.status then
        self.status:update()
        self:redraw(self.status, "ui")
    end
end

function Console:holdAwake(on)
    if on and not self.awake then
        self.awake = true
        pcall(function() UIManager:preventStandby() end)
    elseif not on and self.awake then
        self.awake = false
        pcall(function() UIManager:allowStandby() end)
    end
end

--- Read the battery again and redraw it if it changed (no timer of its own: a clock running while
-- the game is paused would keep waking the Kobo).
function Console:checkBattery()
    self.battery_at = os.time()
    if self.battery and self.battery:check() then self:redraw(self.battery, "ui") end
end

function Console:run()
    if self.running or self.game:isOver() then return end
    self:checkBattery()
    self.running = true
    self:holdAwake(true)
    UIManager:unschedule(self.tick)
    UIManager:scheduleIn(self.game:interval(), self.tick)
    self:redraw(self.keys, "fast")
    self:updateStatus()
end

--- Stop the clock (keeps the game as it is).
function Console:pause()
    UIManager:unschedule(self.tick)
    self:holdAwake(false)
    if not self.running then return end
    self.running = false
    if self.frame and not self.frame.closing then
        self:checkBattery()
        self:redraw(self.field, "ui")
        self:redraw(self.keys, "fast")
        self:updateStatus()
    end
end

function Console:newGame()
    self:pause()
    self.game:newGame()
    self.moves = 0
    if self.frame then self.frame:refresh("ui") end
end

--- A button: "up" | "down" | "left" | "right" | "a" | "b" | "start".
function Console:press(what)
    local g = self.game
    what = (g.aliases and g.aliases[what]) or what
    if what == "start" then
        if self.running then
            self:pause()
        elseif g:isOver() then
            self:newGame()
            self:run()
        else
            self:run()
        end
        return
    end
    if not self.running and not g:starts(what) then return end
    if g:isOver() then self:newGame() end
    local changed = g:press(what, self.running)
    if self.running and g:isOver() then
        -- a press can end it (Blocks: dropping a piece onto a full well)
        self:ended()
        return
    end
    if not self.running then
        self:redraw(self.field, "fast")
        self:run()
    elseif changed then
        self:redraw(self.field, changed == "clean" and "ui" or "fast")
        if changed == "status" or changed == "clean" then self:updateStatus() end
    end
end

--- The game has just ended: stop the clock, keep the scores, show it.
function Console:ended()
    self.running = false
    UIManager:unschedule(self.tick)
    self:holdAwake(false)
    pcall(self.game.finish, self.game)
    self:save()
    self:redraw(self.field, "ui")
    self:redraw(self.keys, "fast")
    self:updateStatus()
end

function Console:onTick()
    if not self.running then return end
    if not self.frame or self.frame.closing then
        self:pause()
        return
    end
    local ok, res = pcall(self.game.step, self.game)
    if not ok then
        logger.warn("Band 80s Games: step failed:", res)
        self:pause()
        return
    end
    self.moves = self.moves + 1
    if os.time() - (self.battery_at or 0) >= 60 then self:checkBattery() end
    if res == "end" then
        self:ended()
        return
    end
    -- a clean refresh now and then clears e-ink ghosting; quick ones otherwise
    self:redraw(self.field, (res == "clean" or self.moves % CLEAN_EVERY == 0) and "ui" or "fast")
    if res == "status" or res == "clean" then self:updateStatus() end
    UIManager:scheduleIn(self.game:interval(), self.tick)
end

function Console:save()
    self.settings:saveSetting(self.entry.id, self.game:data())
    self.settings:saveSetting("game", self.entry.id)
    self.settings:flush()
end

function Console:stop()
    self:pause()
end

--- Redraw everything (after a ⋯ setting changed).
function Console:refreshAll(mode)
    if self.frame then self.frame:refresh(mode or "ui") end
end

function Console:menuItems(_frame)
    -- The ⋯ menu covers the field: stop the clock first.
    self:pause()
    local items = {
        { text = _("New game"), callback = function() self:newGame() end },
    }
    if self.game.menuItems then
        for _i, it in ipairs(self.game:menuItems(self)) do table.insert(items, it) end
    end
    table.insert(items, { text = _("Change game…"), callback = function() self:showGames() end })
    return items
end

return Console
