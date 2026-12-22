--[[
The Web Reader's Lua side for Band Tools & Games (9 Dec 2026).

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

-- ------------------------------------------------------------------ Speech Timer (btmcore.lua)
function WR.st_text(elapsed, seed)
    local C = require("btmcore")
    return { time = C.fmt(elapsed), msg = C.message(elapsed, seed) }
end

-- ------------------------------------------------------------------ 80s Games (b80snakecore, b80invcore, b80blockscore)
-- A game's state is its rule file's own table, crossing as JSON; `res` is what the rules answered.
do
    local FILES = { snake = "b80snakecore", invaders = "b80invcore", blocks = "b80blockscore" }
    local function core(id) return require(FILES[id]) end
    function WR.b8_new(id, start_level)
        if id == "blocks" then return core(id).new(start_level) end
        return core(id).new()
    end
    -- The saved state made ready to play, or false.
    function WR.b8_valid(id, s)
        local ok, good = pcall(core(id).valid, s)
        return ok and good and s or false
    end
    function WR.b8_step(id, s, wrap)
        local C = core(id)
        local res
        if id == "snake" then res = C.step(s, wrap) else res = C.step(s) end
        return { s = s, res = res }
    end
    -- A button while the game runs. Snake also takes the arrow that starts it ("go").
    function WR.b8_press(id, s, what, starting)
        local C, res = core(id), nil
        if id == "snake" then
            if starting then
                if C.canGo(s, what) then s.queue = {}; C.turn(s, what) end
            else C.turn(s, what) end
        elseif id == "invaders" then
            if what == "left" or what == "right" then res = C.move(s, what)
            elseif what == "a" or what == "b" then res = C.fire(s) end
        else
            if what == "left" or what == "right" then res = C.shift(s, what)
            elseif what == "a" then res = C.turn(s, 1)
            elseif what == "b" then res = C.turn(s, -1)
            elseif what == "down" then res = C.softDrop(s)
            elseif what == "up" then res = C.hardDrop(s) end
        end
        return { s = s, res = res or false }
    end
    -- Blocks: the squares of the falling piece, where it would land, and the next piece's.
    function WR.b8_blocks(s)
        local C = core("blocks")
        local out = { interval = C.interval(s.level), piece = {}, ghost = {}, next = C.cells(s.next, 0),
                      next_n = C.SHAPES[s.next].n }
        local p = s.piece
        if p and not s.over then
            local gy = C.dropY(s)
            for i, q in ipairs(C.cells(p.k, p.r)) do
                out.piece[i] = { p.x + q[1], p.y + q[2] }
                if gy ~= p.y then out.ghost[i] = { p.x + q[1], gy + q[2] } end
            end
        end
        return out
    end
end

-- ------------------------------------------------------------------ Kingdoms (bkingrules, map, core, ai, turn, pack)
-- One world is kept here (S) while a game is open; it crosses to the browser packed (bkingpack), for saving on the
-- device or sending to the lobby. `me` is the side whose map is on screen; everything the screen shows is asked for here.
do
    local S = nil
    local Core, Rules, Map, Turn, Pack
    local function need()
        if not Core then
            Core, Rules, Map = require("bkingcore"), require("bkingrules"), require("bkingmap")
            Turn, Pack = require("bkingturn"), require("bkingpack")
        end
    end
    local function turns(n) return n == 1 and "1 turn" or (string.format("%d", n) .. " turns") end

    function WR.k_load(world)
        need()
        if type(world) ~= "table" or world.v ~= 1 then return false end
        local ok, s = pcall(Pack.unpack, world)
        if not ok or not s then return false end
        S = s
        return true
    end
    function WR.k_new(opts, seed) need(); S = Turn.newWorld(opts, seed); return true end
    function WR.k_online_world(max_turns, seed) need(); return Pack.pack(Turn.newOnlineWorld(max_turns, seed)) end
    function WR.k_save() return Pack.pack(S) end
    function WR.k_names(a, b)
        if S.players[1] then S.players[1].name = a end
        if S.players[2] then S.players[2].name = b end
        return true
    end
    function WR.k_meta()
        need()
        local sides, diffs = {}, {}
        for k, x in ipairs(Core.SIDES) do sides[k] = { name = x.name, shape = x.shape, shapes = x.shapes } end
        for k, id in ipairs(Core.DIFFICULTY_ORDER) do diffs[k] = { id = id, name = Core.DIFFICULTY[id].name } end
        return { sides = sides, diffs = diffs, w = Map.W, h = Map.H, max_turns = Rules.MAX_TURNS }
    end

    local function own(id, me)
        local u = Core.unitById(S, id)
        if u and u.owner == me then return u end
    end

    -- Everything the map and the top of the panel show. me = 0: whoever's go it is.
    function WR.k_view(me, sel)
        local s = S
        if me == 0 then me = s.current or 1 end
        local p, vis = s.players[me], Core.visible(s, me)
        local seen, now = {}, {}
        for i = 1, Map.W * Map.H do
            seen[i] = p.seen[i] and "1" or "0"
            now[i] = vis[i] and "1" or "0"
        end
        local units, cities, roads, imps, sides = {}, {}, {}, {}, {}
        for _, u in ipairs(s.units) do
            if p.seen[u.i] and (u.owner == me or vis[u.i]) then
                local ut = Rules.UNITS[u.type]
                units[#units + 1] = { id = u.id, owner = u.owner, i = u.i, letter = ut.letter, sea = ut.sea or false,
                    vet = u.vet or false, busy = (u.fort or u.work or u.explore or u.auto or u.goal) and true or false }
            end
        end
        local mine = 0
        for _, c in ipairs(s.cities) do
            if c.owner == me then mine = mine + 1 end
            if p.seen[c.i] then cities[#cities + 1] = { id = c.id, owner = c.owner, i = c.i, size = c.size, name = c.name } end
        end
        for i = 1, Map.W * Map.H do
            if p.seen[i] then
                if Core.hasRoad(s, i) then roads[#roads + 1] = i end
                if s.imps[i] then imps[#imps + 1] = { i, s.imps[i] } end
            end
        end
        for k, x in ipairs(s.players) do
            local n = 0
            for _, c in ipairs(s.cities) do if c.owner == k then n = n + 1 end end
            sides[k] = { name = Core.Cap(x.name), poss = Core.Cap(Core.possessive(s, k)), human = x.human and true or false,
                out = x.out and true or false, met = k == me or (p.met and p.met[k]) or false, score = Core.score(s, k),
                cities = n, techs = Core.knownCount(x) }
        end
        local people, left = Core.people(s)
        local per = Core.science(s, me)
        local research
        if p.research then
            local cost = Core.techCost(p)
            research = { name = Rules.TECHS[p.research].name, science = p.science, need = cost,
                turns = per > 0 and turns(math.max(1, math.ceil((cost - p.science) / per))) or nil }
        end
        local reach = {}
        local u = not s.over and own(sel, me)
        if u then for i, r in pairs(Core.reachable(s, u)) do reach[#reach + 1] = { i, r.kind } end end
        return { me = me, current = s.current or 1, turn = s.turn, label = Core.turnLabel(s), terrain = Core.terrain(s),
            seen = table.concat(seen), vis = table.concat(now), units = units, cities = cities, roads = roads, imps = imps,
            sides = sides, people = people, left = left, research = research, can_research = #Core.techOptions(s, me) > 0,
            any_city = #s.cities > 0, my_cities = mine, reach = reach, over = Core.overText(s, me),
            reason = s.over and s.over.reason or nil, free = s.free or false, wake = Core.wakes(s),
            diff = (Core.DIFFICULTY[s.diff or "normal"] or Core.DIFFICULTY.normal).name,
            next = (Core.nextUnit(s, me, sel) or {}).id or 0 }
    end

    local function tileText(i, me)
        local s = S
        local tr = Rules.TERRAIN[Core.tile(s, i)]
        local f, p, sc = Core.tileYield(s, i, me)
        local extra = {}
        if s.roads[i] then extra[#extra + 1] = "road" end
        if s.imps[i] then extra[#extra + 1] = Rules.WORK[s.imps[i]].name:lower() end
        local line = string.format("%s: food %d, production %d, science %d", tr.name, f, p, sc)
        if #extra > 0 then line = line .. " (" .. table.concat(extra, ", ") .. ")" end
        if tr.defence > 0 then line = line .. string.format("\nDefence +%d%%", tr.defence) end
        if tr.water then line = line .. "\nOnly boats can go on water." end
        return line
    end

    local function rivalText(i, me)
        local s, lines = S, {}
        local c = Core.cityAt(s, i)
        if c and c.owner == me then c = nil end
        if c then
            lines[1] = string.format("%s · size %d · a city of %s", c.name, c.size, Core.sideName(s, c.owner))
            if c.has.walls then lines[#lines + 1] = "It has city walls." end
        end
        if Core.visible(s, me)[i] then
            for _, u in ipairs(s.units) do
                if u.i == i and u.owner ~= me then
                    local ut, notes = Rules.UNITS[u.type], {}
                    if u.vet then notes[#notes + 1] = "veteran" end
                    if u.fort then notes[#notes + 1] = "fortified" end
                    lines[#lines + 1] = Core.Cap(string.format("%s%s · attack %d, defence %d%s", Core.whose(s, u.owner, me),
                        ut.name, ut.attack, ut.defence, #notes > 0 and (" (" .. table.concat(notes, ", ") .. ")") or ""))
                end
            end
        elseif c then lines[#lines + 1] = "You can't see who's in it from here." end
        return #lines > 0 and table.concat(lines, "\n") or nil
    end

    local function cityText(c)
        local s = S
        local y = Core.cityYields(s, c)
        local out = { string.format("%s · size %d of %d", c.name, c.size, Core.sizeCap(c)) }
        local surplus, grow = y.food - y.eat, Rules.growFood(c.size)
        out[#out + 1] = string.format("Food: %d a turn, eats %d → %s%d (store %d of %d)", y.food, y.eat,
            surplus >= 0 and "+" or "", surplus, c.food, grow)
        if surplus > 0 and c.size < Core.sizeCap(c) then
            local n = math.max(1, math.ceil((grow - c.food) / surplus))
            out[#out + 1] = n == 1 and "Grows next turn" or ("Grows in " .. turns(n))
        end
        out[#out + 1] = string.format("Production: %d a turn · Science: %d a turn", y.prod, y.sci)
        if c.build then
            local t = Core.turnsToBuild(s, c, c.build, y)
            out[#out + 1] = string.format("Building: %s (%d of %d, %s)", (Core.buildInfo(c.build)), c.prod,
                Core.buildCost(s, c, c.build), t and turns(t) or "never at this rate")
        else out[#out + 1] = string.format("Building: nothing (%d production stored)", c.prod) end
        if c.queue and #c.queue > 0 then
            local names = {}
            for k, item in ipairs(c.queue) do names[k] = (Core.buildInfo(item)) end
            out[#out + 1] = "Then: " .. table.concat(names, ", ")
        end
        local had = {}
        for _, id in ipairs(Rules.BUILDING_ORDER) do
            if c.has[id] then had[#had + 1] = Rules.BUILDINGS[id].name end
        end
        if #had > 0 then out[#out + 1] = "Has: " .. table.concat(had, ", ") end
        return table.concat(out, "\n"), y
    end

    -- What's on a hex: your units there (in tap order), your city, rivals, the ground.
    function WR.k_tile(i, me)
        local s = S
        if not s.players[me].seen[i] then return { seen = false } end
        local mine = {}
        for k, u in ipairs(Core.unitsAt(s, i, me)) do mine[k] = { id = u.id, name = Rules.UNITS[u.type].name } end
        local c = Core.cityAt(s, i)
        if c and c.owner ~= me then c = nil end
        return { seen = true, text = tileText(i, me), rival = rivalText(i, me), mine = mine,
                 city = c and { id = c.id, name = c.name, text = (cityText(c)) } or nil }
    end

    -- The chosen unit's panel: words and buttons {act, arg, text, go, off}. null when it's gone.
    function WR.k_unit(id, me)
        local s = S
        local u = own(id, me)
        if not u then return nil end
        local ut, lines, b = Rules.UNITS[u.type], {}, {}
        local function add(act, text, arg, go, off) b[#b + 1] = { act = act, text = text, arg = arg, go = go, off = off } end
        if u.work then lines[1] = "Building a " .. Rules.WORK[u.work.kind].name:lower() .. ": " .. turns(u.work.left) .. " to go"
        elseif u.explore then lines[1] = "Exploring (Move… to take over)"
        elseif u.auto then lines[1] = "Working on its own (Move… to take over)"
        elseif u.goal then lines[1] = "On its way (Stop going, or Move…)"
        elseif u.fort then lines[1] = ut.sea and "On sentry (Move… to sail)" or "Fortified (Move… to move it)"
        elseif u.on then
            lines[1] = Core.tile(s, u.i) == "w" and "On a boat: Move…, then tap land next to it to go ashore" or "On a boat in harbour"
        else
            lines[1] = string.format("Moves left: %d%s of %d", u.mp // 2, u.mp % 2 == 0 and "" or "½", Core.fullMoves(u) // 2)
        end
        if ut.sea then
            local names = {}
            for k, x in ipairs(Core.passengers(s, u)) do names[k] = Rules.UNITS[x.type].name end
            lines[2] = #names > 0 and ("Carrying: " .. table.concat(names, ", ")) or "Carries 2 land units"
        else lines[2] = string.format("Attack %d · Defence %d", ut.attack, ut.defence) end
        if ut.settler then
            local ok, why = Core.canFound(s, u)
            if ok or why then add("found", "Found city", nil, true) end
            for _, kind in ipairs({ "road", "farm", "mine" }) do
                local can, w = Core.canWork(s, u, kind)
                if can or w then
                    add("work", string.format("%s (%d)", Rules.WORK[kind].name, Core.workTurns(s, u, kind)), kind)
                end
            end
        end
        if Core.canAutoWork(s, u) then
            if u.auto then add("stop_auto", "Stop auto work") else add("auto", "Auto work") end
        end
        if u.mp > 0 and not u.goal then add("moving", "Move…", nil, true) end
        if u.mp > 0 and Core.harbourBoat(s, u) then add("board", "Board boat") end
        if not ut.settler and not u.on then
            local on, off = "Fortify", "Fortified"
            if ut.sea then on, off = "Sentry", "On sentry" end
            add("fortify", u.fort and off or on, nil, nil, (u.fort or u.mp <= 0) and true or nil)
        end
        if u.goal then add("stop_goto", "Stop going") elseif Core.canGoto(s, u) then add("sending", "Go to…") end
        if u.explore then add("stop_explore", "Stop exploring")
        elseif Core.canExplore(s, u) then add("explore", "Explore", nil, nil, u.mp <= 0 and true or nil) end
        if Core.canAct(u) then add("skip", "Skip turn") end
        local targets = 0
        for _, r in pairs(Core.reachable(s, u)) do
            if r.kind == "attack" or r.kind == "capture" then targets = targets + 1 end
        end
        local c = Core.cityAt(s, u.i)
        if c and c.owner ~= me then c = nil end
        return { id = u.id, i = u.i, name = ut.name .. (u.vet and " (veteran)" or ""), text = table.concat(lines, "\n"),
                 tile = tileText(u.i, me), buttons = b, targets = targets, here = #Core.unitsAt(s, u.i, me),
                 city = c and { id = c.id, name = c.name } or nil }
    end

    function WR.k_city(id)
        local s = S
        local c = Core.cityById(s, id)
        if not c then return nil end
        local text, y = cityText(c)
        local options, queue = {}, {}
        for k, item in ipairs(Core.buildOptions(s, c)) do
            local name, _cost, kind, what = Core.buildInfo(item)
            local t = Core.turnsToBuild(s, c, item, y)
            local ut = kind == "unit" and Rules.UNITS[what]
            options[k] = { item = item, name = name, turns = t and turns(t) or "—", on = item == c.build,
                says = kind == "building" and Rules.BUILDINGS[what].says or
                    (ut and string.format("Attack %d, defence %d, moves %d", ut.attack, ut.defence, ut.moves)) or nil }
        end
        for k, item in ipairs(c.queue or {}) do queue[k] = (Core.buildInfo(item)) end
        return { id = c.id, i = c.i, name = c.name, size = c.size, text = text, options = options, queue = queue }
    end
    function WR.k_cities(me)
        local out = {}
        for _, c in ipairs(S.cities) do
            if c.owner == me then
                out[#out + 1] = { id = c.id, i = c.i, name = c.name, size = c.size,
                    what = c.build and (Core.buildInfo(c.build)) or "nothing" }
            end
        end
        return out
    end

    function WR.k_research(me)
        local s = S
        local p, per, cost = S.players[me], Core.science(s, me), Core.techCost(S.players[me])
        local out = {}
        for k, id in ipairs(Core.techOptions(s, me)) do
            local t = Rules.TECHS[id]
            out[k] = { id = id, name = t.name, gives = t.gives, on = p.research == id,
                turns = per > 0 and turns(math.max(1, math.ceil((cost - p.science) / per))) or nil }
        end
        return { options = out, per = per, cost = cost, saved = p.science }
    end

    -- Something a person does. {ok = true, …} or {why = "…"} when the rules say no.
    function WR.k_do(what, me, id, arg)
        local s = S
        if what == "build" or what == "queue" or what == "clear_queue" then
            local c = Core.cityById(s, id)
            if not c or c.owner ~= me then return { why = "That city isn't yours any more." } end
            if what == "build" then Core.setBuild(s, c, arg) return { ok = true } end
            if what == "clear_queue" then Core.clearQueue(s, c) return { ok = true } end
            local ok, why = Core.queueBuild(s, c, arg)
            return { ok = ok or false, why = why }
        elseif what == "research" then return { ok = Core.setResearch(s, me, arg) or false }
        elseif what == "wake" then s.wake = not Core.wakes(s) return { ok = true, on = s.wake }
        elseif what == "keep" then return { ok = Core.keepPlaying(s) or false }
        elseif what == "finish" then Core.finish(s) return { ok = true } end
        local u = own(id, me)
        if not u then return { why = "That unit has gone." } end
        local ok, r2
        if what == "found" then
            local c, why = Core.found(s, u)
            if not c then return { why = why or "You can't found a city here." } end
            return { ok = true, city = c.id, research = not s.players[me].research }
        elseif what == "work" then ok, r2 = Core.startWork(s, u, arg)
        elseif what == "auto" then ok, r2 = Core.autoWork(s, u)
        elseif what == "stop_auto" then Core.stopAuto(s, u) ok = true
        elseif what == "board" then ok, r2 = Core.board(s, u)
        elseif what == "fortify" then Core.fortify(s, u) ok = true
        elseif what == "stop_goto" then Core.stopGoto(s, u) ok = true
        elseif what == "goto" then ok, r2 = Core.goTo(s, u, arg)
        elseif what == "explore" then ok, r2 = Core.explore(s, u)
        elseif what == "stop_explore" then Core.stopExploring(s, u) ok = true
        elseif what == "skip" then Core.skip(s, u) ok = true
        elseif what == "move" then
            local taken
            ok, taken = Core.move(s, u, arg)
            if ok then return { ok = true, taken = type(taken) == "table" and taken.name or nil } end
            r2 = taken
        end
        if ok then return { ok = true } end
        return { why = r2 or "It can't do that now." }
    end

    -- The unit to have chosen after an action: the same one while it can still act, else the next.
    function WR.k_after(me, sel)
        local u = own(sel, me)
        if u and Core.canAct(u) and not (u.on and Core.tile(S, u.i) == "w") then return u.id end
        return (Core.nextUnit(S, me, u and u.id) or {}).id or 0
    end

    function WR.k_odds(id, i, me)
        local s, u = S, own(id, me)
        if not u then return nil end
        local chance, d = Core.odds(s, u, i)
        if not d then return nil end
        local notes, tr, c, dt = {}, Rules.TERRAIN[Core.tile(s, d.i)], Core.cityAt(s, d.i), Rules.UNITS[d.type]
        if tr.defence > 0 and not tr.water then notes[1] = string.format("%s +%d%%", tr.name:lower(), tr.defence) end
        if not dt.sea then
            if c then notes[#notes + 1] = "in a city +50%" elseif d.fort then notes[#notes + 1] = "fortified +50%" end
            if c and c.has.walls then notes[#notes + 1] = "walls +100%" end
        end
        if d.vet then notes[#notes + 1] = "veteran +50%" end
        local pct = math.floor(chance * 100 + 0.5)
        local text = string.format("Attack %s%s with your %s?\n\nYour chance of winning: %d%%", Core.whose(s, d.owner, me),
            dt.name, Rules.UNITS[u.type].name, pct)
        if #notes > 0 then text = text .. "\nThey're helped by: " .. table.concat(notes, ", ") .. "." end
        if pct < 40 then text = text .. "\nThat's a long shot." end
        return text
    end
    function WR.k_attack(id, i, me)
        local s, u = S, own(id, me)
        local res = u and Core.attack(s, u, i)
        if not res then return nil end
        local mine, theirs, whose = Rules.UNITS[res.attacker].name, Rules.UNITS[res.defender].name, Core.whose(s, res.defender_owner, me)
        local msg
        if res.won then
            msg = "Your " .. mine .. " beat " .. whose .. theirs .. "."
            if res.vet then msg = msg .. " Your " .. mine .. " are veterans now." end
            local c = Core.cityAt(s, i)
            if c and c.owner ~= me and not Core.enemyUnitsAt(s, i, me) then
                msg = msg .. "\n" .. c.name .. " has nobody left in it: move a unit in to take it."
            end
        else
            msg = "Your " .. mine .. " lost to " .. whose .. theirs .. "."
            if res.vet then msg = msg .. " Their " .. theirs .. " are veterans now." end
        end
        return msg
    end

    -- End turn on this device: the computers take their goes. Answers any computer turn that failed.
    function WR.k_pass()
        local failed = {}
        Turn.passGo(S, require("bkingai"), function(...)
            local t = { ... }
            for k = 1, #t do t[k] = tostring(t[k]) end
            failed[#failed + 1] = table.concat(t, " ")
        end)
        return failed
    end
    function WR.k_pass_online() Turn.passOnline(S) return true end
    function WR.k_start(me)
        local go = Turn.startOfGo(S, me)
        local ids = {}
        for k, c in ipairs(go.cities) do ids[k] = c.id end
        return { events = go.events, show_end = go.show_end, research = go.research, cities = ids }
    end
    -- Is the end still to be shown to this side? (Marks it as shown.)
    function WR.k_tell_end(me)
        local o = S.over
        if not o then return false end
        o.told = o.told or {}
        local first = not o.told[me]
        o.told[me] = true
        return first
    end
    function WR.k_result() return Turn.onlineResult(S) end

    function WR.k_end(me)
        local s, rows, hist, stats = S, {}, {}, {}
        for k, p in ipairs(s.players) do
            rows[k] = { side = k, name = Core.Cap(p.name), out = p.out or false, score = Core.score(s, k), techs = Core.knownCount(p), cities = 0 }
            for _, c in ipairs(s.cities) do if c.owner == k then rows[k].cities = rows[k].cities + 1 end end
            local h = s.hist and s.hist[k] or {}
            hist[k] = {}
            for _, key in ipairs({ "score", "cities", "units" }) do
                -- (a game older than the records has gaps at its start: they stay gaps)
                local line, last = {}, 0
                for t in pairs(h[key] or {}) do if t > last then last = t end end
                for t = 1, last do line[t] = h[key][t] or false end
                hist[k][key] = line
            end
            local st, out = s.stats and s.stats[k] or {}, {}
            for _, key in ipairs({ "built", "founded", "captured", "won", "lost", "cityLost" }) do out[key] = st[key] or 0 end
            stats[k] = out
        end
        return { text = Core.overText(s, me) or "The game is over.", rows = rows, hist = hist, stats = stats,
                 can_keep = s.over and s.over.reason == "turns" and not s.players[me].out or false }
    end
end
