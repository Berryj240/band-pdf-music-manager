--[[--
Band Sync Tool: "still working" while waiting on the network.

While a request to the website or Dropbox is under way, KOReader can't redraw anything, so the
screen looks frozen. Here the slow part runs in a second process (as KOReader's own Wikipedia
lookups do) and the message is redrawn about once a second with a moving line and the seconds
so far, so it's plain the device hasn't frozen. A tap stops the wait.

Must be called from inside Trapper:wrap (Band Sync Tool's runOnline). Where a second process
isn't possible (outside Trapper, or an older KOReader without the helpers) the task simply runs
here as before, with the message shown once.

run(text, task, opts) -> true, result | false, "cancelled"
  task()      runs in the second process; returns a string (or nil)
  opts.extra  optional function() -> a line added under the moving line
]]

local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local socket = require("socket")

local W = {}

W.DOTS_ONLY = false         -- true: always the plain moving dots, never the snake

W.DRAW_SECONDS = 1          -- how often the line moves
W.SNAKE_SECONDS = 0.5       -- how often the snake is redrawn (2 squares each time: 4 a second)
W.CHECK_SECONDS = 0.25      -- how often to see whether the task has finished
W.WIDTH = 8                 -- places the marker moves along

local function now() return socket.gettime() end

--- The moving line: a marker sliding along, back and forth, and the time so far.
function W.line(step, seconds)
    local n = W.WIDTH
    local pos = step % (2 * (n - 1))
    if pos >= n then pos = 2 * (n - 1) - pos end
    local cells = {}
    for i = 0, n - 1 do cells[#cells + 1] = (i == pos) and "●" or "·" end
    local secs = math.floor(seconds + 0.5)
    local t = secs < 60 and (secs .. " s") or string.format("%d min %02d s", math.floor(secs / 60), secs % 60)
    return table.concat(cells, " ") .. "    " .. t
end

local function helpers()
    local ok, ffiutil = pcall(require, "ffi/util")
    if not ok or type(ffiutil) ~= "table" then return nil end
    for _i, f in ipairs({ "runInSubProcess", "isSubProcessDone", "terminateSubProcess",
                          "getNonBlockingReadSize", "readAllFromFD", "writeToFD" }) do
        if type(ffiutil[f]) ~= "function" then return nil end
    end
    return ffiutil
end

--- Forget a stopped second process, collecting it later so it doesn't linger.
local function collectLater(ffiutil, pid, fd)
    ffiutil.terminateSubProcess(pid)
    local function collect()
        if ffiutil.isSubProcessDone(pid) then
            if fd then pcall(ffiutil.readAllFromFD, fd) end
        else
            if fd and ffiutil.getNonBlockingReadSize(fd) ~= 0 then
                pcall(ffiutil.readAllFromFD, fd)
                fd = nil
            end
            UIManager:scheduleIn(5, collect)
        end
    end
    UIManager:scheduleIn(5, collect)
end

function W.run(text, task, opts)
    opts = opts or {}
    local co = coroutine.running()
    local ffiutil = helpers()
    local pid, fd
    if co and ffiutil then
        local okp, p, f = pcall(ffiutil.runInSubProcess, function(_pid, write_fd)
            local okt, r = pcall(task)
            local out = okt and ((type(r) == "string") and r or "") or ("\0error\0" .. tostring(r))
            ffiutil.writeToFD(write_fd, out, true)
        end, true)
        if okp and p then pid, fd = p, f end
    end
    if not pid then
        -- No second process here: as before (the message once, then the wait).
        Trapper:info(text)
        return true, task()
    end
    local started, step, last_draw = now(), 0, 0
    local expect = W.expected(opts.kind)
    local function score() return math.min(99, math.floor(100 * (now() - started) / expect)) end
    -- The snake (bssnakeview) if it can be shown here; otherwise the moving dots in a message.
    local view
    if not W.DOTS_ONLY then
        local okv, v = pcall(function()
            local View = require("bssnakeview")
            Trapper:clear()
            local w = View:new{ text = text, seed = math.floor(now() * 1000) % 100000 + 1,
                                on_tap = function() coroutine.resume(co, false) end }
            UIManager:show(w)
            return w
        end)
        if okv then view = v else logger.warn("Band Sync Tool: no snake here, dots instead:", v) end
    end
    local function closeView()
        if view and not view.closed then
            view.closed = true
            pcall(function() UIManager:close(view) end)
        end
    end
    local function draw()
        last_draw = now()
        if view then
            if pcall(view.advance, view, 2, score()) then return true end
            closeView()
            view = nil                       -- something about the snake failed: dots from here on
        end
        local lines = text .. "\n\n" .. W.line(step, now() - started)
        if opts.extra then
            local okx, x = pcall(opts.extra)
            if okx and type(x) == "string" and x ~= "" then lines = lines .. "\n" .. x end
        end
        lines = lines .. "\n\n" .. "(Tap to stop)"
        step = step + 1
        return Trapper:info(lines, true)     -- false: tapped
    end
    if not view and draw() == false then collectLater(ffiutil, pid, fd) return false, "cancelled" end
    last_draw = now()
    while true do
        -- Give KOReader the screen for a moment (a tap to stop resumes us with false).
        local function go_on() coroutine.resume(co, true) end
        UIManager:scheduleIn(W.CHECK_SECONDS, go_on)
        local go = coroutine.yield()
        if go == false then
            UIManager:unschedule(go_on)
            closeView()
            collectLater(ffiutil, pid, fd)
            return false, "cancelled"
        end
        local done = ffiutil.isSubProcessDone(pid)
        local ready = fd and ffiutil.getNonBlockingReadSize(fd) ~= 0
        if done or ready then
            local out = ready and ffiutil.readAllFromFD(fd) or ""
            if not done then
                -- It has written its answer and is on its way out: collect it in the background.
                UIManager:scheduleIn(1, function() ffiutil.isSubProcessDone(pid) end)
            elseif not ready and fd then
                pcall(ffiutil.readAllFromFD, fd)
            end
            if view then pcall(view.finish, view) end      -- score 100, then the box goes
            closeView()
            local err = out:sub(1, 7) == "\0error\0" and out:sub(8) or nil
            if err then
                logger.warn("Band Sync Tool: the second process failed:", err)
                error(err, 0)
            end
            W.learn(opts.kind, now() - started)
            return true, out
        end
        if now() - last_draw >= (view and W.SNAKE_SECONDS or W.DRAW_SECONDS) then
            if draw() == false then collectLater(ffiutil, pid, fd) return false, "cancelled" end
        end
    end
end

-- How long each kind of wait usually takes on this device, so the score reaches 100 about when
-- it's over. Starts from these guesses and learns from each finished wait (kept in
-- settings/bandsync_waits.lua). kind = the website address asked, e.g. "/api/kobo/sync".
W.GUESS = { ["/api/kobo/sync"] = 10, ["/api/kobo/links"] = 6, ["/api/kobo/filters"] = 3,
            ["/api/kobo/builder"] = 8, ["/api/kobo/setlist"] = 5 }
W.DEFAULT_GUESS = 6

local store
local function waits()
    if store == nil then
        local ok, s = pcall(function()
            local DataStorage = require("datastorage")
            local LuaSettings = require("luasettings")
            return LuaSettings:open(DataStorage:getSettingsDir() .. "/bandsync_waits.lua")
        end)
        store = ok and s or false
    end
    return store or nil
end

function W.expected(kind)
    local s = kind and waits()
    local t = s and tonumber(s:readSetting(kind))
    return math.max(1, t or W.GUESS[kind or ""] or W.DEFAULT_GUESS)
end

function W.learn(kind, seconds)
    local s = kind and waits()
    if not s or not seconds or seconds <= 0 then return end
    local old = tonumber(s:readSetting(kind)) or W.GUESS[kind] or W.DEFAULT_GUESS
    s:saveSetting(kind, math.floor((old * 0.6 + seconds * 0.4) * 10 + 0.5) / 10)
    pcall(function() s:flush() end)
end

return W
