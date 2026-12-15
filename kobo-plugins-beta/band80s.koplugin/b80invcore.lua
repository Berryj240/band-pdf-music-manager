--[[--
Sky Raiders' rules (Band 80s Games; pure Lua, no KOReader modules, so they can be tested on
their own). Everything is on a grid of squares, so the e-ink screen only has to show a few
changes each move.

    row 1          the mystery ship's lane
    rows 3..       the invaders: 5 rows of 8, marching sideways together and stepping down a
                   row at each edge (faster as fewer are left)
    row SHIELD     four shields of two squares, each square taking 3 hits
    row H          the cannon

A game state (saved as it is in the plugin's settings):
    { w, h, aliens = { {x, y, kind}, ... } (kind 1 = top row, 30 points; 2 = 20; 3 = 10),
      dir = 1 | -1, march = ticks until the invaders next move, frame = 0 | 1 (legs),
      cannon = x, shot = {x, y} | nil, bombs = { {x, y}, ... },
      shields = { ["x,y"] = hits left }, ufo = {x, dir} | nil, boom = { {x, y, ticks} },
      score, lives, wave, respawn = ticks the cannon is down, over = bool, invaded = bool,
      ticks = n }
]]

local Core = {}

Core.W = 15
Core.H = 15
Core.ROWS = 5
Core.COLS = 8
Core.SHIELD = 12
Core.LIVES = 3
Core.MAX_BOMBS = 3
Core.POINTS = { 30, 20, 10 }
Core.UFO_POINTS = { 50, 100, 150, 300 }
local SHIELD_X = { 2, 3, 6, 7, 9, 10, 13, 14 }
local RESPAWN = 6

local function key(x, y) return x .. "," .. y end

local function newShields()
    local out = {}
    for _i, x in ipairs(SHIELD_X) do out[key(x, Core.SHIELD)] = 3 end
    return out
end

--- A fresh wave of invaders (wave 1 starts at row 3; later waves start a little lower).
local function newAliens(wave)
    local top = 3 + math.min(wave - 1, 3)
    local out = {}
    for r = 1, Core.ROWS do
        local kind = (r == 1) and 1 or (r <= 3 and 2 or 3)
        for c = 1, Core.COLS do
            out[#out + 1] = { c, top + r - 1, kind }
        end
    end
    return out
end

--- Ticks between the invaders' steps: slow with all 40, every tick for the last few.
function Core.marchEvery(s)
    local n = #s.aliens
    local every = math.ceil(n / 6) - math.min(s.wave - 1, 2)
    return math.max(1, every)
end

function Core.new(rand)
    local s = {
        w = Core.W, h = Core.H, dir = 1, frame = 0, cannon = math.ceil(Core.W / 2),
        bombs = {}, boom = {}, shields = newShields(), score = 0, lives = Core.LIVES, wave = 1,
        respawn = 0, over = false, invaded = false, ticks = 0,
    }
    s.aliens = newAliens(1)
    s.march = Core.marchEvery(s)
    return s
end

local function alienAt(s, x, y)
    for i, a in ipairs(s.aliens) do
        if a[1] == x and a[2] == y then return i end
    end
end

local function bombAt(s, x, y)
    for i, b in ipairs(s.bombs) do
        if b[1] == x and b[2] == y then return i end
    end
end

local function explode(s, x, y)
    s.boom[#s.boom + 1] = { x, y, 2 }
end

--- Move the cannon one square ("left" / "right"). Returns true when it moved.
function Core.move(s, dir)
    if s.over or s.respawn > 0 then return false end
    local nx = s.cannon + (dir == "left" and -1 or (dir == "right" and 1 or 0))
    if nx < 1 or nx > s.w or nx == s.cannon then return false end
    s.cannon = nx
    return true
end

--- Fire (one shot on the field at a time). Returns true when a shot went off.
function Core.fire(s)
    if s.over or s.respawn > 0 or s.shot then return false end
    s.shot = { s.cannon, s.h - 1 }
    return true
end

-- The shot is on (x, y): what does it hit there? Returns true when it's used up.
local function shotHits(s, x, y)
    local i = alienAt(s, x, y)
    if i then
        local a = table.remove(s.aliens, i)
        s.score = s.score + (Core.POINTS[a[3]] or 10)
        explode(s, x, y)
        return true
    end
    local k = key(x, y)
    if s.shields[k] then
        s.shields[k] = s.shields[k] - 1
        if s.shields[k] <= 0 then s.shields[k] = nil end
        return true
    end
    local b = bombAt(s, x, y)
    if b then
        table.remove(s.bombs, b)
        explode(s, x, y)
        return true
    end
    if s.ufo and y == 1 and s.ufo[1] == x then
        s.score = s.score + s.ufo_points
        explode(s, x, y)
        s.ufo = nil
        return true
    end
    return false
end

local function moveShot(s)
    if not s.shot then return end
    -- two squares a move, checking both
    for _i = 1, 2 do
        if shotHits(s, s.shot[1], s.shot[2]) then
            s.shot = nil
            return
        end
        s.shot[2] = s.shot[2] - 1
        if s.shot[2] < 1 then
            s.shot = nil
            return
        end
    end
    if shotHits(s, s.shot[1], s.shot[2]) then s.shot = nil end
end

local function loseLife(s)
    s.lives = s.lives - 1
    s.bombs = {}
    s.shot = nil
    explode(s, s.cannon, s.h)
    if s.lives <= 0 then
        s.over = true
        return
    end
    s.respawn = RESPAWN
end

local function moveBombs(s)
    local keep = {}
    for _i, b in ipairs(s.bombs) do
        local x, y = b[1], b[2] + 1
        local k = key(x, y)
        if s.shot and s.shot[1] == x and (s.shot[2] == y or s.shot[2] == b[2]) then
            s.shot = nil
            explode(s, x, y)
        elseif s.shields[k] then
            s.shields[k] = s.shields[k] - 1
            if s.shields[k] <= 0 then s.shields[k] = nil end
        elseif y == s.h and x == s.cannon and s.respawn == 0 then
            loseLife(s)
            return
        elseif y <= s.h then
            keep[#keep + 1] = { x, y }
        end
    end
    s.bombs = keep
end

local function dropBomb(s, rand)
    if #s.bombs >= Core.MAX_BOMBS or #s.aliens == 0 or s.respawn > 0 then return end
    local chance = math.min(0.35, 0.10 + 0.03 * (s.wave - 1))
    if rand() > chance then return end
    -- the lowest invader of a column (more often the column over the cannon)
    local cols = {}
    for _i, a in ipairs(s.aliens) do
        if not cols[a[1]] or a[2] > cols[a[1]] then cols[a[1]] = a[2] end
    end
    local list = {}
    for x, y in pairs(cols) do list[#list + 1] = { x, y } end
    table.sort(list, function(p, q) return p[1] < q[1] end)
    local pick
    if cols[s.cannon] and rand() < 0.4 then
        pick = { s.cannon, cols[s.cannon] }
    else
        pick = list[math.floor(rand() * #list) + 1] or list[1]
    end
    if not bombAt(s, pick[1], pick[2] + 1) then
        s.bombs[#s.bombs + 1] = { pick[1], pick[2] + 1 }
    end
end

local function marchAliens(s)
    s.march = s.march - 1
    if s.march > 0 then return end
    s.march = Core.marchEvery(s)
    s.frame = 1 - s.frame
    local edge = false
    for _i, a in ipairs(s.aliens) do
        local nx = a[1] + s.dir
        if nx < 1 or nx > s.w then edge = true break end
    end
    if edge then
        s.dir = -s.dir
        for _i, a in ipairs(s.aliens) do a[2] = a[2] + 1 end
    else
        for _i, a in ipairs(s.aliens) do a[1] = a[1] + s.dir end
    end
    for _i, a in ipairs(s.aliens) do
        -- invaders crush the shields they walk into
        s.shields[key(a[1], a[2])] = nil
        -- a shot already there hits it
        if s.shot and s.shot[1] == a[1] and s.shot[2] == a[2] then
            shotHits(s, a[1], a[2])
            s.shot = nil
            break
        end
    end
    for _i, a in ipairs(s.aliens) do
        if a[2] >= s.h then
            s.over, s.invaded = true, true
            explode(s, s.cannon, s.h)
            return
        end
    end
end

local function moveUfo(s, rand)
    if s.ufo then
        s.ufo[1] = s.ufo[1] + s.ufo[2]
        if s.ufo[1] < 1 or s.ufo[1] > s.w then s.ufo = nil end
    elseif #s.aliens >= 8 and s.ticks > 30 and rand() < 0.012 then
        local dir = rand() < 0.5 and 1 or -1
        s.ufo = { dir == 1 and 1 or s.w, dir }
        s.ufo_points = Core.UFO_POINTS[math.floor(rand() * #Core.UFO_POINTS) + 1] or 100
    end
end

--- One move. Returns "move", "score" (score, lives or wave changed), or "over".
function Core.step(s, rand)
    rand = rand or math.random
    if s.over then return "over" end
    s.ticks = s.ticks + 1
    local before = s.score * 1000 + s.lives * 100 + s.wave
    -- explosions fade
    local keep = {}
    for _i, b in ipairs(s.boom) do
        b[3] = b[3] - 1
        if b[3] > 0 then keep[#keep + 1] = b end
    end
    s.boom = keep
    if s.respawn > 0 then
        s.respawn = s.respawn - 1
        if s.respawn == 0 then s.cannon = math.ceil(s.w / 2) end
    end
    moveShot(s)
    moveBombs(s)
    if s.over then return "over" end
    marchAliens(s)
    if s.over then return "over" end
    moveUfo(s, rand)
    dropBomb(s, rand)
    if #s.aliens == 0 then
        s.wave = s.wave + 1
        s.aliens = newAliens(s.wave)
        s.shields = newShields()
        s.bombs, s.shot, s.dir = {}, nil, 1
        s.march = Core.marchEvery(s) + 4
    end
    if s.score * 1000 + s.lives * 100 + s.wave ~= before then return "score" end
    return "move"
end

--- Is a saved state usable?
function Core.valid(s)
    if type(s) ~= "table" or s.w ~= Core.W or s.h ~= Core.H then return false end
    if type(s.aliens) ~= "table" or type(s.shields) ~= "table" or type(s.bombs) ~= "table" then return false end
    for _i, a in ipairs(s.aliens) do
        if type(a) ~= "table" or type(a[1]) ~= "number" or type(a[2]) ~= "number" or type(a[3]) ~= "number" then
            return false
        end
    end
    if type(s.cannon) ~= "number" or s.cannon < 1 or s.cannon > s.w then return false end
    for _i, k in ipairs({ "score", "lives", "wave", "respawn", "march", "ticks", "dir", "frame" }) do
        if type(s[k]) ~= "number" then return false end
    end
    if type(s.boom) ~= "table" then s.boom = {} end
    return true
end

return Core
