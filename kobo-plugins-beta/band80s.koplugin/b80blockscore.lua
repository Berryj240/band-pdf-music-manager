--[[--
Blocks' rules (Band 80s Games: a falling-block game; pure Lua, no KOReader modules, so they can be
tested on their own).

A well 10 squares wide and 20 deep. Pieces of four squares (the seven shapes) fall one row a move;
a full row clears. A piece that can't fall gets one more move to slide before it settles (handy on
e-ink, where a press lands a moment later than on a screen that updates instantly).

A game state (saved as it is in the plugin's settings):
    { w, h, grid = { [row] = { [col] = 0 | shape 1..7 } } (row 1 at the top),
      piece = { k = shape, r = turn 0..3, x, y } (top-left of its box), next = shape,
      bag = { shapes still to come }, landed = bool, score, lines, level, start_level,
      over = bool, cleared = n (rows cleared by the last settle, for the screen) }
]]

local Core = {}

Core.W = 10
Core.H = 20
Core.POINTS = { 100, 300, 500, 800 }   -- 1..4 rows at once, times the level
Core.LINES_PER_LEVEL = 10

-- Each shape in its first position, as {x, y} squares in a box of `n` (I: 4, O: 2, the rest: 3).
-- 1 I, 2 O, 3 T, 4 S, 5 Z, 6 J, 7 L
local SHAPES = {
    { n = 4, cells = { { 0, 1 }, { 1, 1 }, { 2, 1 }, { 3, 1 } } },
    { n = 2, cells = { { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } } },
    { n = 3, cells = { { 1, 0 }, { 0, 1 }, { 1, 1 }, { 2, 1 } } },
    { n = 3, cells = { { 1, 0 }, { 2, 0 }, { 0, 1 }, { 1, 1 } } },
    { n = 3, cells = { { 0, 0 }, { 1, 0 }, { 1, 1 }, { 2, 1 } } },
    { n = 3, cells = { { 0, 0 }, { 0, 1 }, { 1, 1 }, { 2, 1 } } },
    { n = 3, cells = { { 2, 0 }, { 0, 1 }, { 1, 1 }, { 2, 1 } } },
}
Core.SHAPES = SHAPES

--- The squares of shape k turned r quarter-turns clockwise, relative to its box.
function Core.cells(k, r)
    local sh = SHAPES[k]
    local out = {}
    for i, c in ipairs(sh.cells) do
        local x, y = c[1], c[2]
        for _t = 1, (r or 0) % 4 do
            x, y = sh.n - 1 - y, x
        end
        out[i] = { x, y }
    end
    return out
end

--- Seconds between moves at a level (the speed setting scales it).
function Core.interval(level)
    return math.max(0.12, 0.8 - 0.07 * (level - 1))
end

local function emptyGrid(w, h)
    local g = {}
    for r = 1, h do
        local row = {}
        for c = 1, w do row[c] = 0 end
        g[r] = row
    end
    return g
end

-- The next shape from a shuffled bag of all seven (so a shape never stays away for long).
local function draw(s, rand)
    if #s.bag == 0 then
        local b = { 1, 2, 3, 4, 5, 6, 7 }
        for i = #b, 2, -1 do
            local j = math.floor(rand() * i) + 1
            b[i], b[j] = b[j], b[i]
        end
        s.bag = b
    end
    return table.remove(s.bag, 1)
end

--- Can shape k, turned r, sit with its box's top-left at (x, y)? (Above the top is allowed.)
function Core.fits(s, k, r, x, y)
    for _i, c in ipairs(Core.cells(k, r)) do
        local cx, cy = x + c[1], y + c[2]
        if cx < 1 or cx > s.w or cy > s.h then return false end
        if cy >= 1 and s.grid[cy][cx] ~= 0 then return false end
    end
    return true
end

-- Bring the next piece in at the top; no room = game over.
local function spawn(s, rand)
    local k = s.next or draw(s, rand)
    s.next = draw(s, rand)
    local n = SHAPES[k].n
    local p = { k = k, r = 0, x = math.floor((s.w - n) / 2) + 1, y = (k == 1) and 0 or 1 }
    s.piece, s.landed = p, false
    if not Core.fits(s, p.k, p.r, p.x, p.y) then
        s.over = true
        return false
    end
    return true
end

function Core.new(start_level, rand)
    rand = rand or math.random
    local lvl = math.max(1, math.floor(tonumber(start_level) or 1))
    local s = { w = Core.W, h = Core.H, grid = emptyGrid(Core.W, Core.H), bag = {}, score = 0, lines = 0,
        level = lvl, start_level = lvl, over = false, cleared = 0 }
    spawn(s, rand)
    return s
end

-- Settle the piece into the grid, clear full rows, score, bring the next one.
local function settle(s, rand)
    local p = s.piece
    for _i, c in ipairs(Core.cells(p.k, p.r)) do
        local cx, cy = p.x + c[1], p.y + c[2]
        if cy < 1 then
            -- settled sticking out of the top
            s.over = true
        else
            s.grid[cy][cx] = p.k
        end
    end
    s.piece = nil
    local kept, n = {}, 0
    for r = 1, s.h do
        local full = true
        for c = 1, s.w do
            if s.grid[r][c] == 0 then full = false break end
        end
        if full then n = n + 1 else kept[#kept + 1] = s.grid[r] end
    end
    if n > 0 then
        local g = {}
        for _r = 1, n do
            local row = {}
            for c = 1, s.w do row[c] = 0 end
            g[#g + 1] = row
        end
        for _i, row in ipairs(kept) do g[#g + 1] = row end
        s.grid = g
        s.lines = s.lines + n
        s.score = s.score + (Core.POINTS[n] or 800) * s.level
        s.level = math.max(s.start_level, s.start_level + math.floor(s.lines / Core.LINES_PER_LEVEL))
    end
    s.cleared = n
    if s.over then return end
    spawn(s, rand)
end

--- Move sideways ("left" / "right"). Returns true when it moved.
function Core.shift(s, dir)
    local p = s.piece
    if s.over or not p then return false end
    local dx = dir == "left" and -1 or 1
    if Core.fits(s, p.k, p.r, p.x + dx, p.y) then
        p.x = p.x + dx
        return true
    end
    return false
end

--- Turn (1 = clockwise, -1 = anticlockwise), nudging off a wall or the stack if it must.
function Core.turn(s, dir)
    local p = s.piece
    if s.over or not p or p.k == 2 then return false end
    local r = (p.r + (dir or 1)) % 4
    for _i, d in ipairs({ { 0, 0 }, { -1, 0 }, { 1, 0 }, { -2, 0 }, { 2, 0 }, { 0, -1 } }) do
        if Core.fits(s, p.k, r, p.x + d[1], p.y + d[2]) then
            p.r, p.x, p.y = r, p.x + d[1], p.y + d[2]
            return true
        end
    end
    return false
end

--- Down one row now (1 point). Returns "move", "settled" or false.
function Core.softDrop(s, rand)
    rand = rand or math.random
    local p = s.piece
    if s.over or not p then return false end
    if Core.fits(s, p.k, p.r, p.x, p.y + 1) then
        p.y = p.y + 1
        s.landed = false
        s.score = s.score + 1
        return "move"
    end
    settle(s, rand)
    return "settled"
end

--- Where the piece would land (its box's y).
function Core.dropY(s)
    local p = s.piece
    if not p then return nil end
    local y = p.y
    while Core.fits(s, p.k, p.r, p.x, y + 1) do y = y + 1 end
    return y
end

--- All the way down at once (2 points a row) and settle.
function Core.hardDrop(s, rand)
    rand = rand or math.random
    local p = s.piece
    if s.over or not p then return false end
    local y = Core.dropY(s)
    s.score = s.score + 2 * (y - p.y)
    p.y = y
    settle(s, rand)
    return "settled"
end

--- One move of the clock. Returns "move", "settled" or "over".
function Core.step(s, rand)
    rand = rand or math.random
    if s.over then return "over" end
    if not s.piece then spawn(s, rand) return s.over and "over" or "move" end
    local p = s.piece
    if Core.fits(s, p.k, p.r, p.x, p.y + 1) then
        p.y = p.y + 1
        s.landed = false
        s.cleared = 0
        return "move"
    end
    if not s.landed then
        -- one more move to slide it before it settles
        s.landed = true
        return "move"
    end
    settle(s, rand)
    return s.over and "over" or "settled"
end

--- Is a saved state usable?
function Core.valid(s)
    if type(s) ~= "table" or s.w ~= Core.W or s.h ~= Core.H or type(s.grid) ~= "table" then return false end
    for r = 1, s.h do
        if type(s.grid[r]) ~= "table" then return false end
        for c = 1, s.w do
            local v = s.grid[r][c]
            if type(v) ~= "number" or v < 0 or v > 7 then return false end
        end
    end
    for _i, k in ipairs({ "score", "lines", "level", "start_level" }) do
        if type(s[k]) ~= "number" then return false end
    end
    if s.piece ~= nil then
        local p = s.piece
        if type(p) ~= "table" or not SHAPES[p.k] or type(p.r) ~= "number" or type(p.x) ~= "number"
                or type(p.y) ~= "number" then
            return false
        end
    end
    if type(s.next) ~= "number" or not SHAPES[s.next] then return false end
    if type(s.bag) ~= "table" then s.bag = {} end
    s.cleared = 0
    return true
end

return Core
