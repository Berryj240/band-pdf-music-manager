--[[--
Mouthpiece Showdown's game screen, shown in Band Tools & Games' game screen (bcframe.lua: the band top bar
with Home, Back to music and ⋯ is the frame's; this draws everything under it).

Landscape:
    ┌───────────────┐ ┌───────────────┐   Your turn: tap a
    │ 4B            │ │               │   category on your card.
    │ Denis Wick ·  │ │   Computer's  │
    │ Cornet        │ │     card      │   You 16 · Computer 16
    │ [drawing]     │ │       ?       │   Round 1
    │ Cup  16.50 mm │ │               │
    │ Throat …      │ │               │   [      Next card      ]
    └───────────────┘ └───────────────┘
Portrait: the two cards side by side, the panel under them.

The rules are bmpscore.lua; the cards bmpscards.lua; the drawings bmpsdraw.lua. Black and white only.
Saved after every change in the plugin's settings (settings/bandshowdown.lua, given by Band Tools & Games),
key "showdown": { g = the game (bmpscore), level = "clever" | "easy", short = bool,
                  deck = deck id for new games and challenges (bmpscards DECKS), stats = { won, lost, drawn } }.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Cards = require("bmpscards")
local Core = require("bmpscore")
local Device = require("device")
local Draw = require("bmpsdraw")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE

local COMPUTER_PAUSE = 1.2   -- seconds the computer "reads its card" before choosing

---------------------------------------------------------------------------
-- A category row: label on the left, value on the right; black with white words when chosen;
-- tappable when callback is set.
---------------------------------------------------------------------------

local Row = InputContainer:extend{
    width = 300, height = 50,
    label = "", value = "",
    inverted = false,
    border = 2,
    callback = nil,
    label_size = 18, value_size = 20,
}

function Row:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    if self.callback then
        self.ges_events = {
            TapShowdownRow = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        }
    end
end

function Row:getSize() return Geom:new{ w = self.width, h = self.height } end

function Row:onTapShowdownRow()
    if self.callback then self.callback() end
    return true
end

function Row:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local w, h, b = self.width, self.height, self.border
    local fg, bg = self.inverted and WHITE or BLACK, self.inverted and BLACK or WHITE
    bb:paintRect(x, y, w, h, BLACK)
    bb:paintRect(x + b, y + b, w - 2 * b, h - 2 * b, bg)
    local pad = Screen:scaleBySize(10)
    -- both at their natural width when they fit; otherwise the label keeps at least 40 % and is cut first
    -- ("not published" and "Medium-shallow" must show whole beside a short label)
    -- when both don't fit, the value's text gets smaller (down to 3/4) before anything is cut
    -- ("Medium-deep" beside "Cup depth" on a portrait or Libra-size card)
    local space = w - 3 * pad
    local function width(text, face, bold)
        local t = TextWidget:new{ text = text, face = face, bold = bold }
        local n = t:getSize().w
        t:free()
        return n
    end
    local nl = width(self.label, Font:getFace("cfont", self.label_size), false)
    local size = self.value_size
    local face_v = Font:getFace("cfont", size)
    local nv = width(self.value, face_v, true)
    local smallest = math.floor(self.value_size * 0.75)
    while nl + nv > space and size > smallest do
        size = size - 1
        face_v = Font:getFace("cfont", size)
        nv = width(self.value, face_v, true)
    end
    -- then the label's text gets smaller too (down to 3/4) before it's cut
    local lsize = self.label_size
    local face_l = Font:getFace("cfont", lsize)
    local lsmallest = math.floor(self.label_size * 0.75)
    while nl + nv > space and lsize > lsmallest do
        lsize = lsize - 1
        face_l = Font:getFace("cfont", lsize)
        nl = width(self.label, face_l, false)
    end
    local label = TextWidget:new{
        text = self.label, face = face_l, fgcolor = fg,
        max_width = math.max(math.floor(space * 0.4), space - nv),
    }
    local ls = label:getSize()
    local value = TextWidget:new{
        text = self.value, face = face_v, bold = true, fgcolor = fg,
        max_width = math.max(10, space - ls.w),
    }
    local vs = value:getSize()
    label:paintTo(bb, x + pad, y + math.floor((h - ls.h) / 2))
    value:paintTo(bb, x + w - pad - vs.w, y + math.floor((h - vs.h) / 2))
    label:free()
    value:free()
end

---------------------------------------------------------------------------
-- The cross-section drawing
---------------------------------------------------------------------------

local Drawing = Widget:extend{ width = 300, height = 120, card = nil, scale = 3 }

function Drawing:getSize() return Geom:new{ w = self.width, h = self.height } end

function Drawing:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    pcall(Draw.paint, bb, self.card, x, y, self.width, self.height, self.scale, BLACK, WHITE)
end

---------------------------------------------------------------------------
-- The game
---------------------------------------------------------------------------

local Game = {}
Game.__index = Game

Game.rules = _([[Mouthpiece Showdown: brass band mouthpieces from Denis Wick, Mercer & Barker, Vincent Bach, Alliance, Warburton and Randefalk, dealt between you and the computer.

Choose a deck in the ⋯ menu: Standard (every card), Cornet, soprano and flugel, Tenor horn, Trombone, euphonium and baritone, or Basses.

Each round you both play your top card. Whoever's turn it is picks a category from their own card:
• Cup diameter, Throat, Rim width: the bigger number wins.
• Price: the cheapest wins.
• Cup depth: the deeper cup wins (Shallow, Medium-shallow, Medium, Medium-deep, Deep).

The winner takes both cards (and any in the middle) and picks next. A tie puts both cards in the middle and the other player picks next; the next winner takes the middle cards too.

A figure the maker doesn't publish (Bach rim widths, Warburton throats) loses to any number.

A short game (the usual one) ends after 30 rounds: most cards wins. A long game goes on until one side has every card, which can take a hundred rounds or more.

On your turn, tap a category on your card. ⋯ menu: New game, Deck, Computer (Clever or Easy), Game length, Your scores, Where the numbers come from.

To play another band member on their own device, choose Mouthpiece Showdown → Against a band member (online). Your challenge uses the deck chosen in the ⋯ menu; online games are always short games of 30 rounds.]])

function Game.new(settings, _opts)
    local self = setmetatable({ settings = settings }, Game)
    local s = settings:readSetting("showdown")
    self.s = type(s) == "table" and s or {}
    if self.s.level ~= "easy" and self.s.level ~= "clever" then self.s.level = "clever" end
    if type(self.s.stats) ~= "table" then self.s.stats = {} end
    -- Short games by default: a whole game averages about 60 rounds (some go past 300), long on e-ink.
    if self.s.short == nil then self.s.short = true end
    if not Cards.DECK_BY_ID[self.s.deck] then self.s.deck = Core.DEFAULT_DECK end
    if not Core.valid(self.s.g) then
        self.s.g = Core.newGame(self.s.short and Core.SHORT_ROUNDS or nil, nil, self.s.deck)
    end
    return self
end

function Game:save()
    self.settings:saveSetting("showdown", self.s)
    self.settings:flush()
end

function Game:levelName()
    return self.s.level == "easy" and _("Easy") or _("Clever")
end

function Game:score()
    local g = self.s.g
    if g.phase ~= "over" or g.scored then return end
    g.scored = true
    local key = g.winner == "you" and "won" or (g.winner == "kobo" and "lost" or "drawn")
    self.s.stats[key] = (self.s.stats[key] or 0) + 1
end

--- Your tap on a category of your card.
function Game:choose(key)
    local g = self.s.g
    if g.phase ~= "choose" or g.turn ~= "you" then return end
    Core.play(g, key)
    self:score()
    self:save()
    self.frame:refresh(g.phase == "over" and "full" or "ui")
end

function Game:cancelComputer()
    if self.pending then
        UIManager:unschedule(self.pending)
        self.pending = nil
    end
end

--- The computer's turn to choose: after a short pause, so its choice is seen as a move of its own.
function Game:computerTurn()
    local g = self.s.g
    if g.phase ~= "choose" or g.turn ~= "kobo" or self.pending then return end
    self.pending = function()
        self.pending = nil
        local frame = self.frame
        if not frame or frame.closing then return end
        if g ~= self.s.g or g.phase ~= "choose" or g.turn ~= "kobo" then return end
        local card = Core.top(g, "kobo")
        Core.play(g, Core.computerChoice(card, self.s.level, nil, g.deck))
        self:score()
        self:save()
        frame:refresh(g.phase == "over" and "full" or "ui")
    end
    UIManager:scheduleIn(COMPUTER_PAUSE, self.pending)
end

function Game:nextCard()
    local g = self.s.g
    if g.phase ~= "reveal" then return end
    Core.next(g)
    self:save()
    self.frame:refresh("ui")
    self:computerTurn()
end

function Game:newGame()
    self:cancelComputer()
    self.s.g = Core.newGame(self.s.short and Core.SHORT_ROUNDS or nil, nil, self.s.deck)
    self:save()
    self.frame:refresh("full")
    self:computerTurn()
end

function Game:askNewGame(text)
    local g = self.s.g
    if g.phase == "over" or g.rounds == 0 then return self:newGame() end
    UIManager:show(ConfirmBox:new{
        text = text or _("Start a new game? This one will be lost."),
        ok_text = _("New game"),
        ok_callback = function() self:newGame() end,
    })
end

function Game:start(frame)
    self.frame = frame
    self:computerTurn()
end

function Game:stop()
    self:cancelComputer()
end

function Game:menuItems(frame)
    self.frame = frame
    local function pick(title, rows)
        local dialog
        local buttons = {}
        for _i, r in ipairs(rows) do
            table.insert(buttons, { {
                text = r.text .. (r.on and "  ✓" or ""),
                callback = function()
                    UIManager:close(dialog)
                    r.callback()
                end,
            } })
        end
        table.insert(buttons, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
        dialog = ButtonDialog:new{ title = title, title_align = "center", width_factor = 0.6, buttons = buttons }
        UIManager:show(dialog)
    end
    return {
        { text = _("New game"), callback = function() self:askNewGame() end },
        { text = T(_("Deck: %1"), Cards.deckName(self.s.deck)), callback = function()
            local rows = {}
            for _i, d in ipairs(Cards.DECKS) do
                local n = #Cards.deckIds(d.id)
                table.insert(rows, { text = T(_("%1 (%2 cards)"), d.name, n - n % 2), on = self.s.deck == d.id,
                    callback = function()
                        if self.s.deck == d.id then return end
                        self.s.deck = d.id
                        self:save()
                        if self.s.g.deck ~= d.id then
                            self:askNewGame(T(_("Deal a new game with the %1 deck? This one will be lost."), d.name))
                        end
                    end })
            end
            pick(_("Deck"), rows)
        end },
        { text = T(_("Computer: %1"), self:levelName()), callback = function()
            pick(_("Computer"), {
                { text = _("Clever: picks its card's best category"), on = self.s.level == "clever",
                  callback = function() self.s.level = "clever" self:save() frame:refresh() end },
                { text = _("Easy: picks any category"), on = self.s.level == "easy",
                  callback = function() self.s.level = "easy" self:save() frame:refresh() end },
            })
        end },
        { text = self.s.short and T(_("Game length: short (%1 rounds)"), Core.SHORT_ROUNDS) or _("Game length: until one side has every card"),
          callback = function()
            local function set(short)
                self.s.short = short
                self:save()
                UIManager:show(InfoMessage:new{ text = _("This is used from your next new game."), timeout = 3 })
            end
            pick(_("Game length"), {
                { text = _("Until one side has every card"), on = not self.s.short, callback = function() set(false) end },
                { text = T(_("Short: most cards after %1 rounds"), Core.SHORT_ROUNDS), on = self.s.short == true,
                  callback = function() set(true) end },
            })
        end },
        { text = _("Your scores"), callback = function()
            local st = self.s.stats
            UIManager:show(InfoMessage:new{
                text = T(_("Games won: %1\nGames lost: %2\nDrawn: %3"), st.won or 0, st.lost or 0, st.drawn or 0),
            })
        end },
        { text = _("Where the numbers come from"), callback = function()
            UIManager:show(InfoMessage:new{ text = Cards.SOURCES })
        end },
    }
end

---------------------------------------------------------------------------
-- Drawing the screen
---------------------------------------------------------------------------

--- A line of text at the largest size from `size` down to `smallest` that fits in max_w (cut only when even
-- the smallest doesn't fit). 1.0.1: card titles like "MB4.5-MW “Mark Wilkinson”" were cut off.
local function fitText(text, size, smallest, max_w, bold)
    for s = size, smallest + 1, -1 do
        local t = TextWidget:new{ text = text, face = Font:getFace("cfont", s), bold = bold }
        if t:getSize().w <= max_w then return t end
        t:free()
    end
    return TextWidget:new{ text = text, face = Font:getFace("cfont", smallest), bold = bold, max_width = max_w }
end

local function title(card)
    local t = card.model
    if card.nick then t = t .. " “" .. card.nick .. "”" end
    return t
end

--- One card, face up. opts: choose (tappable rows), cat (the chosen category, inverted), mark (a word
-- shown under the title, e.g. "Wins").
function Game:faceUp(card, w, h, opts)
    opts = opts or {}
    local border = Size.border.thick
    local pad = Screen:scaleBySize(8)
    local iw = w - 2 * (border + pad)
    local group = VerticalGroup:new{ align = "left" }
    local head = fitText(title(card), 24, 14, iw, true)
    local inst = Cards.INSTRUMENTS[card.inst]
    local sub = fitText(card.maker .. " · " .. (inst and inst.name or "?"), 17, 12, iw, false)
    local gap = Screen:scaleBySize(6)
    local ih = h - 2 * (border + pad)
    local rows_h = math.floor(ih * 0.5)
    local row_h = math.floor((rows_h - 4 * gap) / 5)
    local draw_h = ih - head:getSize().h - sub:getSize().h - rows_h - 2 * gap
    table.insert(group, head)
    table.insert(group, sub)
    table.insert(group, VerticalSpan:new{ width = gap })
    if draw_h > 20 then
        table.insert(group, Drawing:new{
            width = iw, height = draw_h, card = card,
            scale = Draw.scaleFor(iw, draw_h),   -- both cards are the same size, so the same scale
        })
    end
    table.insert(group, VerticalSpan:new{ width = gap })
    for i, c in ipairs(Cards.CATEGORIES) do
        if i > 1 then table.insert(group, VerticalSpan:new{ width = gap }) end
        local key = c.key
        local label = c.name
        if c.key == "price" then label = label .. " " .. _("(lowest wins)") end
        local row = Row:new{
            width = iw, height = row_h,
            label = label, value = Core.show(card, key),
            inverted = opts.cat == key,
            border = opts.choose and Size.border.thick or Size.border.thin,
            callback = opts.choose and function()
                if opts.on_choose then opts.on_choose(key) else self:choose(key) end
            end or nil,
            label_size = 17, value_size = 19,
        }
        if opts.choose and self.rows then self.rows[key] = row end   -- (tests tap them)
        table.insert(group, row)
    end
    return FrameContainer:new{
        bordersize = border, padding = pad, margin = 0, radius = Size.radius.window,
        background = WHITE, width = w, height = h,
        group,
    }
end

--- The other side's card, face down. label: whose card (default "Computer's card"); pile: "N cards in its pile".
function Game:faceDown(w, h, count, label, pile)
    local border = Size.border.thick
    local inner = VerticalGroup:new{
        align = "center",
        TextWidget:new{ text = label or _("Computer's card"), face = Font:getFace("cfont", 22), bold = true,
                        max_width = w - 2 * border - Screen:scaleBySize(16) },
        VerticalSpan:new{ width = Screen:scaleBySize(12) },
        TextWidget:new{ text = "?", face = Font:getFace("cfont", 90), bold = true },
        VerticalSpan:new{ width = Screen:scaleBySize(12) },
        TextWidget:new{ text = pile or T(_("%1 cards in its pile"), count), face = Font:getFace("cfont", 18),
                        max_width = w - 2 * border - Screen:scaleBySize(16) },
    }
    return FrameContainer:new{
        bordersize = border, padding = 0, margin = 0, radius = Size.radius.window,
        background = WHITE, width = w, height = h,
        CenterContainer:new{ dimen = Geom:new{ w = w - 2 * border, h = h - 2 * border }, inner },
    }
end

function Game:statusText()
    local g = self.s.g
    local last = g.last
    if g.phase == "over" then
        if g.winner == "you" then return _("You win the game!") end
        if g.winner == "kobo" then return _("The computer wins the game.") end
        return _("A draw: you have the same number of cards.")
    end
    if g.phase == "choose" then
        if g.turn == "you" then return _("Your turn: tap a category on your card.") end
        return _("The computer is choosing…")
    end
    return self:roundText()
end

--- What happened in the last round, e.g. "Throat: your 4.60 mm beats 4.27 mm. You win both cards!"
function Game:roundText()
    local last = self.s.g.last
    if not last then return "" end
    local cat = Core.CAT[last.cat]
    local you, kobo = Core.card(last.you), Core.card(last.kobo)
    -- a value that isn't published (a Bach rim) reads "unpublished" in a sentence
    local function say(card)
        if Core.value(card, last.cat) == nil then return _("unpublished one") end
        return Core.show(card, last.cat)
    end
    local vy, vk = say(you), say(kobo)
    if last.result == "tie" then
        if Core.value(you, last.cat) == nil then
            return T(_("%1: neither is published, a tie. Both cards go in the middle."), cat.name)
        end
        return T(_("%1: %2 each, a tie. Both cards go in the middle."), cat.name, vy)
    end
    if last.result == "you" then
        return T(_("%1: your %2 beats the computer's %3. You win both cards!"), cat.name, vy, vk)
    end
    return T(_("%1: the computer's %2 beats your %3. It wins both cards."), cat.name, vk, vy)
end

function Game:whoChoseText()
    local g = self.s.g
    if g.phase ~= "reveal" and not (g.phase == "over" and g.last) then return nil end
    -- after a win the winner picks next; after a tie the pick passes over
    if g.last.result == "tie" then
        return g.turn == "you" and _("A draw: you choose next.") or _("A draw: the computer chooses next.")
    end
    return g.last.result == "you" and _("You choose next.") or _("The computer chooses next.")
end

--- The card counts and the round; sep: "\n" (a narrow panel) or " · " (a wide one).
function Game:countsText(sep)
    local g = self.s.g
    local parts = { T(_("You: %1 cards"), #g.you), T(_("Computer: %1 cards"), #g.kobo) }
    table.insert(parts, T(_("Deck: %1"), Cards.deckName(g.deck)))
    if #g.pot > 0 then table.insert(parts, T(_("In the middle: %1"), #g.pot)) end
    local n = g.rounds + (g.phase == "choose" and 1 or 0)
    if g.max_rounds then
        table.insert(parts, T(_("Round %1 of %2"), math.min(n, g.max_rounds), g.max_rounds))
    else
        table.insert(parts, T(_("Round %1"), n))
    end
    return table.concat(parts, sep or "\n")
end

function Game:panel(w, h, wide)
    local g = self.s.g
    local texts = {
        { text = self:statusText(), size = 22, bold = true },
    }
    -- most important first: anything that doesn't fit is left off the end
    table.insert(texts, { text = self:countsText(wide and " · " or "\n"), size = 18 })
    local who = g.phase == "reveal" and self:whoChoseText()
    if who then table.insert(texts, { text = who, size = 18 }) end
    if g.phase == "over" and g.last then
        table.insert(texts, { text = T(_("Last round: %1"), self:roundText()), size = 17 })
    end
    if g.phase == "over" then
        local st = self.s.stats
        table.insert(texts, { text = T(_("Your games: won %1, lost %2"), st.won or 0, st.lost or 0), size = 16 })
    end
    local rows = {}
    if g.phase == "reveal" then
        rows[1] = { { text = _("Next card"), callback = function() self:nextCard() end } }
    elseif g.phase == "over" then
        rows[1] = { { text = _("New game"), callback = function() self:newGame() end } }
    end
    return Game.panelOf(w, h, wide, texts, rows, self.frame)
end

--- A panel: texts (most important first; those that don't fit are left off) above rows of buttons at the
-- bottom. texts = { {text, size, bold} }, rows = { { {text, callback, enabled}, ... }, ... }.
function Game.panelOf(w, h, wide, texts, rows, frame)
    local gap = Screen:scaleBySize(14)
    local group = VerticalGroup:new{ align = "left" }
    local buttons = VerticalGroup:new{ align = "left" }
    for r, row in ipairs(rows) do
        if r > 1 then table.insert(buttons, VerticalSpan:new{ width = Screen:scaleBySize(8) }) end
        local line = HorizontalGroup:new{}
        local bgap = Screen:scaleBySize(8)
        local bw = math.floor((w - bgap * (#row - 1)) / math.max(1, #row))
        for i, b in ipairs(row) do
            if i > 1 then table.insert(line, HorizontalSpan:new{ width = bgap }) end
            table.insert(line, Button:new{
                text = b.text, text_font_size = r == 1 and 22 or 18, width = bw,
                height = Screen:scaleBySize(r == 1 and (wide and 52 or 64) or 48),
                bordersize = Size.border.thick, radius = Size.radius.button,
                enabled = b.enabled ~= false, callback = b.callback, show_parent = frame,
            })
        end
        table.insert(buttons, line)
    end
    local bh = #rows > 0 and buttons:getSize().h or 0
    local left = h - (bh > 0 and (bh + gap) or 0)
    for _i, t in ipairs(texts) do
        local box = TextBoxWidget:new{ text = t.text, face = Font:getFace("cfont", t.size), bold = t.bold, width = w }
        local need = box:getSize().h + gap
        if need > left then box:free() break end
        table.insert(group, box)
        table.insert(group, VerticalSpan:new{ width = gap })
        left = left - need
    end
    if bh > 0 then
        if left > 0 then table.insert(group, VerticalSpan:new{ width = left }) end
        table.insert(group, buttons)
    end
    return group
end

--- The screen's shape: the two cards side by side, the panel beside them (landscape) or under them.
function Game.sizes(w, h)
    local m = Screen:scaleBySize(12)
    local z = { m = m, landscape = w > h * 1.15 }
    if z.landscape then
        z.panel_w = math.floor(w * 0.27)
        z.card_w = math.floor((w - z.panel_w - 5 * m) / 2)
        z.card_h = h - 2 * m
        z.panel_h = z.card_h
    else
        z.panel_h = math.floor(h * 0.3)
        z.card_w = math.floor((w - 3 * m) / 2)
        z.card_h = h - z.panel_h - 3 * m
        z.panel_w = w - 2 * m
    end
    return z
end

function Game.arrange(z, left_card, right_card, panel)
    local m = z.m
    local cards = HorizontalGroup:new{ align = "top", left_card, HorizontalSpan:new{ width = m }, right_card }
    if z.landscape then
        return VerticalGroup:new{
            align = "left",
            VerticalSpan:new{ width = m },
            HorizontalGroup:new{
                align = "top",
                HorizontalSpan:new{ width = m }, cards,
                HorizontalSpan:new{ width = 2 * m }, panel,
            },
        }
    end
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, cards },
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, panel },
    }
end

function Game:build(w, h, frame)
    self.frame = frame
    self.rows = {}
    local g = self.s.g
    local z = Game.sizes(w, h)
    -- your card: the top of your pile, or the one just played
    local mine, theirs, cat
    if g.phase == "choose" then
        mine = Core.top(g, "you")
    elseif g.last then
        mine, theirs, cat = Core.card(g.last.you), Core.card(g.last.kobo), g.last.cat
    end
    local left_card, right_card
    if mine then
        left_card = self:faceUp(mine, z.card_w, z.card_h, {
            choose = g.phase == "choose" and g.turn == "you",
            cat = cat,
        })
    else
        left_card = self:faceDown(z.card_w, z.card_h, #g.you)
    end
    if theirs then
        right_card = self:faceUp(theirs, z.card_w, z.card_h, { cat = cat })
    else
        right_card = self:faceDown(z.card_w, z.card_h, #g.kobo)
    end
    return Game.arrange(z, left_card, right_card, self:panel(z.panel_w, z.panel_h, not z.landscape))
end

---------------------------------------------------------------------------
-- Online, against another band member (bmpsonline.lua)
---------------------------------------------------------------------------

function Game.onlineState(settings, prev)
    return require("bmpsonline").onlineState(settings, prev)
end

function Game.newOnline(settings, host, g)
    return require("bmpsonline").newOnline(Game, settings, host, g)
end

return Game
