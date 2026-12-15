--[[--
Band Sync Tool: the self-playing snake shown while waiting on the website (bswait).

Pure Lua, no KOReader parts, so it can be tested on its own. A small field, a snake that heads
for the food, turns away from walls and itself, grows when it eats (up to MAX_LENGTH), and starts
again if it ever traps itself.

new(cols, rows, seed) -> game
step(game)            -> moves one square (eating and growing as it goes)
cells(game)           -> { {x, y}, ... } the snake, head first (0-based squares)
]]

local S = {}

S.START_LENGTH = 3
S.MAX_LENGTH = 18

local DIRS = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 } }

local function rand(g, n)
    -- a small repeatable random number generator (the same game every time for a given seed)
    g.seed = (g.seed * 1103515245 + 12345) % 2147483648
    return math.floor(g.seed / 65536) % n + 1
end

local function occupied(g, x, y, ignore_tail)
    local last = #g.body - ((ignore_tail and g.grow == 0) and 1 or 0)
    for i = 1, last do
        local c = g.body[i]
        if c[1] == x and c[2] == y then return true end
    end
    return false
end

local function place_food(g)
    local free = {}
    for y = 0, g.rows - 1 do
        for x = 0, g.cols - 1 do
            if not occupied(g, x, y) then free[#free + 1] = { x, y } end
        end
    end
    g.food = #free > 0 and free[rand(g, #free)] or nil
end

local function reset(g)
    local y = math.floor(g.rows / 2)
    g.body, g.dir, g.grow = {}, 1, 0
    for i = 0, S.START_LENGTH - 1 do g.body[#g.body + 1] = { S.START_LENGTH - 1 - i, y } end
    place_food(g)
end

function S.new(cols, rows, seed)
    local g = { cols = cols or 16, rows = rows or 6, seed = seed or 1, eaten = 0, resets = 0 }
    reset(g)
    return g
end

--- Squares the snake can still reach from (x, y) without crossing itself (a quick flood fill),
-- so it doesn't turn into a dead end when there's a way out.
local function room(g, x, y, limit)
    local seen, queue, n = { [y * g.cols + x] = true }, { { x, y } }, 0
    while #queue > 0 and n < limit do
        local c = table.remove(queue)
        n = n + 1
        for _i, d in ipairs(DIRS) do
            local nx, ny = c[1] + d[1], c[2] + d[2]
            local k = ny * g.cols + nx
            if nx >= 0 and ny >= 0 and nx < g.cols and ny < g.rows and not seen[k] and not occupied(g, nx, ny, true) then
                seen[k] = true
                queue[#queue + 1] = { nx, ny }
            end
        end
    end
    return n
end

function S.step(g)
    local head = g.body[1]
    local best, best_score
    for i, d in ipairs(DIRS) do
        local back = (i - g.dir) % 4 == 2
        local nx, ny = head[1] + d[1], head[2] + d[2]
        if not back and nx >= 0 and ny >= 0 and nx < g.cols and ny < g.rows and not occupied(g, nx, ny, true) then
            local score = 0
            if g.food then score = -(math.abs(nx - g.food[1]) + math.abs(ny - g.food[2])) end
            -- a dead end is worse than any distance to the food
            if room(g, nx, ny, #g.body + 2) < #g.body + 1 then score = score - 1000 end
            if i == g.dir then score = score + 0.5 end          -- a little preference for straight on
            score = score + rand(g, 100) / 1000                 -- and a little wander
            if not best_score or score > best_score then best, best_score = i, score end
        end
    end
    if not best then
        g.resets = g.resets + 1
        reset(g)
        return
    end
    g.dir = best
    local nx, ny = head[1] + DIRS[best][1], head[2] + DIRS[best][2]
    table.insert(g.body, 1, { nx, ny })
    g.hungry = (g.hungry or 0) + 1
    if g.hungry > 40 then g.hungry = 0 place_food(g) end   -- food it won't risk reaching moves on
    if g.food and nx == g.food[1] and ny == g.food[2] then
        g.eaten = g.eaten + 1
        g.hungry = 0
        if #g.body < S.MAX_LENGTH then g.grow = g.grow + 1 end
        place_food(g)
    end
    if g.grow > 0 then g.grow = g.grow - 1 else table.remove(g.body) end
end

function S.cells(g)
    return g.body
end

return S
