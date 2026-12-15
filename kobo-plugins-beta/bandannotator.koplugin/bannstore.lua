--[[--
Band PDF Annotator: where annotations are kept on the Kobo.

Setlist music (pieces from a piece map): one small file per player + piece in
koreader/settings/bandannotator/, holding a record (see banncore.lua "Records"):
the server's copy of that player's annotations on the piece, plus what this Kobo
hasn't sent yet. Each change is written straight away, so nothing is lost if
the Kobo turns off. index.lua there lists every record's player and whether it
has unsent changes, so a sync doesn't have to open every file (a spare Kobo
can end up holding the whole band's annotations).

By file name ("named", 1.6.0): one file per PDF name in the same folder, key
"n|<name>". Never in the index, so never synced and not anyone's in particular.
Used for merged setlists' pieces and for other PDFs.

Any other PDF ("local"): the record lives in that PDF's own book settings
(its .sdr folder, wherever KOReader keeps those), shared by whoever uses the
Kobo, and is never synced. From 1.6.0 only PDFs that already had annotations kept this
way still use it.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Core = require("banncore")

local md5
do
    local ok, sha2 = pcall(require, "ffi/sha2")
    if ok and sha2 and sha2.md5 then md5 = sha2.md5 end
end

local LOCAL_SETTING = "bandannotator_annotations"
local INDEX_VERSION = 1

local Store = {
    dir = nil,
    cache = {},   -- key -> { settings = LuaSettings, data = record }
}

-- Local records -> the DocSettings they belong to (not saved inside the record).
local local_owner = setmetatable({}, { __mode = "k" })

function Store:init(dir)
    self.dir = dir or (DataStorage:getSettingsDir() .. "/bandannotator")
    if lfs.attributes(self.dir, "mode") ~= "directory" then
        lfs.mkdir(self.dir)
    end
    self.cache = {}
    self.index_file = nil
    self.index = nil
    self.batching = 0
    self.index_dirty = false
end

function Store:path(key)
    return self.dir .. "/" .. Core.storageName(key, md5)
end

---------------------------------------------------------------------------
-- Index: key -> { player = name, pending = true|nil }
---------------------------------------------------------------------------

function Store:loadIndex()
    if self.index then return self.index end
    self.index_file = LuaSettings:open(self.dir .. "/index.lua")
    local idx = self.index_file:readSetting("records")
    if self.index_file:readSetting("version") ~= INDEX_VERSION or type(idx) ~= "table" then
        -- First run (or older version): build it from the record files once.
        idx = {}
        for name in lfs.dir(self.dir) do
            if name:match("%.lua$") and name ~= "index.lua" then
                local s = LuaSettings:open(self.dir .. "/" .. name)
                local data = s:readSetting("record")
                if type(data) == "table" and data.format == 3 and data.key and data.player
                        and data.kind == "piece" then
                    idx[data.key] = { player = data.player,
                                      pending = Core.hasPending(Core.normalise(data)) or nil }
                end
            end
        end
        self.index = idx
        self.index_dirty = true
        self:flushIndex()
    end
    self.index = idx
    return idx
end

---------------------------------------------------------------------------
-- Records
---------------------------------------------------------------------------

local function open(self, key)
    local entry = self.cache[key]
    if entry then return entry end
    local settings = LuaSettings:open(self:path(key))
    local data = settings:readSetting("record")
    if type(data) ~= "table" or data.key ~= key or data.format ~= 3 then data = nil end
    entry = { settings = settings, data = data and Core.normalise(data) or nil }
    self.cache[key] = entry
    return entry
end

function Store:flushIndex()
    if not self.index_dirty or not self.index then return end
    local ok, err = pcall(function()
        self.index_file:saveSetting("version", INDEX_VERSION)
        self.index_file:saveSetting("records", self.index)
        self.index_file:flush()
    end)
    if ok then self.index_dirty = false else logger.warn("Band PDF Annotator: could not save the index", err) end
end

local function noteInIndex(self, record)
    if record.kind ~= "piece" or not record.player then return end
    local idx = self:loadIndex()
    local pending = Core.hasPending(record) or nil
    local entry = idx[record.key]
    if not entry or entry.player ~= record.player or entry.pending ~= pending then
        idx[record.key] = { player = record.player, pending = pending }
        self.index_dirty = true
        if self.batching == 0 then self:flushIndex() end
    end
end

--- Many saves in a row (a sync): write the index once at the end.
function Store:beginBatch()
    self.batching = self.batching + 1
end

function Store:endBatch()
    self.batching = math.max(0, self.batching - 1)
    if self.batching == 0 then self:flushIndex() end
end

--- The local record of a PDF (loc.doc_settings = that book's DocSettings).
local function localRecord(loc)
    local ds = loc.doc_settings
    local data = ds and ds:readSetting(LOCAL_SETTING)
    if type(data) ~= "table" or data.format ~= 3 then
        -- Not stored until something is drawn, so unmarked PDFs get nothing added.
        data = Core.newRecord("local", nil, loc)
    end
    Core.normalise(data)
    local_owner[data] = ds
    return data
end

--- The record for a located page (loc from Editor:locate).
function Store:get(loc)
    if loc.kind == "local" then return localRecord(loc) end
    local entry = open(self, loc.key)
    if not entry.data then
        entry.data = Core.newRecord(loc.key, loc.player, loc)
    end
    return entry.data
end

--- The record for a server record (pull), creating it if this Kobo hasn't seen it.
function Store:getForServer(player, num, file, ensemble)
    local loc = { kind = "piece", folder = num, file = file, ensemble = ensemble }
    loc.key = Core.recordKey(player, loc)
    loc.player = player
    return self:get(loc)
end

function Store:save(record)
    if record.kind == "local" then
        local ds = local_owner[record]
        if not ds then return end
        local ok, err = pcall(function()
            ds:saveSetting(LOCAL_SETTING, record)
            ds:flush()
        end)
        if not ok then logger.warn("Band PDF Annotator: could not save annotations", err) end
        return
    end
    local entry = open(self, record.key)
    entry.data = record
    local ok, err = pcall(function()
        record.saved_at = os.time()
        entry.settings:saveSetting("record", record)
        entry.settings:flush()
    end)
    if not ok then logger.warn("Band PDF Annotator: could not save annotations", record.key, err) end
    noteInIndex(self, record)
end

--- Annotations shown on the located page.
function Store:ops(loc)
    return Core.mergedOps(self:get(loc), loc.page)
end

--- Does this PDF have any local annotations? (without creating a record)
function Store:hasLocalAnnotations(doc_settings)
    local data = doc_settings and doc_settings:readSetting(LOCAL_SETTING)
    return type(data) == "table" and data.format == 3 and Core.annotationCount(Core.normalise(data)) > 0
end

function Store:add(loc, op, at)
    local record = self:get(loc)
    Core.addOp(record, loc.page, op, at)
    self:save(record)
end

--- Remove an annotation by id; returns an undo token (or nil).
function Store:remove(loc, id)
    local record = self:get(loc)
    local token = Core.removeOp(record, loc.page, id)
    if token then self:save(record) end
    return token
end

function Store:restore(loc, token)
    local record = self:get(loc)
    Core.restoreOp(record, token)
    self:save(record)
end

--- Remove every annotation shown on the page; returns the undo tokens.
function Store:clearPage(loc)
    local record = self:get(loc)
    local tokens = {}
    for _, op in ipairs(Core.mergedOps(record, loc.page)) do
        local t = Core.removeOp(record, loc.page, op.id)
        if t then tokens[#tokens + 1] = t end
    end
    self:save(record)
    return tokens
end

--- Named record's annotation count, without creating one (1.6.0).
function Store:namedCount(key)
    local data = open(self, key).data
    return data and Core.annotationCount(data) or 0
end

--- Delete a named record (1.6.0).
function Store:deleteNamed(key)
    self.cache[key] = nil
    os.remove(self:path(key))
end

--- The player has checked their annotations against changed music.
function Store:acknowledge(loc)
    if loc.kind == "named" then
        local record = self:get(loc)
        record.size = loc.size
        self:save(record)
        return
    end
    if loc.kind ~= "piece" then return end
    local record = self:get(loc)
    record.pending.ack = { size = loc.size, hash = loc.hash }
    record.size, record.hash = loc.size, loc.hash
    self:save(record)
end

--- The stored record for `key` if it has unsent changes, else nil.
-- Never creates one.
function Store:pendingRecord(key)
    local entry = self:loadIndex()[key]
    if not entry or not entry.pending then return nil end
    local record = open(self, key).data
    if record and Core.hasPending(record) then return record end
    return nil
end

--- Names with annotations stored on this Kobo.
function Store:players()
    local seen, out = {}, {}
    for _, entry in pairs(self:loadIndex()) do
        if entry.player and not seen[entry.player] then
            seen[entry.player] = true
            out[#out + 1] = entry.player
        end
    end
    table.sort(out)
    return out
end

--- A player's stored records (optionally only those with unsent changes).
function Store:records(player, pending_only)
    local out = {}
    for key, entry in pairs(self:loadIndex()) do
        if entry.player == player and (not pending_only or entry.pending) then
            local record = open(self, key).data
            if record and (not pending_only or Core.hasPending(record)) then
                out[#out + 1] = record
            end
        end
    end
    table.sort(out, function(a, b) return a.key < b.key end)
    return out
end

--- Delete every record of this player from this Kobo (1.3.0). The website's copy
-- is untouched. Returns how many records were removed. The caller also forgets the
-- name (used_players, sync cursor), or the next sync would fetch them all again.
function Store:forgetPlayer(player)
    if type(player) ~= "string" or player == "" then return 0 end
    local idx = self:loadIndex()
    local keys = {}
    for key, entry in pairs(idx) do
        if entry.player == player then keys[#keys + 1] = key end
    end
    self:beginBatch()
    for _, key in ipairs(keys) do
        local path = self:path(key)
        os.remove(path)
        os.remove(path .. ".old")   -- LuaSettings' backup copy
        self.cache[key] = nil
        idx[key] = nil
        self.index_dirty = true
    end
    self:endBatch()
    return #keys
end

--- How many annotations / pieces this player has on this Kobo, and how many pieces have unsent changes.
function Store:counts(player)
    local pieces, annotations, unsent = 0, 0, 0
    for _, record in ipairs(self:records(player)) do
        local n = Core.annotationCount(record)
        if n > 0 then
            pieces = pieces + 1
            annotations = annotations + n
        end
        if Core.hasPending(record) then unsent = unsent + 1 end
    end
    return pieces, annotations, unsent
end

--- (1.2.3) Records follow renames (a piece renamed or renumbered, a part folder given a new number, a
-- player renamed). `change(record)` returns the record's new {player, ensemble, folder, file} (any left
-- out stay) or nil to leave it. A record that would land on one already here (the website's renamed copy,
-- fetched by the last sync) is merged into it: its unsent changes go across, then it's removed.
-- Returns how many records moved.
function Store:moveRecords(change)
    local idx = self:loadIndex()
    local keys = {}
    for key in pairs(idx) do keys[#keys + 1] = key end
    local moved = 0
    self:beginBatch()
    for _, key in ipairs(keys) do
        local record = open(self, key).data
        local to = record and record.kind == "piece" and change(record)
        if type(to) == "table" then
            local loc = { kind = "piece", ensemble = to.ensemble or record.ensemble, folder = to.folder or record.folder,
                          file = to.file or record.file }
            local player = to.player or record.player
            local new_key = Core.recordKey(player, loc)
            if new_key ~= key then
                local target = idx[new_key] and open(self, new_key).data
                if target then
                    for page, ops in pairs(record.pending.add) do
                        target.pending.add[page] = target.pending.add[page] or {}
                        for _i, op in ipairs(ops) do table.insert(target.pending.add[page], op) end
                    end
                    for id, v in pairs(record.pending.remove) do target.pending.remove[id] = v end
                    self:save(target)
                else
                    record.key, record.player = new_key, player
                    record.ensemble, record.folder, record.file = loc.ensemble, loc.folder, loc.file
                    self.cache[new_key] = nil
                    self:save(record)
                end
                local path = self:path(key)
                os.remove(path)
                os.remove(path .. ".old")
                self.cache[key] = nil
                idx[key] = nil
                self.index_dirty = true
                moved = moved + 1
            end
        end
    end
    self:endBatch()
    return moved
end

return Store
