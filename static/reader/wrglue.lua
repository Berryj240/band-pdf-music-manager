--[[
The Web Reader's Lua side for Band Chat & Games (9 Dec 2026).

The games' RULES are the Kobo plugins' own plain Lua files (bchesscore.lua, bdrcore.lua, bhangcore.lua…), run here
unchanged in wasmoon (Lua 5.4). This file is everything else the browser needs around them:

  - `bit`: LuaJIT's bit library (Band Chess uses it), done with Lua 5.4's own operators, 32-bit and signed as LuaJIT's.
  - JSON: wasmoon hands JavaScript objects to Lua as proxies, not tables, so game states cross as JSON text.
  - __wr_call(name, json): calls WR[name](table.unpack(args)) and returns its answer as JSON text.
  - __wr_think_start(name, json, seconds) / __wr_think_step(): a computer player's search run in short slices (as
    the Kobos' bdrthink.lua does), so the screen keeps going while it thinks. __wr_now() is set by games.js.
  - WR.*: small "glue" per game that asks the rules for what a screen needs (the board, legal moves, the result).
    Never rules of its own: anything that decides the game is the Kobo plugin's code.

games.js loads this once into the engine, after gettext/unpack shims and before any game.
]]

-- ------------------------------------------------------------------ bit (LuaJIT's, for Band Chess)
package.preload["bit"] = function()
    local function n32(x)
        x = math.tointeger(x) or math.floor(x)
        x = x & 0xFFFFFFFF
        if x >= 0x80000000 then x = x - 0x100000000 end
        return x
    end
    local M = {}
    M.tobit = n32
    function M.band(a, b, ...)
        local r = n32(a) & n32(b)
        for _, v in ipairs({...}) do r = r & n32(v) end
        return n32(r)
    end
    function M.bor(a, b, ...)
        local r = n32(a) | n32(b)
        for _, v in ipairs({...}) do r = r | n32(v) end
        return n32(r)
    end
    function M.bxor(a, b, ...)
        local r = n32(a) ~ n32(b)
        for _, v in ipairs({...}) do r = r ~ n32(v) end
        return n32(r)
    end
    function M.bnot(a) return n32(~n32(a)) end
    function M.lshift(a, k) return n32((n32(a) & 0xFFFFFFFF) << (n32(k) & 31)) end
    function M.rshift(a, k) return n32((n32(a) & 0xFFFFFFFF) >> (n32(k) & 31)) end
    function M.arshift(a, k) return n32(n32(a) >> (n32(k) & 31)) end -- 64-bit sign copies fill the top
    function M.tohex(a, w) return string.format("%0" .. (w or 8) .. "x", n32(a) & 0xFFFFFFFF) end
    return M
end

-- ------------------------------------------------------------------ JSON
local Json = {}
do
    local esc = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
    local function str(s)
        return '"' .. s:gsub('[%c"\\]', function(c) return esc[c] or string.format("\\u%04x", c:byte()) end) .. '"'
    end
    local function enc(v, out)
        local t = type(v)
        if v == nil or t == "function" or t == "userdata" then out[#out + 1] = "null"
        elseif t == "boolean" then out[#out + 1] = tostring(v)
        elseif t == "number" then
            if v ~= v or v == math.huge or v == -math.huge then out[#out + 1] = "null"
            elseif math.type(v) == "integer" then out[#out + 1] = tostring(v)
            elseif v == math.floor(v) and math.abs(v) < 2 ^ 53 then out[#out + 1] = string.format("%d", v)
            else out[#out + 1] = string.format("%.14g", v) end
        elseif t == "string" then out[#out + 1] = str(v)
        else
            local n, count = #v, 0
            for _ in pairs(v) do count = count + 1 end
            if count == n then          -- an array (an empty table too)
                out[#out + 1] = "["
                for i = 1, n do if i > 1 then out[#out + 1] = "," end enc(v[i], out) end
                out[#out + 1] = "]"
            else
                out[#out + 1] = "{"
                local first = true
                for k, x in pairs(v) do
                    if type(x) ~= "function" then
                        if not first then out[#out + 1] = "," end
                        first = false
                        out[#out + 1] = str(tostring(k)); out[#out + 1] = ":"; enc(x, out)
                    end
                end
                out[#out + 1] = "}"
            end
        end
    end
    function Json.encode(v) local out = {}; enc(v, out); return table.concat(out) end

    local function decode(s)
        local i = 1
        local function ws() i = s:find("[^ \t\r\n]", i) or #s + 1 end
        local val
        local function err(what) error("JSON: " .. what .. " at " .. i, 0) end
        local function string_()
            local out, j = {}, i + 1
            while true do
                local c = s:sub(j, j)
                if c == "" then err("unfinished text") end
                if c == '"' then i = j + 1; return table.concat(out) end
                if c == "\\" then
                    local e = s:sub(j + 1, j + 1)
                    local map = { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }
                    if e == "u" then
                        local cp = tonumber(s:sub(j + 2, j + 5), 16) or 63
                        if cp >= 0xD800 and cp <= 0xDBFF and s:sub(j + 6, j + 7) == "\\u" then
                            local lo = tonumber(s:sub(j + 8, j + 11), 16) or 0xDC00
                            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                            j = j + 6
                        end
                        out[#out + 1] = utf8.char(cp)
                        j = j + 6
                    else
                        out[#out + 1] = map[e] or e
                        j = j + 2
                    end
                else
                    local k = s:find('["\\]', j) or #s + 1
                    out[#out + 1] = s:sub(j, k - 1)
                    j = k
                end
            end
        end
        function val()
            ws()
            local c = s:sub(i, i)
            if c == "{" then
                i = i + 1; local t = {}
                ws(); if s:sub(i, i) == "}" then i = i + 1; return t end
                while true do
                    ws(); if s:sub(i, i) ~= '"' then err("a name") end
                    local k = string_(); ws()
                    if s:sub(i, i) ~= ":" then err("':'") end
                    i = i + 1
                    t[k] = val(); ws()
                    local d = s:sub(i, i); i = i + 1
                    if d == "}" then return t end
                    if d ~= "," then err("',' or '}'") end
                end
            elseif c == "[" then
                i = i + 1; local t = {}
                ws(); if s:sub(i, i) == "]" then i = i + 1; return t end
                while true do
                    t[#t + 1] = val(); ws()
                    local d = s:sub(i, i); i = i + 1
                    if d == "]" then return t end
                    if d ~= "," then err("',' or ']'") end
                end
            elseif c == '"' then return string_()
            elseif s:sub(i, i + 3) == "true" then i = i + 4; return true
            elseif s:sub(i, i + 4) == "false" then i = i + 5; return false
            elseif s:sub(i, i + 3) == "null" then i = i + 4; return nil
            else
                local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
                if not num or num == "" then err("a value") end
                i = i + #num
                return math.tointeger(tonumber(num)) or tonumber(num)
            end
        end
        local v = val()
        return v
    end
    Json.decode = decode
end
__wr_json = Json

WR = WR or {}

function __wr_call(name, args_json)
    local f = WR[name]
    if not f then return Json.encode({ error = "no " .. tostring(name) }) end
    local args = Json.decode(args_json or "[]") or {}
    local ok, res = pcall(f, table.unpack(args, 1, #args))
    if not ok then return Json.encode({ error = tostring(res) }) end
    return Json.encode(res)
end

-- ------------------------------------------------------------------ thinking in slices
local job = nil
function __wr_think_start(name, args_json, seconds)
    local f = WR[name]
    local args = Json.decode(args_json or "[]") or {}
    local started = __wr_now()
    local slice_start = started
    local opts = {
        yield = function() if __wr_now() - slice_start >= 0.04 then coroutine.yield() end end,
        deadline = function() return __wr_now() - started >= (seconds or 5) end,
    }
    job = { co = coroutine.create(function() return f(opts, table.unpack(args, 1, #args)) end),
            set_slice = function() slice_start = __wr_now() end }
end
-- One slice: returns JSON {state = "run"} or {state = "done", result = ...} or {state = "error", error = "..."}.
function __wr_think_step()
    if not job then return Json.encode({ state = "error", error = "nothing to think about" }) end
    job.set_slice()
    local ok, res = coroutine.resume(job.co)
    if not ok then job = nil; return Json.encode({ state = "error", error = tostring(res) }) end
    if coroutine.status(job.co) == "dead" then job = nil; return Json.encode({ state = "done", result = res }) end
    return Json.encode({ state = "run" })
end
function __wr_think_stop() job = nil end

-- ------------------------------------------------------------------ Chess (bchesscore.lua, bchessai.lua)
do
    local function core() return require("bchesscore") end
    local function letter(C, p)
        if p == 0 then return "." end
        local l = C.LETTER[C.kind_of(p)]
        return C.color_of(p) == C.WHITE and l:upper() or l
    end
    local function rec_of(r)
        return { start = type(r) == "table" and type(r.start) == "string" and r.start or nil,
                 moves = type(r) == "table" and type(r.moves) == "table" and r.moves or {} }
    end
    -- What the screen needs: board (64 letters, a1 b1 … h8; "." empty), side to move, legal moves (UCI),
    -- check, status (nil or {result, reason}), every move in standard notation, the last move.
    function WR.chess_view(r)
        local C = core()
        local rec = rec_of(r)
        local rp, err = C.replay(rec)
        if not rp then return { err = tostring(err) } end
        local pos = rp.pos
        local board = {}
        for rank = 0, 7 do
            for file = 0, 7 do board[#board + 1] = letter(C, pos.b[rank * 16 + file]) end
        end
        local legal = {}
        for _, m in ipairs(pos:legal_moves()) do legal[#legal + 1] = C.uci(m) end
        local start_board = {}
        for rank = 0, 7 do
            for file = 0, 7 do start_board[#start_board + 1] = letter(C, rp.start.b[rank * 16 + file]) end
        end
        return { board = table.concat(board), start = table.concat(start_board),
                 side = pos.side == C.WHITE and "w" or "b", legal = legal,
                 check = pos:in_check() and true or false, status = C.status(pos, rp.hashes),
                 sans = rp.sans, last = rec.moves[#rec.moves] }
    end
    function WR.chess_valid(r) return core().valid_record(r) and core().replay(rec_of(r)) ~= nil end
    function WR.chess_levels()
        local out = {}
        for i, L in ipairs(require("bchessai").LEVELS) do out[i] = L.name end
        return { levels = out, default = require("bchessai").DEFAULT_LEVEL }
    end
    function WR.chess_think_seconds(level)
        local AI = require("bchessai")
        local L = AI.LEVELS[level] or AI.LEVELS[AI.DEFAULT_LEVEL]
        return L.think or 5
    end
    -- The computer's move (UCI) for the side to move, at a level (the Lua settings; no Stockfish here).
    function WR.chess_think(opts, r, level)
        local C, AI = core(), require("bchessai")
        local rp = C.replay(rec_of(r))
        if not rp then return { err = "not a game" } end
        local L = AI.LEVELS[level] or AI.LEVELS[AI.DEFAULT_LEVEL]
        local m, info = AI.choose(rp.pos:copy(), { depth = L.depth, noise = L.noise, blunder = L.blunder,
            history = rp.hashes, yield = opts.yield, deadline = opts.deadline })
        return { uci = m and C.uci(m) or nil, depth = info and info.depth }
    end
end

-- ------------------------------------------------------------------ Draughts (bdrcore.lua)
do
    local function core() return require("bdrcore") end
    local function rec_of(r)
        return { moves = type(r) == "table" and type(r.moves) == "table" and r.moves or {},
                 must = not (type(r) == "table" and r.must == false) }
    end
    -- board (64 letters, row 0 at the top), side, legal moves [{path = {...}, caps = n}], status, counts, last.
    function WR.dr_view(r)
        local C = core()
        local rec = rec_of(r)
        local rp, err = C.replay(rec)
        if not rp then return { err = tostring(err) } end
        local pos = rp.pos
        local legal = {}
        for _, m in ipairs(C.legal(pos, rec.must)) do legal[#legal + 1] = { path = m.path, caps = #m.caps } end
        local jumps = {}
        for _, m in ipairs(C.jumps(pos)) do jumps[#jumps + 1] = m.path[1] end
        local bm, bk = C.count(pos, "b")
        local wm, wk = C.count(pos, "w")
        local last = rp.moves[#rp.moves]
        return { board = table.concat(pos.b), side = pos.side, legal = legal, jumps = jumps, must = rec.must,
                 status = C.status(pos, rec.must), count = { b = { bm, bk }, w = { wm, wk } },
                 last = last and last.path or nil, moves = #rec.moves }
    end
    function WR.dr_levels()
        local out = {}
        for i, L in ipairs(core().LEVELS) do out[i] = L.name end
        return { levels = out, default = core().DEFAULT_LEVEL }
    end
    function WR.dr_think_seconds(level)
        local C = core()
        local L = C.LEVELS[level] or C.LEVELS[C.DEFAULT_LEVEL]
        return L.think or 4
    end
    function WR.dr_think(opts, r, level)
        local C = core()
        local rec = rec_of(r)
        local rp = C.replay(rec)
        if not rp then return { err = "not a game" } end
        local L = C.LEVELS[level] or C.LEVELS[C.DEFAULT_LEVEL]
        local m = C.choose(rp.pos, { depth = L.depth, noise = L.noise, blunder = L.blunder, must = rec.must,
            yield = opts.yield, deadline = opts.deadline })
        return { move = m and C.move_text(m) or nil }
    end
end

-- ------------------------------------------------------------------ Hangman (bhangcore.lua, bhangwords.lua)
do
    local function core() return require("bhangcore") end
    local function view(g)
        local H = core()
        return { word = g.word, hint = g.hint, guessed = g.guessed, masked = H.masked(g), shown = H.masked(g, true),
                 wrong = H.wrong_letters(g), won = H.is_won(g), lost = H.is_lost(g), over = H.is_over(g),
                 max = H.MAX_WRONG }
    end
    -- A new word from the band word list, avoiding the recent ones (kept by the screen, as the Kobo keeps them).
    function WR.hang_new(recent)
        local H, Words = core(), require("bhangwords")
        recent = type(recent) == "table" and recent or {}
        local e = H.pick(Words, recent)
        local g = H.new(e)
        recent = H.remember(recent, g.word, math.max(1, math.min(#Words - 10, 120)))
        return { game = { word = g.word, hint = g.hint, guessed = g.guessed }, recent = recent }
    end
    function WR.hang_view(g)
        if not core().valid(g) then return { err = "not a game" } end
        return view(g)
    end
    -- A letter guessed: the game afterwards and "hit" / "miss" / "already" / "over".
    function WR.hang_guess(g, letter)
        local H = core()
        if not H.valid(g) then return { err = "not a game" } end
        local r = H.guess(g, letter)
        return { game = { word = g.word, hint = g.hint, guessed = g.guessed }, result = r, view = view(g) }
    end
    function WR.hang_random()
        local H, Words = core(), require("bhangwords")
        local e = H.pick(Words, {})
        return { word = H.new(e).word, hint = e.h }
    end
end

-- ------------------------------------------------------------------ Mouthpiece Showdown (bmpscards, bmpscore, bmpsdraw)
-- The game state is bmpscore's own table (ids only), crossing as JSON; the screen asks for cards to show and the
-- drawing's outline (bmpsdraw.profile sampled every half millimetre), so no rule or measurement lives here.
do
    local function cards() return require("bmpscards") end
    local function core() return require("bmpscore") end
    local function cardView(id)
        local Cards, Core = cards(), core()
        local c = Cards.BY_ID[id]
        if not c then return nil end
        local inst = Cards.INSTRUMENTS[c.inst]
        local rows = {}
        for _i, cat in ipairs(Cards.CATEGORIES) do
            rows[#rows + 1] = { key = cat.key, name = cat.name, value = Core.show(c, cat.key), low = not cat.high,
                                missing = Core.value(c, cat.key) == nil }
        end
        local D = require("bmpsdraw")
        local p = D.profile(c)
        local pts, x = {}, 0
        while x <= p.length + 1e-9 do
            local ri, ro = p.r(x)
            if ri then pts[#pts + 1] = { math.floor(x * 100 + 0.5) / 100, math.floor(ri * 100 + 0.5) / 100,
                                         math.floor(ro * 100 + 0.5) / 100 } end
            x = x + 0.5
        end
        return { id = c.id, model = c.model, nick = c.nick, maker = c.maker, inst = inst and inst.name or "?",
                 rows = rows, draw = pts, length = p.length }
    end
    function WR.sd_meta()
        local Cards, Core, D = cards(), core(), require("bmpsdraw")
        local decks = {}
        for _i, d in ipairs(Cards.DECKS) do
            local n = #Cards.deckIds(d.id)
            decks[#decks + 1] = { id = d.id, name = d.name, count = n - n % 2 }
        end
        local cats = {}
        for _i, c in ipairs(Cards.CATEGORIES) do cats[#cats + 1] = { key = c.key, name = c.name, high = c.high } end
        return { decks = decks, cats = cats, short = Core.SHORT_ROUNDS, default_deck = Core.DEFAULT_DECK,
                 sources = Cards.SOURCES, max_length = D.MAX_LENGTH, max_width = D.MAX_WIDTH }
    end
    function WR.sd_new(short, deck)
        local Core = core()
        return Core.newGame(short and Core.SHORT_ROUNDS or nil, nil, deck)
    end
    function WR.sd_valid(g) return core().valid(g) end
    function WR.sd_card(id) return cardView(id) end
    -- A round played on key by whoever's turn it is: the game afterwards.
    function WR.sd_play(g, key)
        local Core = core()
        if not Core.valid(g) then return { err = "not a game" } end
        if g.phase ~= "choose" then return { err = "not choosing" } end
        Core.play(g, key)
        return { game = g }
    end
    function WR.sd_next(g)
        core().next(g)
        return { game = g }
    end
    function WR.sd_computer(g, level)
        local Core = core()
        local card = Core.top(g, g.turn)
        if not card then return { err = "no card" } end
        return { key = Core.computerChoice(card, level, nil, g.deck) }
    end
end
