--[[--
Band Chess: the chess computer written in Lua. Works on every device KOReader runs on
(Kobos and the Android Tolinos), needs nothing else.

It looks a few moves ahead (alpha-beta search with a "quiet" search of captures at the end,
so it doesn't stop counting halfway through an exchange) and scores positions by material
and where pieces stand. To play like a person at the easier strengths it:
- looks fewer moves ahead,
- adds some randomness to how it rates its choices ("noise"),
- now and then plays a random move instead ("blunder").

The search is cut into small slices: after every few hundred positions it calls
opts.yield(), which the screen uses to pause it (a coroutine) so taps, Back to music and
screen updates are never held up. opts.deadline (a function returning true when time is up)
stops it early; it then plays the best move found so far.

Pure Lua apart from LuaJIT's bit library; tested with KOReader's LuaJIT.
]]

local Core = require("bchesscore")
local bit = require("bit")
local band, rshift = bit.band, bit.rshift

local AI = {}

local WHITE, BLACK = Core.WHITE, Core.BLACK
local PAWN, KNIGHT, BISHOP, ROOK, QUEEN, KING = Core.PAWN, Core.KNIGHT, Core.BISHOP, Core.ROOK, Core.QUEEN, Core.KING
local m_from, m_to, m_promo = Core.m_from, Core.m_to, Core.m_promo

local MATE = 100000
local INF = 1000000
AI.MATE = MATE

local VALUE = { [PAWN] = 100, [KNIGHT] = 320, [BISHOP] = 330, [ROOK] = 500, [QUEEN] = 900, [KING] = 0 }
AI.VALUE = VALUE

-- Where pieces like to stand (white's view, a8 first row as written, so rank 8 at the top).
-- The widely used "simplified evaluation" tables.
local PST_TEXT = {
    [PAWN] = {
        0, 0, 0, 0, 0, 0, 0, 0,
        50, 50, 50, 50, 50, 50, 50, 50,
        10, 10, 20, 30, 30, 20, 10, 10,
        5, 5, 10, 25, 25, 10, 5, 5,
        0, 0, 0, 20, 20, 0, 0, 0,
        5, -5, -10, 0, 0, -10, -5, 5,
        5, 10, 10, -20, -20, 10, 10, 5,
        0, 0, 0, 0, 0, 0, 0, 0 },
    [KNIGHT] = {
        -50, -40, -30, -30, -30, -30, -40, -50,
        -40, -20, 0, 0, 0, 0, -20, -40,
        -30, 0, 10, 15, 15, 10, 0, -30,
        -30, 5, 15, 20, 20, 15, 5, -30,
        -30, 0, 15, 20, 20, 15, 0, -30,
        -30, 5, 10, 15, 15, 10, 5, -30,
        -40, -20, 0, 5, 5, 0, -20, -40,
        -50, -40, -30, -30, -30, -30, -40, -50 },
    [BISHOP] = {
        -20, -10, -10, -10, -10, -10, -10, -20,
        -10, 0, 0, 0, 0, 0, 0, -10,
        -10, 0, 5, 10, 10, 5, 0, -10,
        -10, 5, 5, 10, 10, 5, 5, -10,
        -10, 0, 10, 10, 10, 10, 0, -10,
        -10, 10, 10, 10, 10, 10, 10, -10,
        -10, 5, 0, 0, 0, 0, 5, -10,
        -20, -10, -10, -10, -10, -10, -10, -20 },
    [ROOK] = {
        0, 0, 0, 0, 0, 0, 0, 0,
        5, 10, 10, 10, 10, 10, 10, 5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        -5, 0, 0, 0, 0, 0, 0, -5,
        0, 0, 0, 5, 5, 0, 0, 0 },
    [QUEEN] = {
        -20, -10, -10, -5, -5, -10, -10, -20,
        -10, 0, 0, 0, 0, 0, 0, -10,
        -10, 0, 5, 5, 5, 5, 0, -10,
        -5, 0, 5, 5, 5, 5, 0, -5,
        0, 0, 5, 5, 5, 5, 0, -5,
        -10, 5, 5, 5, 5, 5, 0, -10,
        -10, 0, 5, 0, 0, 0, 0, -10,
        -20, -10, -10, -5, -5, -10, -10, -20 },
    [KING] = { -- middle game: stay tucked away
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -30, -40, -40, -50, -50, -40, -40, -30,
        -20, -30, -30, -40, -40, -30, -30, -20,
        -10, -20, -20, -20, -20, -20, -20, -10,
        20, 20, 0, 0, 0, 0, 20, 20,
        20, 30, 10, 0, 0, 10, 30, 20 },
}
local KING_END_TEXT = { -- end game: come to the middle
    -50, -40, -30, -20, -20, -30, -40, -50,
    -30, -20, -10, 0, 0, -10, -20, -30,
    -30, -10, 20, 30, 30, 20, -10, -30,
    -30, -10, 30, 40, 40, 30, -10, -30,
    -30, -10, 30, 40, 40, 30, -10, -30,
    -30, -10, 20, 30, 30, 20, -10, -30,
    -30, -30, 0, 0, 0, 0, -30, -30,
    -50, -30, -30, -30, -30, -30, -30, -50 }

-- Tables indexed [piece][0x88 square] holding value + placement, for each colour.
local PST = {}
local KING_END = { [WHITE] = {}, [BLACK] = {} }
do
    local function index_white(sq) -- table entry for a white piece on sq
        local file, rank = band(sq, 7), rshift(sq, 4)
        return (7 - rank) * 8 + file + 1
    end
    local function index_black(sq)
        local file, rank = band(sq, 7), rshift(sq, 4)
        return rank * 8 + file + 1
    end
    for kind = PAWN, KING do
        PST[WHITE + kind], PST[BLACK + kind] = {}, {}
        for sq = 0, 119 do
            if band(sq, 0x88) == 0 then
                PST[WHITE + kind][sq] = VALUE[kind] + PST_TEXT[kind][index_white(sq)]
                PST[BLACK + kind][sq] = VALUE[kind] + PST_TEXT[kind][index_black(sq)]
                if kind == KING then
                    KING_END[WHITE][sq] = KING_END_TEXT[index_white(sq)]
                    KING_END[BLACK][sq] = KING_END_TEXT[index_black(sq)]
                end
            end
        end
    end
end

--- Score from the point of view of the side to move (positive = good for them).
function AI.evaluate(pos)
    local b = pos.b
    local score = 0
    local heavy = 0 -- non-pawn material, to tell middle game from end game
    for sq = 0, 119 do
        if band(sq, 0x88) == 0 then
            local p = b[sq]
            if p ~= 0 then
                local k = band(p, 7)
                if k ~= KING then
                    if band(p, 8) == WHITE then score = score + PST[p][sq] else score = score - PST[p][sq] end
                    if k ~= PAWN then heavy = heavy + VALUE[k] end
                end
            end
        end
    end
    local wk, bk = pos.king[WHITE], pos.king[BLACK]
    if heavy <= 1300 then
        score = score + KING_END[WHITE][wk] - KING_END[BLACK][bk]
    else
        score = score + PST[WHITE + KING][wk] - PST[BLACK + KING][bk]
    end
    return pos.side == WHITE and score or -score
end

---------------------------------------------------------------------------
-- Search
---------------------------------------------------------------------------

local Abort = {} -- thrown (as an error value) when time is up

local Search = {}
Search.__index = Search

--- Order moves: captures of big pieces by small ones first, then the rest.
local function order(pos, list, n, first, scores)
    local b = pos.b
    for i = 1, n do
        local m = list[i]
        local s = 0
        if m == first then
            s = 1000000
        else
            local victim = b[m_to(m)]
            if victim ~= 0 then
                s = 10000 + VALUE[band(victim, 7)] * 10 - VALUE[band(b[m_from(m)], 7)] / 10
            elseif Core.m_flag(m) == Core.EP then
                s = 10000 + 1000
            end
            local promo = m_promo(m)
            if promo ~= 0 then s = s + VALUE[promo] * 10 end
        end
        scores[i] = s
    end
    -- insertion sort, highest first (lists are short)
    for i = 2, n do
        local m, s = list[i], scores[i]
        local j = i - 1
        while j >= 1 and scores[j] < s do
            list[j + 1], scores[j + 1] = list[j], scores[j]
            j = j - 1
        end
        list[j + 1], scores[j + 1] = m, s
    end
end

function Search:tick()
    self.nodes = self.nodes + 1
    if band(self.nodes, 255) == 0 then
        if self.deadline and self.deadline() then error(Abort) end
        if self.yield then self.yield() end
    end
end

--- Has this position been seen before (in the game or along this line)? Counts as a draw.
function Search:repeated(pos)
    local h = pos.hash
    local path = self.path
    -- Only positions since the last capture or pawn move can repeat.
    local lim = pos.half
    local n = #path
    for i = n - 2, math.max(1, n - lim), -2 do
        if path[i] == h then return true end
    end
    return false
end

function Search:quiet(pos, alpha, beta, ply)
    self:tick()
    local stand = AI.evaluate(pos)
    if stand >= beta then return stand end
    if stand > alpha then alpha = stand end
    local list = self.lists[ply]
    if not list then list = {}; self.lists[ply] = list; self.scores[ply] = {} end
    local n = pos:gen(list, true)
    order(pos, list, n, nil, self.scores[ply])
    local us = pos.side
    for i = 1, n do
        local m = list[i]
        pos:make(m)
        if not pos:attacked(pos.king[us], 8 - us) then
            local score = -self:quiet(pos, -beta, -alpha, ply + 1)
            pos:unmake()
            if score >= beta then return score end
            if score > alpha then alpha = score end
        else
            pos:unmake()
        end
    end
    return alpha
end

function Search:negamax(pos, depth, alpha, beta, ply)
    if ply > 0 and (pos.half >= 100 or self:repeated(pos)) then return 0 end
    local in_check = pos:in_check()
    if in_check then depth = depth + 1 end -- don't stop looking while in check
    if depth <= 0 then return self:quiet(pos, alpha, beta, ply) end
    self:tick()
    local list = self.lists[ply]
    if not list then list = {}; self.lists[ply] = list; self.scores[ply] = {} end
    local n = pos:gen(list)
    order(pos, list, n, self.best_at[ply], self.scores[ply])
    local us = pos.side
    local legal = 0
    local best = -INF
    local path = self.path
    for i = 1, n do
        local m = list[i]
        pos:make(m)
        if not pos:attacked(pos.king[us], 8 - us) then
            legal = legal + 1
            path[#path + 1] = pos.hash
            local score = -self:negamax(pos, depth - 1, -beta, -alpha, ply + 1)
            path[#path] = nil
            pos:unmake()
            if score > best then
                best = score
                if score > alpha then
                    alpha = score
                    self.best_at[ply] = m
                    if alpha >= beta then break end
                end
            end
        else
            pos:unmake()
        end
    end
    if legal == 0 then
        return in_check and (-MATE + ply) or 0
    end
    return best
end

--[[--
Pick a move.
    pos      position (left as it was)
    opts = {
        depth     how many moves ahead (1 = just its own move, then captures)
        noise     random +/- centipawns added to each choice's score (0 = none)
        blunder   chance 0..1 of playing a random legal move instead
        history   hashes of the positions so far in the game (repetition = draw)
        yield     function called every few hundred positions (pause point)
        deadline  function returning true when time is up
        random    function(n) → 1..n (default math.random), for tests
    }
Returns move (number) and a little report { depth = reached, score, nodes, blunder = bool },
or nil when there's no legal move.
]]
function AI.choose(pos, opts)
    opts = opts or {}
    local random = opts.random or math.random
    local legal = pos:legal_moves()
    if #legal == 0 then return nil end
    if #legal == 1 then return legal[1], { depth = 0, score = 0, nodes = 0 } end

    if (opts.blunder or 0) > 0 and random() < opts.blunder then
        return legal[random(#legal)], { depth = 0, score = 0, nodes = 0, blunder = true }
    end

    local s = setmetatable({
        nodes = 0, lists = {}, scores = {}, best_at = {},
        yield = opts.yield, deadline = opts.deadline,
        path = {},
    }, Search)
    for i, h in ipairs(opts.history or {}) do s.path[i] = h end
    if s.path[#s.path] ~= pos.hash then s.path[#s.path + 1] = pos.hash end

    local noise = opts.noise or 0
    -- A little variety in the first moves, so games don't all start the same way.
    if pos.full <= 3 and noise < 20 then noise = 20 end
    local target = math.max(1, opts.depth or 2)
    local best_move, best_score, reached = legal[1], -INF, 0
    local root_scores = {}
    local saved_nundo = pos.nundo

    for depth = 1, target do
        -- Searched moves first: last iteration's best.
        local ordered = {}
        for i, m in ipairs(legal) do ordered[i] = m end
        order(pos, ordered, #ordered, best_move, {})
        local ok, err = pcall(function()
            local alpha = -INF
            local this_best, this_score = ordered[1], -INF
            for _, m in ipairs(ordered) do
                pos:make(m)
                s.path[#s.path + 1] = pos.hash
                -- With noise every choice needs a true score, so no cut-offs at the top.
                local a = noise > 0 and -INF or alpha
                local score = -s:negamax(pos, depth - 1, -INF, -a, 1)
                s.path[#s.path] = nil
                pos:unmake()
                root_scores[m] = score
                if score > this_score then this_best, this_score = m, score end
                if score > alpha then alpha = score end
                if pos.nundo ~= saved_nundo then error("search left the board changed") end
            end
            best_move, best_score, reached = this_best, this_score, depth
        end)
        if not ok then
            -- Put the board back exactly as it was (time ran out mid-line).
            while pos.nundo > saved_nundo do pos:unmake() end
            if err ~= Abort then error(err, 0) end
            break
        end
        if best_score >= MATE - 100 then break end -- found a mate: no need to look further
    end

    if noise > 0 and reached > 0 then
        local pick, pick_score = best_move, -INF
        for _, m in ipairs(legal) do
            local sc = root_scores[m]
            if sc then
                -- Never "randomly" miss a mate it has seen, or walk into one.
                if math.abs(sc) < MATE - 100 then sc = sc + (random() * 2 - 1) * noise end
                if sc > pick_score then pick, pick_score = m, sc end
            end
        end
        best_move = pick
    end
    return best_move, { depth = reached, score = best_score, nodes = s.nodes }
end

---------------------------------------------------------------------------
-- Strength levels (shared with the screen; Stockfish fields used where it runs)
---------------------------------------------------------------------------

--[[
Each level: name, Lua settings (depth, noise, blunder, think = seconds allowed),
and for the strongest two the Stockfish settings used on Kobos where it runs
(sf_skill 0-20, sf_depth, sf_ms). Without Stockfish those two use the Lua settings.
]]
AI.LEVELS = {
    { name = "Beginner", depth = 1, noise = 150, blunder = 0.30, think = 3 },
    { name = "Casual", depth = 2, noise = 70, blunder = 0.12, think = 4 },
    { name = "Improving", depth = 2, noise = 25, blunder = 0.05, think = 5 },
    { name = "Steady", depth = 3, noise = 10, blunder = 0.02, think = 6 },
    { name = "Strong", depth = 4, noise = 0, blunder = 0, think = 8, sf_skill = 6, sf_depth = 8, sf_ms = 1500 },
    { name = "Toughest", depth = 6, noise = 0, blunder = 0, think = 10, sf_skill = 16, sf_ms = 2500 },
}
AI.DEFAULT_LEVEL = 2

return AI
