--[[--
Snake's rules (Band 80s Games) (pure Lua, no KOReader modules, so they can be tested on their own).

A game state (saved as it is in the plugin's settings):
    { n = field size (squares a side), snake = { {x, y}, ... } head first (1..n),
      dir = "up" | "down" | "left" | "right", queue = { dir, ... } (turns waiting, at most 2),
      food = {x, y} or nil, score = number, over = bool, won = bool }
]]

local Core = {}

Core.SIZE = 15
Core.DIRS = {
    up = { 0, -1 }, down = { 0, 1 }, left = { -1, 0 }, right = { 1, 0 },
}
local OPPOSITE = { up = "down", down = "up", left = "right", right = "left" }

local function occupied(s, x, y)
    for _i, p in ipairs(s.snake) do
        if p[1] == x and p[2] == y then return true end
    end
    return false
end

--- Put the food on a random empty square (nil when the snake fills the field).
function Core.placeFood(s, rand)
    rand = rand or math.random
    local free = {}
    for y = 1, s.n do
        for x = 1, s.n do
            if not occupied(s, x, y) then free[#free + 1] = { x, y } end
        end
    end
    s.food = #free > 0 and free[rand(#free)] or nil
    return s.food
end

--- A new game: a snake of 3 in the middle, heading right.
function Core.new(n, rand)
    n = n or Core.SIZE
    local c = math.ceil(n / 2)
    local s = { n = n, snake = { { c, c }, { c - 1, c }, { c - 2, c } }, dir = "right", queue = {},
        score = 0, over = false, won = false }
    Core.placeFood(s, rand)
    return s
end

--- The way the snake will be heading after the turns already waiting.
local function lastDir(s)
    return s.queue[#s.queue] or s.dir
end

--- Ask for a turn. Turning straight back, or the way it's already going, is ignored.
-- Returns true when the turn was taken.
function Core.turn(s, dir)
    if not Core.DIRS[dir] or s.over then return false end
    local last = lastDir(s)
    if dir == last or dir == OPPOSITE[last] then return false end
    if #s.queue >= 2 then return false end
    s.queue[#s.queue + 1] = dir
    return true
end

--- Would the snake be able to go `dir` straight away (used to start a paused game in a direction)?
function Core.canGo(s, dir)
    return Core.DIRS[dir] ~= nil and dir ~= OPPOSITE[s.dir]
end

--- One move. wrap = true: going off one side comes back on the other.
-- Returns "move", "eat", "dead" or "won".
function Core.step(s, wrap, rand)
    if s.over then return "dead" end
    if #s.queue > 0 then s.dir = table.remove(s.queue, 1) end
    local d = Core.DIRS[s.dir]
    local head = s.snake[1]
    local x, y = head[1] + d[1], head[2] + d[2]
    if wrap then
        x = (x - 1) % s.n + 1
        y = (y - 1) % s.n + 1
    elseif x < 1 or x > s.n or y < 1 or y > s.n then
        s.over = true
        return "dead"
    end
    local eats = s.food and s.food[1] == x and s.food[2] == y
    -- The tail moves away this turn (unless the snake grows), so its square is free to enter.
    for i, p in ipairs(s.snake) do
        if p[1] == x and p[2] == y and not (i == #s.snake and not eats) then
            s.over = true
            return "dead"
        end
    end
    table.insert(s.snake, 1, { x, y })
    if eats then
        s.score = s.score + 1
        if not Core.placeFood(s, rand) then
            s.over, s.won = true, true
            return "won"
        end
        return "eat"
    end
    s.snake[#s.snake] = nil
    return "move"
end

--- Is a saved state usable?
function Core.valid(s)
    if type(s) ~= "table" or type(s.n) ~= "number" or s.n < 5 or s.n > 40 then return false end
    if type(s.snake) ~= "table" or #s.snake < 1 or not Core.DIRS[s.dir] then return false end
    for _i, p in ipairs(s.snake) do
        if type(p) ~= "table" or type(p[1]) ~= "number" or type(p[2]) ~= "number"
                or p[1] < 1 or p[1] > s.n or p[2] < 1 or p[2] > s.n then
            return false
        end
    end
    if s.food ~= nil and (type(s.food) ~= "table" or type(s.food[1]) ~= "number" or type(s.food[2]) ~= "number") then
        return false
    end
    if type(s.queue) ~= "table" then s.queue = {} end
    if type(s.score) ~= "number" then s.score = #s.snake - 3 end
    return true
end

return Core
