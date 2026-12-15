--[[--
Band Updater 1.2.0: "Restore band taps, gestures, sleep and view settings" (John, 13 Nov 2026), for a
player who turned the band's settings down on Set up a Kobo and later wants them after all.

The website hands over the same settings Set up a Kobo writes (GET /api/kobo/band-settings: kobo-setup/
band_settings.json + the gestures file), so the two never drift apart. This works out what's different on
this device (`changes`), lists it for a yes/no, and puts it right (`apply`):
- taps and gestures: settings/gestures.lua replaced with the band's (the old one kept as gestures.lua.before-
  restore), and KOReader's Gestures plugin told so it doesn't write its old copy back;
- the touch settings (long-press does nothing, no double taps);
- the simple settings (sleep, standby, Wi-Fi, refreshes, landscape, one page at a time, whole page, sleep covers,
  file names only);
- the status bar, handed to Band Sync Tool as band_footer as the setup page does.
KOReader then restarts so all of it takes hold. Not touched: the home folder, hidden KOReader plugins, the music.
]]

local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local logger = require("logger")
local _ = require("gettext")

local M = {}

local GESTURES = DataStorage:getSettingsDir() .. "/gestures.lua"

-- KOReader's JSON decodes null as a function: only strings count as text.
local function str(v) return type(v) == "string" and v or nil end

local function same(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do if not same(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end

--- The gestures file's text → its table, or nil.
local function gestures_table(text)
    if type(text) ~= "string" then return nil end
    local chunk = loadstring(text)
    if not chunk then return nil end
    setfenv(chunk, {})
    local ok, t = pcall(chunk)
    return ok and type(t) == "table" and t or nil
end

--- The gestures this device has now: KOReader's Gestures plugin's own copy (changes not saved yet
-- included), else the file.
local function current_gestures(ui)
    local g = ui and ui.gestures
    if g and g.settings_data and type(g.settings_data.data) == "table" then return g.settings_data.data end
    local ok, s = pcall(LuaSettings.open, LuaSettings, GESTURES)
    return ok and s.data or nil
end

--- The cover browser is showing covers anywhere (file browser, history or collections).
local function showing_covers(ui)
    if not (ui and ui.coverbrowser) then return false end
    local ok, BIM = pcall(require, "bookinfomanager")
    if not ok or type(BIM) ~= "table" or type(BIM.getSetting) ~= "function" then return false end
    local covers = false
    pcall(function()
        covers = BIM:getSetting("filemanager_display_mode") ~= nil
            or (not BIM:getSetting("unified_display_mode")
                and (BIM:getSetting("history_display_mode") ~= nil or BIM:getSetting("collection_display_mode") ~= nil))
    end)
    return covers
end

--- What differs from the band's settings: a list of {say = text, apply = function}.
function M.changes(data, ui)
    local out = {}
    local S = G_reader_settings

    -- taps and gestures
    local want = gestures_table(data.gestures)
    local have = current_gestures(ui)
    if want and not (have and same(want.gesture_reader, have.gesture_reader) and same(want.gesture_fm, have.gesture_fm)) then
        table.insert(out, { say = _("Taps and gestures: the band's (corners for the list of pieces, the previous piece, drawing and the light; edge swipes for brightness and warmth)"),
            apply = function()
                pcall(function()
                    local f = io.open(GESTURES, "rb")
                    if f then
                        local old = f:read("*a"); f:close()
                        local b = io.open(GESTURES .. ".before-restore", "wb")
                        if b then b:write(old); b:close() end
                    end
                end)
                local f = assert(io.open(GESTURES, "wb"))
                f:write(data.gestures); f:close()
                -- KOReader's Gestures plugin keeps its own copy and writes it back when it has changes: hand it the
                -- new one so the restart doesn't undo this.
                pcall(function()
                    local g = ui and ui.gestures
                    if g then
                        g.settings_data = LuaSettings:open(GESTURES)
                        g.updated = false
                    end
                end)
            end })
    end

    -- the touch settings
    local touch_wrong = false
    for _i, t in ipairs(type(data.touch) == "table" and data.touch or {}) do
        if type(t) == "table" and str(t[1]) and S:readSetting(t[1]) ~= t[3] then touch_wrong = true end
    end
    if touch_wrong then
        table.insert(out, { say = _("Touch: holding a finger on the music does nothing, and there are no double taps"),
            apply = function()
                for _i, t in ipairs(data.touch) do
                    if type(t) == "table" and str(t[1]) then S:saveSetting(t[1], t[3]) end
                end
            end })
    end

    -- the simple settings (a row with no words of its own goes with the row before)
    -- rows that differ on some devices ("not_on": standby off on a Kobo Libra, 1.3.1)
    local model = ""
    pcall(function() model = require("device").model or "" end)
    local function forDevice(row)
        for _j, n in ipairs(type(data.not_on) == "table" and data.not_on or {}) do
            if type(n) == "table" and n.key == row[1] and type(n.models) == "table" and type(n.row) == "table" then
                for _k, m in ipairs(n.models) do if m == model then return n.row end end
            end
        end
        return row
    end
    local prev
    for _i, row0 in ipairs(type(data.set) == "table" and data.set or {}) do
        local row = type(row0) == "table" and forDevice(row0) or row0
        local key, value, say = str(row[1]), row[2], str(row[3])
        if key and type(value) ~= "function" then
            local cur = S:readSetting(key)
            local ok = cur == value
            if not ok and type(row[5]) == "table" then
                for _j, v in ipairs(row[5]) do if cur == v then ok = true end end
            end
            -- file names only: "done" means Band Sync Tool applied it once; check covers aren't back on
            if key == "band_files_classic" and cur == "done" and showing_covers(ui) then ok = false end
            if not ok then
                local set = function() S:saveSetting(key, value) end
                if not say and prev then
                    local first = prev.apply
                    prev.apply = function() first(); set() end
                elseif say then
                    prev = { say = say, apply = set }
                    table.insert(out, prev)
                end
            elseif say then
                prev = nil
            end
        end
    end

    -- the status bar
    local footer = type(data.footer) == "table" and data.footer or {}
    local now = S:readSetting("footer") or {}
    local pending = S:readSetting("band_footer") or {}
    local bar_wrong = false
    for k, v in pairs(footer) do
        local cur = pending[k]
        if cur == nil then cur = now[k] end
        if type(v) ~= "function" and cur ~= v then bar_wrong = true end
    end
    local mode = S:readSetting("reader_footer_mode")
    if bar_wrong or mode == 0 then
        table.insert(out, { say = _("Status bar always shown: the time, battery, page x of y, light % and Wi-Fi, with a progress line marked where each piece starts"),
            apply = function()
                local t = {}
                for k, v in pairs(footer) do if type(v) ~= "function" then t[k] = v end end
                S:saveSetting("band_footer", t)   -- Band Sync Tool merges it into the status bar when KOReader starts
                local m = S:readSetting("reader_footer_mode")
                if m == nil or m == 0 then S:saveSetting("reader_footer_mode", 1) end
            end })
    end
    return out
end

--- Puts every change right; true, or false + what went wrong.
function M.apply(changes)
    for _i, c in ipairs(changes) do
        local ok, err = pcall(c.apply)
        if not ok then
            logger.warn("Band Updater: restoring a setting failed:", err)
            return false, tostring(err)
        end
    end
    pcall(function() G_reader_settings:flush() end)
    return true
end

return M
