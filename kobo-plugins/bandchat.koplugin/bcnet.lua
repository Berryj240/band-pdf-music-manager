--[[--
Band Tools & Games: talking to the band website without ever freezing the Kobo (from JBs Games'
jbgchatnet.lua).

Every request runs in a background process (KOReader's ffiutil.runInSubProcess), and the
screen checks for its answer a few times a second. So bad Wi-Fi, a login page or the website
waking up never stop the buttons working, and closing a screen simply stops the background
process (instant).

The website address and this Kobo's own key come from Band Sync Tool's settings
(koreader/settings/bandsync.lua, read fresh each time), sent as X-Kobo-Key. The "is there
real internet?" check is Band Sync Tool's bsnet.lua when it's there.
]]

local DataStorage = require("datastorage")
local JSON = require("json")
local LuaSettings = require("luasettings")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local M = {}

M.FIRST = { block = 75, total = 100 }   -- first contact: the website may be waking up (~1 min)
M.NORMAL = { block = 15, total = 20 }
M.LONG = { block = 45, total = 50 }     -- a question the website may hold up to 25 s
M.POLL_INTERVAL = 0.25                  -- how often the screen looks for an answer

local function sync_file(name)
    for _i, dir in ipairs({ DataStorage:getDataDir() .. "/plugins", "plugins" }) do
        local path = dir .. "/bandsync.koplugin/" .. name
        if lfs.attributes(path, "mode") == "file" then return path end
    end
end

--- Band Sync Tool's settings, read fresh (nil if it has none yet).
function M.sync_settings()
    local ok, s = pcall(LuaSettings.open, LuaSettings, DataStorage:getSettingsDir() .. "/bandsync.lua")
    if ok and s then return s end
end

--- {base_url, key} or nil + message.
function M.config()
    local s = M.sync_settings()
    local site, key = s and s:readSetting("site"), s and s:readSetting("key")
    if type(site) ~= "string" or site == "" or type(key) ~= "string" or key == "" then
        return nil, "This Kobo isn't signed in to the band website yet. Choose Tools → Band Sync Tool → Sync music now first."
    end
    return { base_url = (site:gsub("/+$", "")), key = key }
end

---------------------------------------------------------------------------
-- Background jobs
---------------------------------------------------------------------------

--- Run task() in a background process; on_done(result) or on_done(nil, error) later, on
-- the main screen. task must return something JSON can carry. Returns a job with :cancel().
-- If a background process can't be started, the task runs here instead (blocking).
function M.run(task, on_done, max_seconds)
    local job = { done = false }
    local function finish(res, err)
        if job.done then return end
        job.done = true
        on_done(res, err)
    end
    local pid, fd = ffiutil.runInSubProcess(function(_pid, write_fd)
        local ok, res = pcall(task)
        local out = JSON.encode({ ok = ok, res = ok and res or nil, err = (not ok) and tostring(res) or nil })
        ffiutil.writeToFD(write_fd, out, true)
    end, true)
    if not pid then
        logger.warn("Band Tools & Games: no background process (", fd, "), running here")
        local ok, res = pcall(task)
        UIManager:nextTick(function() if ok then finish(res) else finish(nil, tostring(res)) end end)
        function job.cancel() job.done = true end
        return job
    end
    local started = os.time()
    local check
    local function reap()
        if not ffiutil.isSubProcessDone(pid) then UIManager:scheduleIn(1, reap) end
    end
    function job.cancel()
        if job.done then return end
        job.done = true
        UIManager:unschedule(check)
        pcall(ffiutil.terminateSubProcess, pid)
        pcall(function() require("ffi").C.close(fd) end)
        UIManager:scheduleIn(1, reap)
    end
    check = function()
        if job.done then return end
        local exited = ffiutil.isSubProcessDone(pid)
        local waiting = ffiutil.getNonBlockingReadSize(fd)
        if exited or (waiting and waiting > 0) then
            local data = ffiutil.readAllFromFD(fd)
            if not exited then UIManager:scheduleIn(0.5, reap) end
            local ok, out = pcall(JSON.decode, data or "")
            if not ok or type(out) ~= "table" then
                return finish(nil, "no answer")
            end
            if not out.ok then return finish(nil, out.err or "error") end
            return finish(out.res)
        end
        if max_seconds and os.time() - started > max_seconds then
            job.cancel()
            return on_done(nil, "timeout")
        end
        UIManager:scheduleIn(M.POLL_INTERVAL, check)
    end
    UIManager:scheduleIn(M.POLL_INTERVAL, check)
    return job
end

---------------------------------------------------------------------------
-- What runs in the background process
---------------------------------------------------------------------------

--- Is there real internet? "ok" | "login" | "none" (Band Sync Tool's check, if it's there).
function M.netcheck_task()
    local path = sync_file("bsnet.lua")
    if not path then return "ok" end   -- no Band Sync Tool: just try the website
    local ok, m = pcall(dofile, path)
    if not ok or type(m) ~= "table" or not m.check then return "ok" end
    local ok2, status = pcall(m.check)
    return ok2 and status or "ok"
end

--- One HTTP call to the website → {code = number or error text, body = text}.
function M.request_task(cfg, method, path, tbl, timeouts)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local body = tbl and JSON.encode(tbl) or nil
    local sink = {}
    local headers = { ["X-Kobo-Key"] = cfg.key, ["Accept"] = "application/json" }
    local source
    if body then
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#body)
        source = ltn12.source.string(body)
    end
    timeouts = timeouts or M.NORMAL
    socketutil:set_timeout(timeouts.block, timeouts.total)
    local ok, code = pcall(function()
        return socket.skip(1, http.request{
            url = cfg.base_url:gsub("/+$", "") .. path, method = method, headers = headers, source = source,
            sink = socketutil.table_sink(sink), redirect = false,
        })
    end)
    socketutil:reset_timeout()
    if not ok then code = tostring(code) end
    return { code = code, body = table.concat(sink) }
end

--- Turn an HTTP answer into (data) or (nil, message for the player, kind).
-- kind: "network" (try again later), "refused" (key/setup problem), "error".
function M.decode(res)
    if type(res) ~= "table" then return nil, "Could not reach the band website.", "network" end
    local code = res.code
    local ok, data = pcall(JSON.decode, res.body or "")
    if not ok or type(data) ~= "table" then data = nil end
    if code == 200 and data and data.status == "success" then return data end
    if type(code) ~= "number" then
        return nil, "Could not reach the band website.", "network"
    end
    if code == 401 or code == 302 then
        return nil, "This Kobo has been signed out of the band website. Sign in again in Tools → Band Sync Tool → Sync music now.", "refused"
    end
    if data and type(data.message) == "string" then
        return nil, data.message, (code >= 500) and "network" or "error"
    end
    return nil, "The band website had a problem (" .. tostring(code) .. ").", (code >= 500) and "network" or "error"
end

return M
