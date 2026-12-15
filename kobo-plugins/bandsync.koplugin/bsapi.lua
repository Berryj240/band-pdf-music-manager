--[[--
Band Sync Tool: talking to the band website, and downloading music from the short-lived
links it hands out. The download code is JBs Cloud Storage's (resumable .part file, retries,
size check), without any Dropbox login: the links need none.

request(site, path, opts) -> code, data (decoded JSON table, or nil), err
  opts = { method = "GET"|"POST", body = table (sent as JSON), key = this Kobo's key }
download(url, dest, expected_size, notify) -> true | false, reason
  notify(text) -> false to stop (Trapper:info).
]]

local http = require("socket.http")
local ltn12 = require("ltn12")
local socket = require("socket")
local socketutil = require("socketutil")
local logger = require("logger")

local M = {
    MAX_ATTEMPTS = 4,
    BLOCK_TIMEOUT = 20,
    ATTEMPT_TIMEOUT = 600,
    REQUEST_TIMEOUT = { block = 30, total = 120 },
    RETRY_TIMEOUT = { block = 75, total = 180 },     -- the second try, while the website wakes up
    MIN_SALVAGE = 64 * 1024,
}

local function log(...) logger.warn("BandSync:", ...) end

local function json()
    return require("json")
end

--- The site's address as typed: add https:// if missing, no / at the end.
function M.clean_site(s)
    s = tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""):gsub("/+$", "")
    if s ~= "" and not s:match("^https?://") then s = "https://" .. s end
    return s
end

--- A link from the website may be relative (test sites); make it whole.
function M.absolute(site, url)
    if url:match("^https?://") then return url end
    return site .. url
end

--- Is this network error the website being slow (often: waking up)? With HTTPS a timeout can
-- come back as LuaSec's "wantread"/"wantwrite" instead of "timeout".
function M.is_timeout(err)
    local e = tostring(err or "")
    return e:find("timeout", 1, true) ~= nil or e:find("wantread", 1, true) ~= nil
        or e:find("wantwrite", 1, true) ~= nil
end

local function request_once(site, path, opts, timeouts)
    local body_text, headers = nil, { ["Accept"] = "application/json" }
    if opts.body then
        body_text = json().encode(opts.body)
        headers["Content-Type"] = "application/json"
        headers["Content-Length"] = tostring(#body_text)
    end
    if opts.key then headers["X-Kobo-Key"] = opts.key end
    local out = {}
    socketutil:set_timeout(timeouts.block, timeouts.total)
    local ok, r1, code = pcall(http.request, {
        url = site .. path, method = opts.method or (opts.body and "POST" or "GET"), headers = headers,
        source = body_text and ltn12.source.string(body_text) or nil,
        sink = ltn12.sink.table(out),
    })
    socketutil:reset_timeout()
    if not ok then return nil, nil, tostring(r1) end
    if r1 == nil then return nil, nil, tostring(code) end
    local text = table.concat(out)
    if opts.raw then return code, text, nil end
    local okj, data = pcall(json().decode, text)
    if not okj or type(data) ~= "table" then data = nil end
    return code, data, nil
end

--- One call to the website: (code, data, err). A call that times out (the website waking up) is
-- tried once more after a short pause, with longer to answer.
function M.request(site, path, opts)
    opts = opts or {}
    local code, data, err = request_once(site, path, opts, M.REQUEST_TIMEOUT)
    if err and M.is_timeout(err) and not opts.no_retry then
        pcall(function() require("socket").sleep(3) end)
        code, data, err = request_once(site, path, opts, M.RETRY_TIMEOUT)
    end
    return code, data, err
end

--- M.request with a "still working" line while it waits (bswait: the request runs in a second
-- process, the screen moves about once a second, a tap stops it). Only from inside Trapper:wrap;
-- elsewhere it's M.request with the message shown once. -> code, data, err ("cancelled" if stopped)
-- `reading`, if given, is shown while a big answer is read (that part can't move).
function M.request_shown(site, path, opts, text, reading)
    local Wait = require("bswait")
    local raw = {}
    for k, v in pairs(opts or {}) do raw[k] = v end
    raw.raw = true
    local ok, out = Wait.run(text, function()
        local code, body, err = M.request(site, path, raw)
        return tostring(code or "") .. "\0" .. tostring(err or "") .. "\0" .. (body or "")
    end, { kind = path:match("^[^?]*") })
    if not ok then return nil, nil, "cancelled" end
    local c, e, body = (out or ""):match("^(.-)%z(.-)%z(.*)$")
    if not c then return nil, nil, "no answer" end
    if e ~= "" then return nil, nil, e end
    if reading and #body > 200000 then require("ui/trapper"):info(reading) end
    local okj, data = pcall(json().decode, body)
    if not okj or type(data) ~= "table" then data = nil end
    return tonumber(c), data, nil
end

--- JSON text of a Lua table (for a request's query string).
function M.encode(t)
    return json().encode(t)
end

--- A readable reason for a failed request.
function M.describe(code, data, err)
    if data and type(data.message) == "string" then return data.message end
    if err == "cancelled" then return "Stopped." end
    if err then
        if M.is_timeout(err) then return "The band website took too long to answer. It may be waking up: try again in a minute." end
        return "The band website couldn't be reached (" .. tostring(err) .. ")."
    end
    if code == 404 then return "That isn't the band website's address (or it's an older version)." end
    if code == 502 or code == 503 then return "The band website is starting up or busy. Try again in a minute." end
    return "The band website answered with an error (" .. tostring(code) .. ")."
end

---------------------------------------------------------------------------
-- Downloads (from JBs Cloud Storage)
---------------------------------------------------------------------------

local function file_size(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local size = f:seek("end")
    f:close()
    return size
end
M.file_size = file_size

local function append_file(src, dst)
    local fin = io.open(src, "rb")
    if not fin then return false end
    local fout = io.open(dst, "ab")
    if not fout then fin:close() return false end
    local ok = true
    while true do
        local block = fin:read(65536)
        if not block then break end
        if not fout:write(block) then ok = false break end
    end
    fin:close()
    fout:close()
    return ok
end

local function retryable(code)
    return type(code) ~= "number" or code == 429 or code >= 500
end

local function start_of_content_range(headers)
    local v = headers and headers["content-range"]
    return v and tonumber(v:match("bytes%s+(%d+)%-"))
end

function M.download(url, dest, expected_size, notify)
    local part, chunk = dest .. ".part", dest .. ".chunk"
    local name = dest:match("[^/]+$")
    local last_err = "unknown error"
    local range_ok = false
    for attempt = 1, M.MAX_ATTEMPTS do
        local have = file_size(part) or 0
        if expected_size and have > expected_size then os.remove(part); have = 0 end
        if expected_size and have == expected_size then last_err = nil break end
        local fh, ferr = io.open(chunk, "wb")
        if not fh then return false, "cannot write " .. chunk .. " (" .. tostring(ferr) .. ")" end
        local headers = {}
        if have > 0 then headers["Range"] = "bytes=" .. have .. "-" end
        local started, got = os.time(), 0
        local sink = function(data)
            if data then
                if os.time() - started > M.ATTEMPT_TIMEOUT then return nil, "attempt timeout" end
                local okw, werr = fh:write(data)
                if not okw then return nil, werr end
                got = got + #data
            end
            return 1
        end
        socketutil:set_timeout(M.BLOCK_TIMEOUT, M.ATTEMPT_TIMEOUT)
        local ok, code, resp_headers = pcall(function()
            return socket.skip(1, http.request{ url = url, method = "GET", headers = headers, sink = sink })
        end)
        socketutil:reset_timeout()
        fh:close()
        if not ok then code, resp_headers = tostring(code), nil end
        local keep_going = true
        if code == 200 or code == 206 then
            local good = true
            if code == 206 then
                local from = start_of_content_range(resp_headers)
                if have > 0 and from ~= have then good = false; last_err = "server resumed from the wrong place"
                else range_ok = true end
            end
            if good then
                if code == 206 and have > 0 then
                    if not append_file(chunk, part) then good = false; last_err = "could not add to " .. part end
                else
                    os.remove(part)
                    if not os.rename(chunk, part) then good = false; last_err = "could not write " .. part end
                end
            end
            if good then
                last_err = nil
                if expected_size == nil or (file_size(part) or 0) >= expected_size then keep_going = false
                else last_err = "connection ended early" end
            end
        else
            last_err = type(code) == "number" and ("error " .. code) or tostring(code)
            if type(code) ~= "number" and got >= M.MIN_SALVAGE and (have == 0 or range_ok) then
                if have == 0 then os.remove(part); os.rename(chunk, part) else append_file(chunk, part) end
            end
            if code == 416 then os.remove(part)
            elseif code == 403 or code == 404 or code == 410 then
                os.remove(chunk)
                return false, "the download link has expired"
            elseif not retryable(code) then
                os.remove(chunk)
                return false, last_err
            end
        end
        os.remove(chunk)
        if not keep_going then break end
        log(name, "attempt", attempt, "failed:", last_err)
        if attempt < M.MAX_ATTEMPTS then
            if notify and notify(string.format("Retrying (%d/%d)…\n%s", attempt + 1, M.MAX_ATTEMPTS, name)) == false then
                return false, "cancelled"
            end
            socket.sleep(math.min(2 ^ attempt, 10))
        end
    end
    local final = file_size(part)
    if not final then return false, last_err or "nothing was received" end
    if expected_size and final ~= expected_size then
        return false, string.format("incomplete: %d of %d bytes", final, expected_size)
    end
    os.remove(dest)
    if not os.rename(part, dest) then return false, "could not move the finished download into place" end
    return true
end

return M
