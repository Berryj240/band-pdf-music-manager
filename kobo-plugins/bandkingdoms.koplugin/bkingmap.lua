--[[--
Band Kingdoms: the hex map. Pure Lua (no KOReader code), so it runs the same on every device
and can be tested on its own.

Hexes are pointy-topped, in rows; odd rows sit half a hex to the right. Columns and rows
count from 0; a tile's index is row * W + col + 1.

The map is made from a seed with our own random numbers (Park–Miller), never math.random,
so the same seed gives the same map on every Kobo and every KOReader version. The map is
never saved: the seed is.
]]

local Rules = require("bkingrules")

local M = {}

local W, H = Rules.MAP_W, Rules.MAP_H
M.W, M.H = W, H

---------------------------------------------------------------------------
-- Random numbers
---------------------------------------------------------------------------

local Rand = {}
Rand.__index = Rand

--- seed: any whole number; the same seed always gives the same numbers.
function M.rand(seed)
    local s = math.floor(math.abs(tonumber(seed) or 1)) % 2147483646 + 1
    return setmetatable({ s = s }, Rand)
end

--- A number from 0 (included) to 1 (not included).
function Rand:next()
    -- 16807 * 2147483646 < 2^53, so this is exact in a double.
    self.s = (self.s * 16807) % 2147483647
    return (self.s - 1) / 2147483646
end

--- A whole number from a to b.
function Rand:int(a, b)
    return a + math.floor(self:next() * (b - a + 1))
end

---------------------------------------------------------------------------
-- Hex helpers
---------------------------------------------------------------------------

function M.index(c, r) return r * W + c + 1 end
function M.colrow(i) return (i - 1) % W, math.floor((i - 1) / W) end
function M.inside(c, r) return c >= 0 and c < W and r >= 0 and r < H end

local ODD = { { 0, -1 }, { 1, -1 }, { -1, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } }
local EVEN = { { -1, -1 }, { 0, -1 }, { -1, 0 }, { 1, 0 }, { -1, 1 }, { 0, 1 } }

local neighbour_cache = {}

--- The indexes of the (up to six) tiles next to tile i.
function M.neighbours(i)
    local n = neighbour_cache[i]
    if n then return n end
    n = {}
    local c, r = M.colrow(i)
    for _k, d in ipairs(r % 2 == 1 and ODD or EVEN) do
        local nc, nr = c + d[1], r + d[2]
        if M.inside(nc, nr) then table.insert(n, M.index(nc, nr)) end
    end
    neighbour_cache[i] = n
    return n
end

local function cube(i)
    local c, r = M.colrow(i)
    local x = c - (r - r % 2) / 2
    return x, r, -x - r
end

--- Steps between two tiles.
function M.distance(a, b)
    local ax, ay, az = cube(a)
    local bx, by, bz = cube(b)
    return math.max(math.abs(ax - bx), math.abs(ay - by), math.abs(az - bz))
end

--- Every tile within `radius` steps of tile i (i itself first).
function M.around(i, radius)
    local out, seen, frontier = { i }, { [i] = true }, { i }
    for _step = 1, radius do
        local nextf = {}
        for _k, t in ipairs(frontier) do
            for _j, n in ipairs(M.neighbours(t)) do
                if not seen[n] then
                    seen[n] = true
                    table.insert(out, n)
                    table.insert(nextf, n)
                end
            end
        end
        frontier = nextf
    end
    return out
end

---------------------------------------------------------------------------
-- Making a map
---------------------------------------------------------------------------

local function noise(rand, smooth)
    local v = {}
    for i = 1, W * H do v[i] = rand:next() end
    for _pass = 1, smooth do
        local nv = {}
        for i = 1, W * H do
            local sum, n = v[i] * 2, 2
            for _k, j in ipairs(M.neighbours(i)) do
                sum, n = sum + v[j], n + 1
            end
            nv[i] = sum / n
        end
        v = nv
    end
    return v
end

--- The value below which `share` of the given values lie.
local function cut(values, list, share)
    local sorted = {}
    for _k, i in ipairs(list) do table.insert(sorted, values[i]) end
    table.sort(sorted)
    if #sorted == 0 then return 0 end
    return sorted[math.max(1, math.min(#sorted, math.floor(#sorted * share) + 1))]
end

--- Land tiles grouped into landmasses: { [tile] = landmass number }, sizes.
function M.landmasses(terrain)
    local mass, sizes = {}, {}
    local n = 0
    for i = 1, W * H do
        if terrain:sub(i, i) ~= "w" and not mass[i] then
            n = n + 1
            local stack, count = { i }, 0
            mass[i] = n
            while #stack > 0 do
                local t = table.remove(stack)
                count = count + 1
                for _k, j in ipairs(M.neighbours(t)) do
                    if not mass[j] and terrain:sub(j, j) ~= "w" then
                        mass[j] = n
                        table.insert(stack, j)
                    end
                end
            end
            sizes[n] = count
        end
    end
    return mass, sizes
end

local function make_once(seed)
    local rand = M.rand(seed)
    local height = noise(rand, 3)
    -- Two to four continents: a bump of land around each centre, the map's edges sea.
    local centres = {}
    local count = rand:int(2, 4)
    for k = 1, count do
        local band = W / count
        local c = math.floor((k - 1) * band + band * (0.3 + 0.4 * rand:next()))
        local r = rand:int(4, H - 5)
        table.insert(centres, M.index(math.max(2, math.min(W - 3, c)), r))
    end
    for i = 1, W * H do
        local near = 99
        for _k, ci in ipairs(centres) do near = math.min(near, M.distance(i, ci)) end
        local c, r = M.colrow(i)
        local edge = math.min(c, W - 1 - c, r, H - 1 - r)
        height[i] = height[i] + math.max(0, 0.6 - near * 0.09) - (edge == 0 and 1 or edge == 1 and 0.25 or 0)
    end
    local all = {}
    for i = 1, W * H do all[i] = i end
    local sea_level = cut(height, all, 0.56) -- about 44% land
    local land = {}
    for i = 1, W * H do
        if height[i] >= sea_level then table.insert(land, i) end
    end
    local wet = noise(rand, 2)
    local mountain = cut(height, land, 0.90)
    local hill = cut(height, land, 0.75)
    local forest = cut(wet, land, 0.70)
    local grass = cut(wet, land, 0.35)
    local t = {}
    for i = 1, W * H do
        if height[i] < sea_level then t[i] = "w"
        elseif height[i] >= mountain then t[i] = "m"
        elseif height[i] >= hill then t[i] = "h"
        elseif wet[i] >= forest then t[i] = "f"
        elseif wet[i] >= grass then t[i] = "g"
        else t[i] = "p" end
    end
    return table.concat(t)
end

--- How good tile i is to start a city on (0 = can't).
function M.siteValue(terrain, i)
    local here = terrain:sub(i, i)
    if here == "w" or here == "m" then return 0 end
    local score = 0
    for _k, j in ipairs(M.around(i, 2)) do
        local tr = Rules.TERRAIN[terrain:sub(j, j)]
        score = score + tr.food * 3 + tr.prod * 2 + tr.sci
    end
    local c, r = M.colrow(i)
    if math.min(c, W - 1 - c, r, H - 1 - r) < 2 then score = score - 20 end
    return score
end

local cache = {}

--- The map for a seed: a string of W * H terrain letters (see bkingrules). A seed that makes a
--- poor map (too little land in one piece) moves on to the next seed, the same way everywhere,
--- so the seed stored in a game is always the one that made its map.
function M.make(seed)
    if cache[seed] then return cache[seed], seed end
    local tries, s = 0, seed
    while true do
        local terrain = make_once(s)
        local _mass, sizes = M.landmasses(terrain)
        local biggest = 0
        for _k, n in ipairs(sizes) do biggest = math.max(biggest, n) end
        tries = tries + 1
        if (biggest >= 45 and #sizes >= 2) or tries >= 20 then
            cache[s] = terrain
            return terrain, s
        end
        s = s % 2147483646 + 1
    end
end

--- Starting tiles for `players` sides: the best site on the biggest landmass for the first,
--- the others as far from earlier ones as possible (good sites only).
function M.starts(terrain, players)
    local mass, sizes = M.landmasses(terrain)
    local biggest, best_n = 0, 1
    for n, size in ipairs(sizes) do
        if size > biggest then biggest, best_n = size, n end
    end
    local starts = {}
    local sites = {}
    for i = 1, W * H do
        local v = M.siteValue(terrain, i)
        if v > 0 and sizes[mass[i] or 0] and sizes[mass[i]] >= 12 then table.insert(sites, { i = i, v = v }) end
    end
    table.sort(sites, function(a, b) return a.v > b.v or (a.v == b.v and a.i < b.i) end)
    for _k, s in ipairs(sites) do
        if mass[s.i] == best_n then
            starts[1] = s.i
            break
        end
    end
    starts[1] = starts[1] or (sites[1] and sites[1].i) or 1
    -- The others: far from earlier starts, and sharing out the land, so each side has
    -- room to grow (a landmass already holding a side counts as smaller).
    local good = math.max(1, math.floor(#sites * 0.5))
    for p = 2, players do
        local pick, best = nil, nil
        for k = 1, good do
            local s = sites[k]
            local near = 99
            local share = 0
            for _q, st in ipairs(starts) do
                near = math.min(near, M.distance(s.i, st))
                if mass[st] == mass[s.i] then share = share + 1 end
            end
            local room = sizes[mass[s.i]] / (share + 1)
            local score = math.min(near, 12) + math.min(room, 80) / 10 + s.v / 100
            if near >= 6 and (not best or score > best) then pick, best = s.i, score end
        end
        if not pick then
            -- nothing 6 away: the farthest site
            local far = -1
            for k = 1, good do
                local near = 99
                for _q, st in ipairs(starts) do near = math.min(near, M.distance(sites[k].i, st)) end
                if near > far then pick, far = sites[k].i, near end
            end
        end
        starts[p] = pick or starts[1]
    end
    return starts
end

return M
