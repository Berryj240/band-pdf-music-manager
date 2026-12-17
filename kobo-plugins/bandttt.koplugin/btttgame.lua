--[[--
Band Noughts and Crosses: against the computer, two players taking turns on this device, or
another band member online (Band Tools & Games' lobby, bconline.lua). Ported from JBs Games.

Saved after every move in koreader/settings/bandttt.lua, key "ttt":
    { b = board (btttcore.lua), you = "X" | "O", strength = "easy" | "medium" | "best",
      scored = bool, stats = { [strength] = { won, drawn, lost } } }
and, for two players on this device, key "ttt_two" = { b = board } (no scores).
You and the computer take turns to start (X always starts).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local Core = require("btttcore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

---------------------------------------------------------------------------
-- The board (shared with the two-player screen)
---------------------------------------------------------------------------

local Board = InputContainer:extend{
    size = 300,
    board = Core.EMPTY,
    on_tap = nil,       -- function(square 1-9)
    last = nil,         -- square of the last move (gets a small marker)
}

function Board:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.size, h = self.size }
    self.ges_events = {
        TapTtt = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
end

function Board:getSize() return Geom:new{ w = self.size, h = self.size } end

function Board:squareAt(px, py)
    local cell = self.size / 3
    local col = math.floor((px - self.dimen.x) / cell)
    local row = math.floor((py - self.dimen.y) / cell)
    if col < 0 or col > 2 or row < 0 or row > 2 then return nil end
    return row * 3 + col + 1
end

--- Centre of square i (tests and the winning line).
function Board:squareCentre(i)
    local cell = self.size / 3
    local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
    return math.floor(self.dimen.x + (col + 0.5) * cell), math.floor(self.dimen.y + (row + 0.5) * cell)
end

function Board:onTapTtt(_arg, ges)
    local i = ges and ges.pos and self:squareAt(ges.pos.x, ges.pos.y)
    if i and self.on_tap then self.on_tap(i) end
    return true
end

-- A thick straight line as small squares (BlitBuffer has no line call).
local function line(bb, x0, y0, x1, y1, t, c)
    local dx, dy = x1 - x0, y1 - y0
    local steps = math.max(math.abs(dx), math.abs(dy), 1)
    local half = math.floor(t / 2)
    for i = 0, steps do
        bb:paintRect(math.floor(x0 + dx * i / steps + 0.5) - half, math.floor(y0 + dy * i / steps + 0.5) - half, t, t, c)
    end
end

function Board:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local s = self.size
    local cell = s / 3
    local black = Blitbuffer.COLOR_BLACK
    bb:paintRect(x, y, s, s, Blitbuffer.COLOR_WHITE)
    local grid = math.max(3, math.floor(s / 80))
    for k = 1, 2 do
        bb:paintRect(math.floor(x + k * cell - grid / 2), y, grid, s, black)
        bb:paintRect(x, math.floor(y + k * cell - grid / 2), s, grid, black)
    end
    local t = math.max(5, math.floor(cell / 11))
    local pad = math.floor(cell * 0.22)
    for i = 1, 9 do
        local mark = self.board:sub(i, i)
        local col, row = (i - 1) % 3, math.floor((i - 1) / 3)
        local cx0, cy0 = math.floor(x + col * cell), math.floor(y + row * cell)
        if mark == "X" then
            line(bb, cx0 + pad, cy0 + pad, cx0 + cell - pad, cy0 + cell - pad, t, black)
            line(bb, cx0 + cell - pad, cy0 + pad, cx0 + pad, cy0 + cell - pad, t, black)
        elseif mark == "O" then
            bb:paintCircle(math.floor(cx0 + cell / 2), math.floor(cy0 + cell / 2), math.floor(cell / 2 - pad), black, t)
        end
        if i == self.last and mark ~= "." then
            -- small corner marker for the last move
            local m = math.floor(cell * 0.12)
            bb:paintRect(cx0 + grid + 4, cy0 + grid + 4, m, math.max(3, math.floor(t / 2)), black)
            bb:paintRect(cx0 + grid + 4, cy0 + grid + 4, math.max(3, math.floor(t / 2)), m, black)
        end
    end
    local _w, win = Core.winner(self.board)
    if win then
        local ax, ay = self:squareCentre(win[1])
        local bx, by = self:squareCentre(win[3])
        line(bb, ax, ay, bx, by, math.max(4, math.floor(t * 0.6)), Blitbuffer.COLOR_DARK_GRAY)
    end
end

---------------------------------------------------------------------------
-- Against the computer, or two players on this device
---------------------------------------------------------------------------

local Ttt = { Board = Board }
Ttt.__index = Ttt

local STRENGTHS = {
    { id = "easy", name = _("Easy") },
    { id = "medium", name = _("Medium") },
    { id = "best", name = _("Unbeatable") },
}

Ttt.rules = _([[Noughts and crosses against the computer, or two players taking turns on this device.

Get three in a row (across, down or diagonally) to win. X always goes first; against the computer, you and the computer take turns to start.

Tap an empty square to play there.

⋯ menu: New game, Computer strength (Easy, Medium, Unbeatable), Your scores.

To play another band member, choose Tools → Band Tools & Games → Noughts and crosses → Against a band member (online).]])

--- opts.mode = "two" (1.3.0): two players taking turns on this device.
function Ttt.new(settings, opts)
    if opts and opts.mode == "two" then return Ttt.newTwo(settings) end
    local self = setmetatable({ settings = settings }, Ttt)
    local s = settings:readSetting("ttt")
    self.s = type(s) == "table" and s or {}
    if self.s.strength ~= "easy" and self.s.strength ~= "medium" and self.s.strength ~= "best" then
        self.s.strength = "medium"
    end
    if type(self.s.stats) ~= "table" then self.s.stats = {} end
    if not Core.valid(self.s.b) or (self.s.you ~= "X" and self.s.you ~= "O") then
        self.s.b, self.s.you, self.s.scored = Core.EMPTY, "X", false
    end
    return self
end

--- Two players on this device (1.3.0): its own board, no computer, no scores.
function Ttt.newTwo(settings)
    local self = setmetatable({ settings = settings, two = true }, Ttt)
    local s = settings:readSetting("ttt_two")
    self.s = type(s) == "table" and s or {}
    if not Core.valid(self.s.b) then self.s.b = Core.EMPTY end
    return self
end

function Ttt:save()
    self.settings:saveSetting(self.two and "ttt_two" or "ttt", self.s)
    self.settings:flush()
end

function Ttt:strengthName()
    for _i, st in ipairs(STRENGTHS) do if st.id == self.s.strength then return st.name end end
    return "?"
end

function Ttt:kobo() return self.s.you == "X" and "O" or "X" end

function Ttt:score()
    local r = Core.result(self.s.b)
    if not r or self.s.scored then return end
    self.s.scored = true
    local st = self.s.stats[self.s.strength] or { won = 0, drawn = 0, lost = 0 }
    self.s.stats[self.s.strength] = st
    local key = (r.winner == nil) and "drawn" or (r.winner == self.s.you and "won" or "lost")
    st[key] = (st[key] or 0) + 1
end

function Ttt:koboMove()
    local b = self.s.b
    if self.two or Core.result(b) or Core.turn(b) ~= self:kobo() then return end
    local i = Core.computer_move(b, self.s.strength)
    self.s.b = Core.play(b, i)
    self.last = i
    self:score()
    self:save()
end

function Ttt:tap(i, frame)
    local b = self.s.b
    if self.two then
        -- Two players: whoever's turn it is plays here.
        if Core.result(b) or not Core.can_play(b, i) then return end
        self.s.b = Core.play(b, i)
        self.last = i
        self:save()
        frame:refresh(Core.result(self.s.b) and "full" or "ui")
        return
    end
    if Core.turn(b) ~= self.s.you or not Core.can_play(b, i) then return end
    self.s.b = Core.play(b, i)
    self.last = i
    self:score()
    self:save()
    if not Core.result(self.s.b) then
        frame:refresh("ui")
        -- A moment's pause so the computer's reply is seen as a separate move.
        UIManager:scheduleIn(0.4, function()
            if frame.closing then return end
            self:koboMove()
            frame:refresh(Core.result(self.s.b) and "full" or "ui")
        end)
    else
        frame:refresh("full")
    end
end

function Ttt:newGame(frame)
    if self.two then
        self.s.b, self.last = Core.EMPTY, nil
        self:save()
        frame:refresh("full")
        return
    end
    local r = Core.result(self.s.b)
    if not r and self.s.b ~= Core.EMPTY and not self.s.scored then
        -- abandoning a game in play counts as lost
        self.s.scored = true
        local st = self.s.stats[self.s.strength] or { won = 0, drawn = 0, lost = 0 }
        self.s.stats[self.s.strength] = st
        st.lost = (st.lost or 0) + 1
    end
    self.s.you = self.s.you == "X" and "O" or "X" -- take turns to start
    self.s.b, self.s.scored, self.last = Core.EMPTY, false, nil
    self:koboMove()
    self:save()
    frame:refresh("full")
end

function Ttt:start(frame)
    self.frame = frame
    if not self.two and not Core.result(self.s.b) and Core.turn(self.s.b) == self:kobo() then
        self:koboMove()
        frame:refresh()
    end
end

function Ttt:menuItems(frame)
    if self.two then
        return { { text = _("New game"), callback = function() self:newGame(frame) end } }
    end
    return {
        { text = _("New game"), callback = function() self:newGame(frame) end },
        { text = T(_("Computer strength: %1"), self:strengthName()), callback = function()
            local dialog
            local rows = {}
            for _i, st in ipairs(STRENGTHS) do
                table.insert(rows, { {
                    text = st.name .. (st.id == self.s.strength and "  ✓" or ""),
                    callback = function()
                        UIManager:close(dialog)
                        self.s.strength = st.id
                        self:save()
                        frame:refresh()
                    end,
                } })
            end
            table.insert(rows, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
            dialog = ButtonDialog:new{ title = _("Computer strength"), title_align = "center", width_factor = 0.5, buttons = rows }
            UIManager:show(dialog)
        end },
        { text = _("Your scores"), callback = function()
            local lines = {}
            for _i, st in ipairs(STRENGTHS) do
                local x = self.s.stats[st.id]
                if x then table.insert(lines, T(_("%1: won %2, drawn %3, lost %4"), st.name, x.won or 0, x.drawn or 0, x.lost or 0)) end
            end
            UIManager:show(InfoMessage:new{ text = #lines > 0 and table.concat(lines, "\n") or _("No games finished yet.") })
        end },
    }
end

function Ttt:statusText()
    local r = Core.result(self.s.b)
    if self.two then
        if r then
            if r.winner == nil then return _("A draw.") end
            return T(_("Three in a row: %1 wins!"), r.winner)
        end
        return T(_("%1's turn."), Core.turn(self.s.b))
    end
    if r then
        if r.winner == nil then return _("A draw.") end
        if r.winner == self.s.you then return _("Three in a row: you win!") end
        return _("The computer wins this one.")
    end
    if Core.turn(self.s.b) == self.s.you then
        return T(_("Your turn: you are %1."), self.s.you)
    end
    return _("The computer's turn…")
end

--- Shared layout: board + a panel (text lines, then buttons at the bottom).
-- texts = { {text, size, bold, gray}, ... }, buttons = { {text, callback}, ... }
function Ttt.layout(w, h, frame, board_widget_args, texts, buttons)
    local m = Size.padding.large * 2
    local landscape = w > h * 1.15
    local board_size = landscape and math.min(h - 2 * m, math.floor(w * 0.55)) or math.min(w - 2 * m, math.floor(h * 0.58))
    board_widget_args.size = board_size
    local board = Board:new(board_widget_args)
    local panel_w = landscape and (w - board_size - 3 * m) or (w - 2 * m)
    local panel_h = landscape and (h - 2 * m) or (h - board_size - 3 * m)
    local key_h = Screen:scaleBySize(56)
    local row = HorizontalGroup:new{}
    local gap = Size.padding.large
    local bw = math.floor((panel_w - gap * (#buttons - 1)) / math.max(1, #buttons))
    for i, b in ipairs(buttons) do
        if i > 1 then table.insert(row, HorizontalSpan:new{ width = gap }) end
        table.insert(row, Button:new{
            text = b.text, text_font_size = 20, width = bw, height = key_h,
            bordersize = Size.border.thick, radius = Size.radius.button,
            enabled = b.enabled ~= false, callback = b.callback, show_parent = frame,
        })
    end
    local group = VerticalGroup:new{ align = "left" }
    local left = panel_h - row:getSize().h - gap
    for _i, t in ipairs(texts) do
        local box = TextBoxWidget:new{
            text = t.text, face = Font:getFace("cfont", t.size or 20), bold = t.bold, width = panel_w,
            fgcolor = t.gray and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
        }
        local need = box:getSize().h + gap
        if need > left then box:free() break end
        table.insert(group, box)
        table.insert(group, VerticalSpan:new{ width = gap })
        left = left - need
    end
    if left > 0 then table.insert(group, VerticalSpan:new{ width = left }) end
    table.insert(group, row)
    group:resetLayout()
    local content
    if landscape then
        content = HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = m }, board, HorizontalSpan:new{ width = m }, group }
    else
        content = VerticalGroup:new{
            align = "center",
            CenterContainer:new{ dimen = Geom:new{ w = w, h = board_size }, board },
            VerticalSpan:new{ width = m },
            HorizontalGroup:new{ HorizontalSpan:new{ width = m }, group },
        }
    end
    return VerticalGroup:new{ align = "left", VerticalSpan:new{ width = m }, content }, board
end

---------------------------------------------------------------------------
-- Online (Band Tools & Games' lobby, bconline.lua): the game's state is { b = board };
-- the first player (decided by luck) is X.
---------------------------------------------------------------------------

function Ttt.onlineState()
    return { b = Core.EMPTY }
end

local OnlineView = {}
OnlineView.__index = OnlineView

function Ttt.newOnline(settings, host, g)
    return setmetatable({ settings = settings, host = host, online = g }, OnlineView)
end

--- Your mark in this game.
function OnlineView:mark()
    local g = self.online
    if not g.players then return nil end
    return g.players[1] == self.host:me() and "X" or "O"
end

function OnlineView:board()
    local b = type(self.online.state) == "table" and self.online.state.b
    return Core.valid(b) and b or Core.EMPTY
end

function OnlineView:tap(i)
    local g, host = self.online, self.host
    if not host:canMove(g) then return end
    local b = self:board()
    if Core.turn(b) ~= self:mark() or not Core.can_play(b, i) then return end
    local nb = Core.play(b, i)
    local r = Core.result(nb)
    local result
    if r then result = { winner = r.winner and host:me() or nil, reason = r.winner and "line" or "draw" } end
    host.last_square = i
    host:sendMove(g, { b = nb }, result)
end

function OnlineView:status()
    local g, host = self.online, self.host
    local me = host:me()
    local other = host:opponent(g) or "?"
    local r = g.result or {}
    if g.status ~= "active" then
        if g.status == "over" and r.reason == "line" then
            return r.winner == me and _("Three in a row: you win!") or T(_("%1 wins this one."), other)
        end
        return host:endText(g)
    end
    if g.turn == me then return T(_("Your turn: you are %1."), self:mark() or "?") end
    return T(_("%1's turn…"), other)
end

function OnlineView:build(w, h, frame)
    local host, g = self.host, self.online
    local mark = self:mark()
    local texts = {
        { text = self:status(), size = 24, bold = true },
        { text = T(_("You are %1, %2 is %3."), mark or "?", host:opponent(g) or "?", mark == "X" and "O" or "X"), size = 18, gray = true },
    }
    local info = host:infoText(g)
    if info ~= "" then table.insert(texts, { text = info, size = 18 }) end
    local content = Ttt.layout(w, h, frame,
        { board = self:board(), last = host.last_square, on_tap = function(i) self:tap(i) end },
        texts, host:gameButtons(g))
    return content
end

function Ttt:build(w, h, frame)
    self.frame = frame
    local score_line
    if self.two then
        score_line = _("Two players on this device: take turns. X starts.")
    else
        local st = self.s.stats[self.s.strength]
        score_line = st and T(_("Against %1: won %2, drawn %3, lost %4"), self:strengthName(), st.won or 0, st.drawn or 0, st.lost or 0)
            or T(_("Computer strength: %1"), self:strengthName())
    end
    local content, board = Ttt.layout(w, h, frame,
        { board = self.s.b, last = self.last, on_tap = function(i) self:tap(i, frame) end },
        {
            { text = self:statusText(), size = 24, bold = true },
            { text = score_line, size = 18, gray = true },
        },
        { { text = _("New game"), callback = function() self:newGame(frame) end } })
    self.board = board
    return content
end

return Ttt
