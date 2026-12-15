--[[--
Band Draughts (from the kids' Games plugin, 2 Nov 2026).
Games: Draughts rules (English draughts, as played in the UK) and the computer player.
Pure Lua, no KOReader modules, so it can be tested on its own.

The board: 64 squares, sq = row * 8 + col + 1, row 0 at the top, col 0 on the left.
Only the dark squares are used ((row + col) odd), so each player has a dark square in
their bottom-left corner. Pieces: "b" black man, "B" black king, "w" white man, "W" white
king, "." empty. Black starts at the bottom (rows 5-7) and moves first; White starts at the
top (rows 0-2).

Rules:
- Men move one square diagonally forward; kings one square diagonally either way.
- Taking: jump over an opponent's piece next to you onto the empty square behind it. Men
  only take forwards; kings either way. After a jump, if the same piece can jump again it
  must carry on, in the same turn.
- "Must take" (on unless the game was started with it off): if you can take, you must
  (any taking move will do, not necessarily the longest).
- A man reaching the far row becomes a king; that ends the move.
- You lose when you have no pieces left or can't move. A draw when 40 moves each go by
  with only kings moving and nothing taken.

A position: { b = { [1..64] = char }, side = "b" | "w", quiet = moves without a take or a man moving }.
A move: { path = { from, landing, ... }, caps = { taken squares }, crown = bool }.
A game record (what's saved): { moves = { "42-35", "19-28-37", ... }, must = true | false }
(each move = its path, squares joined by "-").
]]

local Core = {}

Core.QUIET_DRAW = 80 -- half-moves: 40 each

local DIRS = { { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }

function Core.sq(row, col) return row * 8 + col + 1 end
function Core.row(sq) return math.floor((sq - 1) / 8) end
function Core.col(sq) return (sq - 1) % 8 end
function Core.dark(sq) return (Core.row(sq) + Core.col(sq)) % 2 == 1 end

local function owner(p)
    if p == "b" or p == "B" then return "b" end
    if p == "w" or p == "W" then return "w" end
    return nil
end
Core.owner = owner
function Core.is_king(p) return p == "B" or p == "W" end
function Core.other(side) return side == "b" and "w" or "b" end

--- The starting position.
function Core.start()
    local b = {}
    for sq = 1, 64 do
        local r = Core.row(sq)
        if not Core.dark(sq) then b[sq] = "."
        elseif r <= 2 then b[sq] = "w"
        elseif r >= 5 then b[sq] = "b"
        else b[sq] = "." end
    end
    return { b = b, side = "b", quiet = 0 }
end

function Core.copy(pos)
    local b = {}
    for i = 1, 64 do b[i] = pos.b[i] end
    return { b = b, side = pos.side, quiet = pos.quiet }
end

function Core.to_string(pos) return table.concat(pos.b) .. pos.side end

local function forward(side) return side == "b" and -1 or 1 end
local function crown_row(side) return side == "b" and 0 or 7 end

local function on_board(r, c) return r >= 0 and r <= 7 and c >= 0 and c <= 7 end

--- Can this piece go in direction dr (as a man only forwards)?
local function allowed(p, dr)
    return Core.is_king(p) or dr == forward(owner(p))
end

-- All the ways the piece on `from` can keep jumping (b is changed while searching, then put back).
local function jumps_from(b, sq, p, path, caps, out)
    local side = owner(p)
    local them = Core.other(side)
    local r, c = Core.row(sq), Core.col(sq)
    local more = false
    for _, d in ipairs(DIRS) do
        local dr, dc = d[1], d[2]
        if allowed(p, dr) and on_board(r + 2 * dr, c + 2 * dc) then
            local mid = Core.sq(r + dr, c + dc)
            local land = Core.sq(r + 2 * dr, c + 2 * dc)
            if owner(b[mid]) == them and b[land] == "." then
                more = true
                local taken = b[mid]
                b[sq], b[mid] = ".", "."
                path[#path + 1] = land
                caps[#caps + 1] = mid
                local crowned = not Core.is_king(p) and Core.row(land) == crown_row(side)
                if crowned then
                    local pc, cc = {}, {}
                    for i, v in ipairs(path) do pc[i] = v end
                    for i, v in ipairs(caps) do cc[i] = v end
                    out[#out + 1] = { path = pc, caps = cc, crown = true }
                else
                    b[land] = p
                    jumps_from(b, land, p, path, caps, out)
                    b[land] = "."
                end
                path[#path] = nil
                caps[#caps] = nil
                b[sq], b[mid] = p, taken
            end
        end
    end
    if not more and #caps > 0 then
        local pc, cc = {}, {}
        for i, v in ipairs(path) do pc[i] = v end
        for i, v in ipairs(caps) do cc[i] = v end
        out[#out + 1] = { path = pc, caps = cc, crown = false }
    end
end

--- Taking moves for the side to move.
function Core.jumps(pos)
    local out = {}
    local b = pos.b
    for sq = 1, 64 do
        local p = b[sq]
        if owner(p) == pos.side then
            jumps_from(b, sq, p, { sq }, {}, out)
        end
    end
    return out
end

--- Plain (non-taking) moves for the side to move.
function Core.steps(pos)
    local out = {}
    local b = pos.b
    for sq = 1, 64 do
        local p = b[sq]
        if owner(p) == pos.side then
            local r, c = Core.row(sq), Core.col(sq)
            for _, d in ipairs(DIRS) do
                local dr, dc = d[1], d[2]
                if allowed(p, dr) and on_board(r + dr, c + dc) then
                    local to = Core.sq(r + dr, c + dc)
                    if b[to] == "." then
                        out[#out + 1] = { path = { sq, to }, caps = {},
                            crown = not Core.is_king(p) and Core.row(to) == crown_row(pos.side) }
                    end
                end
            end
        end
    end
    return out
end

--- Every legal move. must: "must take" (default true).
function Core.legal(pos, must)
    local j = Core.jumps(pos)
    if #j > 0 and must ~= false then return j end
    local s = Core.steps(pos)
    for _, m in ipairs(j) do s[#s + 1] = m end
    return s
end

function Core.move_text(m) return table.concat(m.path, "-") end

--- The position after a move (a new table; pos is left alone).
function Core.apply(pos, m)
    local n = Core.copy(pos)
    local from, to = m.path[1], m.path[#m.path]
    local p = n.b[from]
    n.b[from] = "."
    for _, c in ipairs(m.caps) do n.b[c] = "." end
    if m.crown then p = p:upper() end
    n.b[to] = p
    if #m.caps > 0 or not Core.is_king(pos.b[from]) then n.quiet = 0 else n.quiet = pos.quiet + 1 end
    n.side = Core.other(pos.side)
    return n
end

--- Find the legal move written as text ("42-35"), or nil.
function Core.find(pos, text, must)
    for _, m in ipairs(Core.legal(pos, must)) do
        if Core.move_text(m) == text then return m end
    end
    return nil
end

function Core.count(pos, side)
    local men, kings = 0, 0
    for sq = 1, 64 do
        local p = pos.b[sq]
        if owner(p) == side then
            if Core.is_king(p) then kings = kings + 1 else men = men + 1 end
        end
    end
    return men, kings
end

--- nil while the game goes on, else { winner = "b" | "w" | nil (draw), reason = "pieces" | "blocked" | "quiet" }.
function Core.status(pos, must)
    local men, kings = Core.count(pos, pos.side)
    if men + kings == 0 then return { winner = Core.other(pos.side), reason = "pieces" } end
    if #Core.legal(pos, must) == 0 then return { winner = Core.other(pos.side), reason = "blocked" } end
    if pos.quiet >= Core.QUIET_DRAW then return { winner = nil, reason = "quiet" } end
    return nil
end

function Core.valid_record(rec)
    if type(rec) ~= "table" or type(rec.moves) ~= "table" then return false end
    for _, t in ipairs(rec.moves) do
        if type(t) ~= "string" or not t:match("^%d+%-%d+[%-%d]*$") then return false end
    end
    return true
end

--- Play a record through from the start. Returns { pos, positions = {...}, moves = {...} } or nil, error.
function Core.replay(rec)
    if not Core.valid_record(rec) then return nil, "not a game record" end
    local pos = Core.start()
    local positions, moves = { pos }, {}
    for i, t in ipairs(rec.moves) do
        if Core.status(pos, rec.must) then return nil, "move " .. i .. " after the end" end
        local m = Core.find(pos, t, rec.must)
        if not m then return nil, "move " .. i .. " (" .. t .. ") isn't legal" end
        pos = Core.apply(pos, m)
        positions[#positions + 1] = pos
        moves[#moves + 1] = m
    end
    return { pos = pos, positions = positions, moves = moves }
end

---------------------------------------------------------------------------
-- The computer
---------------------------------------------------------------------------

local MAN, KING = 100, 170
local WIN = 100000

--- Score for the side to move (positive = good for them).
function Core.evaluate(pos)
    local score = 0
    local b = pos.b
    for sq = 1, 64 do
        local p = b[sq]
        if p ~= "." then
            local side = owner(p)
            local r, c = Core.row(sq), Core.col(sq)
            local v
            if Core.is_king(p) then
                v = KING + ((c >= 2 and c <= 5 and r >= 2 and r <= 5) and 6 or 0)
            else
                local advanced = side == "b" and (7 - r) or r
                v = MAN + advanced * 3
                if advanced == 0 then v = v + 8 end         -- guarding the back row
                if c >= 2 and c <= 5 then v = v + 3 end     -- the middle of the board
                if c == 0 or c == 7 then v = v - 2 end      -- the edges are less use
            end
            if side == pos.side then score = score + v else score = score - v end
        end
    end
    return score
end

-- Takes first (more pieces first), then crowning moves.
local function order(moves)
    for _, m in ipairs(moves) do
        m.order = #m.caps * 10 + (m.crown and 5 or 0)
    end
    table.sort(moves, function(a, b) return a.order > b.order end)
    return moves
end

local function search(s, pos, depth, alpha, beta, ply)
    s.nodes = s.nodes + 1
    if s.nodes % 200 == 0 then
        if s.yield then s.yield() end
        if s.deadline and s.deadline() then s.stopped = true end
    end
    if s.stopped then return 0 end
    local moves = Core.legal(pos, s.must)
    if #moves == 0 then return -WIN + ply end
    if pos.quiet >= Core.QUIET_DRAW then return 0 end
    local taking = false
    for _, m in ipairs(moves) do
        if #m.caps > 0 then taking = true break end
    end
    -- Keep looking while pieces are being taken, so it never stops halfway through an exchange.
    if depth <= 0 and (not taking or depth <= -6) then return Core.evaluate(pos) end
    order(moves)
    local best = -WIN * 2
    for _, m in ipairs(moves) do
        local v = -search(s, Core.apply(pos, m), depth - 1, -beta, -alpha, ply + 1)
        if s.stopped then return 0 end
        if v > best then best = v end
        if v > alpha then alpha = v end
        if alpha >= beta then break end
    end
    return best
end

--[[--
The computer's move. opts:
  depth (moves looked ahead), noise (random points added to each choice), blunder (chance of
  a random move), must ("must take"), yield/deadline (see bdrthink.lua), random(n) (tests).
Returns the move and { depth = reached }.
]]
function Core.choose(pos, opts)
    opts = opts or {}
    local random = opts.random or math.random
    local moves = Core.legal(pos, opts.must)
    if #moves == 0 then return nil end
    if #moves == 1 then return moves[1], { depth = 0 } end
    if opts.blunder and random() < opts.blunder then
        return moves[random(#moves)], { depth = 0, blunder = true }
    end
    order(moves)
    local s = { nodes = 0, must = opts.must, yield = opts.yield, deadline = opts.deadline }
    local noise = {}
    for i = 1, #moves do
        noise[i] = (opts.noise and opts.noise > 0) and (random() * 2 - 1) * opts.noise or 0
    end
    local best_move, reached = moves[1], 0
    for depth = 1, opts.depth or 4 do
        local best_v, pick = -WIN * 2, nil
        for i, m in ipairs(moves) do
            local v = -search(s, Core.apply(pos, m), depth - 1, -WIN * 2, WIN * 2, 1)
            if s.stopped then break end
            -- Noise never hides a win or a loss.
            if math.abs(v) < WIN / 2 then v = v + noise[i] end
            if v > best_v then best_v, pick = v, m end
        end
        if s.stopped then break end
        best_move, reached = pick, depth
        if best_v > WIN / 2 then break end -- a sure win: no need to look further
    end
    return best_move, { depth = reached, nodes = s.nodes }
end

Core.LEVELS = {
    { name = "Very easy", depth = 1, noise = 120, blunder = 0.5, think = 2 },
    { name = "Easy", depth = 2, noise = 60, blunder = 0.2, think = 3 },
    { name = "Medium", depth = 4, noise = 20, blunder = 0.05, think = 4 },
    { name = "Hard", depth = 6, noise = 0, blunder = 0, think = 6 },
    { name = "Hardest", depth = 9, noise = 0, blunder = 0, think = 8 },
}
Core.DEFAULT_LEVEL = 2

return Core
