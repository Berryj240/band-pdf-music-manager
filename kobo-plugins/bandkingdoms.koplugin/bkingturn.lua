--[[--
Band Kingdoms: the order of play, pure Lua (0.12.0; moved out of the game screens bkinggame.lua / bkingonline.lua so
the Web Reader can run the same rules: whose go is next, the computer's goes, the end of a whole turn, and what to
settle at the start of someone's go). The screens only show what these say.

sidesFor(opts)            → the sides Core.new wants, from the New game choices
newWorld(opts, seed)      → a new game on this device
newOnlineWorld(max, seed) → a new online game: two people, the first is Northvale
passGo(s, Ai, warn)       → this person's go is over: the sides after them take theirs (the computer's at once, with
                            Ai = bkingai or nil), and after the last side every city grows and builds, until it's a
                            person's go again or the game is over. warn(...) is told if a computer turn fails.
passOnline(s)             → the same for an online game (two people, no computer)
startOfGo(s, me)          → {events, show_end, research, cities}: what happened since their last go, whether the
                            end of the game still has to be shown to them (now marked as told), whether a research
                            choice is needed, and their cities with nothing to build
onlineResult(s)           → the lobby's result {winner = name | nil, reason "turns" | "conquest"} once the game is over
]]

local Core = require("bkingcore")
local Rules = require("bkingrules")

local M = {}

--- opts = {sides = {"person", "computer" | "person" | "none", …} (3), names = {…}, difficulty, turns}
function M.sidesFor(opts)
    local list = {}
    local people = 0
    for k = 1, 3 do
        if opts.sides[k] == "person" then people = people + 1 end
    end
    for k = 1, 3 do
        local kind = opts.sides[k]
        if kind == "person" or kind == "computer" then
            -- a lone person stays "you"; names only matter when people share the device
            table.insert(list, { kind = kind, name = (kind == "person" and people > 1) and (opts.names or {})[k] or nil })
        end
    end
    return list
end

function M.newWorld(opts, seed)
    return Core.new{ seed = seed, sides = M.sidesFor(opts), difficulty = opts.difficulty, max_turns = opts.turns }
end

function M.newOnlineWorld(max_turns, seed)
    return Core.new{ seed = seed, sides = { { kind = "person" }, { kind = "person" } },
        difficulty = "normal", max_turns = tonumber(max_turns) or Rules.MAX_TURNS }
end

function M.passGo(s, Ai, warn)
    if s.over then return end
    local cur = s.current or 1
    for _guard = 1, 3 * (#s.players + 1) do
        cur = cur + 1
        if cur > #s.players then
            Core.endTurn(s)
            cur = 1
        end
        if s.over then break end
        local p = s.players[cur]
        if not p.out then
            if p.human then break end
            if Ai then
                local ok, err = pcall(Ai.play, s, cur)
                if not ok and warn then warn("Band Kingdoms: computer turn failed for side", cur, err) end
            end
            if s.over then break end
        end
    end
    -- Game over: the go stays with whoever ended it, so they're told first.
    if not s.over then s.current = cur end
end

function M.passOnline(s)
    if s.over then return end
    local cur = s.current or 1
    for _guard = 1, 2 * (#s.players + 1) do
        cur = cur + 1
        if cur > #s.players then
            Core.endTurn(s)
            cur = 1
        end
        if s.over or not s.players[cur].out then break end
    end
    if not s.over then s.current = cur end
end

function M.startOfGo(s, me)
    Core.standingOrders(s, me)
    local out = { events = Core.takeNews(s, me) or {}, show_end = false, research = false, cities = {} }
    if s.over and not (s.over.told and s.over.told[me]) then
        s.over.told = s.over.told or {}
        s.over.told[me] = true
        out.show_end = true
    end
    if not s.over then
        out.research = not s.players[me].research and #Core.techOptions(s, me) > 0 and #s.cities > 0
        for _k, c in ipairs(s.cities) do
            if c.owner == me and not c.build then table.insert(out.cities, c) end
        end
    end
    return out
end

function M.onlineResult(s)
    if not s.over then return nil end
    local w = s.over.winner and s.players[s.over.winner] and s.players[s.over.winner].name or nil
    return { winner = w, reason = s.over.reason == "turns" and "turns" or "conquest" }
end

return M
