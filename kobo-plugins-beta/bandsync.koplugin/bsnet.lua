--[[--
Band Sync Tool: is there really internet, or just Wi-Fi? (from JBs Cloud Storage)

KOReader's own check (NetworkMgr:isOnline) only asks whether names can be looked up,
which Wi-Fi with a login page ("captive portal", e.g. open work/café Wi-Fi) usually
allows. So the first real request fails with a confusing error.

This asks the same well-known "are you online?" addresses phones use. Each should
answer with something exact; a login page answers with its own page or a redirect
instead. Plain http on purpose: a login page can only show itself on http.

check() → "ok" | "login" (a login page answered) | "none" (nothing answered)
Takes about a second normally; at most a few seconds per address when nothing answers.
]]

local M = {}

M.PROBES = {
    { url = "http://connectivitycheck.gstatic.com/generate_204",
      ok = function(code, _body) return code == 204 end },
    { url = "http://captive.apple.com/hotspot-detect.html",
      ok = function(code, body) return code == 200 and body:find("Success", 1, true) ~= nil end },
}
M.TIMEOUT = { block = 4, total = 5 }

--- One request: returns code (number) + body, or nil + error. request(url) is injectable for tests.
local function default_request(url)
    local http = require("socket.http")
    local ltn12 = require("ltn12")
    local socketutil = require("socketutil")
    local body = {}
    socketutil:set_timeout(M.TIMEOUT.block, M.TIMEOUT.total)
    local ok, r1, code = pcall(http.request, {
        url = url, method = "GET", redirect = false,
        sink = ltn12.sink.table(body),
        headers = { ["Cache-Control"] = "no-cache" },
    })
    socketutil:reset_timeout()
    if not ok then return nil, tostring(r1) end
    if r1 == nil or type(code) ~= "number" then return nil, tostring(code) end
    return code, table.concat(body):sub(1, 4096)
end

--- "ok", "login" or "none". The first address that answers decides; if neither answers, "none".
function M.check(request)
    request = request or default_request
    for _i, probe in ipairs(M.PROBES) do
        local code, body = request(probe.url)
        if type(code) == "number" then
            return probe.ok(code, body or "") and "ok" or "login"
        end
    end
    return "none"
end

return M
