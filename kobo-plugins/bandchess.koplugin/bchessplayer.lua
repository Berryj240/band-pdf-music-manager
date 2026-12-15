--[[--
Band Chess: the chess screen's computer opponent. Runs the thinking without ever holding
up the screen, and stops instantly on Back to music.

Two ways of thinking:
- the Lua computer (bchessai.lua): every level, every device. Run as a coroutine in
  short slices (~60 ms), with the screen free in between.
- Stockfish 11 (engines/stockfish-<cpu>, a separate program talking UCI over pipes): only the
  two strongest levels, only on Kobos (never on Android: Android won't run programs from the
  plugins folder), and only if it starts and answers within a few seconds. Its answers are
  read with poll() every 0.1 s, never waited for. If it fails to start, stops answering or
  sends a move that isn't legal, this move (and the rest of this KOReader session) uses the
  Lua computer instead, at that level's Lua settings.

Usage:
    local p = Player.new{ dir = plugin folder }
    p:think(record, replay, level_number, function(uci, info) ... end)
        -- record = { start, moves } (bchesscore.lua), replay = Core.replay(record)
        -- the callback is never called after cancel()/close()
    p:cancel()   -- forget the current thinking (Take back, New game)
    p:close()    -- also stop Stockfish (Back to music; must be instant)
]]

local AI = require("bchessai")
local Core = require("bchesscore")
local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local Player = {}
Player.__index = Player

-- Stockfish failed once this KOReader session: don't keep trying (each try costs seconds).
Player.stockfish_failed = false

local SLICE_S = 0.06       -- Lua computer: work this long, then let the screen run
local POLL_S = 0.1         -- Stockfish: check for its answer this often
local SF_START_S = 6       -- Stockfish: must say "uciok"/"readyok" within this
local SF_EXTRA_S = 8       -- Stockfish: allowed beyond the think time before giving up

local function log(...) logger.warn("Band Chess:", ...) end

function Player.new(opts)
    local self = setmetatable({}, Player)
    self.dir = opts and opts.dir or "."
    self.token = 0
    return self
end

---------------------------------------------------------------------------
-- Which engine
---------------------------------------------------------------------------

function Player:stockfishPath()
    local arch = jit and jit.arch or "?"
    return self.dir .. "/engines/stockfish-" .. arch:lower()
end

--- Could Stockfish run here at all? (Not on Android; only if a program for this CPU is shipped.)
function Player:stockfishPossible()
    if Player.stockfish_failed or Player.force_lua then return false end
    if Device:isAndroid() then return false end
    local f = io.open(self:stockfishPath(), "rb")
    if not f then return false end
    f:close()
    return true
end

--- Which engine a level will use here: "stockfish" or "lua".
function Player:engineFor(level)
    local L = AI.LEVELS[level] or AI.LEVELS[AI.DEFAULT_LEVEL]
    if L.sf_skill and self:stockfishPossible() then return "stockfish" end
    return "lua"
end

---------------------------------------------------------------------------
-- Thinking
---------------------------------------------------------------------------

function Player:think(record, replay, level, on_move)
    self:cancel()
    self.token = self.token + 1
    local token = self.token
    local function done(uci, info)
        if token ~= self.token then return end -- cancelled meanwhile
        self.thinking = false
        on_move(uci, info)
    end
    self.thinking = true
    local L = AI.LEVELS[level] or AI.LEVELS[AI.DEFAULT_LEVEL]
    if self:engineFor(level) == "stockfish" then
        self:thinkStockfish(record, replay, L, token, done)
    else
        self:thinkLua(replay, L, token, done)
    end
end

function Player:cancel()
    self.token = self.token + 1
    self.thinking = false
    if self.sf and self.sf.searching then
        self:sfSend("stop")
        self.sf.searching = false
        self.sf.discard_bestmove = true -- its answer to the old position must be ignored
    end
end

function Player:close()
    self:cancel()
    self:sfQuit()
end

--- Lua computer, as a coroutine run in short slices.
function Player:thinkLua(replay, L, token, done)
    local pos = replay.pos:copy()
    local started = time.now()
    local slice_start = started
    local limit = time.s(L.think or 5)
    local co = coroutine.create(function()
        return AI.choose(pos, {
            depth = L.depth, noise = L.noise, blunder = L.blunder,
            history = replay.hashes,
            yield = function()
                if time.now() - slice_start >= time.s(SLICE_S) then coroutine.yield() end
            end,
            deadline = function() return time.now() - started >= limit end,
        })
    end)
    local function step()
        if token ~= self.token then return end -- cancelled: just drop the coroutine
        slice_start = time.now()
        local ok, m, info = coroutine.resume(co)
        if not ok then
            log("Lua computer failed:", m)
            -- Never leave the player stuck: any legal move will do.
            local legal = replay.pos:legal_moves()
            done(legal[1] and Core.uci(legal[1]) or nil, { engine = "lua", error = true })
            return
        end
        if coroutine.status(co) == "dead" then
            info = info or {}
            info.engine = "lua"
            info.seconds = time.to_s(time.now() - started)
            done(m and Core.uci(m) or nil, info)
        else
            UIManager:scheduleIn(0.005, step)
        end
    end
    UIManager:nextTick(step)
end

---------------------------------------------------------------------------
-- Stockfish over pipes
---------------------------------------------------------------------------

local ffi, C
local function ffi_setup()
    if C then return true end
    local ok = pcall(function()
        ffi = require("ffi")
        require("ffi/posix_h")
        C = ffi.C
        pcall(ffi.cdef, "void _exit(int);")
        pcall(ffi.cdef, "int chmod(const char *, unsigned int);")
    end)
    -- LuaSocket ignores SIGPIPE when it loads, so writing to a Stockfish that has died
    -- gives an error instead of closing KOReader. Make sure it's loaded.
    pcall(require, "socket")
    return ok and C ~= nil
end

--- Start a program with pipes to its input and output. Returns pid, read_fd, write_fd or nil.
local function spawn(path)
    if not ffi_setup() then return nil end
    pcall(function() C.chmod(path, 493) end) -- 0755: the updater doesn't keep "executable"
    local to_child = ffi.new("int[2]")
    local from_child = ffi.new("int[2]")
    if C.pipe(to_child) ~= 0 then return nil end
    if C.pipe(from_child) ~= 0 then
        C.close(to_child[0]); C.close(to_child[1])
        return nil
    end
    local pid = C.fork()
    if pid < 0 then
        C.close(to_child[0]); C.close(to_child[1]); C.close(from_child[0]); C.close(from_child[1])
        return nil
    end
    if pid == 0 then
        -- The child: wire up the pipes, close everything else KOReader had open, become Stockfish.
        C.dup2(to_child[0], 0)
        C.dup2(from_child[1], 1)
        local null = C.open("/dev/null", C.O_WRONLY)
        if null >= 0 then C.dup2(null, 2) end
        for fd = 3, 1023 do C.close(fd) end
        C.execl(path, path, ffi.cast("char *", nil))
        C._exit(127)
    end
    C.close(to_child[0])
    C.close(from_child[1])
    return pid, from_child[0], to_child[1]
end

function Player:sfSend(line)
    local sf = self.sf
    if not sf or sf.dead then return false end
    local data = line .. "\n"
    local n = C.write(sf.wfd, data, #data)
    if n ~= #data then
        sf.dead = true
        return false
    end
    return true
end

--- Read whatever Stockfish has said so far, without waiting. Returns complete lines.
function Player:sfRead()
    local sf = self.sf
    local lines = {}
    if not sf or sf.dead then return lines end
    local pfd = ffi.new("struct pollfd[1]")
    pfd[0].fd = sf.rfd
    pfd[0].events = C.POLLIN
    local buf = ffi.new("char[4096]")
    while C.poll(pfd, 1, 0) > 0 do
        local n = C.read(sf.rfd, buf, 4096)
        if n <= 0 then
            sf.dead = true -- closed: it has exited
            break
        end
        sf.pending = sf.pending .. ffi.string(buf, n)
    end
    while true do
        local line, rest = sf.pending:match("^([^\n]*)\n(.*)$")
        if not line then break end
        sf.pending = rest
        lines[#lines + 1] = line:gsub("\r$", "")
    end
    return lines
end

function Player:sfQuit()
    local sf = self.sf
    if not sf then return end
    self.sf = nil
    if not sf.dead then pcall(function() self:sfSend("quit") end) end
    pcall(function() C.close(sf.wfd) end)
    pcall(function() C.close(sf.rfd) end)
    local pid = sf.pid
    -- Make sure it's gone and reaped, without waiting here.
    pcall(function() C.kill(pid, 15) end)
    local tries = 0
    local function reap()
        tries = tries + 1
        local status = ffi.new("int[1]")
        local r = C.waitpid(pid, status, 1) -- WNOHANG
        if r == 0 then
            if tries == 5 then pcall(function() C.kill(pid, 9) end) end
            if tries < 20 then UIManager:scheduleIn(0.5, reap) end
        end
    end
    UIManager:scheduleIn(0.2, reap)
end

--- Give up on Stockfish for this session; think with Lua instead.
function Player:sfFail(why, replay, L, token, done)
    log("Stockfish not used:", why)
    Player.stockfish_failed = true
    self:sfQuit()
    if token == self.token then
        self:thinkLua(replay, L, token, done)
    end
end

--- Poll every POLL_S until want(line) is true for a line, or timeout. Then call next_step(ok).
function Player:sfWait(seconds, want, token, next_step)
    local deadline = time.now() + time.s(seconds)
    local function poll()
        if token ~= self.token then return end
        local sf = self.sf
        if not sf then return next_step(false, "closed") end
        for _i, line in ipairs(self:sfRead()) do
            if want(line) then return next_step(true, line) end
        end
        if sf.dead then return next_step(false, "it stopped") end
        if time.now() > deadline then return next_step(false, "no answer") end
        UIManager:scheduleIn(POLL_S, poll)
    end
    UIManager:scheduleIn(POLL_S, poll)
end

function Player:thinkStockfish(record, replay, L, token, done)
    local started = time.now()
    local function go()
        local sf = self.sf
        if sf.skill ~= L.sf_skill then
            self:sfSend("setoption name Skill Level value " .. tostring(L.sf_skill))
            sf.skill = L.sf_skill
        end
        local pos_cmd = record.start and ("position fen " .. record.start) or "position startpos"
        if #record.moves > 0 then pos_cmd = pos_cmd .. " moves " .. table.concat(record.moves, " ") end
        self:sfSend(pos_cmd)
        local go_cmd = "go movetime " .. tostring(L.sf_ms or 1000)
        if L.sf_depth then go_cmd = go_cmd .. " depth " .. tostring(L.sf_depth) end
        sf.searching = true
        sf.discard_bestmove = false
        if not self:sfSend(go_cmd) then
            return self:sfFail("couldn't send it the position", replay, L, token, done)
        end
        self:sfWait((L.sf_ms or 1000) / 1000 + SF_EXTRA_S, function(line)
            return line:match("^bestmove") ~= nil
        end, token, function(ok, line)
            if token ~= self.token then return end
            if self.sf then self.sf.searching = false end
            if not ok then return self:sfFail("no move (" .. tostring(line) .. ")", replay, L, token, done) end
            local uci = line:match("^bestmove%s+(%S+)")
            if not uci or not replay.pos:find_uci(uci) then
                return self:sfFail("a move that isn't legal: " .. tostring(uci), replay, L, token, done)
            end
            done(uci, { engine = "stockfish", seconds = time.to_s(time.now() - started) })
        end)
    end

    local sf = self.sf
    if sf and not sf.dead then
        -- Already running. An old search's answer may still arrive: wait until it's ready.
        self:sfSend("isready")
        self:sfWait(SF_START_S, function(line) return line == "readyok" end, token, function(ok)
            if not ok then return self:sfFail("stopped answering", replay, L, token, done) end
            go()
        end)
        return
    end
    if sf then self:sfQuit() end

    local pid, rfd, wfd = spawn(self:stockfishPath())
    if not pid then
        return self:sfFail("couldn't start it", replay, L, token, done)
    end
    self.sf = { pid = pid, rfd = rfd, wfd = wfd, pending = "" }
    self:sfSend("uci")
    self:sfWait(SF_START_S, function(line) return line == "uciok" end, token, function(ok, why)
        if token ~= self.token then return end
        if not ok then return self:sfFail("didn't start (" .. tostring(why) .. ")", replay, L, token, done) end
        -- Small and gentle: one thread, little memory (Kobos have 512 MB or less).
        self:sfSend("setoption name Threads value 1")
        self:sfSend("setoption name Hash value 8")
        self:sfSend("ucinewgame")
        self:sfSend("isready")
        self:sfWait(SF_START_S, function(line) return line == "readyok" end, token, function(ready)
            if not ready then return self:sfFail("not ready", replay, L, token, done) end
            go()
        end)
    end)
end

return Player
