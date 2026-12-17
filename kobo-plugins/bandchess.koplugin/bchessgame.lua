--[[--
Band Chess: Chess against the computer, or two players taking turns on this device.

Tap one of your pieces, then the square to move it to (possible moves are dotted, if
"Show possible moves" is on). The computer then thinks (never holding up the screen: see
bchessplayer.lua) and replies. Six strengths, from Beginner to Toughest.

Saved after every move in koreader/settings/bandchess.lua, key "chess":
    {
      current = { mode = "computer", start = FEN or nil, moves = { "e2e4", ... },
                  you = "w" | "b", result = nil | "1-0" | "0-1" | "1/2-1/2", reason, scored },
      level = 1..6, hints = true/false,
      stats = { [level] = { won, drawn, lost } },
      two = { mode = "two", start, moves, you = "w", result, reason },   -- 1.3.0, own game
    }
Two players (mode "two"): whoever's turn it is moves; White is always at the bottom;
no computer, no scores; take back undoes one move.
The game itself is just { start, moves } (bchesscore.lua), the same record a game
between two Kobos will send, so the next version can reuse this screen with another
kind of opponent (mode = "online") instead of the computer.
]]

local AI = require("bchessai")
local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Core = require("bchesscore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Player = require("bchessplayer")
local RenderText = require("ui/rendertext")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local WHITE, BLACK = Core.WHITE, Core.BLACK

-- Chess symbols in FreeSerif (bundled with KOReader). Filled shapes, painted white for
-- white pieces and then outlined, so they show on dark squares.
local FILLED = { [Core.KING] = 0x265A, [Core.QUEEN] = 0x265B, [Core.ROOK] = 0x265C,
    [Core.BISHOP] = 0x265D, [Core.KNIGHT] = 0x265E, [Core.PAWN] = 0x265F }
local OUTLINE = { [Core.KING] = 0x2654, [Core.QUEEN] = 0x2655, [Core.ROOK] = 0x2656,
    [Core.BISHOP] = 0x2657, [Core.KNIGHT] = 0x2658, [Core.PAWN] = 0x2659 }
local PIECE_FONT = "freefont/FreeSerif.ttf"
local DARK_SQUARE = Blitbuffer.COLOR_GRAY_B

local function utf8char(cp)
    if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

--- A piece as text (for the "taken" lines), white pieces as outlines.
local function piece_text(p)
    local kind = Core.kind_of(p)
    return utf8char(Core.color_of(p) == WHITE and OUTLINE[kind] or FILLED[kind])
end

---------------------------------------------------------------------------
-- The board
---------------------------------------------------------------------------

local Board = InputContainer:extend{
    size = 400,      -- whole widget, labels included
    chess = nil,     -- the Chess game object (state + onSquare)
}

function Board:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.size, h = self.size }
    self.label = math.max(Screen:scaleBySize(14), math.floor(self.size * 0.04))
    self.sq = math.floor((self.size - self.label) / 8)
    self.ges_events = {
        TapBoard = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
end

function Board:getSize()
    return Geom:new{ w = self.size, h = self.size }
end

--- Top-left pixel of a square (screen orientation follows the player's colour).
function Board:squareXY(sq)
    local file, rank = Core.file(sq), Core.rank(sq)
    local col, row
    if self.chess:flipped() then col, row = 7 - file, rank else col, row = file, 7 - rank end
    return self.dimen.x + self.label + col * self.sq, self.dimen.y + row * self.sq
end

function Board:squareAt(px, py)
    local col = math.floor((px - self.dimen.x - self.label) / self.sq)
    local row = math.floor((py - self.dimen.y) / self.sq)
    if col < 0 or col > 7 or row < 0 or row > 7 then return nil end
    if self.chess:flipped() then return Core.square(7 - col, row) end
    return Core.square(col, 7 - row)
end

function Board:onTapBoard(_arg, ges)
    local sq = ges and ges.pos and self:squareAt(ges.pos.x, ges.pos.y)
    if sq then self.chess:onSquare(sq) end
    return true
end

local function frame_rect(bb, x, y, w, h, t, color)
    bb:paintRect(x, y, w, t, color)
    bb:paintRect(x, y + h - t, w, t, color)
    bb:paintRect(x, y, t, h, color)
    bb:paintRect(x + w - t, y, t, h, color)
end

function Board:paintGlyphs(bb, x, y, p)
    local s = self.sq
    local kind = Core.kind_of(p)
    local face = self.face
    local filled = RenderText:getGlyph(face, FILLED[kind])
    if not filled then return end
    local fw, fh = filled.bb:getWidth(), filled.bb:getHeight()
    -- Line both shapes up on the filled one's position, centred in the square.
    local pen_x = x + math.floor((s - fw) / 2) - filled.l
    local base = y + math.floor((s - fh) / 2) + filled.t
    if Core.color_of(p) == WHITE then
        bb:colorblitFrom(filled.bb, pen_x + filled.l, base - filled.t, 0, 0, fw, fh, Blitbuffer.COLOR_WHITE)
        local outline = RenderText:getGlyph(face, OUTLINE[kind])
        if outline then
            bb:colorblitFrom(outline.bb, pen_x + outline.l, base - outline.t, 0, 0,
                outline.bb:getWidth(), outline.bb:getHeight(), Blitbuffer.COLOR_BLACK)
        end
    else
        bb:colorblitFrom(filled.bb, pen_x + filled.l, base - filled.t, 0, 0, fw, fh, Blitbuffer.COLOR_BLACK)
    end
end

function Board:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local s = self.sq
    local chess = self.chess
    local pos = chess.replay.pos
    if not self.face then
        -- Font sizes are scaled for the screen; ask for the size that comes out at ~84% of a square.
        local scale = Screen:scaleBySize(1000) / 1000
        self.face = Font:getFace(PIECE_FONT, math.max(8, math.floor(s * 0.84 / scale)))
        self.label_face = Font:getFace("cfont", math.max(8, math.floor(self.label * 0.8 / scale)))
    end
    local black = Blitbuffer.COLOR_BLACK
    bb:paintRect(x, y, self.size, self.size, Blitbuffer.COLOR_WHITE)

    local targets = chess:targets()       -- squares the selected piece can go to
    local last_from, last_to = chess:lastMove()
    local check_sq = (not chess:over() and pos:in_check()) and pos.king[pos.side] or nil
    local thin = math.max(2, math.floor(s / 30))
    local thick = math.max(4, math.floor(s / 12))

    for sq = 0, 119 do
        if Core.on_board(sq) then
            local sx, sy = self:squareXY(sq)
            local dark = (Core.file(sq) + Core.rank(sq)) % 2 == 0
            if dark then bb:paintRect(sx, sy, s, s, DARK_SQUARE) end
            if sq == last_from or sq == last_to then
                frame_rect(bb, sx + thin, sy + thin, s - 2 * thin, s - 2 * thin, thin, black)
            end
            local p = pos.b[sq]
            if p ~= 0 then self:paintGlyphs(bb, sx, sy, p) end
            if sq == chess.selected then
                frame_rect(bb, sx, sy, s, s, thick, black)
            elseif sq == check_sq then
                frame_rect(bb, sx, sy, s, s, thick, black)
                frame_rect(bb, sx + thick + thin, sy + thick + thin, s - 2 * (thick + thin), s - 2 * (thick + thin), thin, black)
            end
            if targets[sq] then
                local cx, cy = sx + math.floor(s / 2), sy + math.floor(s / 2)
                if p ~= 0 or targets[sq] == "ep" then
                    -- a capture: a ring round the square's middle, so the piece still shows
                    local r = math.floor(s * 0.46)
                    bb:paintCircle(cx, cy, r, black, thin)
                else
                    local r = math.max(3, math.floor(s * 0.13))
                    bb:paintCircle(cx, cy, r, Blitbuffer.COLOR_WHITE)
                    bb:paintCircle(cx, cy, r - math.max(1, math.floor(r / 4)), black)
                end
            end
        end
    end
    -- Edge of the board
    local bx, by = x + self.label, y
    frame_rect(bb, bx - 1, by - 1, 8 * s + 2, 8 * s + 2, 1, black)
    -- Coordinates: letters under the board, numbers down the left.
    for i = 0, 7 do
        local file_letter = string.char(97 + (chess:flipped() and 7 - i or i))
        local rank_number = tostring(chess:flipped() and i + 1 or 8 - i)
        local tw = RenderText:sizeUtf8Text(0, self.label * 4, self.label_face, file_letter).x
        RenderText:renderUtf8Text(bb, bx + i * s + math.floor((s - tw) / 2), by + 8 * s + math.floor(self.label * 0.85),
            self.label_face, file_letter, false, false, Blitbuffer.COLOR_DARK_GRAY)
        tw = RenderText:sizeUtf8Text(0, self.label * 4, self.label_face, rank_number).x
        RenderText:renderUtf8Text(bb, x + math.floor((self.label - tw) / 2), by + i * s + math.floor(s / 2 + self.label * 0.35),
            self.label_face, rank_number, false, false, Blitbuffer.COLOR_DARK_GRAY)
    end
end

---------------------------------------------------------------------------
-- The game
---------------------------------------------------------------------------

local Chess = {}
Chess.__index = Chess

Chess.rules = _([[Play chess against the computer, or two players taking turns on this device.

Tap one of your pieces, then the square to move it to. Squares it can go to are marked with a dot (or a ring round a piece it can take). Tap the piece again to put it down. A pawn reaching the far side asks what it should become.

The computer then thinks and replies; this takes a few seconds at the higher strengths. You can go back to the music at any time, even while it's thinking.

⋯ menu:
• New game: choose to play White (you start) or Black.
• Computer strength: 1 Beginner (makes plenty of mistakes) up to 6 Toughest.
• Take back: undo your last move (and the computer's reply). Two players: undo the last move.
• Show possible moves: turn the dots on or off.

Two players on this device: White starts; tap the pieces of whoever's turn it is.

Your game is saved after every move.]])

local REASON_TEXT = {
    checkmate = _("checkmate"),
    stalemate = _("stalemate"),
    repetition = _("the same position three times"),
    fifty = _("50 moves without a capture or pawn move"),
    material = _("not enough pieces left to win"),
}

--- settings: a LuaSettings (koreader/settings/bandchess.lua). opts.dir: the plugin folder.
-- opts.mode = "two": two players taking turns on this device (its own saved game).
function Chess.new(settings, opts)
    local two = opts and opts.mode == "two"
    local self = setmetatable({ settings = settings, slot = two and "two" or "current", two = two or nil }, Chess)
    local s = settings:readSetting("chess")
    self.s = type(s) == "table" and s or {}
    local lvl = tonumber(self.s.level)
    self.s.level = (lvl and AI.LEVELS[lvl]) and lvl or AI.DEFAULT_LEVEL
    if self.s.hints == nil then self.s.hints = true end
    if type(self.s.stats) ~= "table" then self.s.stats = {} end
    if two then
        self.player = { thinking = false, cancel = function() end, close = function() end, think = function() end }
    else
        self.player = Player.new{ dir = opts and opts.dir or Chess.pluginDir() }
    end
    if not self:loadCurrent() then self:newGame("w") end
    return self
end

--[[--
The same screen for a game against another band member: `host` is the online screen
(Band Tools & Games' bconline.lua), `g` the game as the band website sent it (g.state = the record {start, moves};
the first player is White). No computer, nothing saved here: a move goes to host:sendMove().
A new object is made whenever the website's version of the game changes.
]]
--- A new online game's starting state (Band Tools & Games' lobby).
function Chess.onlineState()
    return { moves = {} }
end

function Chess.newOnline(settings, host, g)
    local self = setmetatable({ settings = settings, host = host, online = g }, Chess)
    local saved = settings:readSetting("chess")
    local st = type(g.state) == "table" and g.state or {}
    local moves = {}
    for i, m in ipairs(type(st.moves) == "table" and st.moves or {}) do moves[i] = m end
    self.s = {
        level = AI.DEFAULT_LEVEL, stats = {},
        hints = not (type(saved) == "table" and saved.hints == false),
        current = { mode = "online", start = type(st.start) == "string" and st.start or nil, moves = moves,
                    you = (g.players and g.players[1] == host:me()) and "w" or "b" },
    }
    self.player = { thinking = false, cancel = function() end, close = function() end }
    if not self:loadCurrent() then
        logger.warn("Band Chess: the website's game couldn't be read", g.id)
        self.broken = true
        self.s.current.moves = {}
        self.s.current.start = nil
        self:loadCurrent()
    end
    local stt = Core.status(self.replay.pos, self.replay.hashes)
    if stt then self.s.current.result, self.s.current.reason = stt.result, stt.reason end
    return self
end

--- Your opponent's name ("The computer" when playing the computer).
function Chess:opponentName()
    if self.host then return self.host:opponent(self.online) or "?" end
    return _("The computer")
end

function Chess.pluginDir()
    local src = debug.getinfo(1, "S").source or ""
    return src:match("^@(.*)/[^/]*$") or "."
end

function Chess:loadCurrent()
    local cur = self.s[self.slot or "current"]
    if not (type(cur) == "table" and Core.valid_record(cur) and (cur.you == "w" or cur.you == "b")) then
        return false
    end
    -- each saved game in its own place: never a two-player game in the computer's, or the other way
    if (cur.mode == "two") ~= (self.two == true) then return false end
    local r, err = Core.replay(cur)
    if not r then
        logger.warn("Band Chess: saved game couldn't be read, starting again:", err)
        return false
    end
    self.replay = r
    self.selected = nil
    return true
end

function Chess:game() return self.s[self.slot or "current"] end
--- Whose pieces can be moved: yours; with two players, whoever's turn it is.
function Chess:youColour()
    if self.two then return self.replay.pos.side end
    return self:game().you == "w" and WHITE or BLACK
end
function Chess:flipped() return not self.two and self:game().you == "b" end
function Chess:over()
    if self.host and self.online.status ~= "active" then return true end
    return self:game().result ~= nil
end
function Chess:yourTurn()
    if self:over() or self.replay.pos.side ~= self:youColour() then return false end
    return not self.host or self.host:canMove(self.online)
end
function Chess:level() return AI.LEVELS[self.s.level] end

function Chess:save()
    if self.host then return end -- online: the game lives on the band website
    self.settings:saveSetting("chess", self.s)
    self.settings:flush()
end

function Chess:newGame(you)
    if you == "random" then you = math.random(2) == 1 and "w" or "b" end
    self.player:cancel()
    if self.two then
        self.s.two = { mode = "two", moves = {}, you = "w" }
        self:loadCurrent()
        self:save()
        return
    end
    self.s.current = { mode = "computer", moves = {}, you = you }
    self:loadCurrent()
    self:save()
end

--- Who played move i of the game (WHITE or BLACK).
function Chess:moverOf(i)
    local first = self.replay.start.side
    return (i % 2 == 1) and first or (8 - first)
end

function Chess:lastMove()
    local m = self.replay.moves[#self.replay.moves]
    if not m then return nil end
    return Core.m_from(m), Core.m_to(m)
end

--- Squares the selected piece can move to: { [sq] = true | "ep" }.
function Chess:targets()
    local out = {}
    if not self.selected or not self.s.hints then return out end
    for _i, m in ipairs(self:legalFrom(self.selected)) do
        out[Core.m_to(m)] = Core.m_flag(m) == Core.EP and "ep" or true
    end
    return out
end

function Chess:legalFrom(sq)
    local out = {}
    for _i, m in ipairs(self.replay.pos:legal_moves()) do
        if Core.m_from(m) == sq then out[#out + 1] = m end
    end
    return out
end

--- Redraw just the board (a piece picked up or put down): quicker on e-ink than the whole screen.
function Chess:refreshBoard()
    local board = self.board
    if board and board.dimen and self.frame then
        UIManager:setDirty(self.frame, function() return "ui", board.dimen end)
    elseif self.frame then
        self.frame:refresh()
    end
end

function Chess:onSquare(sq)
    if not self:yourTurn() or self.player.thinking then return end
    local pos = self.replay.pos
    local p = pos.b[sq]
    if self.selected then
        if sq == self.selected then
            self.selected = nil
            return self:refreshBoard()
        end
        local moves = {}
        for _i, m in ipairs(self:legalFrom(self.selected)) do
            if Core.m_to(m) == sq then moves[#moves + 1] = m end
        end
        if #moves == 1 then
            return self:play(moves[1])
        elseif #moves > 1 then
            return self:askPromotion(moves)
        end
    end
    if p ~= 0 and Core.color_of(p) == self:youColour() then
        self.selected = sq
    else
        self.selected = nil
    end
    self:refreshBoard()
end

function Chess:askPromotion(moves)
    local dialog
    local rows = {}
    local names = { [Core.QUEEN] = _("Queen"), [Core.ROOK] = _("Rook"), [Core.BISHOP] = _("Bishop"), [Core.KNIGHT] = _("Knight") }
    for _i, kind in ipairs({ Core.QUEEN, Core.ROOK, Core.BISHOP, Core.KNIGHT }) do
        for _j, m in ipairs(moves) do
            if Core.m_promo(m) == kind then
                table.insert(rows, { {
                    text = names[kind],
                    callback = function()
                        UIManager:close(dialog)
                        self:play(m)
                    end,
                } })
            end
        end
    end
    table.insert(rows, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = _("Your pawn becomes a…"), title_align = "center", buttons = rows, width_factor = 0.5 }
    UIManager:show(dialog)
end

--- Add a move to the game, check for the end, save, redraw.
function Chess:applyMove(m)
    local game = self:game()
    table.insert(game.moves, Core.uci(m))
    local r = Core.replay(game)
    if not r then
        -- Can't happen (the move came from the legal list); never leave a broken save.
        table.remove(game.moves)
        logger.warn("Band Chess: move refused", Core.uci(m))
        return false
    end
    self.replay = r
    self.selected = nil
    local st = Core.status(r.pos, r.hashes)
    if st then
        game.result, game.reason = st.result, st.reason
        if not self.host and not self.two then self:score() end
    end
    self:save() -- after every move: leaving can never lose anything
    return true
end

function Chess:play(m)
    if self.host then
        if not self:applyMove(m) then return end
        local game = self:game()
        local result
        if game.result then
            local winner
            if game.result ~= "1/2-1/2" then
                local you_won = (game.result == "1-0") == (game.you == "w")
                winner = you_won and self.host:me() or self:opponentName()
            end
            result = { winner = winner, reason = game.reason }
        end
        local moves = {}
        for i, u in ipairs(game.moves) do moves[i] = u end
        self.host:sendMove(self.online, { start = game.start, moves = moves }, result)
        return
    end
    if not self:applyMove(m) then return end
    if self:over() then
        self.frame:refresh("full")
        return
    end
    if self.two then
        self.frame:refresh("ui") -- the other player's turn
        return
    end
    self:computerMove()
end

--- Start the computer thinking, if it's its turn (also called when the screen opens).
function Chess:computerMove()
    if self.host or self.two or self:over() or self:yourTurn() then
        if self.frame then self.frame:refresh() end
        return
    end
    local game = self:game()
    local moves_before = #game.moves
    self.player:think({ start = game.start, moves = game.moves }, self.replay, self.s.level, function(uci, info)
        -- Only if nothing changed meanwhile (take back / new game cancel it anyway).
        if #game.moves ~= moves_before or game ~= self:game() then return end
        self.last_info = info
        local m = uci and self.replay.pos:find_uci(uci)
        if not m then
            logger.warn("Band Chess: the computer had no move", uci)
            if self.frame then self.frame:refresh() end
            return
        end
        self:applyMove(m)
        if self.frame and not self.frame.closing then
            self.frame:refresh(self:over() and "full" or "ui")
        end
    end)
    if self.frame then self.frame:refresh() end -- shows "thinking…"
end

--- Count a finished (or abandoned) game once, at the strength it was played at.
function Chess:score(abandoned)
    local game = self:game()
    if game.scored then return end
    game.scored = true
    local st = self.s.stats[self.s.level]
    if type(st) ~= "table" then st = { won = 0, drawn = 0, lost = 0 }; self.s.stats[self.s.level] = st end
    local key
    if abandoned then
        key = "lost"
    elseif game.result == "1/2-1/2" then
        key = "drawn"
    elseif (game.result == "1-0") == (game.you == "w") then
        key = "won"
    else
        key = "lost"
    end
    st[key] = (tonumber(st[key]) or 0) + 1
end

--- Have you moved yet in this game?
function Chess:youHaveMoved()
    local you = self:youColour()
    for i = 1, #self.replay.moves do
        if self:moverOf(i) == you then return true end
    end
    return false
end

function Chess:askNewGame(frame)
    if self.two then
        local function go()
            self:newGame("w")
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
            if not self:over() and self:youHaveMoved() then self:score(true) end
            self:newGame(you)
            self:computerMove()
            frame:refresh("full")
        end
        dialog = ButtonDialog:new{
            title = _("New game: you play…"),
            title_align = "center",
            width_factor = 0.5,
            buttons = {
                { { text = _("White (you start)"), callback = function() start("w") end } },
                { { text = _("Black (the computer starts)"), callback = function() start("b") end } },
                { { text = _("Either (random)"), callback = function() start("random") end } },
                { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
            },
        }
        UIManager:show(dialog)
    end
    if self:over() or not self:youHaveMoved() then
        choose()
    else
        UIManager:show(ConfirmBox:new{
            text = _("Give up this game and start a new one?\n\nIt will count as a lost game."),
            ok_text = _("New game"),
            ok_callback = choose,
        })
    end
end

function Chess:askLevel(frame)
    local dialog
    local rows = {}
    for i, L in ipairs(AI.LEVELS) do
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
        title_align = "center",
        width_factor = 0.5,
        buttons = rows,
    }
    UIManager:show(dialog)
end

--- Undo back to your previous turn: your last move and the computer's reply to it.
function Chess:takeBack(frame)
    local game = self:game()
    local you = self:youColour()
    local n = #game.moves
    -- Find your last move; everything from it on goes. Two players: just the last move.
    local cut
    if self.two then
        cut = n > 0 and n or nil
    else
        for i = n, 1, -1 do
            if self:moverOf(i) == you then cut = i break end
        end
    end
    if not cut then
        UIManager:show(InfoMessage:new{ text = self.two and _("There are no moves to take back yet.")
            or _("There's no move of yours to take back yet."), timeout = 3 })
        return
    end
    self.player:cancel()
    for _i = n, cut, -1 do table.remove(game.moves) end
    game.result, game.reason = nil, nil -- a finished game carries on (it has already been counted)
    self:loadCurrent()
    self:save()
    frame:refresh("full")
end

function Chess:menuItems(frame)
    if self.host then
        local items = {
            { text = self.s.hints and _("Show possible moves: on") or _("Show possible moves: off"), callback = function()
                self.s.hints = not self.s.hints
                local saved = self.settings:readSetting("chess")
                if type(saved) == "table" then
                    saved.hints = self.s.hints
                    self.settings:saveSetting("chess", saved)
                    self.settings:flush()
                end
                frame:refresh()
            end },
        }
        for _i, item in ipairs(self.host:gameMenuItems(self.online)) do table.insert(items, item) end
        return items
    end
    if self.two then
        return {
            { text = _("New game"), callback = function() self:askNewGame(frame) end },
            { text = _("Take back the last move"), callback = function() self:takeBack(frame) end },
            { text = self.s.hints and _("Show possible moves: on") or _("Show possible moves: off"), callback = function()
                self.s.hints = not self.s.hints
                self:save()
                frame:refresh()
            end },
        }
    end
    return {
        { text = _("New game"), callback = function() self:askNewGame(frame) end },
        { text = T(_("Computer strength: %1"), _(self:level().name)), callback = function() self:askLevel(frame) end },
        { text = _("Take back my last move"), callback = function() self:takeBack(frame) end },
        { text = self.s.hints and _("Show possible moves: on") or _("Show possible moves: off"), callback = function()
            self.s.hints = not self.s.hints
            self:save()
            frame:refresh()
        end },
        { text = _("Your scores"), callback = function()
            UIManager:show(InfoMessage:new{ text = self:scoresText() })
        end },
    }
end

function Chess:scoresText()
    local lines = {}
    for i, L in ipairs(AI.LEVELS) do
        local st = self.s.stats[i]
        if type(st) == "table" and ((st.won or 0) + (st.drawn or 0) + (st.lost or 0)) > 0 then
            table.insert(lines, T(_("%1 %2: won %3, drawn %4, lost %5"), i, _(L.name), st.won or 0, st.drawn or 0, st.lost or 0))
        end
    end
    if #lines == 0 then return _("No games finished yet.") end
    return _("Your games against the computer:") .. "\n\n" .. table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Text for the side panel
---------------------------------------------------------------------------

function Chess:statusText()
    local game = self:game()
    local opp = self:opponentName()
    if self.broken then return _("This game couldn't be read on this device.") end
    if self.two then return self:twoStatusText() end
    if game.result then
        local why = REASON_TEXT[game.reason] or game.reason or ""
        if game.result == "1/2-1/2" then return T(_("Draw: %1."), why) end
        local you_won = (game.result == "1-0") == (game.you == "w")
        if you_won then return T(_("You win by %1! Well played."), why) end
        return T(_("%1 wins by %2."), opp, why)
    end
    if self.host and self.online.status ~= "active" then return self.host:endText(self.online) end
    if self.host and self.online.draw_offer == opp then
        return T(_("%1 offers a draw."), opp)
    end
    local pos = self.replay.pos
    local check = pos:in_check() and (" " .. _("Check!")) or ""
    if self:yourTurn() then
        local colour = self:youColour() == WHITE and _("White") or _("Black")
        if self.selected then return T(_("Your move (%1): now tap where it goes."), colour) .. check end
        -- Say what the computer just did: on e-ink a changed square is easy to miss.
        local n = #self.replay.sans
        local played = ""
        if n > 0 and self:moverOf(n) ~= self:youColour() then
            played = T(_("%1 played %2."), opp, self.replay.sans[n]) .. " "
        end
        return played .. T(_("Your move (%1)."), colour) .. check
    end
    if self.host then
        if self.replay.pos.side == self:youColour() then return _("Sending your move…") end
        local offered = self.online.draw_offer == self.host:me() and (" " .. _("(You've offered a draw.)")) or ""
        return T(_("%1's move…"), opp) .. check .. offered
    end
    if self.player.thinking then return _("The computer is thinking…") .. check end
    return _("The computer's move.") .. check
end

--- Two players on this device: the side to move, what the other side just played, the result.
function Chess:twoStatusText()
    local game = self:game()
    local function side_name(c) return c == WHITE and _("White") or _("Black") end
    if game.result then
        local why = REASON_TEXT[game.reason] or game.reason or ""
        if game.result == "1/2-1/2" then return T(_("Draw: %1."), why) end
        return T(_("%1 wins by %2! Well played."), game.result == "1-0" and _("White") or _("Black"), why)
    end
    local pos = self.replay.pos
    local check = pos:in_check() and (" " .. _("Check!")) or ""
    local side = side_name(pos.side)
    if self.selected then return T(_("%1: now tap where it goes."), side) .. check end
    local n = #self.replay.sans
    local played = n > 0 and (T(_("%1 played %2."), side_name(self:moverOf(n)), self.replay.sans[n]) .. " ") or ""
    return played .. T(_("%1 to move."), side) .. check
end

function Chess:levelText()
    if self.two then return _("Two players on this device: take turns. White starts.") end
    if self.host then
        local colour = self:youColour() == WHITE and _("White") or _("Black")
        local line = T(_("Playing %1: you are %2."), self:opponentName(), colour)
        if self.online.status == "active" and self.online.draw_offer == self:opponentName() then
            line = line .. " " .. _("Accept the draw, or say no thanks (making a move also says no).")
        end
        local extra = self.host:infoText(self.online)
        return extra ~= "" and (line .. " " .. extra) or line
    end
    local L = self:level()
    return T(_("Computer: %1 (%2 of %3)"), _(L.name), self.s.level, #AI.LEVELS)
end

--- Pieces each side has taken (comparing the board now with the board at the start).
local function count_pieces(pos)
    local count = { [WHITE] = {}, [BLACK] = {} }
    for sq = 0, 119 do
        if Core.on_board(sq) then
            local p = pos.b[sq]
            if p ~= 0 then
                local c, k = Core.color_of(p), Core.kind_of(p)
                count[c][k] = (count[c][k] or 0) + 1
            end
        end
    end
    return count
end

function Chess:takenText()
    local count = count_pieces(self.replay.pos)
    local start = count_pieces(self.replay.start)
    local function missing(colour)
        local out = {}
        for _i, k in ipairs({ Core.QUEEN, Core.ROOK, Core.BISHOP, Core.KNIGHT, Core.PAWN }) do
            -- (a promoted pawn shows as a pawn gone and a queen gained, so it never counts as taken)
            for _j = 1, math.max(0, (start[colour][k] or 0) - (count[colour][k] or 0)) do
                out[#out + 1] = piece_text(colour + k)
            end
        end
        return table.concat(out)
    end
    local you = self.two and WHITE or self:youColour()
    local mine, theirs = missing(8 - you), missing(you)
    return mine, theirs
end

--- The moves so far, two per line: "12. Nf3  Nc6".
function Chess:moveLines()
    local lines = {}
    local sans = self.replay.sans
    local start = self.replay.start
    local number = start.full
    local i = 1
    if start.side == BLACK and #sans > 0 then
        lines[#lines + 1] = T("%1. …  %2", number, sans[1])
        number, i = number + 1, 2
    end
    while i <= #sans do
        local line = T("%1. %2", number, sans[i])
        if sans[i + 1] then line = line .. "  " .. sans[i + 1] end
        lines[#lines + 1] = line
        number, i = number + 1, i + 2
    end
    return lines
end

---------------------------------------------------------------------------
-- Layout: landscape (usual) = board left, panel right; portrait = board above.
---------------------------------------------------------------------------

function Chess:panel(width, height, frame)
    local gap = Size.padding.large
    local small = Font:getFace("cfont", 18)
    local key_h = Screen:scaleBySize(56)
    local over = self:over()

    -- Text boxes at their natural height, but never more than max_lines.
    local function text_box(args, max_lines)
        local box = TextBoxWidget:new(args)
        local max_h = math.floor(box:getLineHeight() * max_lines + 0.5)
        if box:getSize().h > max_h then
            box:free()
            args.height = max_h
            args.height_overflow_show_ellipsis = true
            box = TextBoxWidget:new(args)
        end
        return box
    end
    local status = text_box({ text = self:statusText(), face = Font:getFace("cfont", 23), bold = true, width = width }, 3)
    local level = text_box({ text = self:levelText(), face = small, width = width, fgcolor = Blitbuffer.COLOR_DARK_GRAY }, self.host and 3 or 2)
    local mine, theirs = self:takenText()
    local piece_face = Font:getFace("cfont", 21) -- chess symbols come from KOReader's fallback fonts
    local taken = VerticalGroup:new{
        align = "left",
        TextBoxWidget:new{ text = self.two and T(_("White has taken: %1"), mine ~= "" and mine or "–")
            or T(_("You've taken: %1"), mine ~= "" and mine or "–"), face = piece_face, width = width },
        TextBoxWidget:new{ text = T(_("%1 has taken: %2"), self.two and _("Black") or (self.host and self:opponentName() or _("Computer")),
            theirs ~= "" and theirs or "–"), face = piece_face, width = width },
    }
    local buttons_w = width
    local list
    if self.host then
        list = self.host:gameButtons(self.online)
    else
        list = {
            { text = _("Take back"), callback = function() self:takeBack(frame) end },
            { text = over and _("New game ▸") or _("New game"), callback = function() self:askNewGame(frame) end },
        }
    end
    -- Up to 3 buttons in a row; on a narrow panel (landscape) 3 go on two rows instead.
    local per_row = #list
    if #list > 2 and (buttons_w - 2 * gap) / 3 < Screen:scaleBySize(190) then per_row = 2 end
    local buttons = VerticalGroup:new{ align = "left" }
    local row
    for i, b in ipairs(list) do
        local col = (i - 1) % per_row
        if col == 0 then
            if row then table.insert(buttons, row); table.insert(buttons, VerticalSpan:new{ width = gap }) end
            row = HorizontalGroup:new{}
        end
        local in_row = math.min(per_row, #list - (i - 1 - col))
        local each = math.floor((buttons_w - gap * (in_row - 1)) / in_row)
        if col > 0 then table.insert(row, HorizontalSpan:new{ width = gap }) end
        table.insert(row, Button:new{
            text = b.text, text_font_size = 20, text_font_bold = false,
            width = each, height = key_h,
            bordersize = Size.border.thick, radius = Size.radius.button,
            enabled = b.enabled ~= false, callback = b.callback, show_parent = frame,
        })
    end
    if row then table.insert(buttons, row) end

    -- Must fit: status, strength line, buttons. Then, if there's room: taken pieces, move list.
    local buttons_h = buttons:getSize().h
    local left = height - status:getSize().h - level:getSize().h - buttons_h - 2 * gap
    local group = VerticalGroup:new{ align = "left", status, VerticalSpan:new{ width = gap }, level }
    local taken_h = taken:getSize().h + gap
    if left >= taken_h then
        table.insert(group, VerticalSpan:new{ width = gap })
        table.insert(group, taken)
        left = left - taken_h
    end
    -- The move list fills what's left (latest moves shown).
    local line_h = math.floor(Screen:scaleBySize(19) * 1.4)
    local fit = math.floor((left - gap) / line_h)
    if fit >= 1 then
        local lines = self:moveLines()
        local shown = {}
        for i = math.max(1, #lines - fit + 1), #lines do shown[#shown + 1] = lines[i] end
        table.insert(group, VerticalSpan:new{ width = gap })
        local list = TextBoxWidget:new{
            text = #shown > 0 and table.concat(shown, "\n") or _("No moves yet."),
            face = Font:getFace("cfont", 19), width = width,
            height = fit * line_h, height_overflow_show_ellipsis = false,
            fgcolor = #shown > 0 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY,
        }
        table.insert(group, list)
        left = left - gap - list:getSize().h
    end
    -- Buttons at the bottom of the panel
    if left > 0 then table.insert(group, VerticalSpan:new{ width = left }) end
    table.insert(group, VerticalSpan:new{ width = gap })
    table.insert(group, buttons)
    group:resetLayout() -- children were added after it measured itself
    return group
end

function Chess:build(w, h, frame)
    self.frame = frame
    local m = Size.padding.large * 2
    local landscape = w > h * 1.15
    local board_size, panel
    if landscape then
        board_size = math.min(h - 2 * m, math.floor(w * 0.62))
        local panel_w = w - board_size - 3 * m
        self.board = Board:new{ size = board_size, chess = self }
        panel = self:panel(panel_w, h - 2 * m, frame)
        return VerticalGroup:new{
            VerticalSpan:new{ width = m },
            HorizontalGroup:new{
                align = "top",
                HorizontalSpan:new{ width = m },
                self.board,
                HorizontalSpan:new{ width = m },
                panel,
            },
        }
    end
    board_size = math.min(w - 2 * m, math.floor(h * 0.6))
    self.board = Board:new{ size = board_size, chess = self }
    panel = self:panel(w - 2 * m, h - board_size - 3 * m, frame)
    return VerticalGroup:new{
        align = "center",
        VerticalSpan:new{ width = m },
        CenterContainer:new{ dimen = Geom:new{ w = w, h = board_size }, self.board },
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, panel },
    }
end

--- The screen is showing: if it's the computer's move (e.g. you play Black, or you left
-- while it was thinking), start it thinking.
function Chess:start(frame)
    self.frame = frame
    if self.host or self.two then return end
    if not self:over() and not self:yourTurn() then self:computerMove() end
end

--- Leaving (Back to music, Other games, KOReader closing): stop thinking at once.
function Chess:stop()
    self.player:close()
end

return Chess
