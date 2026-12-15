--[[--
Band Hangman: pure logic (no KOReader modules), so it can be tested with plain Lua.

A game is a plain table, saved as it is:
    { word = "SOUSAPHONE", hint = "Instrument", guessed = "AEOS" }
Only A–Z are guessed; spaces and hyphens in a word are shown from the start.
]]

local M = {}

M.MAX_WRONG = 6   -- head, body, two arms, two legs

local function upper_letters(s)
    return (tostring(s or ""):upper():gsub("[^A-Z %-]", ""))
end

--- A new game for a word list entry {w = "...", h = "..."}.
function M.new(entry)
    return { word = upper_letters(entry.w), hint = entry.h, guessed = "" }
end

--- A saved game we can carry on with (anything else is thrown away).
function M.valid(g)
    return type(g) == "table" and type(g.word) == "string" and g.word:match("[A-Z]") ~= nil
        and g.word == upper_letters(g.word) and type(g.guessed) == "string"
        and g.guessed:match("^[A-Z]*$") ~= nil
end

function M.has_guessed(g, letter)
    return g.guessed:find(letter, 1, true) ~= nil
end

--- Guess a letter. Returns "hit", "miss", "already" or "over" (game finished / not a letter).
function M.guess(g, letter)
    letter = tostring(letter or ""):upper()
    if not letter:match("^[A-Z]$") or M.is_over(g) then return "over" end
    if M.has_guessed(g, letter) then return "already" end
    g.guessed = g.guessed .. letter
    return g.word:find(letter, 1, true) and "hit" or "miss"
end

--- Letters guessed that aren't in the word, in the order guessed.
function M.wrong_letters(g)
    local out = {}
    for c in g.guessed:gmatch(".") do
        if not g.word:find(c, 1, true) then table.insert(out, c) end
    end
    return out
end

function M.wrong_count(g)
    return #M.wrong_letters(g)
end

function M.is_won(g)
    for c in g.word:gmatch("[A-Z]") do
        if not M.has_guessed(g, c) then return false end
    end
    return true
end

function M.is_lost(g)
    return not M.is_won(g) and M.wrong_count(g) >= M.MAX_WRONG
end

function M.is_over(g)
    return M.is_won(g) or M.wrong_count(g) >= M.MAX_WRONG
end

--- The word as shown: "_ O U _ A _ _ O _ E" (spaces between letters, wider gaps between words).
-- reveal = true shows every letter (after losing).
function M.masked(g, reveal)
    local parts = {}
    for c in g.word:gmatch(".") do
        if c == " " then
            table.insert(parts, " ")
        elseif c == "-" then
            table.insert(parts, "-")
        elseif reveal or M.has_guessed(g, c) then
            table.insert(parts, c)
        else
            table.insert(parts, "_")
        end
    end
    return table.concat(parts, " ")
end

--[[--
Pick a word list entry, avoiding the recent ones (a list of words, newest last).
rand(n) returns 1..n (math.random by default). Returns entry, index.
]]
function M.pick(words, recent, rand)
    rand = rand or math.random
    local avoid = {}
    for _, w in ipairs(recent or {}) do avoid[w] = true end
    local choices = {}
    for i, e in ipairs(words) do
        if not avoid[upper_letters(e.w)] then table.insert(choices, i) end
    end
    if #choices == 0 then
        for i = 1, #words do table.insert(choices, i) end
    end
    local i = choices[rand(#choices)]
    return words[i], i
end

--- Add a word to the recent list, keeping the newest `keep` (most of the list, so words rarely repeat).
function M.remember(recent, word, keep)
    recent = type(recent) == "table" and recent or {}
    table.insert(recent, word)
    while #recent > keep do table.remove(recent, 1) end
    return recent
end

return M
