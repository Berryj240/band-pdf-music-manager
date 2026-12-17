--[[--
Band Hangman: Hangman against the computer (a band-themed word from bhangwords.lua), or band
words online (Band Tools & Games' lobby): guessed one letter at a time on an on-screen keyboard;
six wrong letters and it's lost. Ported from JBs Games.

Progress is saved after every letter (koreader/settings/bandhangman.lua, key "hangman"),
so leaving at any moment loses nothing and the same word is waiting next time.
Saved: { current = game (see bhangcore.lua), recent = {words}, played, won, streak, best_streak }.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Core = require("bhangcore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Words = require("bhangwords")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

---------------------------------------------------------------------------
-- The drawing
---------------------------------------------------------------------------

local Gallows = Widget:extend{
    size = 300,
    wrong = 0,
}

function Gallows:init()
    self.dimen = Geom:new{ w = self.size, h = self.size }
end

function Gallows:getSize()
    return self.dimen
end

-- A thick straight line, drawn as small squares (BlitBuffer has no line call).
local function line(bb, x0, y0, x1, y1, t, c)
    local dx, dy = x1 - x0, y1 - y0
    local steps = math.max(math.abs(dx), math.abs(dy), 1)
    local half = math.floor(t / 2)
    for i = 0, steps do
        local x = math.floor(x0 + dx * i / steps + 0.5)
        local y = math.floor(y0 + dy * i / steps + 0.5)
        bb:paintRect(x - half, y - half, t, t, c)
    end
end

function Gallows:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local s = self.size
    local black = Blitbuffer.COLOR_BLACK
    local t = math.max(3, math.floor(s / 60))
    local function L(ax, ay, bx, by) line(bb, x + s * ax, y + s * ay, x + s * bx, y + s * by, t, black) end
    -- The frame (always there)
    L(0.10, 0.95, 0.60, 0.95)  -- ground
    L(0.25, 0.95, 0.25, 0.05)  -- post
    L(0.25, 0.05, 0.70, 0.05)  -- beam
    L(0.25, 0.20, 0.40, 0.05)  -- brace
    L(0.70, 0.05, 0.70, 0.18)  -- rope
    local w = self.wrong
    if w >= 1 then -- head
        local r = math.floor(s * 0.08)
        bb:paintCircle(math.floor(x + s * 0.70), math.floor(y + s * 0.18 + r), r, black, t)
    end
    if w >= 2 then L(0.70, 0.34, 0.70, 0.62) end -- body
    if w >= 3 then L(0.70, 0.40, 0.58, 0.52) end -- left arm
    if w >= 4 then L(0.70, 0.40, 0.82, 0.52) end -- right arm
    if w >= 5 then L(0.70, 0.62, 0.60, 0.80) end -- left leg
    if w >= 6 then L(0.70, 0.62, 0.80, 0.80) end -- right leg
end

---------------------------------------------------------------------------
-- The game
---------------------------------------------------------------------------

local Hangman = {}
Hangman.__index = Hangman

Hangman.rules = _([[Guess the hidden word one letter at a time by tapping the letters.

The hint says what kind of word it is: an instrument, a musical term or something from band life.

Every wrong letter adds to the drawing. Six wrong letters and the word is lost.

Your game is saved after every letter, so you can go back to the music at any moment and carry on later.]])

--- settings: a LuaSettings (koreader/settings/bandhangman.lua).
function Hangman.new(settings)
    local self = setmetatable({ settings = settings }, Hangman)
    local s = settings:readSetting("hangman")
    self.s = type(s) == "table" and s or {}
    for _i, k in ipairs({ "played", "won", "streak", "best_streak" }) do
        self.s[k] = tonumber(self.s[k]) or 0
    end
    if not Core.valid(self.s.current) then
        self:startNewWord()
    end
    return self
end

--[[--
A Hangman band word: `host` is Band Tools & Games' online screen (bconline.lua), `w` the word as the
band website sent it (w.word, w.hint, w.mine = your progress or nil). You play your own copy;
each letter goes to host:sendProgress(), which keeps it until the website has it. Nothing is
saved here. The setter never gets this screen (they see the word's leaderboard instead).
]]
function Hangman.newBandWord(settings, host, w)
    local self = setmetatable({ settings = settings, host = host, online = w }, Hangman)
    local cur = { word = w.word, hint = w.hint, guessed = (w.mine and w.mine.guessed) or "" }
    if not Core.valid(cur) then
        self.broken = true
        cur = { word = "?", hint = nil, guessed = "" }
    end
    self.s = { current = cur, played = 0, won = 0, streak = 0, best_streak = 0 }
    self.setter = w.from
    return self
end

--- "Random band word" when setting a word for the band: word, hint.
function Hangman.randomWord()
    local e = Core.pick(Words, {})
    return Core.new(e).word, e.h
end

function Hangman:iGuess()
    return self.host ~= nil and not self.online.setter
end

function Hangman:game()
    return self.s.current
end

function Hangman:save()
    if self.host then return end -- online: the game lives on the band website
    self.settings:saveSetting("hangman", self.s)
    self.settings:flush()
end

function Hangman:startNewWord()
    local entry = Core.pick(Words, self.s.recent)
    self.s.current = Core.new(entry)
    -- Most of the list counts as "recent", so a word rarely comes round again soon.
    self.s.recent = Core.remember(self.s.recent, self.s.current.word, math.max(1, math.min(#Words - 10, 120)))
    self:save()
end

--- Count a finished (or abandoned) game once.
function Hangman:score(won)
    local g = self:game()
    if g.scored then return end
    g.scored = true
    self.s.played = self.s.played + 1
    if won then
        self.s.won = self.s.won + 1
        self.s.streak = self.s.streak + 1
        self.s.best_streak = math.max(self.s.best_streak, self.s.streak)
    else
        self.s.streak = 0
    end
end

function Hangman:guess(letter, frame)
    if self.host then
        local cur = self:game()
        if self.broken or not self:iGuess() or not self.host:canPlayWord(self.online) then return end
        local r = Core.guess(cur, letter)
        if r == "already" or r == "over" then return end
        self.host:sendProgress(self.online, cur.guessed, Core.wrong_count(cur), Core.is_won(cur) and "solved" or (Core.is_lost(cur) and "hanged") or nil)
        return
    end
    local g = self:game()
    local r = Core.guess(g, letter)
    if r == "already" or r == "over" then return end
    local finished = Core.is_over(g)
    if finished then self:score(Core.is_won(g)) end
    self:save()   -- after every letter: leaving can never lose anything
    frame:refresh(finished and "full" or "ui")
end

function Hangman:newWord(frame)
    local g = self:game()
    local function go()
        if not Core.is_over(g) then self:score(false) end
        self:startNewWord()
        frame:refresh("full")
    end
    if Core.is_over(g) or g.guessed == "" then
        go()
    else
        UIManager:show(ConfirmBox:new{
            text = _("Give up on this word and start a new one?\n\nIt will count as a lost game."),
            ok_text = _("New word"),
            ok_callback = go,
        })
    end
end

function Hangman:menuItems(frame)
    if self.host then return self.host:gameMenuItems(self.online) end
    return {
        { text = _("New word"), callback = function() self:newWord(frame) end },
        { text = _("Your scores"), callback = function()
            UIManager:show(require("ui/widget/infomessage"):new{ text = self:scoresText() })
        end },
    }
end

function Hangman:scoresText()
    local s = self.s
    return T(_("Words played: %1\nWords guessed: %2\nCurrent run: %3\nBest run: %4"),
        s.played, s.won, s.streak, s.best_streak)
end

---------------------------------------------------------------------------
-- Layout (landscape first: drawing on the left, word on the right, keyboard below)
---------------------------------------------------------------------------

local ROWS_LANDSCAPE = { "ABCDEFGHIJKLM", "NOPQRSTUVWXYZ" }
local ROWS_PORTRAIT = { "ABCDEFGHI", "JKLMNOPQR", "STUVWXYZ" }

function Hangman:keyboard(width, frame)
    local g = self:game()
    if self.host and not (self:iGuess() and self.online.status == "open" and not Core.is_over(g)) then
        -- The setter (or a finished game): the game's buttons instead of the keyboard.
        local key_h = Screen:scaleBySize(62)
        local list = self.host:gameButtons(self.online)
        local gap = Size.padding.large
        local each = math.floor((width - gap * (#list - 1)) / math.max(1, #list))
        local row = HorizontalGroup:new{}
        for i, b in ipairs(list) do
            if i > 1 then table.insert(row, HorizontalSpan:new{ width = gap }) end
            table.insert(row, Button:new{
                text = b.text, text_font_size = 22, width = each, height = key_h,
                bordersize = Size.border.thick, radius = Size.radius.button,
                enabled = b.enabled ~= false, callback = b.callback, show_parent = frame,
            })
        end
        return row, math.max(key_h, row:getSize().h)
    end
    local rows = width > Screen:scaleBySize(700) and ROWS_LANDSCAPE or ROWS_PORTRAIT
    local key_h = Screen:scaleBySize(62)
    if Core.is_over(g) then
        return Button:new{
            text = _("New word"),
            text_font_size = 26,
            width = math.floor(width * 0.4),
            height = key_h,
            bordersize = Size.border.thick,
            radius = Size.radius.button,
            callback = function() self:newWord(frame) end,
            show_parent = frame,
        }, key_h
    end
    local buttons = {}
    for _i, letters in ipairs(rows) do
        local row = {}
        for c in letters:gmatch(".") do
            table.insert(row, {
                text = c,
                font_size = 26,
                height = key_h,
                enabled = not Core.has_guessed(g, c),
                callback = function() self:guess(c, frame) end,
            })
        end
        -- Keep keys the same width on a shorter last row.
        while #row < #rows[1] do table.insert(row, { text = " ", enabled = false, height = key_h, callback = function() end }) end
        table.insert(buttons, row)
    end
    return ButtonTable:new{ width = width, buttons = buttons, show_parent = frame }, key_h * #rows
end

function Hangman:onlineStatus()
    local g = self:game()
    if self.broken then return _("This word couldn't be read on this device.") end
    local word = g.word
    if Core.is_won(g) then
        local pts = Core.MAX_WRONG - Core.wrong_count(g)
        return T(_("You got it with %1 wrong! %2 points."), Core.wrong_count(g), pts)
    elseif Core.is_lost(g) then
        return T(_("Out of guesses. The word was %1. No points this time."), word)
    end
    if self.online.status ~= "open" then return T(_("This word has closed. It was %1."), word) end
    return nil -- the usual "Wrong letters" line
end

function Hangman:statusText()
    if self.host then
        local t = self:onlineStatus()
        if t then return t end
    end
    local g = self:game()
    if Core.is_won(g) then
        return T(_("Well done! You got it with %1 wrong."), Core.wrong_count(g))
    elseif Core.is_lost(g) then
        return _("Out of guesses. Better luck with the next one!")
    end
    local wrong = Core.wrong_letters(g)
    if #wrong == 0 then
        return T(_("Wrong letters: none yet (%1 allowed)"), Core.MAX_WRONG)
    end
    return T(_("Wrong letters: %1  (%2 of %3)"), table.concat(wrong, " "), #wrong, Core.MAX_WRONG)
end

function Hangman:scoreLine()
    if self.host then
        local others = (self.online.played or 0) - ((self.online.mine and 1) or 0)
        local line = T(_("A word from %1."), self.setter or "?")
        if others > 0 then line = line .. " " .. T(others == 1 and _("1 other has played it.") or _("%1 others have played it."), others) end
        local extra = self.host:infoText(self.online)
        return extra ~= "" and (line .. " " .. extra) or line
    end
    local s = self.s
    if s.played == 0 then return " " end
    local line = T(_("Words guessed: %1 of %2"), s.won, s.played)
    if s.streak > 1 then line = line .. "  ·  " .. T(_("run of %1"), s.streak) end
    return line
end

--- The word for the screen: wide gaps between letters, wider ones between words.
-- Returns the text and its separate words (for sizing).
local NBSP = "\u{00A0}"
local function display_word(masked)
    local words = {}
    for part in (masked .. "   "):gmatch("(.-)   ") do
        if part ~= "" then
            table.insert(words, (part:gsub(" ", NBSP .. NBSP)))
        end
    end
    return table.concat(words, "     "), words
end
Hangman.display_word = display_word

--- The biggest text size at which every word (fully revealed) fits on one line,
-- so a word is never split across lines. Worked out once per word.
function Hangman:wordSize(width)
    local g = self:game()
    local key = g.word .. "|" .. width
    if self._size_key == key then return self._size end
    local _text, words = display_word(Core.masked(g, true))
    local size = 20
    for try = 44, 20, -2 do
        local fits = true
        for _i, wd in ipairs(words) do
            local tw = TextWidget:new{ text = wd, face = Font:getFace("cfont", try), bold = true }
            local w = tw:getSize().w
            tw:free()
            if w > width - Size.padding.large * 2 then fits = false break end
        end
        if fits then size = try break end
    end
    self._size_key, self._size = key, size
    return size
end

function Hangman:build(w, h, frame)
    local g = self:game()
    local margin = Size.padding.large * 2
    local inner_w = w - 2 * margin
    local kb, kb_h = self:keyboard(inner_w, frame)
    kb_h = math.max(kb_h, kb:getSize().h) -- the real height (key borders add a little)
    local upper_h = h - kb_h - 3 * margin
    local landscape = w > h

    local picture_size = landscape and math.min(upper_h, math.floor(inner_w * 0.38))
        or math.min(math.floor(inner_w * 0.7), math.floor(upper_h * 0.5))
    local picture = Gallows:new{ size = picture_size, wrong = Core.wrong_count(g) }
    local text_w = landscape and (inner_w - picture_size - margin) or inner_w

    local word_size = self:wordSize(text_w)
    local word = TextBoxWidget:new{
        text = display_word(Core.masked(g, Core.is_over(g))),
        face = Font:getFace("cfont", word_size),
        bold = true,
        width = text_w,
        alignment = "center",
    }
    local info = VerticalGroup:new{
        align = "center",
        TextBoxWidget:new{
            text = T(_("Hint: %1"), g.hint or _("a band word")),
            face = Font:getFace("cfont", 22),
            width = text_w,
            alignment = "center",
        },
        VerticalSpan:new{ width = margin },
        word,
        VerticalSpan:new{ width = margin },
        TextBoxWidget:new{
            text = self:statusText(),
            face = Font:getFace("cfont", 22),
            width = text_w,
            alignment = "center",
        },
        VerticalSpan:new{ width = margin },
        TextBoxWidget:new{
            text = self:scoreLine(),
            face = Font:getFace("cfont", 18),
            width = text_w,
            alignment = "center",
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        },
    }

    local upper
    if landscape then
        upper = HorizontalGroup:new{
            align = "center",
            picture,
            HorizontalSpan:new{ width = margin },
            CenterContainer:new{ dimen = Geom:new{ w = text_w, h = upper_h }, info },
        }
    else
        upper = VerticalGroup:new{
            align = "center",
            picture,
            VerticalSpan:new{ width = margin },
            info,
        }
    end
    return VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = margin },
        CenterContainer:new{ dimen = Geom:new{ w = w, h = upper_h }, upper },
        VerticalSpan:new{ width = margin },
        CenterContainer:new{ dimen = Geom:new{ w = w, h = kb_h }, kb },
    }
end

return Hangman
