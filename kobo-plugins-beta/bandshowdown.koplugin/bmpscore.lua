--[[--
Mouthpiece Showdown's rules. Pure Lua (no KOReader modules), so they can be tested on their own.

A game (saved as a plain table, ids only):
    { deck = deck id (bmpscards DECKS), you = {card ids, top first}, kobo = {…}, pot = {…},
      turn = "you" | "kobo",          -- who picks the category for the next round
      phase = "choose" | "reveal" | "over",
      rounds = n, max_rounds = nil | n,
      last = { you = id, kobo = id, cat = key, result = "you" | "kobo" | "tie" } (after a round),
      winner = "you" | "kobo" | "draw" (when over) }

A round: both top cards are played; whoever's turn it is picks a category; the better value wins both
cards (and the middle pile) to the bottom of the winner's pile, and the winner picks next. A tie puts both
cards in the middle pile and the other player picks next (0.4.0, John: the chooser used to keep the pick, which
gave whoever started a big edge in decks of very alike cards). Price: the cheaper wins. A value that isn't
published (a Bach rim, a Warburton throat) loses to any number; two of them tie. Cup depth compares grades
1..5 (deeper wins).
The game ends when one side has every card (or neither has a card left), or after max_rounds rounds
(most cards wins; the middle pile doesn't count). Simulated (9 Dec 2026): a whole game averages ~58 rounds
and can pass 300, so the game screen starts short games (SHORT_ROUNDS) unless the player chooses otherwise.
]]

local Cards = require("bmpscards")

local M = {}

M.SHORT_ROUNDS = 30   -- "Short game" (the default): most cards after this many rounds

local CAT = {}
for _i, c in ipairs(Cards.CATEGORIES) do CAT[c.key] = c end
M.CAT = CAT

--- The value used to compare (a number), or nil when it isn't published.
function M.value(card, key)
    return card[key]
end

--- How a value is shown on the card.
function M.show(card, key)
    local v = M.value(card, key)
    if v == nil then return "not published" end
    if key == "depth" then return Cards.DEPTHS[v] or "?" end
    if key == "price" then return "£" .. tostring(v) end
    return string.format("%.2f mm", v)
end

--- 1 if card a beats card b on this category, -1 if b beats a, 0 for a tie.
function M.compare(a, b, key)
    local va, vb = M.value(a, key), M.value(b, key)
    if va == nil and vb == nil then return 0 end
    if va == nil then return -1 end
    if vb == nil then return 1 end
    if va == vb then return 0 end
    local high = CAT[key].high
    if (va > vb) == high then return 1 end
    return -1
end

local function shuffle(t, rnd)
    for i = #t, 2, -1 do
        local j = rnd(i)
        t[i], t[j] = t[j], t[i]
    end
    return t
end

M.DEFAULT_DECK = "all"

--- A new game: the deck shuffled and dealt one at a time; you pick first. An odd number of cards leaves
-- the last one out. rnd(n) → a whole number 1..n (math.random by default).
function M.newGame(max_rounds, rnd, deck)
    rnd = rnd or math.random
    if not Cards.DECK_BY_ID[deck] then deck = M.DEFAULT_DECK end
    local ids = Cards.deckIds(deck)
    shuffle(ids, rnd)
    if #ids % 2 == 1 then table.remove(ids) end
    local g = { deck = deck, you = {}, kobo = {}, pot = {}, turn = "you", phase = "choose", rounds = 0,
                max_rounds = max_rounds }
    for i, id in ipairs(ids) do
        table.insert(i % 2 == 1 and g.you or g.kobo, id)
    end
    return g
end

local function isList(t)
    if type(t) ~= "table" then return false end
    for _i, id in ipairs(t) do
        if not Cards.BY_ID[id] then return false end
    end
    return true
end

--- A saved game that can be carried on (every id known, each card once, the fields right).
function M.valid(g)
    if type(g) ~= "table" then return false end
    -- games from before the decks (0.2.x) have no deck: start again
    local deck_ids = Cards.deckIds(g.deck)
    if not deck_ids then return false end
    local in_deck = {}
    for _i, id in ipairs(deck_ids) do in_deck[id] = true end
    if not (isList(g.you) and isList(g.kobo) and isList(g.pot)) then return false end
    if g.turn ~= "you" and g.turn ~= "kobo" then return false end
    if g.phase ~= "choose" and g.phase ~= "reveal" and g.phase ~= "over" then return false end
    if type(g.rounds) ~= "number" then return false end
    local seen, n = {}, 0
    for _k, list in ipairs({ g.you, g.kobo, g.pot }) do
        for _i, id in ipairs(list) do
            if seen[id] or not in_deck[id] then return false end
            seen[id] = true
            n = n + 1
        end
    end
    -- A deck changed by an update: start again rather than play with missing cards.
    return n == #deck_ids - (#deck_ids % 2)
end

function M.card(id) return Cards.BY_ID[id] end

--- The top card of a side, or nil.
function M.top(g, side)
    local id = g[side][1]
    return id and Cards.BY_ID[id]
end

--- Play a round on category key (the chooser is g.turn). Changes g; returns the result
-- ("you" | "kobo" | "tie").
function M.play(g, key)
    assert(g.phase == "choose", "not choosing")
    assert(CAT[key], "unknown category")
    local yid, kid = table.remove(g.you, 1), table.remove(g.kobo, 1)
    assert(yid and kid, "no card to play")
    local r = M.compare(Cards.BY_ID[yid], Cards.BY_ID[kid], key)
    local result = r > 0 and "you" or (r < 0 and "kobo" or "tie")
    if result == "tie" then
        table.insert(g.pot, yid)
        table.insert(g.pot, kid)
        g.turn = g.turn == "you" and "kobo" or "you"   -- a draw passes the pick over
    else
        local pile = g[result]
        -- the winner's own card first, then the loser's, then the middle pile in the order it built up
        local mine, theirs = result == "you" and yid or kid, result == "you" and kid or yid
        table.insert(pile, mine)
        table.insert(pile, theirs)
        for _i, id in ipairs(g.pot) do table.insert(pile, id) end
        g.pot = {}
        g.turn = result
    end
    g.rounds = g.rounds + 1
    g.last = { you = yid, kobo = kid, cat = key, result = result }
    g.phase = "reveal"
    M.checkOver(g)
    return result
end

--- Sets phase "over" and winner when the game has finished.
function M.checkOver(g)
    local ny, nk = #g.you, #g.kobo
    local over = ny == 0 or nk == 0 or (g.max_rounds and g.rounds >= g.max_rounds)
    if not over then return false end
    g.phase = "over"
    if ny == nk then g.winner = "draw"
    elseif ny > nk then g.winner = "you"
    else g.winner = "kobo" end
    return true
end

--- After a round has been seen: on to the next.
function M.next(g)
    if g.phase == "reveal" then g.phase = "choose" end
end

--- How often this card beats the rest of the deck on a category (0..1), counting a tie as half.
function M.strength(card, key, deck)
    local score, n = 0, 0
    for _i, other in ipairs(Cards.deckCards(deck)) do
        if other.id ~= card.id then
            local r = M.compare(card, other, key)
            score = score + (r > 0 and 1 or (r == 0 and 0.5 or 0))
            n = n + 1
        end
    end
    return n > 0 and score / n or 0
end

--- The computer's choice for its card: "clever" takes the category where its card is strongest
-- against the whole deck (it can't see your card); "easy" picks any category.
function M.computerChoice(card, level, rnd, deck)
    rnd = rnd or math.random
    local cats = Cards.CATEGORIES
    if level == "easy" then return cats[rnd(#cats)].key end
    local best, best_s = nil, -1
    for _i, c in ipairs(cats) do
        local s = M.strength(card, c.key, deck)
        if s > best_s then best, best_s = c.key, s end
    end
    return best
end

return M
