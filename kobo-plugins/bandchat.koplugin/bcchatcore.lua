--[[--
Band Chat & Games: Band chat rules, pure Lua (no KOReader parts), so they can be tested on their own.

Saved state (koreader/settings/bandchat.lua, key "chat"):
    {
      cursor   = "2026-10-24/17",   -- how far this Kobo has read (from the website)
      messages = { msg, ... },      -- the latest messages, oldest first (MAX_KEEP)
      outbox   = { {id, from, text, written, held}, ... },  -- written here, not sent yet
      failed   = { {id, from, text, written, error}, ... }, -- the website refused these
      clock_day = "2026-10-24",     -- the band's local day the clock was last checked
    }
A msg from the website: {id, from, to, text, t, at = "14:22", day = "2026-10-24",
day_label = "Sat 24 Oct", wrote = "13:40" (only when written well before it arrived)}.
All times shown come from the website (the band's local time), so a Kobo with a wrong clock still shows
the right times. The Kobo's own clock is only used to say how long ago a waiting message
was written ("age").
]]

local M = {}

M.MAX_TEXT = 500
M.MAX_SEND = 20
M.MAX_KEEP = 150
M.CLOCK_SLACK = 120   -- seconds the Kobo's clock may be out before we offer to set it

--- A fresh, empty state (or a tidied copy of a saved one).
function M.state(saved)
    local s = type(saved) == "table" and saved or {}
    if type(s.messages) ~= "table" then s.messages = {} end
    if type(s.outbox) ~= "table" then s.outbox = {} end
    if type(s.failed) ~= "table" then s.failed = {} end
    if type(s.cursor) ~= "string" then s.cursor = "" end
    return s
end

--- Tidy what was typed: no control characters, no leading/trailing spaces, at most MAX_TEXT
-- characters (UTF-8 aware, so a letter is never cut in half).
function M.clean_text(text)
    if type(text) ~= "string" then return "" end
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    text = text:gsub("[%z\1-\9\11-\31\127]", "")
    text = text:gsub("\n\n\n+", "\n\n")
    text = text:gsub("^%s+", ""):gsub("%s+$", "")
    local count, cut = 0, nil
    for pos in text:gmatch("()[^\128-\191][\128-\191]*") do
        count = count + 1
        if count > M.MAX_TEXT then cut = pos break end
    end
    if cut then text = text:sub(1, cut - 1):gsub("%s+$", "") end
    return text
end

--- A new message id: "kobo-" + 16 hex characters. rand(n) → 1..n (math.random by default).
function M.new_id(rand)
    rand = rand or math.random
    local hex = {}
    for i = 1, 16 do hex[i] = string.format("%x", rand(16) - 1) end
    return "kobo-" .. table.concat(hex)
end

--- Put a typed message in the outbox. Returns the item, or nil if there's nothing to send.
function M.add(s, from, text, now, rand)
    text = M.clean_text(text)
    if text == "" or type(from) ~= "string" or from == "" then return nil end
    local item = { id = M.new_id(rand), from = from, text = text, written = now }
    table.insert(s.outbox, item)
    return item
end

--- Mark everything already waiting as "held": sent only after the player says so
-- (they were written before the chat was last closed).
function M.hold_all(s)
    local n = 0
    for _i, item in ipairs(s.outbox) do
        item.held = true
        n = n + 1
    end
    return n
end

function M.held(s)
    local list = {}
    for _i, item in ipairs(s.outbox) do
        if item.held then table.insert(list, item) end
    end
    return list
end

function M.release_held(s)
    for _i, item in ipairs(s.outbox) do item.held = nil end
end

function M.drop_held(s)
    local keep = {}
    for _i, item in ipairs(s.outbox) do
        if not item.held then table.insert(keep, item) end
    end
    s.outbox = keep
end

--- What to send now: the waiting messages that aren't held, oldest first, at most MAX_SEND.
-- age = how many seconds ago it was written (by this Kobo's clock; never negative).
function M.outgoing(s, now)
    local list = {}
    for _i, item in ipairs(s.outbox) do
        if not item.held then
            table.insert(list, { id = item.id, from = item.from, text = item.text,
                                 age = math.max(0, (now or 0) - (item.written or now or 0)) })
            if #list >= M.MAX_SEND then break end
        end
    end
    return list
end

function M.has_unsent(s)
    for _i, item in ipairs(s.outbox) do
        if not item.held then return true end
    end
    return false
end

--- Take in the website's answer to an exchange. Returns true if anything shown changed.
function M.merge(s, reply)
    if type(reply) ~= "table" then return false end
    local changed = false
    local known = {}
    if reply.reset then
        local before = #s.messages
        s.messages = {}
        changed = before > 0
    end
    for _i, m in ipairs(s.messages) do known[m.id] = true end
    for _i, m in ipairs(type(reply.messages) == "table" and reply.messages or {}) do
        if type(m) == "table" and m.id and not known[m.id] then
            known[m.id] = true
            table.insert(s.messages, m)
            changed = true
        end
    end
    while #s.messages > M.MAX_KEEP do
        table.remove(s.messages, 1)
    end
    -- Results for what was sent: delivered → leaves the outbox (it's in messages now, or
    -- will be at the next fetch); refused → kept aside with the reason.
    local done, refused = {}, {}
    for _i, r in ipairs(type(reply.results) == "table" and reply.results or {}) do
        if type(r) == "table" and r.id then
            if r.ok then
                done[r.id] = true
                if type(r.message) == "table" and not known[r.id] then
                    known[r.id] = true
                    table.insert(s.messages, r.message)
                end
            else
                refused[r.id] = r.error or "Not sent."
            end
        end
    end
    local keep = {}
    for _i, item in ipairs(s.outbox) do
        if done[item.id] or known[item.id] then
            changed = true
        elseif refused[item.id] then
            item.error = refused[item.id]
            item.held = nil
            table.insert(s.failed, item)
            changed = true
        else
            table.insert(keep, item)
        end
    end
    s.outbox = keep
    if type(reply.cursor) == "string" then s.cursor = reply.cursor end
    return changed
end

--- Everything to show, oldest first: messages, then failed, then waiting ones.
-- Each entry: {kind = "msg" | "waiting" | "failed", msg or item}.
function M.timeline(s)
    local list = {}
    for _i, m in ipairs(s.messages) do table.insert(list, { kind = "msg", msg = m }) end
    for _i, item in ipairs(s.failed) do table.insert(list, { kind = "failed", item = item }) end
    for _i, item in ipairs(s.outbox) do table.insert(list, { kind = "waiting", item = item }) end
    return list
end

--- How far the Kobo's clock is from the band's local time, in seconds (positive = Kobo is ahead).
-- Both are wall-clock tables {year, month, day, hour, min, sec}; comparing them the same
-- way means time zones don't matter.
function M.clock_diff(kobo, uk)
    if type(kobo) ~= "table" or type(uk) ~= "table" then return 0 end
    local function stamp(y, mo, d, h, mi, sec)
        return os.time{ year = y, month = mo, day = d, hour = h, min = mi, sec = sec or 0, isdst = false }
    end
    local a = stamp(kobo.year, kobo.month, kobo.day, kobo.hour, kobo.min, kobo.sec)
    local b = stamp(uk.y, uk.m, uk.d, uk.H, uk.M, uk.S)
    if not a or not b then return 0 end
    return a - b
end

--- Should the clock be offered for setting? Once a day, and only if it's out by more than CLOCK_SLACK.
function M.clock_check(s, today, kobo, uk)
    if s.clock_day == today then return false end
    s.clock_day = today
    return math.abs(M.clock_diff(kobo, uk)) > M.CLOCK_SLACK
end

--- When the clock is set, waiting messages keep their real age.
function M.shift_written(s, delta)
    for _i, item in ipairs(s.outbox) do
        if item.written then item.written = item.written + delta end
    end
end

--- "13:05" from a wall-clock table.
function M.hhmm(t)
    return string.format("%02d:%02d", t.hour or t.H or 0, t.min or t.M or 0)
end

return M
