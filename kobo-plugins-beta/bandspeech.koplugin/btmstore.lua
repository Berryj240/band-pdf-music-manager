--[[--
Band Speech Timer's one bit of saved state: settings/bandspeech_data.lua keeps `running = { start }` (seconds
since 1970 by this device's clock), so a stopwatch carries on if the screen is closed or the Kobo sleeps.
Nothing else is kept and nothing is sent anywhere.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")

local M = {}

local function path() return DataStorage:getSettingsDir() .. "/bandspeech_data.lua" end

function M.now()
    local ok, socket = pcall(require, "socket")
    if ok and socket.gettime then return socket.gettime() end
    return os.time()
end

--- -> start time of a stopwatch that's going, or nil
function M.running()
    local r = LuaSettings:open(path()):readSetting("running")
    if type(r) == "table" and tonumber(r.start) then return tonumber(r.start) end
end

--- start = a time, or nil for "not running"
function M.setRunning(start)
    local s = LuaSettings:open(path())
    -- (older versions' timings and leaderboard are dropped)
    for _i, k in ipairs({ "timings", "board", "board_at", "board_for" }) do s:delSetting(k) end
    if start then s:saveSetting("running", { start = start }) else s:delSetting("running") end
    s:flush()
end

return M
