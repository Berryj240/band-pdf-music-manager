--[[--
Band Updater: talking to the band website, which serves the plugins (/api/kobo/plugins/manifest
and /api/kobo/plugins/file). The address and this Kobo's own key come from Band Sync Tool's
settings (koreader/settings/bandsync.lua, read fresh each time; Band Sync Tool writes them when
the Kobo signs in). The update channel ("beta" for a Kobo trying test versions) is kept in this
plugin's own settings (main.lua).
]]

local DataStorage = require("datastorage")
local JSON = require("json")
local LuaSettings = require("luasettings")
local http = require("socket.http")
local logger = require("logger")
local socket = require("socket")
local socketutil = require("socketutil")

local M = {}

M.SLOW = { block = 75, total = 100 }   -- first contact: the website may be waking up
M.NORMAL = { block = 30, total = 90 }

local function url_encode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

--- {base_url, key} or nil + message.
function M.config()
    local ok, s = pcall(LuaSettings.open, LuaSettings, DataStorage:getSettingsDir() .. "/bandsync.lua")
    local site = ok and s:readSetting("site")
    local key = ok and s:readSetting("key")
    if type(site) ~= "string" or site == "" or type(key) ~= "string" or key == "" then
        return nil, "this Kobo isn't signed in to the band website yet (Band Sync Tool → Sync music now)"
    end
    return { base_url = (site:gsub("/+$", "")), key = key }
end

local function channel_query(channel)
    return channel == "beta" and "channel=beta" or nil
end

local function explain(code)
    if type(code) ~= "number" then
        local e = tostring(code)
        if e:find("timeout", 1, true) or e:find("wantread", 1, true) or e:find("wantwrite", 1, true) then
            return "the band website took too long to answer"
        end
        return "couldn't reach the band website"
    end
    if code == 401 then
        return "this Kobo has been signed out of the band website (Band Sync Tool → Sync music now signs it in again)"
    end
    return "the band website replied with an error (" .. code .. ")"
end

-- make_sink() is called after the timeouts are set, so the sink honours the total timeout.
local function request(cfg, path, make_sink, timeouts)
    socketutil:set_timeout(timeouts.block, timeouts.total)
    local sink = make_sink()
    local ok, code = pcall(function()
        return socket.skip(1, http.request{
            url = cfg.base_url .. path, method = "GET",
            headers = { ["X-Kobo-Key"] = cfg.key, ["Accept"] = "application/json" },
            sink = sink, redirect = false,
        })
    end)
    socketutil:reset_timeout()
    if not ok then code = tostring(code) end
    return code
end

--- The manifest request with Band Sync Tool's "still working" line (or snake) on screen (1.1.0):
-- the request runs in a second process and a tap stops it. Only with M.wait_text set, inside
-- Trapper's coroutine and with Band Sync Tool's bswait there; otherwise asked here as before.
-- Returns code (number, error text or "cancelled") and the body.
M.wait_text = nil
local function manifest_request(cfg, path, timeouts)
    local function plain()
        local body = {}
        local code = request(cfg, path, function() return socketutil.table_sink(body) end, timeouts)
        return code, table.concat(body)
    end
    local okw, Wait = pcall(require, "bswait")
    if not M.wait_text or not coroutine.running() or not okw or type(Wait) ~= "table" or type(Wait.run) ~= "function" then
        return plain()
    end
    local ok, done, out = pcall(Wait.run, M.wait_text, function()
        local code, b = plain()
        return tostring(code) .. "\0" .. (b or "")
    end, { kind = (path:gsub("%?.*$", "")) })
    if not ok then
        logger.warn("Band Updater: the moving line failed, asking without it:", done)
        return plain()
    end
    if not done then return "cancelled", "" end
    local c, b = (out or ""):match("^(.-)%z(.*)$")
    if not c then return "no answer", "" end
    return tonumber(c) or c, b
end

--- Any other JSON answer from the band website (1.2.0: the band's settings), with the moving line when
-- M.wait_text is set, allowing for the website waking up. The table, or nil + reason.
function M.get_json(cfg, path)
    local last
    for attempt = 1, 2 do
        local code, body = manifest_request(cfg, path, attempt == 1 and M.SLOW or M.NORMAL)
        if code == "cancelled" then return nil, "stopped" end
        if code == 200 then
            local ok, data = pcall(JSON.decode, body)
            if ok and type(data) == "table" and data.status == "success" then return data end
            last = "the band website sent an answer that couldn't be read"
        else
            last = explain(code)
            logger.warn("Band Updater: request failed:", path, code)
            if type(code) == "number" and code < 500 then break end
        end
        if attempt == 1 then socket.sleep(2) end
    end
    return nil, last
end

--- "bandsync.koplugin:1.6.10,band80s.koplugin:0.3.1" from { [folder] = {version = …} } (band plugins
--- only), so the website's Kobos page can show what this Kobo has (1.3.0). nil when there's nothing.
function M.have_text(installed)
    local items = {}
    for folder, info in pairs(installed or {}) do
        local v = type(info) == "table" and info.version
        if type(folder) == "string" and folder:match("^band[%w_%-]*%.koplugin$") and type(v) == "string"
                and v:match("^%d+[%.%d]*$") then
            table.insert(items, folder .. ":" .. v)
        end
    end
    if #items == 0 then return nil end
    table.sort(items)
    return table.concat(items, ",")
end

--- The manifest table, or nil + reason. Allows for the website waking up. installed (1.3.0, optional):
--- this Kobo's plugins, sent along as `have` for the website's Kobos page.
function M.manifest(cfg, channel, installed)
    local last
    local q = channel_query(channel)
    local have = M.have_text(installed)
    if have then q = (q and (q .. "&") or "") .. "have=" .. url_encode(have) end
    local path = "/api/kobo/plugins/manifest" .. (q and ("?" .. q) or "")
    for attempt = 1, 2 do
        local code, body = manifest_request(cfg, path, attempt == 1 and M.SLOW or M.NORMAL)
        if code == "cancelled" then return nil, "stopped" end
        if code == 200 then
            local ok, data = pcall(JSON.decode, body)
            if ok and type(data) == "table" and data.status == "success" then return data end
            last = "the band website sent an update list that couldn't be read"
        else
            last = explain(code)
            logger.warn("Band Updater: manifest failed:", code)
            if type(code) == "number" and code < 500 then break end
        end
        if attempt == 1 then socket.sleep(2) end
    end
    return nil, last
end

--- Download one plugin file to dest. Returns true or nil + reason. (Size/hash are checked by the caller.)
function M.download(cfg, folder, rel, dest, channel)
    local q = channel_query(channel)
    local last
    for attempt = 1, 3 do
        local fh, ferr = io.open(dest, "wb")
        if not fh then return nil, "couldn't write " .. dest .. " (" .. tostring(ferr) .. ")" end
        local code = request(cfg, "/api/kobo/plugins/file?folder=" .. url_encode(folder) .. "&path=" .. url_encode(rel)
            .. (q and ("&" .. q) or ""),
            function() return socketutil.file_sink(fh) end, M.NORMAL)
        pcall(fh.close, fh) -- file_sink normally closes it already
        if code == 200 then return true end
        last = explain(code)
        logger.warn("Band Updater: download failed:", folder, rel, code)
        if type(code) == "number" and code < 500 then break end
        socket.sleep(2)
    end
    return nil, last
end

return M
