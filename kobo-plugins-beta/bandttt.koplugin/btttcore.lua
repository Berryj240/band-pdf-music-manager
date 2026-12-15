--[[--
Band Noughts and Crosses: Noughts and crosses rules, pure Lua (tested with KOReader's LuaJIT).

A board is 9 characters, squares 1-9 reading left to right, top to bottom:
"." empty, "X", "O". X always goes first. The same board is the "state" sent to the
band website in a two-player game: { b = "X.O......" }.
]]

local Core = {}

Core.EMPTY = "........."
Core.LINES = {
    { 1, 2, 3 }, { 4, 5, 6 }, { 7, 8, 9 },
    { 1, 4, 7 }, { 2, 5, 8 }, { 3, 6, 9 },
    { 1, 5, 9 }, { 3, 5, 7 },
}

function Core.valid(b)
    return type(b) == "string" and #b == 9 and not b:find("[^%.XO]")
end

function Core.at(b, i) return b:sub(i, i) end

function Core.count(b, mark)
    local n = 0
    for c in b:gmatch(mark == "." and "%." or mark) do n = n + 1 end
    return n
end

--- Whose turn: "X" or "O" (X starts).
function Core.turn(b)
    return Core.count(b, "X") <= Core.count(b, "O") and "X" or "O"
end

--- "X" / "O" and the winning line, or nil.
function Core.winner(b)
    for _, l in ipairs(Core.LINES) do
        local a = b:sub(l[1], l[1])
        if a ~= "." and a == b:sub(l[2], l[2]) and a == b:sub(l[3], l[3]) then
            return a, l
        end
    end
    return nil
end

function Core.full(b) return not b:find("%.") end

--- nil (still going), or { winner = "X" | "O" | nil (draw), line = {..} }.
function Core.result(b)
    local w, line = Core.winner(b)
    if w then return { winner = w, line = line } end
    if Core.full(b) then return { winner = nil } end
    return nil
end

--- Is putting the next mark on square i allowed?
function Core.can_play(b, i)
    return Core.valid(b) and not Core.result(b) and type(i) == "number" and i >= 1 and i <= 9 and b:sub(i, i) == "."
end

function Core.play(b, i)
    local m = Core.turn(b)
    return b:sub(1, i - 1) .. m .. b:sub(i + 1)
end

--- Is `after` exactly one legal move on from `before`? (Checks a board from the website.)
function Core.one_move_after(before, after)
    if not (Core.valid(before) and Core.valid(after)) or Core.result(before) then return false end
    local diff, at = 0, nil
    for i = 1, 9 do
        if before:sub(i, i) ~= after:sub(i, i) then diff = diff + 1; at = i end
    end
    return diff == 1 and before:sub(at, at) == "." and after:sub(at, at) == Core.turn(before)
end

--- Score for the player to move: +1 win, 0 draw, -1 loss (with perfect play). Memoised.
local memo = {}
local function score(b)
    local key = b
    if memo[key] ~= nil then return memo[key] end
    local r = Core.result(b)
    local s
    if r then
        -- The player who just moved made the result; the player "to move" is the other one.
        s = r.winner and -1 or 0
    else
        s = -2
        for i = 1, 9 do
            if b:sub(i, i) == "." then
                local v = -score(Core.play(b, i))
                if v > s then s = v end
            end
        end
    end
    memo[key] = s
    return s
end
Core.score = score

--[[--
The Kobo's move. strength: "easy" | "medium" | "best". random(n) → 1..n (default math.random).
- best: never loses (picks at random among the best squares).
- medium: plays the best most of the time, but now and then just a sensible square.
- easy: takes a win or blocks one if it sees it straight away, otherwise anywhere.
]]
function Core.computer_move(b, strength, random)
    random = random or math.random
    local free = {}
    for i = 1, 9 do if b:sub(i, i) == "." then free[#free + 1] = i end end
    if #free == 0 then return nil end
    local me = Core.turn(b)
    local them = me == "X" and "O" or "X"
    local function wins_for(mark)
        for _, i in ipairs(free) do
            local t = b:sub(1, i - 1) .. mark .. b:sub(i + 1)
            if Core.winner(t) == mark then return i end
        end
    end
    if strength == "easy" then
        local w = wins_for(me)
        if w and random() < 0.8 then return w end
        local block = wins_for(them)
        if block and random() < 0.6 then return block end
        return free[random(#free)]
    end
    if strength == "medium" and random() < 0.3 then
        local w = wins_for(me) or wins_for(them)
        if w then return w end
        return free[random(#free)]
    end
    local best, best_s = {}, -2
    for _, i in ipairs(free) do
        local s = -score(Core.play(b, i))
        if s > best_s then best, best_s = { i }, s
        elseif s == best_s then best[#best + 1] = i end
    end
    return best[random(#best)]
end

return Core
