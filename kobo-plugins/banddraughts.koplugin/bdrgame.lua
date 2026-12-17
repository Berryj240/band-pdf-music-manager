--[[--
Band Draughts: Draughts against the computer, two players taking turns on this device, or
against another band member through the band website (Band Tools & Games' bconline.lua).
Rules and the computer: bdrcore.lua. Taken from the kids' Games plugin
(Kids Plugins/kidsgames.koplugin, kgdraughts.lua) on 2 Nov 2026, without its parent limits
and home Wi-Fi mode.

Tap one of your pieces, then where it goes. For a double (or triple) jump, tap each square
it lands on in turn. Possible moves are dotted (if "Show possible moves" is on), and when
you must take, the pieces that can take are ringed.

Saved after every move in koreader/settings/banddraughts.lua, key "draughts":
    {
      current = { mode = "computer", moves = { "42-35", ... }, must = bool,
                  you = "b" | "w", result = nil | "b" | "w" | "draw", reason, scored },
      two = { mode = "two", ... },   -- two players on this device, a game of its own
      level = 1..5, hints = bool, must = bool (for the next game),
      stats = { [level] = { won, drawn, lost } },
    }
Online (mode "online", never saved here): the website's game state is { moves = {...}, must = bool };
the first player is Black (Black starts).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Core = require("bdrcore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local Think = require("bdrthink")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local DARK_SQUARE = Blitbuffer.COLOR_GRAY_B
local CROWN = 0x265A -- ♚ (FreeSerif, bundled with KOReader)
local PIECE_FONT = "freefont/FreeSerif.ttf"

-- (The kids' plugin has parent limits here; Band Draughts allows everything.)
local NO_GATE = { mayPlay = function() return true end, mayStartNew = function() return true end, count = function() end }

local function side_name(side) return side == "b" and _("Black") or _("White") end

---------------------------------------------------------------------------
-- The board
---------------------------------------------------------------------------

local Board = InputContainer:extend{
    size = 400,
    game = nil, -- the Draughts object
}

function Board:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.size, h = self.size }
    self.sq = math.floor(self.size / 8)
    self.ges_events = {
        TapBoard = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
end

function Board:getSize() return Geom:new{ w = self.size, h = self.size } end

function Board:squareXY(sq)
    local r, c = Core.row(sq), Core.col(sq)
    if self.game:flipped() then r, c = 7 - r, 7 - c end
    return self.dimen.x + c * self.sq, self.dimen.y + r * self.sq
end

function Board:squareAt(px, py)
    local c = math.floor((px - self.dimen.x) / self.sq)
    local r = math.floor((py - self.dimen.y) / self.sq)
    if c < 0 or c > 7 or r < 0 or r > 7 then return nil end
    if self.game:flipped() then r, c = 7 - r, 7 - c end
    return Core.sq(r, c)
end

function Board:onTapBoard(_arg, ges)
    local sq = ges and ges.pos and self:squareAt(ges.pos.x, ges.pos.y)
    if sq then self.game:onSquare(sq) end
    return true
end

local function frame_rect(bb, x, y, w, h, t, color)
    bb:paintRect(x, y, w, t, color)
    bb:paintRect(x, y + h - t, w, t, color)
    bb:paintRect(x, y, t, h, color)
    bb:paintRect(x + w - t, y, t, h, color)
end

function Board:paintPiece(bb, x, y, p)
    local s = self.sq
    local cx, cy = x + math.floor(s / 2), y + math.floor(s / 2)
    local r = math.floor(s * 0.40)
    local black = Blitbuffer.COLOR_BLACK
    local white = Blitbuffer.COLOR_WHITE
    local is_black = Core.owner(p) == "b"
    if is_black then
        bb:paintCircle(cx, cy, r, black)
        bb:paintCircle(cx, cy, math.floor(r * 0.72), Blitbuffer.COLOR_DARK_GRAY, math.max(1, math.floor(s / 40)))
    else
        bb:paintCircle(cx, cy, r, white)
        bb:paintCircle(cx, cy, r, black, math.max(2, math.floor(s / 22)))
        bb:paintCircle(cx, cy, math.floor(r * 0.72), Blitbuffer.COLOR_DARK_GRAY, math.max(1, math.floor(s / 40)))
    end
    if Core.is_king(p) then
        local glyph = RenderText:getGlyph(self.face, CROWN)
        if glyph then
            local gw, gh = glyph.bb:getWidth(), glyph.bb:getHeight()
            bb:colorblitFrom(glyph.bb, cx - math.floor(gw / 2), cy - math.floor(gh / 2), 0, 0, gw, gh,
                is_black and white or black)
        end
    end
end

function Board:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local s = self.sq
    local game = self.game
    if not self.face then
        local scale = Screen:scaleBySize(1000) / 1000
        self.face = Font:getFace(PIECE_FONT, math.max(8, math.floor(s * 0.5 / scale)))
    end
    local black = Blitbuffer.COLOR_BLACK
    bb:paintRect(x, y, 8 * s, 8 * s, Blitbuffer.COLOR_WHITE)
    local shown = game:shownBoard()
    local targets = game:targets()
    local can_take = game:piecesThatMustTake()
    local last = game:lastSquares()
    local thin = math.max(2, math.floor(s / 30))
    local thick = math.max(4, math.floor(s / 12))
    for sq = 1, 64 do
        local sx, sy = self:squareXY(sq)
        if Core.dark(sq) then
            bb:paintRect(sx, sy, s, s, DARK_SQUARE)
            if last[sq] then frame_rect(bb, sx + thin, sy + thin, s - 2 * thin, s - 2 * thin, thin, black) end
            local p = shown[sq]
            if p ~= "." then self:paintPiece(bb, sx, sy, p) end
            if sq == game:selectedSquare() then
                frame_rect(bb, sx, sy, s, s, thick, black)
            elseif can_take[sq] then
                -- "this one can take": a bold ring round the piece (white then black, so it
                -- shows on the grey square and next to a black piece alike)
                local cx, cy = sx + math.floor(s / 2), sy + math.floor(s / 2)
                local t = math.max(3, math.floor(s / 14))
                bb:paintCircle(cx, cy, math.floor(s * 0.49), black, t)
                bb:paintCircle(cx, cy, math.floor(s * 0.49) - t, Blitbuffer.COLOR_WHITE, math.max(2, math.floor(t / 2)))
            end
            if targets[sq] then
                local cx, cy = sx + math.floor(s / 2), sy + math.floor(s / 2)
                local r = math.max(5, math.floor(s * 0.2))
                bb:paintCircle(cx, cy, r, Blitbuffer.COLOR_WHITE)
                bb:paintCircle(cx, cy, r - math.max(1, math.floor(r / 3)), black)
            end
        end
    end
    frame_rect(bb, x - 1, y - 1, 8 * s + 2, 8 * s + 2, 1, black)
end

---------------------------------------------------------------------------
-- The game
---------------------------------------------------------------------------

local Draughts = {}
Draughts.__index = Draughts

Draughts.rules = _([[Draughts against the computer, two players on this device (take turns), or another band member on their own device (from the Draughts menu: Against a band member).

Pieces move one square diagonally forwards, on the dark squares. Black goes first.

Take a piece by jumping over it onto the empty square behind. If you can jump again with the same piece, you must: tap each square it lands on in turn.

Must take (on unless you turn it off): if you can take a piece, you have to. The pieces that can take are ringed.

Reach the far side and your piece becomes a king (it gets a crown). Kings can move and take backwards too.

You win when the other side has no pieces left, or can't move.

⋯ menu: New game, Computer strength, Take back, Show possible moves, Must take. (Online: Must take is the setting of whoever made the challenge.)]])

local REASON_TEXT = {
    pieces = _("taking every piece"),
    blocked = _("leaving no moves"),
}

--- opts.mode = "two": two players taking turns on this device (its own saved game).
function Draughts.new(settings, opts)
    local two = opts and opts.mode == "two"
    local self = setmetatable({ settings = settings, runner = Think.new(), gate = NO_GATE,
        slot = two and "two" or "current", two_mode = two or nil }, Draughts)
    local s = settings:readSetting("draughts")
    self.s = type(s) == "table" and s or {}
    -- 1.2.0 kept a two-player game in `current`: give it its own place, so it's still there.
    if type(self.s.current) == "table" and self.s.current.mode == "two" then
        if type(self.s.two) ~= "table" then self.s.two = self.s.current end
        self.s.current = nil
    end
    local lvl = tonumber(self.s.level)
    self.s.level = (lvl and Core.LEVELS[lvl]) and lvl or Core.DEFAULT_LEVEL
    if self.s.hints == nil then self.s.hints = true end
    if self.s.must == nil then self.s.must = true end
    if type(self.s.stats) ~= "table" then self.s.stats = {} end
    if not self:loadCurrent() then self:newGame("b") end
    return self
end

--[[--
The same screen for a game against another band member: `host` is the online
screen (Band Tools & Games' bconline.lua), `g` the game as the band website sent it (g.state = { moves, must }; the
first player is Black). No computer, nothing saved here: a move goes to host:sendMove().
A new object is made whenever the website's version of the game changes.
]]
--- A new online game's starting state (Band Tools & Games' lobby): your "Must take" setting, or
-- for a rematch the last game's.
function Draughts.onlineState(settings, prev)
    if type(prev) == "table" then return { moves = {}, must = prev.must ~= false } end
    local saved = settings:readSetting("draughts")
    return { moves = {}, must = not (type(saved) == "table" and saved.must == false) }
end

function Draughts.newOnline(settings, host, g)
    local self = setmetatable({ settings = settings, runner = Think.new(), gate = NO_GATE, host = host, online = g }, Draughts)
    local saved = settings:readSetting("draughts")
    local st = type(g.state) == "table" and g.state or {}
    local moves = {}
    for i, m in ipairs(type(st.moves) == "table" and st.moves or {}) do moves[i] = m end
    self.s = { level = Core.DEFAULT_LEVEL, stats = {},
        hints = not (type(saved) == "table" and saved.hints == false),
        must = st.must ~= false,
        current = { mode = "online", moves = moves, must = st.must ~= false,
                    you = (g.players and g.players[1] == host:me()) and "b" or "w" } }
    if not self:loadCurrent() then
        logger.warn("Band Draughts: the website's game couldn't be read", g.id)
        self.broken = true
        self.s.current.moves = {}
        self:loadCurrent()
    end
    local stt = Core.status(self.replay.pos, self.s.current.must)
    if stt then self.s.current.result, self.s.current.reason = stt.winner or "draw", stt.reason end
    return self
end

function Draughts:isOnline() return self.host ~= nil end

--- Your opponent's name ("The computer" when playing the computer).
function Draughts:opponentName()
    if self.host then return self.host:opponent(self.online) or "?" end
    return _("The computer")
end

function Draughts:loadCurrent()
    local cur = self.s[self.slot or "current"]
    local want = self.two_mode and (cur and cur.mode == "two")
        or (not self.two_mode and cur and (cur.mode == "computer" or cur.mode == "online"))
    if not (type(cur) == "table" and Core.valid_record(cur) and (cur.you == "b" or cur.you == "w") and want) then
        return false
    end
    local r, err = Core.replay(cur)
    if not r then
        logger.warn("Band Draughts: saved game couldn't be read, starting again:", err)
        return false
    end
    self.replay = r
    self.selected, self.partial = nil, nil
    return true
end

function Draughts:game() return self.s[self.slot or "current"] end
function Draughts:pos() return self.replay.pos end
function Draughts:twoPlayers() return self:game().mode == "two" end
function Draughts:youSide()
    if self:twoPlayers() then return self:pos().side end
    return self:game().you
end
function Draughts:flipped() return not self:twoPlayers() and self:game().you == "w" end
function Draughts:over()
    if self.host and self.online.status ~= "active" then return true end
    return self:game().result ~= nil
end
function Draughts:yourTurn()
    if self:over() or self:pos().side ~= self:youSide() then return false end
    return not self.host or self.host:canMove(self.online)
end
function Draughts:legal() return Core.legal(self:pos(), self:game().must) end
function Draughts:level() return Core.LEVELS[self.s.level] end

function Draughts:save()
    if self.host then return end -- online: the game lives on the band website
    self.settings:saveSetting("draughts", self.s)
    self.settings:flush()
end

function Draughts:newGame(you)
    self.runner:cancel()
    if self.two_mode then
        self.s.two = { mode = "two", moves = {}, you = "b", must = self.s.must }
    else
        self.s.current = { mode = "computer", moves = {}, you = you, must = self.s.must }
    end
    self:loadCurrent()
    self:save()
end

---------------------------------------------------------------------------
-- Choosing a move by taps (a jump of several steps is tapped one landing at a time)
---------------------------------------------------------------------------

function Draughts:selectedSquare()
    if self.partial then return self.partial[#self.partial] end
    return self.selected
end

--- Legal moves that start with the squares tapped so far.
function Draughts:matching()
    local prefix = self.partial or (self.selected and { self.selected })
    if not prefix then return {} end
    local out = {}
    for _i, m in ipairs(self:legal()) do
        local ok = #m.path > #prefix
        for i = 1, #prefix do
            if m.path[i] ~= prefix[i] then ok = false break end
        end
        if ok then out[#out + 1] = m end
    end
    return out
end

--- Where the selected piece can go next: { [sq] = true }.
function Draughts:targets()
    local out = {}
    if not self.s.hints and not self.partial then return out end
    local n = self.partial and #self.partial or 1
    for _i, m in ipairs(self:matching()) do out[m.path[n + 1]] = true end
    return out
end

--- Pieces that can take (shown when taking is a must and nothing is selected).
function Draughts:piecesThatMustTake()
    local out = {}
    if not self.s.hints or self.selected or self.partial or not self:yourTurn() then return out end
    if self:game().must == false or self.runner.thinking then return out end
    for _i, m in ipairs(Core.jumps(self:pos())) do out[m.path[1]] = true end
    return out
end

--- The board as shown: during a jump of several steps, with the steps tapped so far made.
function Draughts:shownBoard()
    local b = self:pos().b
    if not self.partial or #self.partial < 2 then return b end
    local shown = {}
    for i = 1, 64 do shown[i] = b[i] end
    local from = self.partial[1]
    local p = shown[from]
    shown[from] = "."
    for i = 2, #self.partial do
        local a, c = self.partial[i - 1], self.partial[i]
        local mid = Core.sq((Core.row(a) + Core.row(c)) / 2, (Core.col(a) + Core.col(c)) / 2)
        shown[mid] = "."
    end
    shown[self.partial[#self.partial]] = p
    return shown
end

function Draughts:lastSquares()
    local out = {}
    local m = self.replay.moves[#self.replay.moves]
    if m and not self.partial then
        out[m.path[1]] = true
        out[m.path[#m.path]] = true
    end
    return out
end

function Draughts:refreshBoard()
    local board = self.board
    if board and board.dimen and self.frame then
        UIManager:setDirty(self.frame, function() return "ui", board.dimen end)
    elseif self.frame then
        self.frame:refresh()
    end
end

function Draughts:onSquare(sq)
    if not self:yourTurn() or self.runner.thinking then return end
    if not self.gate:mayPlay(self:game()) then return end
    local pos = self:pos()
    if self.partial then
        -- In the middle of a jump: only the next landing square counts.
        local n = #self.partial
        local next_moves = {}
        for _i, m in ipairs(self:matching()) do
            if m.path[n + 1] == sq then next_moves[#next_moves + 1] = m end
        end
        if #next_moves == 0 then
            if sq == self.partial[1] and n == 1 then self.partial = nil; self.selected = nil end
            if self.frame then self.frame:refresh() end
            return
        end
        return self:advance(sq, next_moves)
    end
    if self.selected then
        if sq == self.selected then
            self.selected = nil
            self.frame:refresh()
            return
        end
        local next_moves = {}
        for _i, m in ipairs(self:matching()) do
            if m.path[2] == sq then next_moves[#next_moves + 1] = m end
        end
        if #next_moves > 0 then
            self.partial = { self.selected }
            return self:advance(sq, next_moves)
        end
    end
    if Core.owner(pos.b[sq]) == pos.side then
        self.selected = sq
        local can = false
        for _i, m in ipairs(self:legal()) do if m.path[1] == sq then can = true break end end
        self.cant_move = not can
    else
        self.selected = nil
        self.cant_move = nil
    end
    self.frame:refresh()
end

--- One more landing square tapped: finish the move if that was the last one.
function Draughts:advance(sq, next_moves)
    self.partial[#self.partial + 1] = sq
    for _i, m in ipairs(next_moves) do
        if #m.path == #self.partial then
            self.partial, self.selected = nil, nil
            return self:play(m)
        end
    end
    self.frame:refresh() -- more to jump: show where it's got to
end

function Draughts:applyMove(m)
    local game = self:game()
    table.insert(game.moves, Core.move_text(m))
    local r = Core.replay(game)
    if not r then
        table.remove(game.moves)
        logger.warn("Band Draughts: move refused", Core.move_text(m))
        return false
    end
    self.replay = r
    self.selected, self.partial, self.cant_move = nil, nil, nil
    local st = Core.status(r.pos, game.must)
    if st then
        game.result, game.reason = st.winner or "draw", st.reason
        if not self.host then self:score() end
    end
    self:save() -- after every move: leaving can never lose anything
    return true
end

function Draughts:play(m)
    self.gate:count(self:game()) -- the first move of a game counts it for the day
    if not self:applyMove(m) then return end
    if self.host then
        local game = self:game()
        local result
        if game.result then
            local winner
            if game.result ~= "draw" then
                winner = (game.result == game.you) and self.host:me() or self:opponentName()
            end
            result = { winner = winner, reason = game.reason }
        end
        local moves = {}
        for i, mv in ipairs(game.moves) do moves[i] = mv end
        self.host:sendMove(self.online, { moves = moves, must = game.must }, result)
        return
    end
    if self:over() then
        self.frame:refresh("full")
        return
    end
    self:computerMove()
end

function Draughts:computerMove()
    if self.host or self:game().mode ~= "computer" or self:over() or self:yourTurn() then
        if self.frame then self.frame:refresh() end
        return
    end
    local game = self:game()
    local before = #game.moves
    local L = self:level()
    local pos = Core.copy(self:pos())
    local must = game.must
    self.runner:run(function(opts)
        return Core.choose(pos, {
            depth = L.depth, noise = L.noise, blunder = L.blunder, must = must,
            yield = opts.yield, deadline = opts.deadline,
        })
    end, L.think or 4, function(m, info)
        if #game.moves ~= before or game ~= self:game() then return end
        if not m then
            logger.warn("Band Draughts: the computer had no move")
            if self.frame then self.frame:refresh() end
            return
        end
        local function reply()
            if #game.moves ~= before or game ~= self:game() then return end
            if self.frame and self.frame.closing then return end
            self:applyMove(m)
            if self.frame and not self.frame.closing then
                self.frame:refresh(self:over() and "full" or "ui")
            end
        end
        -- A quick reply waits a moment, so it's seen as a separate move on e-ink.
        local waited = info and info.seconds or 0
        if waited < 0.6 then UIManager:scheduleIn(0.6 - waited, reply) else reply() end
    end, function() return Core.legal(pos, must)[1] end)
    if self.frame then self.frame:refresh() end -- shows "thinking…"
end

function Draughts:score(abandoned)
    local game = self:game()
    if game.scored or game.mode ~= "computer" then return end
    game.scored = true
    local st = self.s.stats[self.s.level]
    if type(st) ~= "table" then st = { won = 0, drawn = 0, lost = 0 }; self.s.stats[self.s.level] = st end
    local key
    if abandoned then key = "lost"
    elseif game.result == "draw" then key = "drawn"
    elseif game.result == game.you then key = "won"
    else key = "lost" end
    st[key] = (tonumber(st[key]) or 0) + 1
end

--- Who made move i (1-based): Black always starts.
function Draughts:moverOf(i) return (i % 2 == 1) and "b" or "w" end

function Draughts:youHaveMoved()
    for i = 1, #self:game().moves do
        if self:moverOf(i) == self:game().you then return true end
    end
    return false
end

function Draughts:askNewGame(frame)
    if not self.gate:mayStartNew() then return end
    if self.two_mode then
        -- Two players: a fresh two-player game, nothing to choose.
        local function go()
            self:newGame("two")
            frame:refresh("full")
        end
        if self:over() or #self:game().moves == 0 then return go() end
        UIManager:show(ConfirmBox:new{
            text = _("Stop this game and start a new one?"),
            ok_text = _("New game"),
            ok_callback = go,
        })
        return
    end
    local function choose()
        local dialog
        local function start(you)
            UIManager:close(dialog)
            if not self:over() and not self:twoPlayers() and self:youHaveMoved() then self:score(true) end
            self:newGame(you)
            self:computerMove()
            frame:refresh("full")
        end
        dialog = ButtonDialog:new{
            title = _("New game"),
            title_align = "center",
            width_factor = 0.6,
            buttons = {
                { { text = _("Me against the computer: I'm Black (I start)"), callback = function() start("b") end } },
                { { text = _("Me against the computer: I'm White"), callback = function() start("w") end } },
                { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
            },
        }
        UIManager:show(dialog)
    end
    if self:over() or #self:game().moves == 0 then
        choose()
    elseif self:twoPlayers() or not self:youHaveMoved() then
        UIManager:show(ConfirmBox:new{
            text = _("Stop this game and start a new one?"),
            ok_text = _("New game"),
            ok_callback = choose,
        })
    else
        UIManager:show(ConfirmBox:new{
            text = _("Give up this game and start a new one?\n\nIt will count as a lost game."),
            ok_text = _("New game"),
            ok_callback = choose,
        })
    end
end

function Draughts:askLevel(frame)
    local dialog
    local rows = {}
    for i, L in ipairs(Core.LEVELS) do
        table.insert(rows, { {
            text = T("%1  %2%3", i, _(L.name), i == self.s.level and "  ✓" or ""),
            callback = function()
                UIManager:close(dialog)
                self.s.level = i
                self:save()
                frame:refresh()
            end,
        } })
    end
    table.insert(rows, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{
        title = _("Computer strength\n(changes from its next move)"),
        title_align = "center", width_factor = 0.5, buttons = rows,
    }
    UIManager:show(dialog)
end

function Draughts:takeBack(frame)
    local game = self:game()
    local n = #game.moves
    local cut
    if self:twoPlayers() then
        cut = n > 0 and n or nil
    else
        for i = n, 1, -1 do
            if self:moverOf(i) == game.you then cut = i break end
        end
    end
    if not cut then
        UIManager:show(InfoMessage:new{ text = _("There's no move of yours to take back yet."), timeout = 3 })
        return
    end
    self.runner:cancel()
    for _i = n, cut, -1 do table.remove(game.moves) end
    game.result, game.reason = nil, nil -- a finished game carries on (it has already been counted)
    self:loadCurrent()
    self:save()
    frame:refresh("full")
end

function Draughts:menuItems(frame)
    if self.host then
        local items = {
            { text = self.s.hints and _("Show possible moves: on") or _("Show possible moves: off"), callback = function()
                self.s.hints = not self.s.hints
                local saved = self.settings:readSetting("draughts")
                if type(saved) == "table" then
                    saved.hints = self.s.hints
                    self.settings:saveSetting("draughts", saved)
                    self.settings:flush()
                end
                frame:refresh()
            end },
        }
        for _i, it in ipairs(self.host:gameMenuItems(self.online)) do items[#items + 1] = it end
        return items
    end
    local items = {
        { text = _("New game"), callback = function() self:askNewGame(frame) end },
        { text = T(_("Computer strength: %1"), _(self:level().name)), callback = function() self:askLevel(frame) end },
        { text = _("Take back my last move"), callback = function() self:takeBack(frame) end },
        { text = self.s.hints and _("Show possible moves: on") or _("Show possible moves: off"), callback = function()
            self.s.hints = not self.s.hints
            self:save()
            frame:refresh()
        end },
        { text = self.s.must and _("Must take: on (from the next game)") or _("Must take: off (from the next game)"), callback = function()
            self.s.must = not self.s.must
            self:save()
            UIManager:show(InfoMessage:new{
                text = self.s.must and _("Must take is on: if you can take a piece, you have to. This starts with the next new game.")
                    or _("Must take is off: you can choose not to take. This starts with the next new game."),
            })
        end },
        { text = _("Your scores"), callback = function()
            UIManager:show(InfoMessage:new{ text = self:scoresText() })
        end },
    }
    if self.two_mode then
        -- Two players: no computer strength or scores; take back = the last move.
        table.remove(items, #items)
        table.remove(items, 2)
        items[2].text = _("Take back the last move")
    end
    return items
end

function Draughts:scoresText()
    local lines = {}
    for i, L in ipairs(Core.LEVELS) do
        local st = self.s.stats[i]
        if type(st) == "table" and ((st.won or 0) + (st.drawn or 0) + (st.lost or 0)) > 0 then
            table.insert(lines, T(_("%1: won %2, drawn %3, lost %4"), _(L.name), st.won or 0, st.drawn or 0, st.lost or 0))
        end
    end
    if #lines == 0 then return _("No games finished yet.") end
    return _("Your games against the computer:") .. "\n\n" .. table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Text for the side panel
---------------------------------------------------------------------------

function Draughts:statusText()
    local game = self:game()
    local pos = self:pos()
    if game.result then
        if game.result == "draw" then return _("A draw: 40 moves each with nothing taken.") end
        local why = REASON_TEXT[game.reason] or ""
        if self.host then
            if game.result == game.you then return T(_("You win by %1! Well played."), why) end
            return T(_("%1 wins by %2."), self:opponentName(), why)
        end
        if self:twoPlayers() then return T(_("%1 wins by %2! Well played."), side_name(game.result), why) end
        if game.result == game.you then return T(_("You win by %1! Well played."), why) end
        return T(_("The computer wins by %1."), why)
    end
    if self.host and self.online.status ~= "active" then return self.host:endText(self.online) end
    if self.host and self.online.draw_offer == self:opponentName() then
        return T(_("%1 offers a draw."), self:opponentName())
    end
    if self.partial then return _("Keep jumping: tap the next square.") end
    local who = self:twoPlayers() and side_name(pos.side) or _("You")
    if self.selected and self.cant_move then
        if self:game().must ~= false and #Core.jumps(pos) > 0 then
            return _("You must take a piece: use one of the ringed pieces.")
        end
        return _("That piece can't move. Try another one.")
    end
    if self.selected then return _("Now tap where it goes.") end
    if self:yourTurn() then
        local must = self:game().must ~= false and #Core.jumps(pos) > 0
        local turn = self:twoPlayers() and T(_("%1's turn."), who) or T(_("Your turn (%1)."), side_name(pos.side))
        if must then turn = turn .. " " .. _("You must take!") end
        return turn
    end
    if self.host then
        if pos.side == self:youSide() then return _("Sending your move…") end
        return T(_("%1's move…"), self:opponentName())
    end
    if self.runner.thinking then return _("The computer is thinking…") end
    return _("The computer's move.")
end

function Draughts:levelText()
    if self.host then
        local line = T(_("Playing %1: you are %2."), self:opponentName(), side_name(self:game().you))
        if self:game().must == false then line = line .. " " .. _("Must take is off in this game.") end
        local extra = self.host:infoText(self.online)
        return extra ~= "" and (line .. " " .. extra) or line
    end
    if self:twoPlayers() then return _("Two players on this device: take turns. Black starts.") end
    local L = self:level()
    return T(_("Computer: %1 (%2 of %3)"), _(L.name), self.s.level, #Core.LEVELS)
end

function Draughts:countText()
    local pos = self:pos()
    local bm, bk = Core.count(pos, "b")
    local wm, wk = Core.count(pos, "w")
    local function part(side, men, kings)
        local t = T(_("%1: %2"), side_name(side), men + kings)
        if kings > 0 then t = t .. " " .. T(kings == 1 and _("(1 king)") or _("(%1 kings)"), kings) end
        return t
    end
    return part("b", bm, bk) .. "   " .. part("w", wm, wk)
end

---------------------------------------------------------------------------
-- Layout: landscape = board left, panel right; portrait = board above.
---------------------------------------------------------------------------

function Draughts:panel(width, height, frame)
    local gap = Size.padding.large
    local key_h = Screen:scaleBySize(56)
    local over = self:over()
    local status = TextBoxWidget:new{ text = self:statusText(), face = Font:getFace("cfont", 23), bold = true, width = width }
    local level = TextBoxWidget:new{ text = self:levelText(), face = Font:getFace("cfont", 18), width = width, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
    local count = TextBoxWidget:new{ text = self:countText(), face = Font:getFace("cfont", 20), width = width }
    local each = math.floor((width - gap) / 2)
    local buttons
    if self.host then
        buttons = HorizontalGroup:new{}
        local list = self.host:gameButtons(self.online)
        local w1 = math.floor((width - gap * (#list - 1)) / math.max(1, #list))
        for i, b in ipairs(list) do
            if i > 1 then table.insert(buttons, HorizontalSpan:new{ width = gap }) end
            table.insert(buttons, Button:new{ text = b.text, text_font_size = 20, text_font_bold = false, width = w1, height = key_h,
                bordersize = Size.border.thick, radius = Size.radius.button, enabled = b.enabled ~= false,
                callback = b.callback, show_parent = frame })
        end
    else buttons = HorizontalGroup:new{
        Button:new{ text = _("Take back"), text_font_size = 20, text_font_bold = false, width = each, height = key_h,
            bordersize = Size.border.thick, radius = Size.radius.button,
            callback = function() self:takeBack(frame) end, show_parent = frame },
        HorizontalSpan:new{ width = gap },
        Button:new{ text = over and _("New game ▸") or _("New game"), text_font_size = 20, text_font_bold = false,
            width = each, height = key_h, bordersize = Size.border.thick, radius = Size.radius.button,
            callback = function() self:askNewGame(frame) end, show_parent = frame },
    } end
    local group = VerticalGroup:new{ align = "left", status, VerticalSpan:new{ width = gap }, level,
        VerticalSpan:new{ width = gap }, count }
    local left = height - group:getSize().h - buttons:getSize().h - gap
    if left > 0 then table.insert(group, VerticalSpan:new{ width = left }) end
    table.insert(group, VerticalSpan:new{ width = gap })
    table.insert(group, buttons)
    group:resetLayout()
    return group
end

function Draughts:build(w, h, frame)
    self.frame = frame
    local m = Size.padding.large * 2
    local landscape = w > h * 1.15
    if landscape then
        local board_size = math.min(h - 2 * m, math.floor(w * 0.62))
        self.board = Board:new{ size = board_size, game = self }
        local panel = self:panel(w - board_size - 3 * m, h - 2 * m, frame)
        return VerticalGroup:new{
            VerticalSpan:new{ width = m },
            HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = m }, self.board, HorizontalSpan:new{ width = m }, panel },
        }
    end
    local board_size = math.min(w - 2 * m, math.floor(h * 0.62))
    self.board = Board:new{ size = board_size, game = self }
    local panel = self:panel(w - 2 * m, h - board_size - 3 * m, frame)
    return VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = m },
        CenterContainer:new{ dimen = Geom:new{ w = w, h = board_size }, self.board },
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, panel },
    }
end

function Draughts:start(frame)
    self.frame = frame
    if self.host then return end
    if not self:over() and not self:yourTurn() then self:computerMove() end
end

function Draughts:stop()
    self.runner:cancel()
end

return Draughts
