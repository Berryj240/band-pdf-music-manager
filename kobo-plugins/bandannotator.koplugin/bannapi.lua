--[[--
Band PDF Annotator: talking to the band website to sync a player's annotations.

The website address and this Kobo's own key come from Band Sync Tool (its settings,
through the plugin: Editor:apiConfig), so they live in one place only. Every request
carries the key in X-Kobo-Key. The website keeps annotations in each ensemble's Dropbox
folder, the same records its Annotate page uses.
]]

local JSON = require("json")
local http = require("socket.http")
local ltn12 = require("ltn12")
local logger = require("logger")
local socket = require("socket")
local socketutil = require("socketutil")

local M = {}

M.SLOW = { block = 75, total = 100 }   -- first contact: the website may be waking up
M.NORMAL = { block = 30, total = 60 }

local function url_encode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end
M.url_encode = url_encode

local function request(cfg, method, path, body, timeouts)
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
            url = cfg.base_url .. path, method = method, headers = headers, source = source,
            sink = socketutil.table_sink(sink), redirect = false,
        })
    end)
    socketutil:reset_timeout()
    if not ok then code = tostring(code) end
    return code, table.concat(sink)
end

--- The same request, with Band Sync Tool's "still working" line (or snake) on screen while it's
-- under way (1.2.0): the request runs in a second process and a tap stops it. Only while a sync has
-- set M.wait_text, inside Trapper's coroutine, and with Band Sync Tool's bswait there; otherwise it
-- runs here as before. Once stopped, the rest of that sync's requests stop at once ("cancelled").
M.wait_text = nil
M.cancelled = false
local function shown_request(cfg, method, path, body, timeouts)
    if M.cancelled then return "cancelled", "" end
    local okw, Wait = pcall(require, "bswait")
    if not M.wait_text or not coroutine.running() or not okw or type(Wait) ~= "table" or type(Wait.run) ~= "function" then
        return request(cfg, method, path, body, timeouts)
    end
    local ok, done, out = pcall(Wait.run, M.wait_text, function()
        local code, b = request(cfg, method, path, body, timeouts)
        return tostring(code) .. "\0" .. (b or "")
    end, { kind = path:match("^[^?]*") })
    if not ok then
        logger.warn("Band PDF Annotator: the moving line failed, asking without it:", done)
        return request(cfg, method, path, body, timeouts)
    end
    if not done then
        M.cancelled = true
        return "cancelled", ""
    end
    local c, b = (out or ""):match("^(.-)%z(.*)$")
    if not c then return "no answer", "" end
    return tonumber(c) or c, b
end

local function decode(body)
    local ok, data = pcall(JSON.decode, body)
    if ok and type(data) == "table" then return data end
end

--- (message, code) for a failed request; code = the website's own ("signed_out", ...).
local function explain(code, data)
    local kind = data and type(data.code) == "string" and data.code or nil
    if code == "cancelled" then return "Stopped.", "cancelled" end
    if type(code) ~= "number" then
        local e = tostring(code)
        if e:find("timeout", 1, true) or e:find("wantread", 1, true) or e:find("wantwrite", 1, true) then
            return "The band website took too long to answer. Please try again in a minute."
        end
        return "Could not reach the band website. Check the Wi-Fi and try again."
    end
    if code == 401 then
        return "This Kobo has been signed out of the band website. Choose Tools → Band Sync Tool → Sync music now to sign in again.", "signed_out"
    end
    if data and type(data.message) == "string" then return data.message, kind end
    return "The band website replied with an error (" .. code .. "). Please try again later.", kind
end

--- GET/POST returning decoded JSON with status "success", or nil + message + code.
local function call(cfg, method, path, tbl, timeouts, attempts)
    local last, kind
    for attempt = 1, attempts or 1 do
        local code, body = shown_request(cfg, method, path, tbl and JSON.encode(tbl) or nil, timeouts)
        local data = decode(body)
        if code == 200 and data and data.status == "success" then return data end
        last, kind = explain(code, data)
        logger.warn("Band PDF Annotator:", method, path, "failed:", code)
        if (type(code) == "number" and code < 500) or code == "cancelled" then break end
        if attempt < (attempts or 1) then socket.sleep(2) end
    end
    return nil, last, kind
end

--- The band's names list (the site names list).
function M.players(cfg, timeouts)
    local data, err, kind = call(cfg, "GET", "/api/kobo/hello", nil, timeouts or M.SLOW, 2)
    if not data then return nil, err, kind end
    return type(data.names) == "table" and data.names or {}
end

--- Records of this player's annotations changed since `cursor` (the website's own text).
function M.pull(cfg, player, cursor, timeouts)
    return call(cfg, "POST", "/api/kobo/annotations-pull", { player = player, cursor = cursor or "" },
        timeouts or M.NORMAL, 2)
end

-- Safe to repeat: the website ignores annotations it already has and rub-outs already done.
function M.push(cfg, player, items, timeouts)
    return call(cfg, "POST", "/api/kobo/annotations-push", { player = player, items = items }, timeouts or M.NORMAL, 2)
end

return M
