--[[--
Band Chess: chess rules, pure Lua (no KOReader widgets), so it can be tested on its own
and shared by the computer player (bchessai.lua) and, later, games between two Kobos.

Board: 0x88 layout. Square index = rank * 16 + file (file 0 = a, rank 0 = 1), so
a1 = 0, h1 = 7, a8 = 112, h8 = 119; an index with (sq & 0x88) ~= 0 is off the board.
Pieces: WHITE + kind or BLACK + kind, kinds PAWN 1 … KING 6; 0 = empty.

Moves are numbers: from + to * 128 + promo * 16384 + flag * 131072
(promo = kind promoted to, flag = NORMAL, DOUBLE (pawn two squares), EP, CASTLE).
In saved games and between devices, moves are written as UCI text ("e2e4", "e7e8q").

A game record (what gets saved, and what a two-player game will send) is just
    { start = FEN or nil (= normal start), moves = { "e2e4", "e7e5", ... } }
and Core.replay() turns it back into a position plus the move list for the screen.
]]

local bit = require("bit")
local band, bor, bxor, rshift = bit.band, bit.bor, bit.bxor, bit.rshift

local Core = {}

local WHITE, BLACK = 0, 8
local PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING = 1, 2, 3, 4, 5, 6
local NORMAL, DOUBLE, EP, CASTLE = 0, 1, 2, 3
Core.WHITE, Core.BLACK = WHITE, BLACK
Core.PAWN, Core.KNIGHT, Core.BISHOP, Core.ROOK, Core.QUEEN, Core.KING = PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING
Core.NORMAL, Core.DOUBLE, Core.EP, Core.CASTLE = NORMAL, DOUBLE, EP, CASTLE

Core.START_FEN = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"

local KNIGHT_STEPS = { 33, 31, 18, 14, -33, -31, -18, -14 }
local KING_STEPS = { 1, -1, 16, -16, 17, 15, -17, -15 }
local BISHOP_STEPS = { 17, 15, -17, -15 }
local ROOK_STEPS = { 1, -1, 16, -16 }
Core.KNIGHT_STEPS, Core.KING_STEPS = KNIGHT_STEPS, KING_STEPS

-- Castling rights bits
local CW_K, CW_Q, CB_K, CB_Q = 1, 2, 4, 8
-- Rights kept when a piece moves from / to a square (rooks and kings)
local CASTLE_MASK = {}
for sq = 0, 127 do CASTLE_MASK[sq] = 15 end
CASTLE_MASK[0] = 15 - CW_Q
CASTLE_MASK[7] = 15 - CW_K
CASTLE_MASK[4] = 15 - CW_K - CW_Q
CASTLE_MASK[112] = 15 - CB_Q
CASTLE_MASK[119] = 15 - CB_K
CASTLE_MASK[116] = 15 - CB_K - CB_Q

local LETTER = { [PAWN] = "p", [KNIGHT] = "n", [BISHOP] = "b", [ROOK] = "r", [QUEEN] = "q", [KING] = "k" }
local KIND_OF = { p = PAWN, n = KNIGHT, b = BISHOP, r = ROOK, q = QUEEN, k = KING }
Core.LETTER = LETTER

local function color_of(p) return band(p, 8) end
local function kind_of(p) return band(p, 7) end
Core.color_of, Core.kind_of = color_of, kind_of

function Core.on_board(sq) return sq >= 0 and band(sq, 0x88) == 0 end
function Core.file(sq) return band(sq, 7) end
function Core.rank(sq) return rshift(sq, 4) end
function Core.square(file, rank) return rank * 16 + file end

function Core.square_name(sq)
    return string.char(97 + band(sq, 7)) .. tostring(rshift(sq, 4) + 1)
end

function Core.parse_square(s)
    if type(s) ~= "string" or #s ~= 2 then return nil end
    local f = s:byte(1) - 97
    local r = s:byte(2) - 49
    if f < 0 or f > 7 or r < 0 or r > 7 then return nil end
    return r * 16 + f
end

---------------------------------------------------------------------------
-- Move numbers
---------------------------------------------------------------------------

local function mk(from, to, promo, flag)
    return from + to * 128 + (promo or 0) * 16384 + (flag or 0) * 131072
end
local function m_from(m) return band(m, 127) end
local function m_to(m) return band(rshift(m, 7), 127) end
local function m_promo(m) return band(rshift(m, 14), 7) end
local function m_flag(m) return band(rshift(m, 17), 3) end
Core.move, Core.m_from, Core.m_to, Core.m_promo, Core.m_flag = mk, m_from, m_to, m_promo, m_flag

---------------------------------------------------------------------------
-- Zobrist keys (for repetition), two 31-bit halves so they stay exact numbers
---------------------------------------------------------------------------

local Z = {}
do
    -- Small fixed generator: the same keys on every device.
    local seed = 0x2545F491
    local function rnd()
        seed = bxor(seed, bit.lshift(seed, 13))
        seed = bxor(seed, rshift(seed, 17))
        seed = bxor(seed, bit.lshift(seed, 5))
        return band(seed, 0x7FFFFFFF)
    end
    Z.piece = {}
    for p = 0, 15 do
        Z.piece[p] = {}
        for sq = 0, 127 do Z.piece[p][sq] = rnd() end
    end
    Z.side = rnd()
    Z.castle = {}
    for c = 0, 15 do Z.castle[c] = rnd() end
    Z.ep = {}
    for sq = 0, 127 do Z.ep[sq] = rnd() end
end

---------------------------------------------------------------------------
-- Position
---------------------------------------------------------------------------

local Pos = {}
Pos.__index = Pos
Core.Pos = Pos

local function new_pos()
    local b = {}
    for i = 0, 127 do b[i] = 0 end
    return setmetatable({
        b = b, side = WHITE, castle = 0, ep = -1, half = 0, full = 1,
        king = { [WHITE] = -1, [BLACK] = -1 },
        hash = 0,
        undo = {}, nundo = 0,
    }, Pos)
end

function Pos:compute_hash()
    local h = 0
    for sq = 0, 119 do
        local p = self.b[sq]
        if band(sq, 0x88) == 0 and p ~= 0 then h = bxor(h, Z.piece[p][sq]) end
    end
    if self.side == BLACK then h = bxor(h, Z.side) end
    h = bxor(h, Z.castle[self.castle])
    if self.ep >= 0 then h = bxor(h, Z.ep[self.ep]) end
    return h
end

--- Build a position from FEN. Returns pos or nil + reason.
function Core.from_fen(fen)
    fen = fen or Core.START_FEN
    local placement, side, castle, ep, half, full = fen:match("^%s*(%S+)%s+([wb])%s+(%S+)%s+(%S+)%s*(%d*)%s*(%d*)")
    if not placement then return nil, "bad FEN" end
    local pos = new_pos()
    local rank, file = 7, 0
    for c in placement:gmatch(".") do
        if c == "/" then
            rank, file = rank - 1, 0
        elseif c:match("%d") then
            file = file + tonumber(c)
        else
            local kind = KIND_OF[c:lower()]
            if not kind or file > 7 or rank < 0 then return nil, "bad FEN" end
            local p = (c:match("%u") and WHITE or BLACK) + kind
            local sq = rank * 16 + file
            pos.b[sq] = p
            if kind == KING then pos.king[color_of(p)] = sq end
            file = file + 1
        end
    end
    if pos.king[WHITE] < 0 or pos.king[BLACK] < 0 then return nil, "a king is missing" end
    pos.side = side == "w" and WHITE or BLACK
    local cr = 0
    if castle:find("K", 1, true) and pos.b[4] == WHITE + KING and pos.b[7] == WHITE + ROOK then cr = bor(cr, CW_K) end
    if castle:find("Q", 1, true) and pos.b[4] == WHITE + KING and pos.b[0] == WHITE + ROOK then cr = bor(cr, CW_Q) end
    if castle:find("k", 1, true) and pos.b[116] == BLACK + KING and pos.b[119] == BLACK + ROOK then cr = bor(cr, CB_K) end
    if castle:find("q", 1, true) and pos.b[116] == BLACK + KING and pos.b[112] == BLACK + ROOK then cr = bor(cr, CB_Q) end
    pos.castle = cr
    pos.ep = (ep ~= "-" and Core.parse_square(ep)) or -1
    pos.half = tonumber(half) or 0
    pos.full = tonumber(full) or 1
    pos.hash = pos:compute_hash()
    return pos
end

function Pos:fen()
    local rows = {}
    for rank = 7, 0, -1 do
        local row, empty = {}, 0
        for file = 0, 7 do
            local p = self.b[rank * 16 + file]
            if p == 0 then
                empty = empty + 1
            else
                if empty > 0 then row[#row + 1] = tostring(empty); empty = 0 end
                local l = LETTER[kind_of(p)]
                row[#row + 1] = color_of(p) == WHITE and l:upper() or l
            end
        end
        if empty > 0 then row[#row + 1] = tostring(empty) end
        rows[#rows + 1] = table.concat(row)
    end
    local cr = ""
    if band(self.castle, CW_K) ~= 0 then cr = cr .. "K" end
    if band(self.castle, CW_Q) ~= 0 then cr = cr .. "Q" end
    if band(self.castle, CB_K) ~= 0 then cr = cr .. "k" end
    if band(self.castle, CB_Q) ~= 0 then cr = cr .. "q" end
    if cr == "" then cr = "-" end
    return string.format("%s %s %s %s %d %d", table.concat(rows, "/"), self.side == WHITE and "w" or "b",
        cr, self.ep >= 0 and Core.square_name(self.ep) or "-", self.half, self.full)
end

--- Is square sq attacked by colour `by`?
function Pos:attacked(sq, by)
    local b = self.b
    -- pawns
    if by == WHITE then
        local s = sq - 15; if band(s, 0x88) == 0 and s >= 0 and b[s] == WHITE + PAWN then return true end
        s = sq - 17; if band(s, 0x88) == 0 and s >= 0 and b[s] == WHITE + PAWN then return true end
    else
        local s = sq + 15; if band(s, 0x88) == 0 and b[s] == BLACK + PAWN then return true end
        s = sq + 17; if band(s, 0x88) == 0 and b[s] == BLACK + PAWN then return true end
    end
    local kn, kg = by + KNIGHT, by + KING
    for i = 1, 8 do
        local s = sq + KNIGHT_STEPS[i]
        if s >= 0 and band(s, 0x88) == 0 and b[s] == kn then return true end
        s = sq + KING_STEPS[i]
        if s >= 0 and band(s, 0x88) == 0 and b[s] == kg then return true end
    end
    local bi, rk, qn = by + BISHOP, by + ROOK, by + QUEEN
    for i = 1, 4 do
        local d = BISHOP_STEPS[i]
        local s = sq + d
        while s >= 0 and band(s, 0x88) == 0 do
            local p = b[s]
            if p ~= 0 then
                if p == bi or p == qn then return true end
                break
            end
            s = s + d
        end
        d = ROOK_STEPS[i]
        s = sq + d
        while s >= 0 and band(s, 0x88) == 0 do
            local p = b[s]
            if p ~= 0 then
                if p == rk or p == qn then return true end
                break
            end
            s = s + d
        end
    end
    return false
end

function Pos:in_check(side)
    side = side or self.side
    return self:attacked(self.king[side], 8 - side)
end

--- Pseudo-legal moves (may leave the king in check) appended to list; returns count.
-- captures_only: only captures and queen promotions (for the computer's quiet search).
function Pos:gen(list, captures_only)
    local b, us = self.b, self.side
    local them = 8 - us
    local n = 0
    for from = 0, 119 do
        if band(from, 0x88) == 0 then
            local p = b[from]
            if p ~= 0 and color_of(p) == us then
                local kind = kind_of(p)
                if kind == PAWN then
                    local fwd = us == WHITE and 16 or -16
                    local start_rank = us == WHITE and 1 or 6
                    local last_rank = us == WHITE and 7 or 0
                    local to = from + fwd
                    if to >= 0 and band(to, 0x88) == 0 and b[to] == 0 then
                        if rshift(to, 4) == last_rank then
                            n = n + 1; list[n] = mk(from, to, QUEEN)
                            if not captures_only then
                                n = n + 1; list[n] = mk(from, to, KNIGHT)
                                n = n + 1; list[n] = mk(from, to, ROOK)
                                n = n + 1; list[n] = mk(from, to, BISHOP)
                            end
                        elseif not captures_only then
                            n = n + 1; list[n] = mk(from, to)
                            if rshift(from, 4) == start_rank and b[to + fwd] == 0 then
                                n = n + 1; list[n] = mk(from, to + fwd, 0, DOUBLE)
                            end
                        end
                    end
                    for side = -1, 1, 2 do
                        to = from + fwd + side
                        if to >= 0 and band(to, 0x88) == 0 then
                            local t = b[to]
                            if t ~= 0 and color_of(t) == them then
                                if rshift(to, 4) == last_rank then
                                    n = n + 1; list[n] = mk(from, to, QUEEN)
                                    n = n + 1; list[n] = mk(from, to, KNIGHT)
                                    n = n + 1; list[n] = mk(from, to, ROOK)
                                    n = n + 1; list[n] = mk(from, to, BISHOP)
                                else
                                    n = n + 1; list[n] = mk(from, to)
                                end
                            elseif to == self.ep then
                                n = n + 1; list[n] = mk(from, to, 0, EP)
                            end
                        end
                    end
                elseif kind == KNIGHT or kind == KING then
                    local steps = kind == KNIGHT and KNIGHT_STEPS or KING_STEPS
                    for i = 1, 8 do
                        local to = from + steps[i]
                        if to >= 0 and band(to, 0x88) == 0 then
                            local t = b[to]
                            if t == 0 then
                                if not captures_only then n = n + 1; list[n] = mk(from, to) end
                            elseif color_of(t) == them then
                                n = n + 1; list[n] = mk(from, to)
                            end
                        end
                    end
                    if kind == KING and not captures_only then
                        -- Castling: squares between empty, king not in check, not passing through check.
                        local cr = self.castle
                        if us == WHITE and from == 4 then
                            if band(cr, CW_K) ~= 0 and b[5] == 0 and b[6] == 0
                                and not self:attacked(4, them) and not self:attacked(5, them) and not self:attacked(6, them) then
                                n = n + 1; list[n] = mk(4, 6, 0, CASTLE)
                            end
                            if band(cr, CW_Q) ~= 0 and b[3] == 0 and b[2] == 0 and b[1] == 0
                                and not self:attacked(4, them) and not self:attacked(3, them) and not self:attacked(2, them) then
                                n = n + 1; list[n] = mk(4, 2, 0, CASTLE)
                            end
                        elseif us == BLACK and from == 116 then
                            if band(cr, CB_K) ~= 0 and b[117] == 0 and b[118] == 0
                                and not self:attacked(116, them) and not self:attacked(117, them) and not self:attacked(118, them) then
                                n = n + 1; list[n] = mk(116, 118, 0, CASTLE)
                            end
                            if band(cr, CB_Q) ~= 0 and b[115] == 0 and b[114] == 0 and b[113] == 0
                                and not self:attacked(116, them) and not self:attacked(115, them) and not self:attacked(114, them) then
                                n = n + 1; list[n] = mk(116, 114, 0, CASTLE)
                            end
                        end
                    end
                else
                    local steps = kind == BISHOP and BISHOP_STEPS or kind == ROOK and ROOK_STEPS or KING_STEPS
                    for i = 1, #steps do
                        local d = steps[i]
                        local to = from + d
                        while to >= 0 and band(to, 0x88) == 0 do
                            local t = b[to]
                            if t == 0 then
                                if not captures_only then n = n + 1; list[n] = mk(from, to) end
                            else
                                if color_of(t) == them then n = n + 1; list[n] = mk(from, to) end
                                break
                            end
                            to = to + d
                        end
                    end
                end
            end
        end
    end
    return n
end

--- Play a move (no legality check). Returns the piece captured (0 if none).
function Pos:make(m)
    local b = self.b
    local from, to, promo, flag = m_from(m), m_to(m), m_promo(m), m_flag(m)
    local p = b[from]
    local captured = b[to]
    local cap_sq = to
    if flag == EP then
        cap_sq = self.side == WHITE and to - 16 or to + 16
        captured = b[cap_sq]
    end
    local nu = self.nundo + 1
    self.nundo = nu
    local u = self.undo[nu]
    if not u then u = {}; self.undo[nu] = u end
    u[1], u[2], u[3], u[4], u[5], u[6] = m, captured, self.castle, self.ep, self.half, self.hash

    local h = self.hash
    local zp = Z.piece
    h = bxor(h, zp[p][from])
    if captured ~= 0 then
        h = bxor(h, zp[captured][cap_sq])
        b[cap_sq] = 0
    end
    b[from] = 0
    local placed = p
    if promo ~= 0 then placed = self.side + promo end
    b[to] = placed
    h = bxor(h, zp[placed][to])
    if flag == CASTLE then
        local rf, rt
        if to == 6 then rf, rt = 7, 5 elseif to == 2 then rf, rt = 0, 3
        elseif to == 118 then rf, rt = 119, 117 else rf, rt = 112, 115 end
        local r = b[rf]
        b[rf] = 0; b[rt] = r
        h = bxor(h, zp[r][rf]); h = bxor(h, zp[r][rt])
    end
    if kind_of(p) == KING then self.king[self.side] = to end

    h = bxor(h, Z.castle[self.castle])
    self.castle = band(self.castle, CASTLE_MASK[from], CASTLE_MASK[to])
    h = bxor(h, Z.castle[self.castle])
    if self.ep >= 0 then h = bxor(h, Z.ep[self.ep]) end
    if flag == DOUBLE then
        self.ep = (from + to) / 2
        h = bxor(h, Z.ep[self.ep])
    else
        self.ep = -1
    end
    if kind_of(p) == PAWN or captured ~= 0 then self.half = 0 else self.half = self.half + 1 end
    if self.side == BLACK then self.full = self.full + 1 end
    self.side = 8 - self.side
    h = bxor(h, Z.side)
    self.hash = h
    return captured
end

function Pos:unmake()
    local u = self.undo[self.nundo]
    self.nundo = self.nundo - 1
    local m, captured = u[1], u[2]
    local b = self.b
    local from, to, promo, flag = m_from(m), m_to(m), m_promo(m), m_flag(m)
    self.side = 8 - self.side
    if self.side == BLACK then self.full = self.full - 1 end
    local p = b[to]
    if promo ~= 0 then p = self.side + PAWN end
    b[from] = p
    b[to] = 0
    if flag == EP then
        b[self.side == WHITE and to - 16 or to + 16] = captured
    else
        b[to] = captured
    end
    if flag == CASTLE then
        local rf, rt
        if to == 6 then rf, rt = 7, 5 elseif to == 2 then rf, rt = 0, 3
        elseif to == 118 then rf, rt = 119, 117 else rf, rt = 112, 115 end
        b[rf] = b[rt]; b[rt] = 0
    end
    if kind_of(p) == KING then self.king[self.side] = from end
    self.castle, self.ep, self.half, self.hash = u[3], u[4], u[5], u[6]
end

--- "Null move" for the computer's search: pass the turn.
function Pos:make_null()
    local nu = self.nundo + 1
    self.nundo = nu
    local u = self.undo[nu]
    if not u then u = {}; self.undo[nu] = u end
    u[1], u[2], u[3], u[4], u[5], u[6] = 0, 0, self.castle, self.ep, self.half, self.hash
    local h = self.hash
    if self.ep >= 0 then h = bxor(h, Z.ep[self.ep]) end
    self.ep = -1
    self.side = 8 - self.side
    self.hash = bxor(h, Z.side)
end

function Pos:unmake_null()
    local u = self.undo[self.nundo]
    self.nundo = self.nundo - 1
    self.side = 8 - self.side
    self.castle, self.ep, self.half, self.hash = u[3], u[4], u[5], u[6]
end

--- All legal moves (a new list).
function Pos:legal_moves()
    local list, out = {}, {}
    local n = self:gen(list)
    local us = self.side
    for i = 1, n do
        local m = list[i]
        self:make(m)
        if not self:attacked(self.king[us], 8 - us) then out[#out + 1] = m end
        self:unmake()
    end
    return out
end

function Pos:copy()
    local c = new_pos()
    for i = 0, 127 do c.b[i] = self.b[i] end
    c.side, c.castle, c.ep, c.half, c.full, c.hash = self.side, self.castle, self.ep, self.half, self.full, self.hash
    c.king[WHITE], c.king[BLACK] = self.king[WHITE], self.king[BLACK]
    return c
end

--- Count leaf positions (testing the move generator against known numbers).
function Pos:perft(depth)
    if depth == 0 then return 1 end
    local list = {}
    local n = self:gen(list)
    local us = self.side
    local total = 0
    for i = 1, n do
        self:make(list[i])
        if not self:attacked(self.king[us], 8 - us) then
            total = total + self:perft(depth - 1)
        end
        self:unmake()
    end
    return total
end

---------------------------------------------------------------------------
-- Move text
---------------------------------------------------------------------------

function Core.uci(m)
    local s = Core.square_name(m_from(m)) .. Core.square_name(m_to(m))
    local promo = m_promo(m)
    if promo ~= 0 then s = s .. LETTER[promo] end
    return s
end

--- Find the legal move matching UCI text, or nil.
function Pos:find_uci(text)
    if type(text) ~= "string" then return nil end
    text = text:lower()
    for _, m in ipairs(self:legal_moves()) do
        if Core.uci(m) == text then return m end
    end
    -- A promotion written without its letter means a queen.
    if #text == 4 then
        for _, m in ipairs(self:legal_moves()) do
            if Core.uci(m) == text .. "q" then return m end
        end
    end
    return nil
end

--- Standard notation ("Nf3", "exd5", "O-O", "e8=Q+") for a legal move in this position.
function Pos:san(m, legal)
    legal = legal or self:legal_moves()
    local from, to, promo, flag = m_from(m), m_to(m), m_promo(m), m_flag(m)
    local p = self.b[from]
    local kind = kind_of(p)
    local s
    if flag == CASTLE then
        s = (to == 6 or to == 118) and "O-O" or "O-O-O"
    else
        local capture = self.b[to] ~= 0 or flag == EP
        if kind == PAWN then
            s = capture and (Core.square_name(from):sub(1, 1) .. "x") or ""
            s = s .. Core.square_name(to)
            if promo ~= 0 then s = s .. "=" .. LETTER[promo]:upper() end
        else
            -- Another piece of the same kind that can reach the same square?
            local same_file, same_rank, other = false, false, false
            for _, o in ipairs(legal) do
                if o ~= m and m_to(o) == to and self.b[m_from(o)] == p then
                    other = true
                    if band(m_from(o), 7) == band(from, 7) then same_file = true end
                    if rshift(m_from(o), 4) == rshift(from, 4) then same_rank = true end
                end
            end
            local dis = ""
            if other then
                local name = Core.square_name(from)
                if not same_file then dis = name:sub(1, 1)
                elseif not same_rank then dis = name:sub(2, 2)
                else dis = name end
            end
            s = LETTER[kind]:upper() .. dis .. (capture and "x" or "") .. Core.square_name(to)
        end
    end
    self:make(m)
    if self:in_check() then
        s = s .. (#self:legal_moves() == 0 and "#" or "+")
    end
    self:unmake()
    return s
end

---------------------------------------------------------------------------
-- Game end
---------------------------------------------------------------------------

--- Not enough pieces left for anyone to mate.
function Pos:insufficient_material()
    local minors, bishops_colour = {}, {}
    local count = 0
    for sq = 0, 119 do
        if band(sq, 0x88) == 0 then
            local p = self.b[sq]
            if p ~= 0 then
                local k = kind_of(p)
                if k == PAWN or k == ROOK or k == QUEEN then return false end
                if k == KNIGHT or k == BISHOP then
                    count = count + 1
                    minors[#minors + 1] = k
                    if k == BISHOP then
                        bishops_colour[#bishops_colour + 1] = (band(sq, 7) + rshift(sq, 4)) % 2
                    end
                end
            end
        end
    end
    if count <= 1 then return true end
    -- Only bishops, all on the same colour of square
    if #bishops_colour == count then
        for i = 2, #bishops_colour do
            if bishops_colour[i] ~= bishops_colour[1] then return false end
        end
        return true
    end
    return false
end

--[[--
Where the game stands. hashes = list of position hashes so far (from Core.replay).
Returns:
    nil                                 still going
    { result = "1-0" | "0-1" | "1/2-1/2", reason = "checkmate" | "stalemate" |
      "repetition" | "fifty" | "material" }
]]
function Core.status(pos, hashes)
    local legal = pos:legal_moves()
    if #legal == 0 then
        if pos:in_check() then
            return { result = pos.side == WHITE and "0-1" or "1-0", reason = "checkmate" }
        end
        return { result = "1/2-1/2", reason = "stalemate" }
    end
    if pos:insufficient_material() then return { result = "1/2-1/2", reason = "material" } end
    if pos.half >= 100 then return { result = "1/2-1/2", reason = "fifty" } end
    if hashes then
        local count = 0
        for i = #hashes, 1, -1 do
            if hashes[i] == pos.hash then count = count + 1 end
        end
        if count >= 3 then return { result = "1/2-1/2", reason = "repetition" } end
    end
    return nil
end

---------------------------------------------------------------------------
-- Game records
---------------------------------------------------------------------------

--- Is this a game record we can use?
function Core.valid_record(rec)
    if type(rec) ~= "table" or type(rec.moves) ~= "table" then return false end
    if rec.start ~= nil and type(rec.start) ~= "string" then return false end
    return true
end

--[[--
Replay a record { start = FEN or nil, moves = { uci, ... } }.
Returns { pos = position now, start = position at the start (a copy), sans = { "e4", ... },
moves = { move numbers }, hashes = { position hash after each move, starting position first } }
or nil + reason if a move isn't legal (a damaged save is noticed rather than quietly changed).
]]
function Core.replay(rec)
    local pos, err = Core.from_fen(rec.start or Core.START_FEN)
    if not pos then return nil, err end
    local out = { start = pos:copy(), sans = {}, moves = {}, hashes = { pos.hash } }
    for i, text in ipairs(rec.moves) do
        local m = pos:find_uci(text)
        if not m then return nil, "move " .. i .. " (" .. tostring(text) .. ") isn't legal" end
        out.sans[i] = pos:san(m)
        out.moves[i] = m
        pos:make(m)
        out.hashes[#out.hashes + 1] = pos.hash
    end
    -- The search only needs the history as hashes; drop the undo stack's links to the past.
    pos.nundo = 0
    out.pos = pos
    return out
end

return Core
