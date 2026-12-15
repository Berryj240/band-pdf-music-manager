--[[--
Band Kingdoms: the game state and every rule. No drawing, no saving, no KOReader widgets,
so it can be tested on its own under LuaJIT.

A game (a plain table, saved as it is):
    {
      v = 1, seed = n (the map comes from it), turn = n, max_turns = n, next_id = n, names = n,
      rs = n (combat's random numbers carry on from here), diff = "easy" | "normal" | "hard" | "vhard",
      players = { { name, human = bool, techs = { [id] = true }, research = id | nil,
                    science = n, seen = { [tile] = true }, met = { [player] = true }, out = bool,
                    style = "builder" | "warlike" | "scholar" (computer sides) } },
      cities  = { { id, owner, i, name, size, food, prod, build = "u:warriors" | "b:library" | nil,
                    has = { [building] = true } } },
      units   = { { id, owner, type, i, mp (half-moves left), vet, fort, done, on = boat id,
                    work = { kind, left } } },
      roads = { [tile] = true }, imps = { [tile] = "farm" | "mine" },
      current = n (whose go it is: always a person's side),
      over = nil | { reason = "won" | "lost" | "turns", winner = side, told = { [side] = true } },
      news = { [side] = { line, ... } } (what happened, for that person's next report),
    }
Tiles are numbered as in bkingmap. Sides are numbered from 1 (up to 3): side 1 is always a
person; sides 2 and 3 are each a person or the computer (bkingai moves those). Side 1 is drawn
as discs, side 2 as squares, side 3 as diamonds, so nothing relies on colour. Sides take
their go in order; after the last one, every city grows and builds (Core.endTurn).
]]

local Map = require("bkingmap")
local Rules = require("bkingrules")
local _ = require("gettext")
local T = function(s, ...)
    local args = { ... }
    return (s:gsub("%%(%d)", function(n) return tostring(args[tonumber(n)]) end))
end

local Core = {}

---------------------------------------------------------------------------
-- A new game
---------------------------------------------------------------------------

-- name = the side's kingdom (John, 13 Nov: Catterick is the player's; Tidworth and Winchester the
-- others), used whenever a side isn't a person with a name of their own
Core.SIDES = {
    { name = _("Catterick"), shape = "disc", shapes = _("discs") },
    { name = _("Tidworth"), shape = "square", shapes = _("squares") },
    { name = _("Winchester"), shape = "diamond", shapes = _("diamonds") },
}
Core.STYLES = { "builder", "warlike", "scholar" }
Core.DIFFICULTY = {
    -- bonus = extra production and science for the computer, %; war = turn its attacks can start
    easy = { name = _("Easy"), bonus = -25, war = 45 },
    normal = { name = _("Normal"), bonus = 0, war = 30 },
    hard = { name = _("Hard"), bonus = 25, war = 20 },
    vhard = { name = _("Very hard"), bonus = 50, war = 14 },
}
Core.DIFFICULTY_ORDER = { "easy", "normal", "hard", "vhard" }

--- opts: { seed = n, sides = { { kind = "person" | "computer", name = "Sam" }, ... } (up to 3;
--- the first is always a person), difficulty = "normal", max_turns = n }.
--- Instead of sides, rivals = 0..2 gives one person against that many computers.
function Core.new(opts)
    opts = opts or {}
    local terrain, seed = Map.make(opts.seed or 1)
    local s = {
        v = 1, seed = seed, turn = 1, max_turns = opts.max_turns or Rules.MAX_TURNS,
        next_id = 1, names = 0, players = {}, cities = {}, units = {}, roads = {}, imps = {},
        rs = (seed * 7 + 13) % 2147483646 + 1, diff = Core.DIFFICULTY[opts.difficulty or ""] and opts.difficulty or "normal",
        news = {}, current = 1,
    }
    local sides = opts.sides
    if type(sides) ~= "table" or #sides == 0 then
        sides = { { kind = "person" } }
        for _k = 1, math.max(0, math.min(2, opts.rivals or 2)) do table.insert(sides, { kind = "computer" }) end
    end
    local list = {}
    for k, side in ipairs(sides) do
        if #list < 3 and (side.kind == "person" or side.kind == "computer") then
            table.insert(list, { human = side.kind == "person" or k == 1, name = side.name })
        end
    end
    local people = 0
    for _k, side in ipairs(list) do
        if side.human then people = people + 1 end
    end
    local count = #list
    local starts = Map.starts(terrain, count)
    for p = 1, count do
        local side = list[p]
        local name
        if side.human then
            name = (type(side.name) == "string" and side.name:match("%S")) and side.name:gsub("^%s+", ""):gsub("%s+$", "")
                or Core.SIDES[p].name
        else
            name = Core.SIDES[p].name
        end
        table.insert(s.players, { name = name, human = side.human,
            techs = {}, science = 0, seen = {}, met = {},
            style = (not side.human) and Core.STYLES[(seed + p) % #Core.STYLES + 1] or nil })
        Core.addUnit(s, p, "settlers", starts[p])
        -- The warriors start next to the settlers, on land.
        local beside = starts[p]
        for _k, n in ipairs(Map.neighbours(starts[p])) do
            if Core.tile(s, n) ~= "w" and Core.tile(s, n) ~= "m" then beside = n break end
        end
        Core.addUnit(s, p, "warriors", beside)
    end
    return s
end

function Core.terrain(s)
    return (Map.make(s.seed))
end

function Core.tile(s, i)
    return Core.terrain(s):sub(i, i)
end

--- A number from 0 to 1, from the game's own random numbers (saved with the game, so a
--- game replays the same on any Kobo; online play will need that).
function Core.random(s)
    s.rs = s.rs or ((s.seed * 7 + 13) % 2147483646 + 1)
    s.rs = (s.rs * 16807) % 2147483647
    return (s.rs - 1) / 2147483646
end

function Core.sideName(s, owner)
    local p = s.players[owner]
    return p and p.name or "?"
end

--- How many people play, and how many of them are still in the game.
function Core.people(s)
    local all, left = 0, 0
    for _k, p in ipairs(s.players) do
        if p.human then
            all = all + 1
            if not p.out then left = left + 1 end
        end
    end
    return all, left
end

--- "Sam's", "Tidworth's": a side's name, belonging.
function Core.possessive(s, owner)
    local name = Core.sideName(s, owner)
    if name:sub(-1) == "s" then return T(_("%1'"), name) end
    return T(_("%1's"), name)
end

--- "your " to the side reading it, else "Tidworth's " / "Sam's ", for "your Spearmen".
function Core.whose(s, owner, viewer)
    if owner == (viewer or 1) then return _("your ") end
    return Core.possessive(s, owner) .. " "
end

--- Old games (0.1, 0.2) kept their news as one list, for side 1.
function Core.upgrade(s)
    if type(s.news) ~= "table" then s.news = {} end
    if type(s.news[1]) == "string" then s.news = { [1] = s.news } end
    s.current = s.current or 1
    if s.over and s.over.reason and not s.over.told then s.over.told = { [1] = s.over.said and true or nil } end
    if s.over and s.over.reason == "won" and not s.over.winner then s.over.winner = 1 end
    return s
end

--- Words for a news line: a capital at the start of a sentence.
local function Cap(text)
    return (text:gsub("^%l", string.upper))
end
Core.Cap = Cap

--- A line for a person's next report (computer sides don't read news).
function Core.note(s, owner, text)
    local p = s.players[owner]
    if not p or not p.human then return end
    s.news = s.news or {}
    s.news[owner] = s.news[owner] or {}
    table.insert(s.news[owner], text)
end

--- Everything waiting for this person, oldest first; clears it.
function Core.takeNews(s, owner)
    local lines = (s.news and s.news[owner]) or {}
    if s.news then s.news[owner] = nil end
    return lines
end

---------------------------------------------------------------------------
-- Looking things up
---------------------------------------------------------------------------

function Core.unitType(u) return Rules.UNITS[u.type] end
function Core.fullMoves(u) return Rules.UNITS[u.type].moves * 2 end

function Core.unitById(s, id)
    for _k, u in ipairs(s.units) do
        if u.id == id then return u end
    end
end

function Core.unitsAt(s, i, owner)
    local out = {}
    for _k, u in ipairs(s.units) do
        if u.i == i and (not owner or u.owner == owner) then table.insert(out, u) end
    end
    return out
end

function Core.cityAt(s, i)
    for _k, c in ipairs(s.cities) do
        if c.i == i then return c end
    end
end

function Core.cityById(s, id)
    for _k, c in ipairs(s.cities) do
        if c.id == id then return c end
    end
end

function Core.countUnits(s, owner)
    local n = 0
    for _k, u in ipairs(s.units) do
        if u.owner == owner then n = n + 1 end
    end
    return n
end

function Core.passengers(s, boat)
    local out = {}
    for _k, u in ipairs(s.units) do
        if u.on == boat.id then table.insert(out, u) end
    end
    return out
end

--- An own boat on tile i with room for one more.
function Core.boatWithRoom(s, i, owner)
    for _k, u in ipairs(s.units) do
        if u.i == i and u.owner == owner and Rules.UNITS[u.type].sea
            and #Core.passengers(s, u) < Rules.BOAT_SPACE then
            return u
        end
    end
end

--- Someone else's unit or city on tile i.
local function foreign(s, i, owner)
    for _k, u in ipairs(s.units) do
        if u.i == i and u.owner ~= owner then return true end
    end
    local c = Core.cityAt(s, i)
    return c ~= nil and c.owner ~= owner
end

function Core.hasRoad(s, i)
    return s.roads[i] == true or Core.cityAt(s, i) ~= nil
end

function Core.isCoastal(s, i)
    for _k, n in ipairs(Map.neighbours(i)) do
        if Core.tile(s, n) == "w" then return true end
    end
    return false
end

---------------------------------------------------------------------------
-- Seeing
---------------------------------------------------------------------------

function Core.reveal(s, owner, i, radius)
    local seen = s.players[owner].seen
    for _k, t in ipairs(Map.around(i, radius)) do seen[t] = true end
end

local function sight(s, u)
    local t = Core.tile(s, u.i)
    return (t == "h" or t == "m") and 2 or 1
end

--- Tiles the side can see right now: { [tile] = true }.
function Core.visible(s, owner)
    local vis = {}
    for _k, u in ipairs(s.units) do
        if u.owner == owner then
            for _j, t in ipairs(Map.around(u.i, sight(s, u))) do vis[t] = true end
        end
    end
    for _k, c in ipairs(s.cities) do
        if c.owner == owner then
            for _j, t in ipairs(Map.around(c.i, 2)) do vis[t] = true end
        end
    end
    return vis
end

function Core.revealAll(s, owner)
    for _k, u in ipairs(s.units) do
        if u.owner == owner then Core.reveal(s, owner, u.i, sight(s, u)) end
    end
    for _k, c in ipairs(s.cities) do
        if c.owner == owner then Core.reveal(s, owner, c.i, 2) end
    end
end

---------------------------------------------------------------------------
-- Units
---------------------------------------------------------------------------

function Core.addUnit(s, owner, utype, i)
    local u = { id = s.next_id, owner = owner, type = utype, i = i, mp = Rules.UNITS[utype].moves * 2 }
    s.next_id = s.next_id + 1
    table.insert(s.units, u)
    Core.reveal(s, owner, i, sight(s, u))
    return u
end

function Core.removeUnit(s, u)
    for k, x in ipairs(s.units) do
        if x == u then table.remove(s.units, k) break end
    end
    if Rules.UNITS[u.type].sea then
        -- A boat that goes takes its passengers with it.
        for _k, p in ipairs(Core.passengers(s, u)) do Core.removeUnit(s, p) end
    end
end

--- Can this unit be told to do anything this turn?
function Core.canAct(u)
    return u.mp > 0 and not u.done and not u.work and not u.fort and not u.explore and not u.auto and not u.goal
end

--- Tiles the unit can go to now: { [tile] = { cost = n, kind = "move" | "board" | "land" } }.
function Core.reachable(s, u)
    local out = {}
    if u.mp <= 0 then return out end
    local ut = Rules.UNITS[u.type]
    local full = Core.fullMoves(u)
    local at_sea = u.on and Core.tile(s, u.i) == "w"
    if ut.sea then
        -- Boats: over water, and into the side's own cities on the coast.
        local left = { [u.i] = u.mp }
        local queue = { u.i }
        while #queue > 0 do
            local t = table.remove(queue, 1)
            for _k, n in ipairs(Map.neighbours(t)) do
                local c = Core.cityAt(s, n)
                local ok = (Core.tile(s, n) == "w" or (c and c.owner == u.owner)) and not foreign(s, n, u.owner)
                local rem = left[t] - 2
                if ok and (rem >= 0 or left[t] == full) and (left[n] == nil or left[n] < math.max(rem, 0)) then
                    left[n] = math.max(rem, 0)
                    out[n] = { cost = u.mp - left[n], kind = "move" }
                    -- A boat stops in a city (it can carry on next turn).
                    if not c then table.insert(queue, n) end
                end
            end
        end
        out[u.i] = nil
        -- Boats fight boats.
        if ut.attack > 0 then
            for _k, n in ipairs(Map.neighbours(u.i)) do
                if Core.tile(s, n) == "w" and Core.enemyUnitsAt(s, n, u.owner) then
                    out[n] = { cost = u.mp, kind = "attack" }
                end
            end
        end
        return out
    end
    if at_sea then
        -- On a boat at sea: only off onto land next to it.
        for _k, n in ipairs(Map.neighbours(u.i)) do
            local tt = Core.tile(s, n)
            if tt ~= "w" and not foreign(s, n, u.owner) then
                local cost = Rules.TERRAIN[tt].cost
                if cost <= u.mp or u.mp == full then out[n] = { cost = u.mp, kind = "land" } end
            end
        end
        return out
    end
    local left = { [u.i] = u.mp }
    local queue = { u.i }
    while #queue > 0 do
        -- the tile with the most moves left first (a small map: a plain scan is fine)
        local best_k, best_v = 1, -1
        for k, t in ipairs(queue) do
            if left[t] > best_v then best_k, best_v = k, left[t] end
        end
        local t = table.remove(queue, best_k)
        for _k, n in ipairs(Map.neighbours(t)) do
            local tt = Core.tile(s, n)
            if tt == "w" then
                if Core.boatWithRoom(s, n, u.owner) and not out[n] then
                    out[n] = { cost = u.mp, kind = "board" }
                end
            elseif not foreign(s, n, u.owner) then
                local cost = (Core.hasRoad(s, t) and Core.hasRoad(s, n)) and 1 or Rules.TERRAIN[tt].cost
                local have = left[t]
                local rem
                if cost <= have then rem = have - cost
                elseif have == full then rem = 0 -- a unit with all its moves can always go one tile
                end
                if rem and (left[n] == nil or left[n] < rem) then
                    left[n] = rem
                    out[n] = { cost = u.mp - rem, kind = "move" }
                    if rem > 0 then table.insert(queue, n) end
                end
            end
        end
    end
    out[u.i] = nil
    -- Fighting: enemies on land next to the unit; an enemy city with nobody in it is taken
    -- by walking in.
    if ut.attack > 0 then
        for _k, n in ipairs(Map.neighbours(u.i)) do
            if Core.tile(s, n) ~= "w" then
                if Core.enemyUnitsAt(s, n, u.owner) then
                    out[n] = { cost = math.min(u.mp, 2), kind = "attack" }
                else
                    local c = Core.cityAt(s, n)
                    if c and c.owner ~= u.owner then
                        out[n] = { cost = u.mp, kind = "capture" }
                    end
                end
            end
        end
    end
    return out
end

--- Move a unit to a tile from reachable(). Returns true or nil + reason.
function Core.move(s, u, i)
    local r = Core.reachable(s, u)[i]
    if not r then return nil, _("It can't get there this turn.") end
    if r.kind == "attack" then return nil, _("There's an enemy there: attack it instead.") end
    u.fort, u.work, u.done, u.explore, u.auto, u.goal = nil, nil, nil, nil, nil, nil
    if r.kind == "capture" then
        local c = Core.cityAt(s, i)
        u.i, u.mp = i, 0
        Core.takeCity(s, c, u.owner)
        Core.reveal(s, u.owner, u.i, sight(s, u))
        return true, c
    end
    if r.kind == "board" then
        local boat = Core.boatWithRoom(s, i, u.owner)
        u.i, u.on, u.mp = i, boat.id, 0
    elseif r.kind == "land" then
        u.i, u.on, u.mp = i, nil, 0
    else
        u.i = i
        u.mp = u.mp - r.cost
        if Rules.UNITS[u.type].sea then
            for _k, p in ipairs(Core.passengers(s, u)) do p.i = i end
        elseif u.on then
            u.on = nil -- walked off a boat in harbour
        end
    end
    Core.reveal(s, u.owner, u.i, sight(s, u))
    return true
end

--- A land unit in a city boards a boat in harbour there.
function Core.harbourBoat(s, u)
    if Rules.UNITS[u.type].sea or u.on or not Core.cityAt(s, u.i) then return nil end
    return Core.boatWithRoom(s, u.i, u.owner)
end

function Core.board(s, u)
    local boat = Core.harbourBoat(s, u)
    if not boat then return nil, _("There's no boat with room here.") end
    u.on, u.mp, u.fort, u.work, u.explore, u.auto, u.goal = boat.id, 0, nil, nil, nil, nil, nil
    return true
end

function Core.fortify(s, u)
    u.fort, u.work, u.explore, u.auto, u.goal, u.mp = true, nil, nil, nil, nil, 0
end

function Core.skip(s, u)
    u.done = true
end

---------------------------------------------------------------------------
-- Standing orders: Sentry (boats), Explore (land units and boats), Auto work (settlers)
---------------------------------------------------------------------------

--- Does a person want sentries and explorers woken when a rival comes near? (On unless switched off.)
function Core.wakes(s)
    return s.wake ~= false
end

--- A rival unit this side can see right now, within 3 tiles of u (or nil).
function Core.rivalNear(s, u, vis)
    for _k, e in ipairs(s.units) do
        if e.owner ~= u.owner and vis[e.i] and Map.distance(e.i, u.i) <= 3 then return e end
    end
end

function Core.canExplore(s, u)
    local ut = Rules.UNITS[u.type]
    if ut.settler or u.on then return false end
    if ut.sea and #Core.passengers(s, u) > 0 then return false end
    return true
end

--- One go of exploring: head for the nearest tile this side has seen that borders tiles it hasn't.
--- Only seen tiles are used, so nothing about the hidden map is given away.
--- Returns "moved", "blocked" (no way forward this turn) or "done" (nothing left to find).
local function exploreStep(s, u)
    local seen = s.players[u.owner].seen
    local sea = Rules.UNITS[u.type].sea and true or false
    local function passable(i)
        return seen[i] and ((Core.tile(s, i) == "w") == sea)
    end
    local dist, queue, head = {}, {}, 1
    for i = 1, Map.W * Map.H do
        if i ~= u.i and passable(i) then
            for _k, n in ipairs(Map.neighbours(i)) do
                if not seen[n] then
                    dist[i] = 0
                    table.insert(queue, i)
                    break
                end
            end
        end
    end
    if #queue == 0 then return "done" end
    while queue[head] do
        local t = queue[head]
        head = head + 1
        for _k, n in ipairs(Map.neighbours(t)) do
            if dist[n] == nil and passable(n) then
                dist[n] = dist[t] + 1
                table.insert(queue, n)
            end
        end
    end
    local here = dist[u.i] or math.huge
    local best, bd, bc
    for i, info in pairs(Core.reachable(s, u)) do
        if info.kind == "move" and dist[i] and (not bd or dist[i] < bd or (dist[i] == bd and info.cost < bc)) then
            best, bd, bc = i, dist[i], info.cost
        end
    end
    if best and bd < here then
        Core.move(s, u, best)
        return "moved"
    end
    return "blocked"
end

--- Explore with what moves the unit has. `first` = the person has just given the order (no
--- waking, and an answer for them); otherwise it is the start of a go and rivals wake it.
function Core.exploreRun(s, u, first)
    local name = Rules.UNITS[u.type].name
    local function stop(text)
        u.explore, u.xfail = nil, nil
        if text then Core.note(s, u.owner, text) end
    end
    if not first and Core.wakes(s) and Core.rivalNear(s, u, Core.visible(s, u.owner)) then
        stop(T(_("%1 stopped exploring: a rival is near."), name))
        return "woke"
    end
    local moved = false
    for _g = 1, 8 do
        if u.mp <= 0 then break end
        local r = exploreStep(s, u)
        if r == "moved" then
            moved = true
            u.explore, u.xfail = true, nil
            if not first and Core.wakes(s) and Core.rivalNear(s, u, Core.visible(s, u.owner)) then
                stop(T(_("%1 stopped exploring: a rival is near."), name))
                return "woke"
            end
        elseif r == "done" then
            stop(not first and T(_("%1 has explored all it can reach."), name) or nil)
            return moved and "done" or "nothing"
        else
            u.explore = true
            u.xfail = (u.xfail or 0) + 1
            if u.xfail >= 3 then
                stop(T(_("%1 is stuck and has stopped exploring."), name))
                return "stuck"
            end
            break
        end
    end
    u.explore = true
    return "moved"
end

--- Auto work (Settlers): do the most useful road, farm or mine round this side's cities, then the next.
local function landPassable(s, owner)
    local seen = s.players[owner].seen
    return function(i)
        return seen[i] and Core.tile(s, i) ~= "w" and not foreign(s, i, owner)
    end
end

--- Steps from the sources over passable tiles.
local function bfs(sources, passable)
    local dist, queue, head = {}, {}, 1
    for _k, t in ipairs(sources) do
        dist[t] = 0
        table.insert(queue, t)
    end
    while queue[head] do
        local t = queue[head]
        head = head + 1
        for _k, n in ipairs(Map.neighbours(t)) do
            if dist[n] == nil and passable(n) then
                dist[n] = dist[t] + 1
                table.insert(queue, n)
            end
        end
    end
    return dist
end

--- Is this still worth doing (the tile is free of that work, and no other settlers have it)?
local function workStands(s, u, g)
    local t = Core.tile(s, g.i)
    if Core.cityAt(s, g.i) or t == "w" then return false end
    if g.kind == "road" then
        if s.roads[g.i] then return false end
    else
        if s.imps[g.i] or not Rules.WORK[g.kind].on[t] then return false end
    end
    for _k, o in ipairs(s.units) do
        if o ~= u and o.owner == u.owner then
            if (o.agoal and o.agoal.i == g.i) or (o.work and o.i == g.i) then return false end
        end
    end
    return true
end

--- The best job near a city for these settlers, or nil: { i, kind }.
local function pickWork(s, u)
    local pass = landPassable(s, u.owner)
    local dist = bfs({ u.i }, pass)
    local worked = Core.workedTiles(s)
    local best, bv
    for _k, c in ipairs(s.cities) do
        if c.owner == u.owner then
            for _j, i in ipairs(Map.around(c.i, Rules.CITY_RADIUS)) do
                if dist[i] ~= nil and not Core.cityAt(s, i) then
                    local mine_tile = worked[i] and worked[i].owner == u.owner
                    local t = Core.tile(s, i)
                    for _m, kind in ipairs({ "farm", "mine", "road" }) do
                        local g = { i = i, kind = kind }
                        local gain = (kind == "farm" and (mine_tile and 6 or 2)) or (kind == "mine" and (mine_tile and 5 or 1))
                            or (mine_tile and 1.5 or 0)
                        if gain > 0 and workStands(s, u, g) then
                            local v = gain * 10 / (dist[i] + Rules.WORK[kind].turns)
                            if not bv or v > bv then best, bv = g, v end
                        end
                    end
                end
            end
        end
    end
    return best
end

--- Step toward a tile over seen land. True if it moved.
local function walkTo(s, u, target, pass)
    local dist = bfs({ target }, pass or landPassable(s, u.owner))
    local here = dist[u.i] or math.huge
    local best, bd, bc
    for i, info in pairs(Core.reachable(s, u)) do
        if info.kind == "move" and dist[i] and (not bd or dist[i] < bd or (dist[i] == bd and info.cost < bc)) then
            best, bd, bc = i, dist[i], info.cost
        end
    end
    if best and bd < here then
        Core.move(s, u, best)
        return true
    end
    return false
end

function Core.canAutoWork(s, u)
    return Rules.UNITS[u.type].settler and not u.on and true or false
end

--- Carry on auto work with what moves the unit has. `first` = just ordered (an answer for the person).
function Core.autoRun(s, u, first)
    local name = Rules.UNITS[u.type].name
    local function stop(text)
        u.auto, u.agoal, u.axfail = nil, nil, nil
        if text then Core.note(s, u.owner, text) end
    end
    if u.work then u.auto = true return "working" end
    if not first and Core.wakes(s) and Core.rivalNear(s, u, Core.visible(s, u.owner)) then
        stop(T(_("%1 stopped working on their own: a rival is near."), name))
        return "woke"
    end
    for _g = 1, 6 do
        if u.mp <= 0 then break end
        if u.agoal and not workStands(s, u, u.agoal) then u.agoal = nil end
        if not u.agoal then
            u.agoal = pickWork(s, u)
            if not u.agoal then
                stop(not first and T(_("%1 have no more work to do near your cities."), name) or nil)
                return "nothing"
            end
        end
        local g = u.agoal
        if u.i == g.i then
            local ok = Core.startWork(s, u, g.kind)
            u.agoal = nil
            if ok then
                u.auto = true
                return "working"
            end
        elseif walkTo(s, u, g.i) then
            u.auto, u.axfail = true, nil
        else
            u.agoal = nil
            u.axfail = (u.axfail or 0) + 1
            if u.axfail >= 3 then
                stop(T(_("%1 are stuck and have stopped working on their own."), name))
                return "stuck"
            end
            break
        end
    end
    u.auto = true
    return "moved"
end

--- Tell settlers to work on their own. True, or nil + why.
function Core.autoWork(s, u)
    if not Core.canAutoWork(s, u) then return nil, _("These can't work on their own from here.") end
    u.fort, u.explore, u.goal = nil, nil, nil
    local had = u.work
    u.auto = true
    local r = Core.autoRun(s, u, true)
    if r == "nothing" then
        u.auto = nil
        return nil, _("There's no road, farm or mine worth making round your cities.")
    end
    return true
end

function Core.stopAuto(s, u)
    u.auto, u.agoal, u.axfail = nil, nil, nil
end

--- Goto: send a unit to a tile it has seen; it carries on at the start of each of your turns.
local function unitPassable(s, u)
    local seen = s.players[u.owner].seen
    local sea = Rules.UNITS[u.type].sea and true or false
    return function(i)
        if not seen[i] then return false end
        local water = Core.tile(s, i) == "w"
        if sea then
            if water then return true end
            local c = Core.cityAt(s, i)
            return c ~= nil and c.owner == u.owner
        end
        return not water and not foreign(s, i, u.owner)
    end
end

function Core.canGoto(s, u)
    return not u.on
end

--- Carry on toward u.goal with the moves it has. `first` = just ordered.
function Core.gotoRun(s, u, first)
    local goal = u.goal
    local name = Rules.UNITS[u.type].name
    local pass = unitPassable(s, u)
    local moved = false
    local function stop(text)
        u.goal, u.gxfail = nil, nil
        if text then Core.note(s, u.owner, text) end
    end
    for _g = 1, 12 do
        if u.i == goal then
            stop(not first and T(_("%1 has arrived."), name) or nil)
            return "arrived"
        end
        if u.mp <= 0 then break end
        if walkTo(s, u, goal, pass) then
            moved = true
            u.goal, u.gxfail = goal, nil -- Core.move clears standing orders
        else
            if first and not moved then
                stop()
                return "blocked"
            end
            u.gxfail = (u.gxfail or 0) + 1
            if u.gxfail >= 3 then
                stop(T(_("%1 can't find a way there and has stopped."), name))
                return "stuck"
            end
            break
        end
    end
    if u.i == goal then
        stop(not first and T(_("%1 has arrived."), name) or nil)
        return "arrived"
    end
    u.goal = goal
    return "moved"
end

--- Tell a unit to go to tile i. True, or nil + why.
function Core.goTo(s, u, i)
    if not Core.canGoto(s, u) then return nil, _("This unit can't be sent from here.") end
    if i == u.i then return nil, _("It's already there.") end
    if not s.players[u.owner].seen[i] then return nil, _("Nobody has explored there yet.") end
    local sea = Rules.UNITS[u.type].sea
    local water = Core.tile(s, i) == "w"
    if sea and not water then
        local c = Core.cityAt(s, i)
        if not (c and c.owner == u.owner) then return nil, _("A boat can only go to sea or to one of your cities.") end
    elseif not sea and water then
        return nil, _("That's water.")
    end
    u.fort, u.work, u.done, u.explore, u.auto = nil, nil, nil, nil, nil
    u.goal = i
    local r = Core.gotoRun(s, u, true)
    if r == "blocked" then return nil, _("It can't find a way there over what you've explored.") end
    return true
end

function Core.stopGoto(s, u)
    u.goal, u.gxfail = nil, nil
end

--- Tell a unit to explore. True, or nil + why.
function Core.explore(s, u)
    if not Core.canExplore(s, u) then return nil, _("This unit can't explore from here.") end
    if u.mp <= 0 then return nil, _("No moves left this turn: it will start next turn.") end
    u.fort, u.work, u.done, u.goal = nil, nil, nil, nil
    u.explore = true
    local r = Core.exploreRun(s, u, true)
    if r == "nothing" then
        u.explore = nil
        return nil, Rules.UNITS[u.type].sea and _("There's no more sea to find from here.")
            or _("There's no more land to find from here.")
    end
    return true
end

function Core.stopExploring(s, u)
    u.explore, u.xfail = nil, nil
end

--- At the start of a person's go: explorers carry on, and sentries wake if a rival is near.
function Core.standingOrders(s, owner)
    local vis = Core.visible(s, owner)
    for _k, u in ipairs(s.units) do
        if u.owner == owner then
            if u.explore then
                Core.exploreRun(s, u, false)
            elseif u.auto then
                Core.autoRun(s, u, false)
            elseif u.goal then
                Core.gotoRun(s, u, false)
            elseif u.fort and Rules.UNITS[u.type].sea and Core.wakes(s) and Core.rivalNear(s, u, vis) then
                u.fort = nil
                Core.note(s, owner, T(_("%1 left sentry: a rival is near."), Rules.UNITS[u.type].name))
            end
        end
    end
end

--- The next unit of `owner` that can still act, after unit id `after` (round the list).
function Core.nextUnit(s, owner, after)
    local list = {}
    for _k, u in ipairs(s.units) do
        -- Passengers at sea wait for their boat; the boat is chosen instead.
        if u.owner == owner and Core.canAct(u) and not (u.on and Core.tile(s, u.i) == "w") then
            table.insert(list, u)
        end
    end
    if #list == 0 then return nil end
    for _k, u in ipairs(list) do
        if after and u.id > after then return u end
    end
    return list[1]
end

---------------------------------------------------------------------------
-- Fighting
---------------------------------------------------------------------------

--- Another side's units on tile i (a list), or nil.
function Core.enemyUnitsAt(s, i, owner)
    local out
    for _k, u in ipairs(s.units) do
        if u.i == i and u.owner ~= owner then
            out = out or {}
            table.insert(out, u)
        end
    end
    return out
end

--- How hard a unit hits, and how hard a unit holds its tile.
function Core.attackStrength(s, u)
    return Rules.UNITS[u.type].attack * (u.vet and 1.5 or 1)
end

function Core.defenceStrength(s, u)
    local ut = Rules.UNITS[u.type]
    local pct = 100
    local at_sea = Core.tile(s, u.i) == "w"
    if not at_sea then pct = pct + Rules.TERRAIN[Core.tile(s, u.i)].defence end
    local c = Core.cityAt(s, u.i)
    if (u.fort or c) and not ut.sea then pct = pct + 50 end
    if c and c.has.walls and not ut.sea then pct = pct + 100 end
    return ut.defence * pct / 100 * (u.vet and 1.5 or 1)
end

--- Who would defend tile i: the strongest unit there (at sea, the boat, as passengers can't fight).
function Core.defender(s, i, attacker_owner)
    local best, bd
    local at_sea = Core.tile(s, i) == "w"
    for _k, u in ipairs(s.units) do
        if u.i == i and u.owner ~= attacker_owner and (not at_sea or Rules.UNITS[u.type].sea) then
            local d = Core.defenceStrength(s, u)
            if not bd or d > bd then best, bd = u, d end
        end
    end
    return best, bd
end

--- The attacker's chance of winning (0..1) and the unit that would defend.
function Core.odds(s, u, i)
    local d, ds = Core.defender(s, i, u.owner)
    if not d then return nil end
    local a = Core.attackStrength(s, u)
    if a + ds <= 0 then return 0, d end
    return a / (a + ds), d
end

--- Attack tile i. Returns { won, chance, attacker = type, defender = type, defender_owner }
--- or nil + reason. The loser is removed; the winner stays where it was and may become a
--- veteran. Costs one move.
function Core.attack(s, u, i)
    local r = Core.reachable(s, u)[i]
    if not r or r.kind ~= "attack" then return nil, _("It can't attack there.") end
    local chance, d = Core.odds(s, u, i)
    if not d then return nil, _("There's nobody there.") end
    local won = Core.random(s) < chance
    local result = { won = won, chance = chance, attacker = u.type, defender = d.type,
        attacker_owner = u.owner, defender_owner = d.owner, tile = i }
    u.fort, u.work, u.done, u.explore, u.goal = nil, nil, nil, nil, nil
    u.mp = math.max(0, u.mp - 2)
    local winner = won and u or d
    Core.bump(s, winner.owner, "won")
    Core.bump(s, (won and d or u).owner, "lost")
    if won then Core.removeUnit(s, d) else Core.removeUnit(s, u) end
    if not winner.vet and Core.random(s) < 0.5 then
        winner.vet = true
        result.vet = true
    end
    if Core.unitById(s, u.id) then Core.reveal(s, u.owner, u.i, sight(s, u)) end
    -- News for the side attacked (the attacker saw it happen).
    local victim = result.defender_owner
    local near = Core.nearestCityName(s, i, victim)
    local where = near and T(_(" near %1"), near) or ""
    if won then
        Core.note(s, victim, Cap(T(_("%1 attacked your %2%3, and won."), Core.sideName(s, result.attacker_owner),
            Rules.UNITS[d.type].name, where)))
    else
        Core.note(s, victim, Cap(T(_("%1 attacked your %2%3, and lost their %4."), Core.sideName(s, result.attacker_owner),
            Rules.UNITS[d.type].name, where, Rules.UNITS[u.type].name)))
    end
    Core.checkSides(s)
    return result
end

function Core.nearestCityName(s, i, owner)
    local best, bd
    for _k, c in ipairs(s.cities) do
        if c.owner == owner then
            local d = Map.distance(c.i, i)
            if d <= 4 and (not bd or d < bd) then best, bd = c, d end
        end
    end
    return best and best.name
end

--- A city changes hands: it loses a size, and starts again on warriors.
function Core.takeCity(s, c, owner)
    local old = c.owner
    c.owner = owner
    Core.bump(s, owner, "captured")
    Core.bump(s, old, "cityLost")
    c.size = math.max(1, c.size - 1)
    c.food, c.prod, c.build, c.capped, c.wait_said = 0, 0, "u:warriors", nil, nil
    c.has.walls = nil
    Core.reveal(s, owner, c.i, 2)
    Core.note(s, old, Cap(T(_("%1 took %2 from you."), Core.sideName(s, owner), c.name)))
    for other, p in ipairs(s.players) do
        if other ~= old and other ~= owner and p.seen[c.i] then
            Core.note(s, other, Cap(T(_("%1 took %2 from %3."), Core.sideName(s, owner), c.name, Core.sideName(s, old))))
        end
    end
    Core.checkSides(s)
end

--- A side with no cities and no settlers is out of the game (its other units go too).
--- Then: is the game over? Over when one side is left (it won), or when no person is.
function Core.checkSides(s)
    if s.over then return end
    for owner, p in ipairs(s.players) do
        if not p.out then
            local alive = false
            for _k, c in ipairs(s.cities) do
                if c.owner == owner then alive = true break end
            end
            if not alive then
                for _k, u in ipairs(s.units) do
                    if u.owner == owner and Rules.UNITS[u.type].settler then alive = true break end
                end
            end
            if not alive then
                p.out = true
                for k = #s.units, 1, -1 do
                    if s.units[k].owner == owner then table.remove(s.units, k) end
                end
                for other = 1, #s.players do
                    if other ~= owner then
                        Core.note(s, other, Cap(T(_("%1 kingdom has fallen."), Core.possessive(s, owner))))
                    end
                end
            end
        end
    end
    local _all, people_left = Core.people(s)
    if people_left == 0 then
        s.over = { reason = "lost", told = {} }
        return
    end
    local left, last = 0, nil
    for owner, p in ipairs(s.players) do
        if not p.out then left, last = left + 1, owner end
    end
    if #s.players > 1 and left == 1 then
        s.over = { reason = "won", winner = last, told = {} }
    end
end

--- Has a person seen another side for the first time? Adds news.
function Core.checkContacts(s)
    for viewer, me in ipairs(s.players) do
        if me.human and not me.out then Core.checkContactsFor(s, viewer) end
    end
end

function Core.checkContactsFor(s, viewer)
    local me = s.players[viewer]
    me.met = me.met or {}
    local vis = Core.visible(s, viewer)
    for owner = 1, #s.players do
        if owner ~= viewer and not me.met[owner] and not s.players[owner].out then
            local seen = false
            for _k, u in ipairs(s.units) do
                if u.owner == owner and vis[u.i] then seen = true break end
            end
            if not seen then
                for _k, c in ipairs(s.cities) do
                    if c.owner == owner and me.seen[c.i] then seen = true break end
                end
            end
            if seen then
                me.met[owner] = true
                Core.note(s, viewer, T(_("You have met %1 (drawn as %2)."), s.players[owner].name, Core.SIDES[owner].shapes))
            end
        end
    end
end

---------------------------------------------------------------------------
-- Settlers
---------------------------------------------------------------------------

function Core.canFound(s, u)
    if not Rules.UNITS[u.type].settler then return nil end
    if u.on and Core.tile(s, u.i) == "w" then return nil, _("Settlers can't found a city at sea.") end
    if u.mp <= 0 then return nil, _("No moves left this turn.") end
    local t = Core.tile(s, u.i)
    if t == "m" then return nil, _("Not on mountains.") end
    for _k, c in ipairs(s.cities) do
        if Map.distance(c.i, u.i) < Rules.MIN_CITY_DISTANCE then
            return nil, T(_("Too close to %1."), c.name)
        end
    end
    return true
end

function Core.found(s, u)
    local ok, why = Core.canFound(s, u)
    if not ok then return nil, why end
    s.names = s.names + 1
    local name = Rules.CITY_NAMES[(s.names - 1) % #Rules.CITY_NAMES + 1]
    if s.names > #Rules.CITY_NAMES then name = name .. " " .. (math.floor((s.names - 1) / #Rules.CITY_NAMES) + 1) end
    local c = { id = s.next_id, owner = u.owner, i = u.i, name = name, size = 1, food = 0, prod = 0,
        build = "u:warriors", has = {} }
    s.next_id = s.next_id + 1
    table.insert(s.cities, c)
    Core.bump(s, u.owner, "founded")
    s.roads[u.i] = true
    Core.removeUnit(s, u)
    Core.reveal(s, c.owner, c.i, 2)
    return c
end

function Core.workTurns(s, u, kind)
    local w = Rules.WORK[kind]
    local turns = w.turns
    if kind == "road" and s.players[u.owner].techs.wheel then turns = math.ceil(turns / 2) end
    local t = Core.tile(s, u.i)
    if t == "f" or t == "h" or t == "m" then turns = turns * 2 end
    return turns
end

--- Can these settlers start this work here? true, or nil + reason (nil, nil = not offered).
function Core.canWork(s, u, kind)
    if not Rules.UNITS[u.type].settler then return nil end
    local t = Core.tile(s, u.i)
    if t == "w" then return nil end
    if u.mp <= 0 then return nil, _("No moves left this turn.") end
    if kind == "road" then
        if Core.hasRoad(s, u.i) then return nil, _("There's a road here already.") end
        return true
    end
    local w = Rules.WORK[kind]
    if not w.on[t] then return nil end
    if Core.cityAt(s, u.i) then return nil end
    if s.imps[u.i] == kind then return nil, T(_("There's a %1 here already."), w.name:lower()) end
    return true
end

function Core.startWork(s, u, kind)
    local ok, why = Core.canWork(s, u, kind)
    if not ok then return nil, why end
    u.work = { kind = kind, left = Core.workTurns(s, u, kind) }
    u.mp, u.fort, u.explore, u.auto, u.goal = 0, nil, nil, nil, nil
    return true
end

---------------------------------------------------------------------------
-- Cities
---------------------------------------------------------------------------

function Core.tileYield(s, i, owner)
    local tr = Rules.TERRAIN[Core.tile(s, i)]
    local food, prod, sci = tr.food, tr.prod, tr.sci
    if s.imps[i] == "farm" then food = food + 1 end
    if s.imps[i] == "mine" then prod = prod + 2 end
    return food, prod, sci
end

--- Which city works which tile: { [tile] = city }. Cities choose in the order they were founded.
function Core.workedTiles(s)
    local taken = {}
    for _k, c in ipairs(s.cities) do taken[c.i] = c end
    for _k, c in ipairs(s.cities) do
        local seen = s.players[c.owner].seen
        local early = c.size < 4
        local cands = {}
        for _j, i in ipairs(Map.around(c.i, Rules.CITY_RADIUS)) do
            if not taken[i] and seen[i] and not foreign(s, i, c.owner) then
                local f, p, sc = Core.tileYield(s, i, c.owner)
                local value = early and (f * 4 + p * 2 + sc) or (f * 2 + p * 3 + sc * 2)
                table.insert(cands, { i = i, v = value })
            end
        end
        table.sort(cands, function(a, b) return a.v > b.v or (a.v == b.v and a.i < b.i) end)
        for k = 1, math.min(c.size, #cands) do taken[cands[k].i] = c end
    end
    return taken
end

--- What a city makes each turn: { food, prod, sci, eat, tiles = { tile, ... } }.
function Core.cityYields(s, c, worked)
    worked = worked or Core.workedTiles(s)
    local techs = s.players[c.owner].techs
    local f, p, sc = Core.tileYield(s, c.i, c.owner)
    -- The city's own tile: one more food, and at least one production and science.
    local food, prod, sci = f + 1, math.max(1, p), math.max(1, sc)
    local tiles = {}
    for i, city in pairs(worked) do
        if city == c and i ~= c.i then
            local tf, tp, ts = Core.tileYield(s, i, c.owner)
            food, prod, sci = food + tf, prod + tp, sci + ts
            table.insert(tiles, i)
        end
    end
    table.sort(tiles)
    if techs.monarchy then prod = prod + 1 end
    if techs.literacy then sci = sci + 1 end
    if c.has.market then prod = math.floor(prod * 1.5) end
    local pct = 100 + (c.has.library and 50 or 0) + (techs.philosophy and 25 or 0)
    local bonus = 0
    if not s.players[c.owner].human then
        bonus = (Core.DIFFICULTY[s.diff or "normal"] or Core.DIFFICULTY.normal).bonus
        prod = math.max(1, math.floor(prod * (100 + bonus) / 100 + 0.5))
    end
    sci = math.floor(sci * (pct + bonus) / 100)
    return { food = food, prod = prod, sci = sci, eat = c.size * 2, tiles = tiles }
end

function Core.sizeCap(c)
    return c.has.temple and Rules.SIZE_CAP_TEMPLE or Rules.SIZE_CAP
end

--- Name and cost of a build ("u:boat" / "b:library").
function Core.buildInfo(item)
    local kind, id = (item or ""):match("^(%a):(.+)$")
    if kind == "u" and Rules.UNITS[id] then return Rules.UNITS[id].name, Rules.UNITS[id].cost, "unit", id end
    if kind == "b" and Rules.BUILDINGS[id] then return Rules.BUILDINGS[id].name, Rules.BUILDINGS[id].cost, "building", id end
end

function Core.buildCost(s, c, item)
    local _name, cost, kind, id = Core.buildInfo(item)
    if kind == "building" and id == "walls" and s.players[c.owner].techs.construction then
        cost = math.floor(cost / 2)
    end
    return cost
end

--- What this city can build now: a list of "u:…" / "b:…".
function Core.buildOptions(s, c)
    local techs = s.players[c.owner].techs
    local out = {}
    for _k, id in ipairs(Rules.UNIT_ORDER) do
        local ut = Rules.UNITS[id]
        if (not ut.needs or techs[ut.needs]) and (not ut.sea or Core.isCoastal(s, c.i)) then
            table.insert(out, "u:" .. id)
        end
    end
    for _k, id in ipairs(Rules.BUILDING_ORDER) do
        local b = Rules.BUILDINGS[id]
        if not c.has[id] and (not b.needs or techs[b.needs]) then table.insert(out, "b:" .. id) end
    end
    return out
end

function Core.setBuild(s, c, item)
    for _k, x in ipairs(Core.buildOptions(s, c)) do
        if x == item then c.build = item return true end
    end
    return nil
end

--- Build queue: things a city builds after the current one, in order (c.queue = { item, ... }).
function Core.queueBuild(s, c, item)
    local ok
    for _k, x in ipairs(Core.buildOptions(s, c)) do if x == item then ok = true end end
    if not ok then return nil end
    c.queue = c.queue or {}
    if #c.queue >= 6 then return nil, _("The queue is full (6).") end
    table.insert(c.queue, item)
    if not c.build then Core.nextInQueue(s, c) end
    return true
end

function Core.clearQueue(s, c) c.queue = nil end

--- Start the next queued item that can still be built. True if one started.
function Core.nextInQueue(s, c)
    while c.queue and #c.queue > 0 do
        local item = table.remove(c.queue, 1)
        if #c.queue == 0 then c.queue = nil end
        if Core.setBuild(s, c, item) then return true end
    end
    return false
end

--- Turns until the current build is done (nil = never at this rate).
function Core.turnsToBuild(s, c, item, yields)
    item = item or c.build
    if not item then return nil end
    yields = yields or Core.cityYields(s, c)
    local need = Core.buildCost(s, c, item) - c.prod
    if need <= 0 then return 1 end
    if yields.prod <= 0 then return nil end
    return math.ceil(need / yields.prod)
end

---------------------------------------------------------------------------
-- Research
---------------------------------------------------------------------------

function Core.knownCount(p)
    local n = 0
    for _k in pairs(p.techs) do n = n + 1 end
    return n
end

function Core.techCost(p)
    return Rules.techCost(Core.knownCount(p))
end

function Core.techOptions(s, owner)
    local p = s.players[owner]
    local out = {}
    for _k, id in ipairs(Rules.TECH_ORDER) do
        if not p.techs[id] then
            local ok = true
            for _j, need in ipairs(Rules.TECHS[id].needs) do
                if not p.techs[need] then ok = false end
            end
            if ok then table.insert(out, id) end
        end
    end
    return out
end

function Core.setResearch(s, owner, id)
    for _k, x in ipairs(Core.techOptions(s, owner)) do
        if x == id then s.players[owner].research = id return true end
    end
end

function Core.science(s, owner, worked)
    worked = worked or Core.workedTiles(s)
    local sum = 0
    for _k, c in ipairs(s.cities) do
        if c.owner == owner then sum = sum + Core.cityYields(s, c, worked).sci end
    end
    return sum
end

---------------------------------------------------------------------------
-- The end of a turn
---------------------------------------------------------------------------

--- Add to one of a side's running totals (built, founded, won, lost, captured, taken) for the
--- game's end screen. Games started before 0.10.0 simply start counting from here.
function Core.bump(s, owner, key, n)
    s.stats = s.stats or {}
    s.stats[owner] = s.stats[owner] or {}
    s.stats[owner][key] = (s.stats[owner][key] or 0) + (n or 1)
end

--- At the end of each round: one point per side for the end screen's graphs (s.hist[side].score[turn] …).
function Core.record(s, turn)
    s.hist = s.hist or {}
    for owner, p in ipairs(s.players) do
        local h = s.hist[owner]
        if not h then h = { score = {}, cities = {}, units = {}, techs = {} } s.hist[owner] = h end
        local cities = 0
        for _k, c in ipairs(s.cities) do
            if c.owner == owner then cities = cities + 1 end
        end
        h.score[turn] = p.out and 0 or Core.score(s, owner)
        h.cities[turn] = cities
        h.units[turn] = p.out and 0 or Core.countUnits(s, owner)
        h.techs[turn] = Core.knownCount(p)
    end
end

--- "Turn 12 of 70", or "Turn 83" once the people have chosen to keep playing past the end.
function Core.turnLabel(s)
    if s.free then return T(_("Turn %1"), s.turn) end
    return T(_("Turn %1 of %2"), math.min(s.turn, s.max_turns), s.max_turns)
end

--- End the game now on points (the last turn, or "Finish the game" after Keep playing).
function Core.finish(s)
    local best, bs
    for owner, p in ipairs(s.players) do
        if not p.out and (not bs or Core.score(s, owner) > bs) then best, bs = owner, Core.score(s, owner) end
    end
    if s.free then Core.record(s, s.turn) end
    s.over = { reason = "turns", winner = best, told = {} }
end

--- Keep playing after the last turn: no turn limit, and ⋯ → Finish the game ends it when they like.
function Core.keepPlaying(s)
    if not s.over or s.over.reason ~= "turns" then return nil end
    s.over = nil
    s.free = true
    return true
end

function Core.score(s, owner)
    local score = Core.knownCount(s.players[owner]) * 2
    for _k, c in ipairs(s.cities) do
        if c.owner == owner then score = score + 5 + c.size end
    end
    return score
end

--- Finish the round, after every side has had its go: cities grow and build, research and
--- settlers' work move on, moves come back. What happened goes into each person's news
--- (Core.takeNews).
function Core.endTurn(s)
    local function say(owner, text) Core.note(s, owner, text) end
    Core.checkContacts(s)
    local worked = Core.workedTiles(s)
    for _k, c in ipairs(s.cities) do
        local y = Core.cityYields(s, c, worked)
        local p = s.players[c.owner]
        -- Food and growth
        c.food = c.food + y.food - y.eat
        local need = Rules.growFood(c.size)
        if c.food >= need then
            if c.size < Core.sizeCap(c) then
                c.size = c.size + 1
                c.food = c.has.granary and math.floor(need / 2) or 0
                say(c.owner, T(_("%1 has grown to size %2."), c.name, c.size))
            else
                c.food = need
                if not c.capped then
                    c.capped = true
                    say(c.owner, c.has.temple and T(_("%1 can't grow any bigger."), c.name)
                        or T(_("%1 can't grow past size %2 without a Temple."), c.name, c.size))
                end
            end
        elseif c.food < 0 then
            if c.size > 1 then
                c.size = c.size - 1
                say(c.owner, T(_("%1 is short of food and has shrunk."), c.name))
            end
            c.food = 0
        end
        if c.size < Core.sizeCap(c) then c.capped = nil end
        -- Production
        c.prod = c.prod + y.prod
        local name, _cost, kind, id = Core.buildInfo(c.build)
        local cost = c.build and Core.buildCost(s, c, c.build)
        if kind and c.prod >= cost then
            if kind == "unit" then
                if Rules.UNITS[id].settler and c.size < 2 then
                    c.prod = cost
                    if not c.wait_said then
                        c.wait_said = true
                        say(c.owner, T(_("%1 needs to be size 2 to make Settlers."), c.name))
                    end
                elseif Core.countUnits(s, c.owner) >= Rules.MAX_UNITS then
                    c.prod = cost
                    if not c.wait_said then
                        c.wait_said = true
                        say(c.owner, T(_("%1 is waiting: you already have %2 units."), c.name, Rules.MAX_UNITS))
                    end
                else
                    c.prod = c.prod - cost
                    c.wait_said = nil
                    local u = Core.addUnit(s, c.owner, id, c.i)
                    if c.has.barracks then u.vet = true end
                    if Rules.UNITS[id].settler then c.size = c.size - 1 end
                    Core.bump(s, c.owner, "built")
                    say(c.owner, T(_("%1 has made %2."), c.name, name))
                    if c.queue and Core.nextInQueue(s, c) then
                        say(c.owner, T(_("%1 moves on to %2."), c.name, (Core.buildInfo(c.build))))
                    end
                end
            else
                c.prod = c.prod - cost
                c.has[id] = true
                c.build = nil
                if c.queue and Core.nextInQueue(s, c) then
                    say(c.owner, T(_("%1 has built a %2 and moves on to %3."), c.name, name, (Core.buildInfo(c.build))))
                else
                    say(c.owner, T(_("%1 has built a %2: choose what to build next."), c.name, name))
                end
            end
        end
        p.science = p.science + y.sci
    end
    for owner, p in ipairs(s.players) do
        if p.research and p.science >= Core.techCost(p) then
            p.science = p.science - Core.techCost(p)
            local t = Rules.TECHS[p.research]
            p.techs[p.research] = true
            p.research = nil
            say(owner, T(_("Discovered %1 (%2). Choose what to research next."), t.name, t.gives))
        end
    end
    -- Settlers' work, then fresh moves for everyone.
    for _k, u in ipairs(s.units) do
        if u.work then
            u.work.left = u.work.left - 1
            if u.work.left <= 0 then
                if u.work.kind == "road" then s.roads[u.i] = true else s.imps[u.i] = u.work.kind end
                say(u.owner, T(_("Settlers have finished a %1."), Rules.WORK[u.work.kind].name:lower()))
                u.work = nil
            end
        end
        u.mp = Core.fullMoves(u)
        u.done = nil
    end
    Core.record(s, s.turn)
    s.turn = s.turn + 1
    if s.turn > s.max_turns and not s.over and not s.free then Core.finish(s) end
end

--- Where a side came, by score, among those still in (1 = top).
function Core.rank(s, owner)
    local mine = Core.score(s, owner)
    local rank = 1
    for other, p in ipairs(s.players) do
        if other ~= owner and not p.out and Core.score(s, other) > mine then rank = rank + 1 end
    end
    return rank
end

--- What the game's end says to one side.
function Core.overText(s, viewer)
    local o = s.over
    if not o then return nil end
    viewer = viewer or 1
    local score = Core.score(s, viewer)
    local out = s.players[viewer] and s.players[viewer].out
    if o.reason == "won" then
        if o.winner == viewer then
            return T(_("Every rival is beaten: you've won! Your score: %1."), score)
        end
        return T(_("The game is over: %1 took every city."), Cap(Core.sideName(s, o.winner)))
    elseif o.reason == "lost" then
        return _("Your last city has fallen: the game is over.")
    end
    if #s.players == 1 then return T(_("That was the last turn. Your score: %1."), score) end
    if out then
        return T(_("That was the last turn. %1 kingdom was the greatest."), Cap(Core.possessive(s, o.winner)))
    end
    local rank = Core.rank(s, viewer)
    if rank == 1 then
        return T(_("That was the last turn, and your kingdom is the greatest: you've won with %1."), score)
    end
    local left = 0
    for _k, p in ipairs(s.players) do
        if not p.out then left = left + 1 end
    end
    return T(_("That was the last turn. %1 kingdom was the greatest; your score of %2 puts you %3 of %4."),
        Cap(Core.possessive(s, o.winner)), score, rank == 2 and _("second") or _("third"), left)
end

return Core
