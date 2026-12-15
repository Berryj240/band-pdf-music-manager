--[[--
Band Kingdoms: the computer players. Pure Lua (only bkingcore/bkingmap/bkingrules), so it can be
tested on its own. No search: each city and unit follows a short list of priorities.

    Ai.play(s, owner)   one whole turn for that side (moves, attacks, builds, research)

Cities: a defender if they have none; more defenders (and walls) when an enemy is near;
settlers while there are good free sites; one explorer; a boat when the land is full or a
target is over the sea; attackers once the side is at war; then buildings in the side's
own order (builder, warlike or scholar).

Units: defenders stay fortified in cities (and, at war, hit an enemy next to them at good odds);
one unit explores; settlers walk to the best free site; boats explore the sea or ferry
settlers and attackers; attackers march on the nearest known enemy city and attack only
at good odds (a little worse after waiting a while).

Before its war turn (by difficulty and style) a side never attacks or takes a city.
The computer only aims at what its side has seen. It knows the terrain of the map, which
only matters for choosing city sites among tiles it has already seen.
Units keep a few small notes between turns: u.role, u.goal (a tile), u.waited.
]]

local Core = require("bkingcore")
local Map = require("bkingmap")
local Rules = require("bkingrules")

local Ai = {}

local W, H = Map.W, Map.H
local N = W * H

local STYLE = {
    builder = {
        cities = 8, war = 8, army = 0.8,
        research = { "pottery", "alphabet", "bronze", "writing", "currency", "mysticism", "masonry", "sailing",
            "literacy", "monarchy", "philosophy", "horses", "wheel", "maths", "iron", "construction", "feudalism" },
        buildings = { "granary", "library", "temple", "market", "barracks", "walls" },
    },
    warlike = {
        cities = 6, war = -8, army = 1.6,
        research = { "bronze", "horses", "pottery", "masonry", "iron", "alphabet", "maths", "wheel", "sailing",
            "currency", "mysticism", "monarchy", "feudalism", "writing", "construction", "literacy", "philosophy" },
        buildings = { "barracks", "granary", "walls", "market", "library", "temple" },
    },
    scholar = {
        cities = 7, war = 15, army = 0.7,
        research = { "alphabet", "writing", "pottery", "bronze", "literacy", "mysticism", "currency", "sailing",
            "philosophy", "masonry", "monarchy", "horses", "maths", "wheel", "iron", "construction", "feudalism" },
        buildings = { "library", "granary", "temple", "market", "walls", "barracks" },
    },
}

local mass_cache = {}
local function landmass(s)
    local m = mass_cache[s.seed]
    if not m then
        m = Map.landmasses(Core.terrain(s))
        mass_cache = { [s.seed] = m }
    end
    return m
end

local function isLand(s, i) return Core.tile(s, i) ~= "w" end
local function military(u)
    local ut = Rules.UNITS[u.type]
    return not ut.settler and not ut.sea
end

--- Steps from the targets over tiles where passable(i) is true (targets always count).
local function distMap(targets, passable)
    local dist, queue, head = {}, {}, 1
    for _k, t in ipairs(targets) do
        if not dist[t] then
            dist[t] = 0
            table.insert(queue, t)
        end
    end
    while queue[head] do
        local t = queue[head]
        head = head + 1
        for _k, n in ipairs(Map.neighbours(t)) do
            if not dist[n] and passable(n) then
                dist[n] = dist[t] + 1
                table.insert(queue, n)
            end
        end
    end
    return dist
end

--- Move one step along a distance map: the reachable tile nearest the goal. True if it moved.
local function stepAlong(s, u, dist, allow)
    local here = dist[u.i] or math.huge
    local best, bd, bc
    for i, info in pairs(Core.reachable(s, u)) do
        if info.kind == "move" or (allow and allow[info.kind]) then
            local d = dist[i]
            if d and (not bd or d < bd or (d == bd and info.cost < bc)) then
                best, bd, bc = i, d, info.cost
            end
        end
    end
    if best and bd < here then
        Core.move(s, u, best)
        return true
    end
    return false
end

---------------------------------------------------------------------------
-- What the side knows this turn
---------------------------------------------------------------------------

local function survey(s, owner)
    local p = s.players[owner]
    local diff = Core.DIFFICULTY[s.diff or "normal"] or Core.DIFFICULTY.normal
    local style = STYLE[p.style or "builder"] or STYLE.builder
    local ctx = {
        owner = owner, p = p, style = style, diff = diff,
        vis = Core.visible(s, owner), mass = landmass(s),
        cities = {}, units = {}, enemies = {}, enemy_cities = {},
        at_war = s.turn >= diff.war + style.war,
        threshold = s.diff == "easy" and 0.65 or 0.55,
    }
    for _k, c in ipairs(s.cities) do
        if c.owner == owner then
            table.insert(ctx.cities, c)
        elseif p.seen[c.i] then
            table.insert(ctx.enemy_cities, c)
        end
    end
    for _k, u in ipairs(s.units) do
        if u.owner == owner then
            table.insert(ctx.units, u)
        elseif ctx.vis[u.i] then
            table.insert(ctx.enemies, u)
        end
    end
    return ctx
end

--- Enemy fighting units within r of tile i.
local function threat(s, ctx, i, r)
    local n = 0
    for _k, e in ipairs(ctx.enemies) do
        if military(e) and Rules.UNITS[e.type].attack > 0 and Map.distance(e.i, i) <= r then n = n + 1 end
    end
    return n
end

local function defendersAt(s, owner, i)
    local n = 0
    for _k, u in ipairs(s.units) do
        if u.owner == owner and u.i == i and military(u) and u.role ~= "attack" and u.role ~= "explore" then
            n = n + 1
        end
    end
    return n
end

local function wantDefenders(s, ctx, c)
    local t = threat(s, ctx, c.i, 3)
    local n = 1
    if t > 0 or c.size >= 5 then n = 2 end
    if t >= 2 and c.size >= 4 then n = 3 end
    return n
end

--- Free city sites the side has seen: { tile = value } (value from Map.siteValue).
local function freeSites(s, ctx)
    local sites = {}
    local terrain = Core.terrain(s)
    for i = 1, N do
        if ctx.p.seen[i] and isLand(s, i) and Core.tile(s, i) ~= "m" then
            local ok = true
            for _k, c in ipairs(s.cities) do
                local d = Map.distance(c.i, i)
                if d < Rules.MIN_CITY_DISTANCE or (c.owner ~= ctx.owner and d < 4) then ok = false break end
            end
            if ok then
                for _k, e in ipairs(ctx.enemies) do
                    if Map.distance(e.i, i) <= 1 then ok = false break end
                end
            end
            if ok then
                local v = Map.siteValue(terrain, i)
                if v >= 34 then sites[i] = v end
            end
        end
    end
    return sites
end

local function landFrontier(s, ctx, m)
    local out = {}
    for i = 1, N do
        if not ctx.p.seen[i] and isLand(s, i) and ctx.mass[i] == m then
            for _k, n in ipairs(Map.neighbours(i)) do
                if ctx.p.seen[n] then table.insert(out, i) break end
            end
        end
    end
    return out
end

local function seaFrontier(s, ctx)
    local out = {}
    for i = 1, N do
        if not ctx.p.seen[i] and not isLand(s, i) then
            for _k, n in ipairs(Map.neighbours(i)) do
                if ctx.p.seen[n] then table.insert(out, i) break end
            end
        end
    end
    return out
end

---------------------------------------------------------------------------
-- Research
---------------------------------------------------------------------------

local function research(s, ctx)
    if ctx.p.research then return end
    local options = {}
    for _k, id in ipairs(Core.techOptions(s, ctx.owner)) do options[id] = true end
    for _k, id in ipairs(ctx.style.research) do
        if options[id] then
            Core.setResearch(s, ctx.owner, id)
            return
        end
    end
    local first = Core.techOptions(s, ctx.owner)[1]
    if first then Core.setResearch(s, ctx.owner, first) end
end

---------------------------------------------------------------------------
-- City builds
---------------------------------------------------------------------------

local function bestUnit(s, c, score)
    local best, bs
    for _k, item in ipairs(Core.buildOptions(s, c)) do
        local id = item:match("^u:(.+)$")
        if id and not Rules.UNITS[id].settler and not Rules.UNITS[id].sea then
            local v = score(Rules.UNITS[id])
            if not bs or v > bs then best, bs = item, v end
        end
    end
    return best
end

local function defenderItem(s, c)
    return bestUnit(s, c, function(ut) return ut.defence * 10 - ut.cost / 10 end)
end

local function attackerItem(s, c)
    return bestUnit(s, c, function(ut) return ut.attack * 10 + ut.moves * 4 - ut.cost / 10 end)
end

local function can(s, c, item)
    for _k, x in ipairs(Core.buildOptions(s, c)) do
        if x == item then return true end
    end
end

local function chooseBuild(s, ctx, c, plan)
    local owner = ctx.owner
    local units = #ctx.units
    local full = units >= Rules.MAX_UNITS - 1
    local def = defendersAt(s, owner, c.i)
    local want = wantDefenders(s, ctx, c)
    if def < 1 and not full then return defenderItem(s, c) end
    local t = threat(s, ctx, c.i, 3)
    if t > 0 and def < want and not full then return defenderItem(s, c) end
    if t > 0 and not c.has.walls and can(s, c, "b:walls") then return "b:walls" end
    -- More cities
    if plan.settle and c.size >= 2 and plan.settlers < plan.settlers_max and not full then
        plan.settlers = plan.settlers + 1
        return "u:settlers"
    end
    -- One boat, when there's a reason for it
    if plan.need_boat and not plan.boat_planned and can(s, c, "u:boat") and not full then
        plan.boat_planned = true
        return "u:boat"
    end
    if plan.explore and not full then
        plan.explore = false
        return "u:warriors"
    end
    if ctx.at_war and plan.attackers < plan.army and not full then
        plan.attackers = plan.attackers + 1
        return attackerItem(s, c)
    end
    if def < want and not full then return defenderItem(s, c) end
    for _k, id in ipairs(ctx.style.buildings) do
        local item = "b:" .. id
        if can(s, c, item) then
            local ok = true
            if id == "temple" and c.size < 5 then ok = false end
            if id == "walls" and not plan.border[c.id] then ok = false end
            if id == "market" and c.size < 3 then ok = false end
            if ok then return item end
        end
    end
    if not full and units < #ctx.cities * 3 then return attackerItem(s, c) end
    -- Nothing useful: keep the production for later (buildings left over).
    for _k, id in ipairs(Rules.BUILDING_ORDER) do
        if can(s, c, "b:" .. id) then return "b:" .. id end
    end
    return c.build
end

local function planBuilds(s, ctx)
    local plan = { settlers = 0, attackers = 0, border = {} }
    local sites = freeSites(s, ctx)
    local any_site, home_site = false, false
    local home_masses = {}
    for _k, c in ipairs(ctx.cities) do home_masses[ctx.mass[c.i] or 0] = true end
    for i in pairs(sites) do
        any_site = true
        if home_masses[ctx.mass[i] or 0] then home_site = true end
    end
    ctx.sites = sites
    local settlers_out, boats, explorers = 0, 0, 0
    for _k, u in ipairs(ctx.units) do
        if Rules.UNITS[u.type].settler then settlers_out = settlers_out + 1 end
        if Rules.UNITS[u.type].sea then boats = boats + 1 end
        if u.role == "explore" then explorers = explorers + 1 end
        if u.role == "attack" then plan.attackers = plan.attackers + 1 end
    end
    for _k, c in ipairs(ctx.cities) do
        if c.build == "u:settlers" then settlers_out = settlers_out + 1 end
    end
    plan.settlers = settlers_out
    plan.settlers_max = math.max(1, math.floor(#ctx.cities / 2))
    plan.settle = #ctx.cities < ctx.style.cities and s.turn < s.max_turns - 12 and (home_site or (any_site and boats > 0) or #ctx.cities == 0)
    -- Overseas: no room at home, or every known enemy city is on other land.
    local overseas_target = false
    if ctx.at_war and #ctx.enemy_cities > 0 then
        overseas_target = true
        for _k, e in ipairs(ctx.enemy_cities) do
            if home_masses[ctx.mass[e.i] or 0] then overseas_target = false end
        end
    end
    local home_frontier = false
    for m in pairs(home_masses) do
        if #landFrontier(s, ctx, m) > 0 then home_frontier = true end
    end
    plan.need_boat = boats == 0 and ctx.p.techs.sailing and (
        (any_site and not home_site) or overseas_target or (not home_frontier and #ctx.enemy_cities == 0)
        or (not home_site and #seaFrontier(s, ctx) > 0))
    plan.explore = explorers == 0 and home_frontier and s.turn < 60
    plan.army = math.floor(#ctx.cities * ctx.style.army + 0.5) + (overseas_target and 0 or 1)
    for _k, c in ipairs(ctx.cities) do
        for _j, e in ipairs(ctx.enemy_cities) do
            if Map.distance(c.i, e.i) <= 6 then plan.border[c.id] = true end
        end
    end
    ctx.home_masses = home_masses
    ctx.overseas_target = overseas_target
    return plan
end

---------------------------------------------------------------------------
-- Units
---------------------------------------------------------------------------

--- Hit an enemy next to the unit if the odds are good. True if it attacked.
local function opportunist(s, ctx, u, need)
    -- Before its war turn a side keeps the peace: no attacks, no walking into empty cities.
    if not ctx.at_war then return false end
    if not Rules.UNITS[u.type] or Rules.UNITS[u.type].attack <= 0 or u.mp <= 0 then return false end
    local best, bo
    for i, info in pairs(Core.reachable(s, u)) do
        if info.kind == "attack" then
            local o = Core.odds(s, u, i)
            if o and o >= need and (not bo or o > bo) then best, bo = i, o end
        elseif info.kind == "capture" then
            Core.move(s, u, i)
            return true
        end
    end
    if best then
        Core.attack(s, u, best)
        return true
    end
    return false
end

local function landDist(s, ctx, targets, m)
    return distMap(targets, function(i) return isLand(s, i) and (not m or ctx.mass[i] == m) end)
end

local function doSettlers(s, ctx, u)
    if u.on and not isLand(s, u.i) then return end -- at sea: the boat decides
    if u.on then return end -- waiting in harbour on a boat
    local m = ctx.mass[u.i]
    -- Already on a good site?
    if ctx.sites[u.i] and Core.canFound(s, u) and (u.goal == u.i or not u.goal or not ctx.sites[u.goal]) then
        Core.found(s, u)
        return
    end
    if u.goal and (not ctx.sites[u.goal] or ctx.mass[u.goal] ~= m) then u.goal = nil end
    if not u.goal then
        -- the best site on this land, not already someone's goal
        local taken = {}
        for _k, o in ipairs(ctx.units) do
            if o ~= u and o.goal then taken[o.goal] = true end
        end
        local here = landDist(s, ctx, { u.i }, m)
        local best, bv
        for i, v in pairs(ctx.sites) do
            local d = here[i]
            if d and d <= 12 and not taken[i] then
                local score = v - d * 4
                if not bv or score > bv then best, bv = i, score end
            end
        end
        u.goal = best
    end
    if u.goal then
        if u.goal == u.i then
            if Core.canFound(s, u) then Core.found(s, u) end
            return
        end
        if not stepAlong(s, u, landDist(s, ctx, { u.goal }, m)) then u.goal = nil end
        if u.goal == u.i and u.mp > 0 and Core.canFound(s, u) then Core.found(s, u) end
        return
    end
    -- No site on this land. The first city goes down anywhere; otherwise wait for a boat
    -- in a coastal city, or improve the land.
    if #ctx.cities == 0 then
        if Core.canFound(s, u) then Core.found(s, u) return end
        for i, info in pairs(Core.reachable(s, u)) do
            if info.kind == "move" then Core.move(s, u, i) break end
        end
        return
    end
    local any_site = next(ctx.sites) ~= nil
    if any_site and ctx.p.techs.sailing then
        local ports = {}
        for _k, c in ipairs(ctx.cities) do
            if Core.isCoastal(s, c.i) and ctx.mass[c.i] == m then table.insert(ports, c.i) end
        end
        if #ports > 0 then
            u.role = "ship"
            if not Core.cityAt(s, u.i) or not Core.isCoastal(s, u.i) then
                stepAlong(s, u, landDist(s, ctx, ports, m))
            else
                local boat = Core.harbourBoat(s, u)
                if boat then Core.board(s, u) else Core.skip(s, u) end
            end
            return
        end
    end
    -- Improve the land near a city: a farm on open ground, else a road.
    for _k, kind in ipairs({ "farm", "road" }) do
        if Core.canWork(s, u, kind) then
            local c = nil
            for _j, x in ipairs(ctx.cities) do
                if Map.distance(x.i, u.i) <= 2 then c = x end
            end
            if c then
                Core.startWork(s, u, kind)
                return
            end
        end
    end
    local targets = {}
    for _k, c in ipairs(ctx.cities) do
        for _j, i in ipairs(Map.around(c.i, 2)) do
            local t = Core.tile(s, i)
            if (t == "g" or t == "p") and not s.imps[i] and not Core.cityAt(s, i) and ctx.mass[i] == m then
                table.insert(targets, i)
            end
        end
    end
    if #targets > 0 then stepAlong(s, u, landDist(s, ctx, targets, m)) else Core.skip(s, u) end
end

local function doBoat(s, ctx, u)
    local cargo = Core.passengers(s, u)
    local in_port = Core.cityAt(s, u.i) ~= nil
    local function water(i)
        if not isLand(s, i) then return true end
        local c = Core.cityAt(s, i)
        return c and c.owner == ctx.owner
    end
    -- Load what's waiting in this port.
    if in_port and #cargo < Rules.BOAT_SPACE then
        for _k, o in ipairs(Core.unitsAt(s, u.i, ctx.owner)) do
            if #Core.passengers(s, u) < Rules.BOAT_SPACE and not o.on and (o.role == "ship" or o.role == "embark") then
                o.on, o.mp, o.fort = u.id, 0, nil
            end
        end
        cargo = Core.passengers(s, u)
        -- A settler goes with an escort if one is spare here.
        local settler = false
        for _k, o in ipairs(cargo) do
            if Rules.UNITS[o.type].settler then settler = true end
        end
        if settler and #cargo < Rules.BOAT_SPACE then
            local here = Core.unitsAt(s, u.i, ctx.owner)
            local defenders = 0
            for _k, o in ipairs(here) do
                if military(o) and not o.on then defenders = defenders + 1 end
            end
            for _k, o in ipairs(here) do
                if defenders > 1 and military(o) and not o.on then
                    o.on, o.mp, o.fort, o.role = u.id, 0, nil, "escort"
                    break
                end
            end
            cargo = Core.passengers(s, u)
        end
    end
    -- Where to?
    if #cargo > 0 then
        if not u.goal then
            local has_settler, has_army = false, false
            for _k, o in ipairs(cargo) do
                if Rules.UNITS[o.type].settler then has_settler = true end
                if o.role == "embark" then has_army = true end
            end
            local land_targets = {}
            if has_army and #ctx.enemy_cities > 0 then
                local best, bd
                for _k, e in ipairs(ctx.enemy_cities) do
                    local d = Map.distance(u.i, e.i)
                    if not ctx.home_masses[ctx.mass[e.i] or 0] and (not bd or d < bd) then best, bd = e, d end
                end
                if best then
                    for _k, n in ipairs(Map.neighbours(best.i)) do
                        if isLand(s, n) and not Core.cityAt(s, n) then table.insert(land_targets, n) end
                    end
                end
            elseif has_settler then
                local best, bv
                for i, v in pairs(ctx.sites) do
                    if not ctx.home_masses[ctx.mass[i] or 0] or not in_port then
                        local score = v - Map.distance(u.i, i) * 2
                        if not bv or score > bv then best, bv = i, score end
                    end
                end
                if best then table.insert(land_targets, best) end
            end
            -- a water tile next to the landing place
            local seas = {}
            for _k, l in ipairs(land_targets) do
                for _j, n in ipairs(Map.neighbours(l)) do
                    if not isLand(s, n) then table.insert(seas, n) end
                end
            end
            if #seas > 0 then
                u.goal = land_targets[1]
                u.seas = seas
            end
        end
        if u.goal then
            local dist = distMap(u.seas or {}, water)
            local moved = stepAlong(s, u, dist)
            if (dist[u.i] or 99) == 0 or not moved then
                -- land everyone next to the goal (or anywhere next to the boat)
                for _k, o in ipairs(Core.passengers(s, u)) do
                    local r = Core.reachable(s, o)
                    local spot
                    if r[u.goal] and r[u.goal].kind == "land" then spot = u.goal end
                    if not spot then
                        for i, info in pairs(r) do
                            if info.kind == "land" and (not spot or Map.distance(i, u.goal) < Map.distance(spot, u.goal)) then spot = i end
                        end
                    end
                    if spot and (dist[u.i] == 0 or Map.distance(spot, u.goal) <= 2) then
                        Core.move(s, o, spot)
                        o.role = o.role == "embark" and "attack" or nil
                        o.goal = Rules.UNITS[o.type].settler and spot or nil
                    end
                end
                if #Core.passengers(s, u) == 0 then u.goal, u.seas = nil, nil end
                if not moved and (dist[u.i] or 99) > 0 and #Core.passengers(s, u) > 0 then
                    -- stuck: try again with a new goal next turn
                    u.goal, u.seas = nil, nil
                end
            end
            return
        end
        if in_port then Core.skip(s, u) return end
    end
    -- Nothing aboard: wait in port for units marked to sail, else explore the sea.
    local waiting = {}
    for _k, o in ipairs(ctx.units) do
        if (o.role == "ship" or o.role == "embark") and not o.on and Core.cityAt(s, o.i) and Core.isCoastal(s, o.i) then
            table.insert(waiting, o.i)
        end
    end
    if #waiting > 0 then
        if not in_port or Core.unitsAt(s, u.i, ctx.owner)[1] == nil then
            stepAlong(s, u, distMap(waiting, water))
        end
        return
    end
    local frontier = seaFrontier(s, ctx)
    if #frontier > 0 and stepAlong(s, u, distMap(frontier, water)) then return end
    -- home
    local ports = {}
    for _k, c in ipairs(ctx.cities) do
        if Core.isCoastal(s, c.i) then table.insert(ports, c.i) end
    end
    if not in_port and #ports > 0 then stepAlong(s, u, distMap(ports, water)) end
end

local function doMilitary(s, ctx, u, garrison, again)
    if u.on and not isLand(s, u.i) then return end
    if u.on then return end
    local c = Core.cityAt(s, u.i)
    -- Defenders strike at good odds and stay put.
    if u.role == "defend" then
        u.fort = nil
        opportunist(s, ctx, u, 0.7)
        if Core.unitById(s, u.id) and u.mp > 0 then Core.fortify(s, u) end
        if not Core.unitById(s, u.id) then return end
        u.fort = true
        return
    end
    u.fort = nil
    if u.role == "attack" or u.role == "explore" or u.role == "escort" or not u.role then
        if opportunist(s, ctx, u, ctx.threshold + 0.1) then return end
    end
    local m = ctx.mass[u.i]
    if u.role == "explore" then
        local frontier = landFrontier(s, ctx, m)
        if #frontier > 0 and stepAlong(s, u, landDist(s, ctx, frontier, m)) then return end
        u.role = nil
    end
    if u.role == "escort" then
        -- guard the settlers it came with until they found a city, then join that city
        if c and c.owner == ctx.owner then
            u.role = "defend"
            Core.fortify(s, u)
            return
        end
        local near
        for _k, o in ipairs(ctx.units) do
            if Rules.UNITS[o.type].settler and Map.distance(o.i, u.i) <= 3 then near = o end
        end
        if near and near.i ~= u.i then stepAlong(s, u, landDist(s, ctx, { near.i }, m)) return end
        if not near then u.role = nil end
        if near then Core.skip(s, u) return end
    end
    if u.role == "attack" then
        local targets = {}
        for _k, e in ipairs(ctx.enemy_cities) do
            if ctx.mass[e.i] == m then table.insert(targets, e) end
        end
        if #targets == 0 then
            -- nothing to reach on this land: go overseas if there's a boat, else go home
            if ctx.overseas_target and ctx.p.techs.sailing then
                u.role = "embark"
            else
                u.role = nil
            end
        else
            local here = landDist(s, ctx, { u.i }, m)
            local best, bs
            for _k, e in ipairs(targets) do
                local d = here[e.i] or 99
                local _dd, ds = Core.defender(s, e.i, ctx.owner)
                local score = d * 2 + (ds or 0) * 2 - (s.players[e.owner].human and 1 or 0)
                if not bs or score < bs then best, bs = e, score end
            end
            local dist = landDist(s, ctx, { best.i }, m)
            if (dist[u.i] or 99) == 1 then
                -- next to it: attack when the odds are good enough (less choosy after a wait)
                u.waited = (u.waited or 0) + 1
                local need = u.waited > 5 and 0.4 or ctx.threshold
                local o = Core.odds(s, u, best.i)
                if not o then
                    Core.move(s, u, best.i) -- empty: walk in
                elseif o >= need then
                    Core.attack(s, u, best.i)
                else
                    Core.fortify(s, u)
                end
                return
            end
            u.waited = 0
            if not stepAlong(s, u, dist) then Core.skip(s, u) end
            return
        end
    end
    if u.role == "embark" then
        local ports = {}
        for _k, x in ipairs(ctx.cities) do
            if Core.isCoastal(s, x.i) and ctx.mass[x.i] == m then table.insert(ports, x.i) end
        end
        if #ports == 0 then u.role = nil
        elseif not (c and Core.isCoastal(s, u.i)) then
            stepAlong(s, u, landDist(s, ctx, ports, m))
            return
        else
            if Core.harbourBoat(s, u) then Core.board(s, u) else Core.skip(s, u) end
            return
        end
    end
    -- No role: a city short of defenders, else join the army, else stay home.
    local short = garrison[1]
    if short then
        local best, bd
        for k, x in ipairs(garrison) do
            local d = Map.distance(u.i, x.i)
            if ctx.mass[x.i] == m and (not bd or d < bd) then best, bd = k, d end
        end
        if best then
            local x = table.remove(garrison, best)
            if x.i == u.i then
                u.role = "defend"
                Core.fortify(s, u)
            else
                u.goal = x.i
                stepAlong(s, u, landDist(s, ctx, { x.i }, m))
                if u.i == x.i then u.role = "defend" Core.fortify(s, u) end
            end
            return
        end
    end
    -- At war: join the army, if there's an enemy city to march on (or sail to).
    if ctx.at_war and Rules.UNITS[u.type].attack >= 2 and not again then
        local reachable_target = false
        for _k, e in ipairs(ctx.enemy_cities) do
            if ctx.mass[e.i] == m then reachable_target = true break end
        end
        if reachable_target or (ctx.overseas_target and ctx.p.techs.sailing) then
            u.role = "attack"
            return doMilitary(s, ctx, u, garrison, true)
        end
    end
    if c and c.owner == ctx.owner then
        Core.fortify(s, u)
    else
        local homes = {}
        for _k, x in ipairs(ctx.cities) do
            if ctx.mass[x.i] == m then table.insert(homes, x.i) end
        end
        if #homes > 0 then stepAlong(s, u, landDist(s, ctx, homes, m)) end
    end
end

--- One whole turn for a computer side.
function Ai.play(s, owner)
    local p = s.players[owner]
    if not p or p.out or s.over then return end
    local ctx = survey(s, owner)
    research(s, ctx)
    local plan = planBuilds(s, ctx)
    -- Garrisons: each city keeps its best defenders (as many as it wants); others are free.
    local garrison = {}
    for _k, c in ipairs(ctx.cities) do
        local want = wantDefenders(s, ctx, c)
        local here = {}
        for _j, u in ipairs(ctx.units) do
            if u.i == c.i and military(u) and not u.on and u.role ~= "attack" and u.role ~= "embark" then
                table.insert(here, u)
            end
        end
        table.sort(here, function(a, b) return Core.defenceStrength(s, a) > Core.defenceStrength(s, b) end)
        for k, u in ipairs(here) do
            if k <= want then
                u.role = "defend"
            elseif u.role == "defend" then
                u.role = nil
            end
        end
        for _j = #here + 1, want do table.insert(garrison, c) end
    end
    -- An explorer, if wanted, from the free units.
    if plan.explore then
        for _k, u in ipairs(ctx.units) do
            if military(u) and not u.role and not u.on then
                u.role = "explore"
                plan.explore = false
                break
            end
        end
    end
    -- Move: boats first (so passengers can land), then settlers, then the rest.
    local order = {}
    for _k, u in ipairs(ctx.units) do table.insert(order, u) end
    local function rank(u)
        local ut = Rules.UNITS[u.type]
        if ut.sea then return 1 end
        if ut.settler then return 2 end
        if u.role == "defend" then return 3 end
        return 4
    end
    table.sort(order, function(a, b)
        local ra, rb = rank(a), rank(b)
        if ra ~= rb then return ra < rb end
        return a.id < b.id
    end)
    for _k, u in ipairs(order) do
        if Core.unitById(s, u.id) and not s.over and (u.mp > 0 or u.fort) and not u.work then
            local ut = Rules.UNITS[u.type]
            if ut.sea then
                doBoat(s, ctx, u)
            elseif ut.settler then
                doSettlers(s, ctx, u)
            else
                doMilitary(s, ctx, u, garrison)
            end
        end
    end
    -- Builds, after the moves (cities just founded choose too).
    ctx = survey(s, owner)
    plan = planBuilds(s, ctx)
    for _k, c in ipairs(ctx.cities) do
        local item = chooseBuild(s, ctx, c, plan)
        if item then Core.setBuild(s, c, item) end
    end
end

return Ai
