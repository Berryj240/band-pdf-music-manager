--[[--
Band PDF Annotator: syncing a player's annotations with the band website.
  1. Send: every piece with unsent annotations / rub-outs / "I've checked" (batches of 20).
  2. Fetch: everything of this player's that changed since the last sync (the
     website hands out a cursor, kept here per name), so annotations made on the website or another Kobo arrive,
     for every piece, even ones not in a setlist on this Kobo yet.
Sync.runAll does this for every name used on this Kobo (a spare Kobo passed
around ends up syncing everyone who has used it), skipping names that are no
longer on the band's list.
Blocking: call it from inside Trapper / a network-ready callback.
]]

local logger = require("logger")

local Api = require("bannapi")
local Core = require("banncore")

local Sync = {}

local BATCH = 20
local MAX_PAGES = 200   -- safety stop for the fetch loop

--- Returns a summary { sent = pieces sent, received = records fetched, failed = n, err = message|nil }.
-- progress(text) is called with short status messages (optional).
function Sync.run(cfg, player, store, settings, progress)
    store:beginBatch()
    local ok, summary = pcall(Sync.runOne, cfg, player, store, settings, progress)
    store:endBatch()
    if not ok then error(summary) end
    return summary
end

function Sync.runOne(cfg, player, store, settings, progress)
    local summary = { sent = 0, received = 0, failed = 0 }
    progress = progress or function() end

    -- 1. send
    local todo = store:records(player, true)
    for i = 1, #todo, BATCH do
        progress(#todo > 0 and ("Sending your annotations… (" .. math.min(i + BATCH - 1, #todo) .. "/" .. #todo .. ")") or "Sending your annotations…")
        local batch, items = {}, {}
        for j = i, math.min(i + BATCH - 1, #todo) do
            batch[#batch + 1] = todo[j]
            items[#items + 1] = Core.pushItem(todo[j])
        end
        local data, err, kind = Api.push(cfg, player, items, i == 1 and Api.SLOW or Api.NORMAL)
        if not data then
            summary.err, summary.err_code = err, kind
            summary.failed = summary.failed + #todo - i + 1
            return summary
        end
        for j, result in ipairs(data.results or {}) do
            local record, item = batch[j], items[j]
            if record and result.ok and type(result.record) == "table" then
                Core.afterPush(record, item, Core.clean(result.record) or {})
                store:save(record)
                summary.sent = summary.sent + 1
            elseif record then
                summary.failed = summary.failed + 1
                logger.warn("Band PDF Annotator: website refused annotations for", record.file, result.message)
            end
        end
    end

    -- 2. fetch
    progress("Fetching your annotations…")
    local cursor_key = "cursor|" .. player
    local cursor = settings:readSetting(cursor_key) or ""
    for _page = 1, MAX_PAGES do
        local data, err, kind = Api.pull(cfg, player, cursor, (#todo == 0 and cursor == "") and Api.SLOW or Api.NORMAL)
        if not data then
            summary.err, summary.err_code = err, kind
            return summary
        end
        for _, rec in ipairs(data.records or {}) do
            rec = Core.clean(rec) or {}
            local ensemble = rec.ensemble
            if type(rec.num) == "string" and type(rec.file) == "string" and Core.validEnsemble(ensemble) then
                local record = store:getForServer(player, rec.num, rec.file, ensemble)
                Core.applyPull(record, rec)
                store:save(record)
                summary.received = summary.received + 1
            end
        end
        -- The website's clock: phone links are dated by it (Kobos have no network time).
        if type(data.now) == "number" then settings:saveSetting("clock_offset", data.now - os.time()) end
        cursor = data.cursor or ""
        settings:saveSetting(cursor_key, cursor)
        settings:flush()
        if not data.has_more then break end
    end
    return summary
end

--[[--
Sync every name in `names` (current first) that is still on the band's list.
Returns { sent, received, failed, synced = n names, err, gone_current = bool }.
`band` = the band's list of names (from Api.players).
]]
function Sync.runAll(cfg, names, current, band, store, settings, progress)
    local total = { sent = 0, received = 0, failed = 0, synced = 0 }
    progress = progress or function() end
    local on_list = {}
    for _, n in ipairs(band or {}) do on_list[n] = true end
    local order = {}
    if current then order[1] = current end
    for _, n in ipairs(names) do
        if n ~= current then order[#order + 1] = n end
    end
    local several = #order > 1
    for _, name in ipairs(order) do
        if not on_list[name] then
            -- Removed from the band's list: kept on the Kobo, not synced.
            if name == current then total.gone_current = true end
        else
            local s = Sync.run(cfg, name, store, settings, function(text)
                progress(several and (name .. ": " .. text) or text)
            end)
            total.sent = total.sent + s.sent
            total.received = total.received + s.received
            total.failed = total.failed + s.failed
            if s.err then
                total.err, total.err_code = s.err, s.err_code
                return total
            end
            total.synced = total.synced + 1
        end
    end
    return total
end

--- One line for the player.
function Sync.describe(summary)
    if summary.err then
        local done = summary.sent > 0 and (" (" .. summary.sent .. " piece(s) sent before that)") or ""
        return "Annotations not synced: " .. summary.err .. done
    end
    local parts = {}
    if summary.sent > 0 then parts[#parts + 1] = summary.sent .. " piece(s) sent" end
    if summary.received > 0 then parts[#parts + 1] = summary.received .. " piece(s) updated" end
    if summary.failed > 0 then parts[#parts + 1] = summary.failed .. " piece(s) refused" end
    local who = (summary.synced or 1) > 1 and (" for " .. summary.synced .. " names") or ""
    if #parts == 0 then return "Annotations" .. who .. ": up to date." end
    return "Annotations synced" .. who .. ": " .. table.concat(parts, ", ") .. "."
end

return Sync
