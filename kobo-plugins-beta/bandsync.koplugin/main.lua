--[[--
Band Sync Tool: the band's setlists on this Kobo, built on the Kobo itself.

Tools → Band Sync Tool:
  Sync music now      signs in the first time (website address + band password, once; the
                      Kobo then has a key of its own), asks "Who are you?", then downloads the
                      pieces the band's setlists need for your parts and builds each setlist
  Who are you         any name on the band's names list (switch whenever you like)
  Choose parts        which of your parts this Kobo keeps
  Settings            website, sign out, music folder, Download the whole library of my parts, Empty cache, About

Settings: koreader/settings/bandsync.lua. The music, and the index of what's here, live in the
music folder (bscore.lua says how). Nothing here holds a Dropbox login: the website hands out
short-lived download links.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local socket = require("socket")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local Api = require("bsapi")
local Core = require("bscore")
local Make = require("bsmake")
local NetCheck = require("bsnet")
local Zoom = require("bszoom")

local Screen = Device.screen
local CREDIT = "Band Music Manager · created by John Berry"
local MENU_KEY = "band_sync"

local BandSync = WidgetContainer:extend{
    name = "bandsync",
    is_doc_only = false,
}

--- Our Tools line, in alphabetical order with the other band plugins' (after Cloud storage / Statistics).
local function placeInToolsMenu()
    -- (12 Nov 2026) Every band plugin with a Tools line puts itself next to the others and then sorts all
    -- of them that are installed into one block in alphabetical order (whichever loads first, the result
    -- is the same). The same function is in each plugin; Band Updater stays under More tools.
    local BAND_TOOLS = { "band_chat", "band_offline_setlist", "band_online_setlist", "band_annotator",
                         "band_raw_pdf_merger", "band_sync" }
    local rank = {}
    for i, k in ipairs(BAND_TOOLS) do rank[k] = i end
    local function place(module_name, anchors)
        local ok, order = pcall(require, module_name)
        local tools = ok and type(order) == "table" and order.tools
        if type(tools) ~= "table" then return end
        local have = false
        for _i, k in ipairs(tools) do if k == MENU_KEY then have = true end end
        if not have then
            local at
            for i, k in ipairs(tools) do if rank[k] then at = i + 1 end end   -- beside the other band lines
            if not at then
                for _a, anchor in ipairs(anchors) do
                    for i, k in ipairs(tools) do if k == anchor then at = i + 1 end end
                    if at then break end
                end
            end
            table.insert(tools, at or (#tools + 1), MENU_KEY)
        end
        -- gather the band lines (where the first one is) and put them back in order
        local mine, first, i = {}, nil, 1
        while i <= #tools do
            if rank[tools[i]] then
                first = first or i
                table.insert(mine, table.remove(tools, i))
            else
                i = i + 1
            end
        end
        table.sort(mine, function(a, b) return rank[a] < rank[b] end)
        for j, k in ipairs(mine) do table.insert(tools, first + j - 1, k) end
    end
    place("ui/elements/filemanager_menu_order", { "cloud_storage" })
    place("ui/elements/reader_menu_order", { "statistics" })
end

local start_checks_done = false

--- The band's status bar from the Kobo setup page ("band_footer" in KOReader's settings): merged
-- into KOReader's own status bar settings (this KOReader's defaults for anything not set yet),
-- once. Done when KOReader starts, before any document is open, so a document opened later
-- shows it; a document already open shows it from the next one.
local function applyBandFooter()
    pcall(function()
        local want = G_reader_settings:readSetting("band_footer")
        if type(want) ~= "table" then return end
        local okf, ReaderFooter = pcall(require, "apps/reader/modules/readerfooter")
        local defaults = okf and type(ReaderFooter) == "table" and ReaderFooter.default_settings
        local footer = {}
        local have = G_reader_settings:readSetting("footer")
        if type(have) == "table" then
            for k, v in pairs(have) do footer[k] = v end     -- a copy (it may be KOReader's defaults table itself)
        end
        if type(defaults) == "table" then
            for k, v in pairs(defaults) do
                if footer[k] == nil then footer[k] = v end
            end
        end
        for k, v in pairs(want) do footer[k] = v end
        G_reader_settings:saveSetting("footer", footer)
        G_reader_settings:delSetting("band_footer")
        G_reader_settings:flush()
        logger.info("Band Sync Tool: the band's status bar is set")
    end)
end

--- The Kobo setup page's Getting started guide ("band_open_first" in KOReader's settings), opened once,
-- the first time KOReader starts after it was put on (the page also stops KOReader's own quick start
-- guide). Only from the file browser: a document already open is left alone.
local function openFirst(ui)
    pcall(function()
        local path = G_reader_settings:readSetting("band_open_first")
        if path == nil then return end
        G_reader_settings:delSetting("band_open_first")
        G_reader_settings:flush()
        if type(path) ~= "string" or (ui and ui.document) or lfs.attributes(path, "mode") ~= "file" then return end
        UIManager:scheduleIn(0.5, function()
            pcall(function() require("apps/reader/readerui"):showReader(path) end)
        end)
    end)
end

--- (1.6.1) The Kobo setup page's "file names only, everywhere" ("band_files_classic" = true): the cover
-- browser keeps its view in its own database, which a browser can't write, so it's done here once, from
-- the file browser: classic (file names only) and "Use this mode everywhere". Then marked "done" (kept,
-- so the setup page doesn't offer it again). Nothing happens without the cover browser plugin.
local function applyClassicFiles(ui)
    pcall(function()
        if G_reader_settings:readSetting("band_files_classic") ~= true then return end
        local cb = ui and ui.coverbrowser
        if not (cb and ui.file_chooser and type(cb.setDisplayMode) == "function") then return end
        local ok, BIM = pcall(require, "bookinfomanager")
        if ok and BIM and type(BIM.saveSetting) == "function" then BIM:saveSetting("unified_display_mode", true) end
        cb:setDisplayMode(nil)
        if type(cb.refreshFileManagerInstance) == "function" then cb:refreshFileManagerInstance() end
        G_reader_settings:saveSetting("band_files_classic", "done")
        G_reader_settings:flush()
    end)
end

--- KOReader 2026.07.x crashes when "Open previous document" (the setup page's top-right corner tap) is used and
-- there is no previous document yet, e.g. on a new Kobo with only the Getting started guide opened
-- (ReaderUI:onOpenLastDoc → filemanagerutil.openFile(nil)). Wrapped once, by whichever band plugin loads
-- first: with nothing to go back to, a short note instead. Any error working that out → KOReader's own.
local function guardPreviousDoc()
    pcall(function()
        local RUI = require("apps/reader/readerui")
        if RUI.__band_prev_guard or type(RUI.onOpenLastDoc) ~= "function" then return end
        local orig = RUI.onOpenLastDoc
        RUI.onOpenLastDoc = function(self, ...)
            local ok, prev = pcall(function() return self.menu:getPreviousFile() end)
            if ok and prev == nil then
                UIManager:show(InfoMessage:new{ text = _("There's no previous document to go back to yet."), timeout = 2 })
                return true
            end
            return orig(self, ...)
        end
        RUI.__band_prev_guard = true
    end)
end

-- Standby off on a Kobo Libra 2 or Libra H2O (1.6.11, John, 13 Nov 2026): the band settings' 4-second standby froze a Libra 2
-- twice ("the kernel refused to enter standby", then a hard hang). Once per device, and only when the setting is
-- still the band's 4, so a player who changes it later keeps their choice. Set up a Kobo and Band Updater's Restore
-- skip it on Libras too (band_settings.json "not_on").
local LIBRAS = { Kobo_storm = true, Kobo_io = true } -- Libra H2O, Libra 2 (not the Libra Colour, John)
local function libraStandbyOff(ui)
    pcall(function()
        local Device = require("device")
        if not LIBRAS[Device.model or ""] then return end
        if G_reader_settings:isTrue("band_libra_standby_off") then return end
        G_reader_settings:makeTrue("band_libra_standby_off")
        if G_reader_settings:readSetting("auto_standby_timeout_seconds") ~= 4 then return end
        G_reader_settings:saveSetting("auto_standby_timeout_seconds", -1)
        logger.warn("BandSync: standby turned off on this Kobo Libra (it can freeze one)")
        -- the AutoSuspend plugin read the setting when it started: tell it too (once every plugin has started)
        UIManager:nextTick(function()
            pcall(function()
                local as = ui and ui.autosuspend
                if not as then return end
                if as._unschedule_standby then as:_unschedule_standby() end
                as.auto_standby_timeout_seconds = -1
                if as.toggleStandbyHandler then as:toggleStandbyHandler(false) end
            end)
        end)
    end)
end

function BandSync:init()
    guardPreviousDoc()
    applyBandFooter()
    libraStandbyOff(self.ui)
    placeInToolsMenu()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandsync.lua")
    self.ui.menu:registerToMainMenu(self)
    if self.ui.document then pcall(Zoom.attach, self) end
    if not start_checks_done then
        start_checks_done = true
        -- Once every plugin has started: the summary of a sync that restarted KOReader, and
        -- whether a new Band Updater started.
        UIManager:nextTick(function()
            pcall(self.showAfterRestart, self)
            pcall(self.checkUpdaterLoaded, self)
            openFirst(self.ui)
            applyClassicFiles(self.ui)
        end)
    end
end

--- (1.7.0) Pinch and spread to zoom: on/off (Band Home's ⋯ menu uses these too).
function BandSync:pinchZoomOn() return self:get("pinch_zoom", false) == true end
function BandSync:setPinchZoom(on)
    self:set("pinch_zoom", on and true or nil)
end
function BandSync:holdZoomOn() return self:get("hold_zoom", false) == true end
function BandSync:setHoldZoom(on)
    self:set("hold_zoom", on and true or nil)
end
BandSync.HOLD_ZOOM_HELP = _("On: when you've locked touch (swipe along the top edge, for playing in the rain), hold the left page button for about a second to see the whole page, or the right one to make the page fill the width. A short press still turns the page. A note at the top says \"Zoomed in\" or \"Zoomed out\". With touch unlocked the buttons work as usual.")
BandSync.PINCH_ZOOM_HELP = _("On: in your music, spread two fingers apart to make the page fill the width (a sheet with two pages side by side shows one page at a time). Page turns then move down the page. Pinch them together to see the whole page again. Each setlist remembers its own zoom.")

function BandSync:onZoomModeUpdate(mode)
    if self.ui.document then Zoom.onZoomModeUpdate(self.ui, mode) end
end

function BandSync:get(key, default)
    local v = self.settings:readSetting(key)
    if v == nil then return default end
    return v
end

function BandSync:set(key, value)
    if value == nil then self.settings:delSetting(key) else self.settings:saveSetting(key, value) end
    self.settings:flush()
end

function BandSync:bandName()
    return self:get("band_name") or _("the band")
end

local MUSIC = "Band Music"     -- the music folder's name, the same for every band (John, 11 Nov 2026)

local function isDir(p) return type(p) == "string" and p ~= "" and lfs.attributes(p, "mode") == "directory" end
local function isKobo() return isDir("/mnt/onboard") end

--- Where the music goes: the folder chosen on this device (`local_root`, from Set up a Kobo or
-- the first sync's question), else the best guess.
function BandSync:root()
    local r = self:get("local_root")
    if r and r ~= "" then return r end
    return self:guessRoot()
end

--- The best guess for the music folder (1.4.0): a Kobo's own storage; else a "Band Music" folder in
-- KOReader's home folder, if one is set; else at the top of the storage KOReader is on (Android
-- says where its storage is itself, which copes with devices that name it oddly; a Kindle's is
-- /mnt/us; otherwise the folder holding KOReader's own folder).
function BandSync:guessRoot()
    if isKobo() then return "/mnt/onboard/" .. MUSIC end
    local home = G_reader_settings and G_reader_settings:readSetting("home_dir")
    if isDir(home) then
        home = home:gsub("/+$", "")
        if home:match("[^/]+$") == MUSIC then return home end
        return home .. "/" .. MUSIC
    end
    local ok, android = pcall(require, "android")
    if ok and type(android) == "table" and type(android.getExternalStoragePath) == "function" then
        local okp, p = pcall(android.getExternalStoragePath)
        if okp and isDir(p) then return p:gsub("/+$", "") .. "/" .. MUSIC end
    end
    if isDir("/mnt/us") then return "/mnt/us/" .. MUSIC end
    local data = DataStorage.getFullDataDir and DataStorage:getFullDataDir() or DataStorage:getDataDir()
    local parent = type(data) == "string" and data:match("^(.+)/[^/]+$")
    if parent and (parent:match("/%.[^/]*$") or parent:match("/applications$")) then
        parent = parent:match("^(.+)/[^/]+$")   -- e.g. .adds/koreader: go above the hidden folder
    end
    if isDir(parent) then return parent .. "/" .. MUSIC end
    return (data or ".") .. "/" .. MUSIC
end

--- A file in the music library (.library/<ensemble id>/<folder>/<file>) as a piece:
-- {ensemble, folder, file, size, hash}, or nil. Band PDF Annotator uses it, so a piece opened
-- on its own shares its annotations with the setlists it's in.
function BandSync:libraryPiece(path)
    if type(path) ~= "string" then return nil end
    local lib = self:root() .. "/" .. Core.LIBRARY .. "/"
    if path:sub(1, #lib) ~= lib then return nil end
    local dir, folder, file = path:sub(#lib + 1):match("^([^/]+)/([^/]+)/([^/]+)$")
    if not dir then return nil end
    local ok, index = pcall(Core.load_index, Core.index_path(self:root()))
    if not ok or type(index) ~= "table" then return nil end
    for id, e in pairs(index.ensembles or {}) do
        if Core.safe_name(id) == dir then
            local f = (e.files or {})[folder .. "/" .. file]
            if not f then return nil end
            return { ensemble = id, folder = folder, file = file, size = f.size, hash = f.hash }
        end
    end
    return nil
end

--- For Band Offline Setlist Builder: what the last sync learnt, by ensemble (only those where
-- this Kobo's player has parts), and whether anything has been synced at all:
-- [{id, name, parts [{folder, name, include}], catalog {library, setlists, filters, lengths, at},
--   files {"folder/file" = {size, hash}} (what's downloaded)}].
function BandSync:offlineEnsembles()
    local ok, index = pcall(Core.load_index, Core.index_path(self:root()))
    local out, synced = {}, false
    for id, e in pairs(ok and index.ensembles or {}) do
        -- only ensembles where this Kobo's player has parts (1.0.1): the others have no music here,
        -- so offering them would only mean an extra question and an empty piece list.
        if type(e.catalog) == "table" then synced = true end
        if type(e.catalog) == "table" and type(e.parts) == "table" and #e.parts > 0 then
            table.insert(out, { id = id, name = e.name or id, parts = e.parts or {}, catalog = e.catalog,
                                files = e.files or {} })
        end
    end
    table.sort(out, function(a, b) return tostring(a.name):lower() < tostring(b.name):lower() end)
    return out, synced      -- synced: at least one ensemble's music list is here (with parts or not)
end

--- This Kobo's part choices for a name (1.1.0: each name used on this Kobo keeps its own, on this
-- Kobo only): {[ens id] = {[folder] = true (kept) | false (offered, not kept), __all = true?}}.
-- The older single `choices` ({ens = {folder = true}}, per Kobo) is adopted once: by the name it
-- was written for (`choices_for`, set by the Set up a Kobo page), or, from 1.0.x, by the first name
-- asked for. `choices` stays as a copy of the current name's kept parts, which the setup page reads.
function BandSync:nameChoices(name)
    name = name or self:getPlayer() or ""
    local all = self:get("name_choices")
    if type(all) ~= "table" then all = {} end
    local legacy, legacy_for = self:get("choices"), self:get("choices_for")
    if type(legacy) == "table" and (legacy_for == name or (legacy_for == nil and next(all) == nil)) then
        local mine = type(all[name]) == "table" and all[name] or {}
        for ens, set in pairs(legacy) do
            if type(set) == "table" then
                -- from the setup page every allowed part was answered (ticked or not); from 1.0.x
                -- only the kept ones are known, so the rest are asked once.
                local m = { __all = legacy_for == name or nil }
                for f, on in pairs(set) do if on == true then m[f] = true end end
                mine[ens] = m
            end
        end
        all[name] = mine
        self:set("name_choices", all)
        self:set("choices_for", nil)
    end
    if type(all[name]) ~= "table" then all[name] = {} end
    return all[name], all
end

function BandSync:saveNameChoices(name, mine)
    local _m, all = self:nameChoices(name)
    all[name] = mine
    self:set("name_choices", all)
    if name == self:getPlayer() then
        local copy = {}
        for ens, set in pairs(mine) do
            copy[ens] = {}
            for f, on in pairs(type(set) == "table" and set or {}) do
                if on == true then copy[ens][f] = true end
            end
        end
        self:set("choices", copy)
    end
end

--- The parts this Kobo keeps for an ensemble, for the player now (Choose parts): {folder = true}.
function BandSync:chosenParts(ens_id)
    local out = {}
    for f, on in pairs(self:nameChoices()[ens_id] or {}) do
        if on == true and f ~= "__all" then out[f] = true end
    end
    return out
end

--- Band website address and this Kobo's key (nil when not signed in).
function BandSync:website()
    local site, key = self:get("site"), self:get("key")
    if site and key then return site, key end
end

--- The player's name (shared with Band PDF Annotator).
function BandSync:getPlayer()
    return self:get("player")
end

---------------------------------------------------------------------------
-- Small helpers
---------------------------------------------------------------------------

--- A message. With needs_ok, it stays until OK is pressed (for things worth reading in full).
local function show(text, timeout, needs_ok)
    if needs_ok then
        local ok = pcall(function()
            local ConfirmBox = require("ui/widget/confirmbox")
            -- one button: the box's cancel button, labelled OK (no_ok_button hides the other)
            UIManager:show(ConfirmBox:new{ text = text, no_ok_button = true, cancel_text = _("OK") })
        end)
        if ok then return end
    end
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

--- After we've removed files or folders: refresh the file browser, and if the folder it was
-- showing has gone (a removed setlist's folder, or its ensemble's), move it up to the nearest
-- folder that's still there (KOReader crashes going "Up" from a folder that no longer exists).
--- KOReader's history (Open previous document, History) still lists files our plugins have
-- removed until it's told: mark every entry whose file has gone, in one pass, saved once.
-- Any KOReader without these parts: skipped.
local function tidyHistory()
    pcall(function()
        local RH = require("readhistory")
        if type(RH) ~= "table" or type(RH.hist) ~= "table" or type(RH.fileDeleted) ~= "function" then return end
        local changed = false
        for i = #RH.hist, 1, -1 do
            local v = RH.hist[i]
            if type(v) == "table" and type(v.file) == "string" and v.select_enabled ~= false
                    and lfs.attributes(v.file, "mode") ~= "file" then
                RH:fileDeleted(i)            -- an index: no saving each time
                changed = true
            end
        end
        if changed then
            if type(RH.ensureLastFile) == "function" then RH:ensureLastFile() end
            if type(RH._flush) == "function" then RH:_flush() end
        end
    end)
end

local function refreshFileBrowser()
    tidyHistory()
    pcall(function()
        local FileManager = require("apps/filemanager/filemanager")
        local fm = FileManager.instance
        local fc = fm and fm.file_chooser
        if not fc then return end
        local path = fc.path
        if type(path) ~= "string" or lfs.attributes(path, "mode") == "directory" then
            fm:onRefresh()
            return
        end
        local up = path
        repeat
            up = up:match("^(.*)/[^/]*$")
        until not up or up == "" or lfs.attributes(up, "mode") == "directory"
        if not up or up == "" then
            local home = G_reader_settings and G_reader_settings:readSetting("home_dir")
            up = (home and lfs.attributes(home, "mode") == "directory") and home or "/"
        end
        logger.info("Band Sync Tool: the folder on show was removed; showing", up)
        fc:changeToPath(up)
    end)
end

local function inside(path, folder)
    return type(path) == "string" and path:sub(1, #folder + 1) == folder .. "/"
end

local function readFile(path)
    local fh = io.open(path, "rb")
    if not fh then return nil end
    local data = fh:read("*a")
    fh:close()
    return data
end

local function removeFile(path)
    os.remove(path)
    pcall(function() require("readhistory"):removeItemByPath(path) end)
end

--- The names in a folder (not . and ..), read to the end so the folder is closed again at once.
-- (Stopping part way through lfs.dir leaves the folder open until Lua tidies up: after a few
-- hundred, "Too many open files" crashed Empty cache on a Kobo.) Unreadable folder -> {}.
local function listDir(dir)
    local out = {}
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok or not iter then return out end
    for name in iter, obj do
        if name ~= "." and name ~= ".." then out[#out + 1] = name end
    end
    if type(obj) == "userdata" or type(obj) == "table" then pcall(function() obj:close() end) end
    return out
end

--- Delete a folder and everything in it (only ever used inside the music folder).
local function removeTree(dir)
    if lfs.attributes(dir, "mode") ~= "directory" then return end
    for _i, name in ipairs(listDir(dir)) do
        local p = dir .. "/" .. name
        if lfs.attributes(p, "mode") == "directory" then removeTree(p) else os.remove(p) end
    end
    lfs.rmdir(dir)
end

--- A removed setlist or piece: the file, and what KOReader kept beside it once it was opened
-- (its .sdr folder: reading position, settings), wherever KOReader keeps those.
local function removeDoc(path)
    pcall(function() require("docsettings"):open(path):purge() end)
    removeTree((path:gsub("%.[Pp][Dd][Ff]$", "")) .. ".sdr")
    removeFile(path)
end

--- Move a built setlist part to another place in the music folder, taking KOReader's book settings
-- (.sdr: page, zoom, its own annotations) and history (Open previous document) with it. true when moved.
local function moveDoc(from, to)
    if from == to or lfs.attributes(from, "mode") ~= "file" or lfs.attributes(to, "mode") then return false end
    pcall(util.makePath, to:match("^(.*)/[^/]+$"))
    if not os.rename(from, to) then return false end
    local moved_sdr = false
    pcall(function()
        local DS = require("docsettings")
        if type(DS.updateLocation) == "function" then DS.updateLocation(from, to); moved_sdr = true end
    end)
    if not moved_sdr then
        local a, b = (from:gsub("%.[Pp][Dd][Ff]$", "")) .. ".sdr", (to:gsub("%.[Pp][Dd][Ff]$", "")) .. ".sdr"
        if lfs.attributes(a, "mode") == "directory" and not lfs.attributes(b, "mode") then os.rename(a, b) end
    end
    pcall(function()
        local RH = require("readhistory")
        if type(RH.updateItem) == "function" then RH:updateItem(from, to)
        elseif type(RH.updateItemsByPath) == "function" then RH:updateItemsByPath(from, to) end
    end)
    pcall(function()      -- KOReader's collections (Favorites)
        local RC = require("readcollection")
        if type(RC.updateItem) == "function" then RC:updateItem(from, to) end
    end)
    pcall(function()
        if G_reader_settings:readSetting("lastfile") == from then G_reader_settings:saveSetting("lastfile", to) end
    end)
    return true
end

--- Does dir hold nothing but KOReader's .sdr folders (or nothing at all)?
local function onlySidecars(dir)
    for _i, name in ipairs(listDir(dir)) do
        if not (name:match("%.sdr$") and lfs.attributes(dir .. "/" .. name, "mode") == "directory") then return false end
    end
    return true
end

--- Remove empty folders from dir up to (not including) stop.
local function pruneEmpty(dir, stop)
    while dir and dir ~= stop and inside(dir, stop) do
        if lfs.attributes(dir, "mode") ~= "directory" or #listDir(dir) > 0 then return end
        lfs.rmdir(dir)
        dir = dir:match("^(.*)/[^/]+$")
    end
end

local function noInternetText(status)
    if status == "login" then
        return _("No internet: this Wi-Fi wants you to log in first (it has a login page).\n\nLog in on the Kobo's own browser (outside KOReader), or connect to another Wi-Fi such as a phone hotspot, then try again.")
    elseif status == "none" then
        return _("No internet: the Wi-Fi is connected, but the internet can't be reached.\n\nTry another Wi-Fi, such as a phone hotspot, then try again.")
    end
end

--- Keep the device from going to sleep by itself while a sync runs (a sleeping Kobo drops its
-- Wi-Fi and the sync stops part way). The power button still works. Each KOReader version and
-- device does this differently, so every step is tried and allowed to fail.
local function keepAwake(on)
    local Device = require("device")
    local okd, is_kobo = pcall(function() return Device:isKobo() or Device:isCervantes() end)
    if okd and is_kobo then
        pcall(function() require("pluginshare").pause_auto_suspend = on end)
    end
    local okk, is_kindle = pcall(function() return Device:isKindle() end)
    if okk and is_kindle then
        pcall(os.execute, "lipc-set-prop com.lab126.powerd preventScreenSaver " .. (on and "1" or "0"))
    end
    pcall(function()
        if on then UIManager:preventStandby() else UIManager:allowStandby() end
    end)
end

--- Run fn inside Trapper once Wi-Fi is up and there's real internet; any error is shown.
-- The device stays awake until it's finished.
---------------------------------------------------------------------------
-- Stuck Wi-Fi (1.6.7, John 13 Nov): sometimes KOReader asks for Wi-Fi, then never connects; its Wi-Fi
-- screen looks connected but Network info is greyed out (no address), and only restarting KOReader
-- helps. One cause seen in KOReader's code: a connection attempt that never finished leaves it
-- "still ongoing", and every later attempt is dropped. Turning Wi-Fi off clears that, so before giving
-- up we turn Wi-Fi off and on again, once.
---------------------------------------------------------------------------


--- Wi-Fi is on, but KOReader has no connection (or thinks one is still being made).
local function wifiLooksStuck()
    local ok, stuck = pcall(function()
        if not NetworkMgr:isWifiOn() then return false end
        if NetworkMgr.pending_connection then return true end
        return not NetworkMgr:isConnected()
    end)
    return ok and stuck == true
end

--- Wi-Fi off, a short pause, then after() (which turns it on again by asking to go online).
local function cycleWifi(after)
    logger.warn("BandSync: Wi-Fi looks stuck: turning it off and on again")
    UIManager:show(InfoMessage:new{ text = _("Wi-Fi seems stuck: turning it off and on again…"), timeout = 3 })
    local called = false
    local function go()
        if called then return end
        called = true
        UIManager:scheduleIn(2, after)
    end
    local ok = pcall(function() NetworkMgr:disableWifi(go) end)
    if not ok then go() end
    UIManager:scheduleIn(8, go)     -- in case the "turned off" callback never comes
end

--- KOReader's runWhenOnline, with one off-and-on when Wi-Fi looks stuck: before asking (Wi-Fi on but
-- not connected), or when nothing has connected after WIFI_WATCHDOG seconds. fn runs once at most.
BandSync.WIFI_WATCHDOG = 60      -- seconds to wait for a connection before trying the off-and-on
function BandSync:goOnline(fn)
    local done = false
    local started = os.time()
    local function once()
        if done then return end
        done = true
        -- (1.6.13) Answering No to the Wi-Fi question drops the request, but KOReader may still call back when Wi-Fi
        -- is switched on much later. A request that old is a cancelled one: don't start a sync nobody asked for now.
        if os.time() - started > 180 then
            logger.warn("BandSync: ignoring an old request that waited for Wi-Fi")
            return
        end
        fn()
    end
    local function attempt(may_cycle)
        local okn, online = pcall(function() return NetworkMgr:isOnline() end)
        if okn and online then return once() end
        if may_cycle and wifiLooksStuck() then
            return cycleWifi(function() attempt(false) end)
        end
        NetworkMgr:runWhenOnline(once)
        if may_cycle then
            UIManager:scheduleIn(self.WIFI_WATCHDOG or 60, function()
                if not done and wifiLooksStuck() then cycleWifi(function() attempt(false) end) end
            end)
        end
    end
    attempt(true)
end

function BandSync:runOnline(fn, wifi_off, retried, was_on_before)
    -- wifi_off (syncs): Wi-Fi this turned on is turned off again afterwards when KOReader's
    -- "Action when done with Wi-Fi" says so (the band setup sets it). Other uses (the online
    -- setlist builder's calls, signing in) leave it on, so it isn't switched on and off between steps.
    local was_on = was_on_before
    if was_on == nil then
        local okw, on = pcall(function() return NetworkMgr:isWifiOn() end)
        was_on = okw and on or false
    end
    self:goOnline(function()
        Trapper:wrap(function()
            keepAwake(true)
            local retrying = false
            local ok_all, err_all = pcall(function()
                Trapper:info(_("Checking the internet connection…"))
                local okc, status = pcall(NetCheck.check)
                if okc and status == "none" and not retried then
                    -- connected, yet nothing answers: the same off-and-on, once
                    retrying = true
                    Trapper:clear()
                    return
                end
                local problem = okc and noInternetText(status)
                if problem then
                    Trapper:clear()
                    show(problem)
                    return
                end
                local ok, err = xpcall(fn, debug.traceback)
                if not ok then
                    logger.warn("BandSync: unexpected error:", err)
                    Trapper:clear()
                    show(T(_("Something went wrong:\n%1\n\n(Details are in crash.log)"), tostring(err):match("^[^\n]*") or "?"))
                end
            end)
            keepAwake(false)
            if retrying then
                cycleWifi(function() self:runOnline(fn, wifi_off, true, was_on) end)
                return
            end
            if wifi_off and not was_on and G_reader_settings and G_reader_settings:readSetting("wifi_disable_action") == "turn_off" then
                pcall(function() NetworkMgr:disableWifi() end)
            end
            -- (1.6.8) Tell other plugins it's over (Band Home comes back after a sync started from it).
            pcall(function() UIManager:broadcastEvent(Event:new("BandSyncFinished", { wifi_off = wifi_off })) end)
            if not ok_all then error(err_all, 0) end
        end)
    end)
end

---------------------------------------------------------------------------
-- Signing in (once per Kobo)
---------------------------------------------------------------------------

function BandSync:askText(title, hint, value, password, done)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = value or "",
        input_hint = hint,
        text_type = password and "password" or nil,
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("OK"), is_enter_default = true, callback = function()
                local text = dialog:getInputText()
                UIManager:close(dialog)
                done(text)
            end },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--- Make sure this Kobo has its own key; then cont().
function BandSync:ensureSignedIn(cont)
    if self:get("key") and self:get("site") then return cont() end
    self:askText(_("Band website"), _("e.g. my-band.onrender.com"), self:get("site", ""), false, function(site)
        site = Api.clean_site(site)
        if site == "" then return end
        self:askText(_("Band password"), _("The band's password"), "", true, function(pw)
            if pw == "" then return end
            self:runOnline(function()
                Trapper:info(_("Signing in to the band website…"))
                local code, data, err = Api.request(site, "/api/kobo/register", {
                    body = { password = pw, device = Device.model or "Kobo" } })
                Trapper:clear()
                if code ~= 200 or not data or not data.key then
                    show(Api.describe(code, data, err))
                    return
                end
                self:set("site", site)
                self:set("key", data.key)
                self:set("kobo_id", data.kobo)
                if type(data.band_name) == "string" then self:set("band_name", data.band_name) end
                if type(data.names) == "table" then self:set("names", data.names) end
                UIManager:nextTick(cont)
            end)
        end)
    end)
end

function BandSync:signOut(keep_site)
    local site, key = self:get("site"), self:get("key")
    self:set("key", nil)
    self:set("kobo_id", nil)
    if not keep_site then self:set("site", nil) end
    if site and key then
        -- Tell the website too, if it can be reached (it's fine if not: the key is gone here).
        NetworkMgr:runWhenOnline(function()
            pcall(Api.request, site, "/api/kobo/signout", { key = key, body = {} })
        end)
    end
end

---------------------------------------------------------------------------
-- Who are you? / Choose parts
---------------------------------------------------------------------------

-- `bar` (optional, 1.6.19): our own top bar (bspickbar.lua); where this KOReader's Menu ignores it the
-- result is nil, and the caller makes the plain menu instead.
local function fullMenu(title, items, bar)
    local menu = Menu:new{
        title = title,
        item_table = items,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        custom_title_bar = bar,
    }
    if bar and menu.title_bar ~= bar then return nil end
    -- Flashing refreshes when it opens and closes, so no music is left showing on e-ink.
    local orig_show, orig_close = menu.onShow, menu.onCloseWidget
    menu.onShow = function(this, ...)
        local r
        if orig_show then r = orig_show(this, ...) end
        UIManager:setDirty(this, "full")
        return r
    end
    menu.onCloseWidget = function(this, ...)
        local r
        if orig_close then r = orig_close(this, ...) end
        UIManager:setDirty(nil, "full")
        return r
    end
    return menu
end

function BandSync:choosePlayer(cont)
    local names = self:get("names", {})
    if #names == 0 then
        show(_("The band's names list is empty. Ask whoever runs the band website to add your name, then sync again."))
        return
    end
    local current = self:getPlayer()
    local menu
    local items = {}
    for _i, n in ipairs(names) do
        table.insert(items, {
            text = n,
            mandatory = (n == current) and "✓" or nil,
            callback = function()
                self:set("player", n)
                UIManager:close(menu)
                if cont then UIManager:nextTick(cont) end
            end,
        })
    end
    menu = fullMenu(_("Who are you?"), items)
    UIManager:show(menu)
end

--- Choose which of an ensemble's allowed parts this Kobo keeps for the player (Settings → Choose
-- parts): each tap is saved. done() when the list is closed.
function BandSync:chooseParts(ens_id, ens_name, parts, done)
    local name = self:getPlayer() or ""
    local all_mine = self:nameChoices(name)
    local mine = all_mine[ens_id] or {}
    for _i, p in ipairs(parts) do if mine[p.folder] == nil then mine[p.folder] = false end end
    local menu
    local function save()
        all_mine[ens_id] = mine
        self:saveNameChoices(name, all_mine)
    end
    local function build()
        local items = {}
        for idx, p in ipairs(parts) do
            table.insert(items, {
                text = (mine[p.folder] == true and "☑ " or "☐ ") .. p.name,
                mandatory = p.folder,
                callback = function()
                    mine[p.folder] = mine[p.folder] ~= true
                    save()
                    menu:switchItemTable(nil, build(), idx)
                end,
            })
        end
        return items
    end
    save()
    menu = fullMenu(T(_("%1: %2's parts on this Kobo"), ens_name, name), build())
    pcall(function() menu.title_bar:setRightIcon("check") end)
    local orig = menu.onCloseWidget
    menu.onCloseWidget = function(m, ...)
        if orig then orig(m, ...) end
        if done then UIManager:nextTick(done) end
    end
    UIManager:show(menu)
end

--- Parts offered to this name for the first time (an ensemble's first sync, a newly given part,
-- a name swapped on this Kobo): tick which this Kobo keeps, then confirm. Nothing is added without
-- this. Ticked to start with: parts already kept; a part offered alone; a new part this Kobo kept
-- for the name before (`last_player`), so swapping names downloads nothing new unless asked.
-- cont() after confirming; closing the list stops the sync (asked again next time).
function BandSync:askNewParts(e, cont)
    local name = self:getPlayer() or ""
    local all_mine = self:nameChoices(name)
    local mine = {}
    for f, v in pairs(all_mine[e.id] or {}) do mine[f] = v end
    local is_new = {}
    for _i, f in ipairs(e.new or {}) do is_new[f] = true end
    local before = {}
    local last = self:get("last_player")
    if last and last ~= name then
        local _x, all = self:nameChoices(name)
        for f, on in pairs(type(all[last]) == "table" and all[last][e.id] or {}) do
            if on == true then before[f] = true end
        end
    end
    local tick = {}
    for _i, p in ipairs(e.parts) do
        if mine[p.folder] == true then tick[p.folder] = true
        elseif is_new[p.folder] and (#e.parts == 1 or before[p.folder]) then tick[p.folder] = true end
    end
    local menu, confirmed = nil, false
    local with_bar = false          -- (1.6.19) the tick and cross are in the top bar, not a row of the list
    local function names_of(set)
        local out = {}
        for _i, p in ipairs(e.parts) do if set[p.folder] then out[#out + 1] = p.name end end
        return out
    end
    -- The question after the tick: the ticked parts listed once more, then "Yes, keep these" or "Back".
    local function confirmKeep()
        local kept = names_of(tick)
        local text = #kept > 0
            and T(_("Keep these parts of %1 on this Kobo for %2?\n\n%3\n\nThey're downloaded when the sync carries on. Change this any time in Band Sync Tool → Choose parts."),
                  e.name, name, "• " .. table.concat(kept, "\n• "))
            or T(_("Keep none of %1's parts on this Kobo for %2?\n\nNothing of it is downloaded, and you won't be asked again. Change this any time in Band Sync Tool → Choose parts."),
                 e.name, name)
        UIManager:show(ConfirmBox:new{
            text = text,
            ok_text = _("Yes, keep these"),
            cancel_text = _("Back"),
            ok_callback = function()
                for _i, p in ipairs(e.parts) do mine[p.folder] = tick[p.folder] == true end
                all_mine[e.id] = mine
                self:saveNameChoices(name, all_mine)
                confirmed = true
                UIManager:close(menu)
            end,
        })
    end
    local function build()
        local items = {}
        for idx, p in ipairs(e.parts) do
            table.insert(items, {
                text = (tick[p.folder] and "☑ " or "☐ ") .. p.name,
                mandatory = is_new[p.folder] and _("new") or p.folder,
                callback = function()
                    tick[p.folder] = not tick[p.folder] or nil
                    menu:switchItemTable(nil, build(), idx)
                end,
            })
        end
        if not with_bar then
            -- a KOReader whose lists can't take our top bar keeps the old last row
            table.insert(items, {
                text = _("Keep the ticked parts on this Kobo →"),
                bold = true,
                callback = confirmKeep,
            })
        end
        return items
    end
    local title = T(_("%1: %2's parts on this Kobo"), e.name, name)
    local ok_bar, bar = pcall(function()
        return require("bspickbar"):new{
            width = Screen:getWidth(), title = title,
            on_ok = confirmKeep,
            on_close = function() UIManager:close(menu) end,
        }
    end)
    if ok_bar and bar then
        with_bar = true
        local ok_menu, m = pcall(fullMenu, title, build(), bar)
        if ok_menu and m then menu = m else with_bar = false end
    end
    if not menu then menu = fullMenu(title, build()) end
    local orig = menu.onCloseWidget
    menu.onCloseWidget = function(m, ...)
        if orig then orig(m, ...) end
        UIManager:nextTick(function()
            if confirmed then cont()
            else show(_("Sync stopped: nothing was changed.\n\nChoose Sync music now when you're ready to pick your parts."), 4) end
        end)
    end
    UIManager:show(menu)
end

function BandSync:choosePartsMenu()
    local known = self:get("ensembles", {})
    local list = {}
    for id, e in pairs(known) do
        if type(e) == "table" and e.parts and #e.parts > 0 then table.insert(list, { id = id, name = e.name, parts = e.parts }) end
    end
    table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
    if #list == 0 then
        show(_("Sync your music once first, then your parts are listed here."))
        return
    end
    if #list == 1 then
        return self:chooseParts(list[1].id, list[1].name, list[1].parts)
    end
    local menu
    local items = {}
    for _i, e in ipairs(list) do
        table.insert(items, { text = e.name, callback = function()
            UIManager:close(menu)
            self:chooseParts(e.id, e.name, e.parts)
        end })
    end
    menu = fullMenu(_("Choose parts"), items)
    UIManager:show(menu)
end

---------------------------------------------------------------------------
-- Syncing
---------------------------------------------------------------------------

--- The reader, if it has a piece from the music folder open.
local function openPieceIn(root)
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    local reader = ok and ReaderUI.instance
    local file = reader and reader.document and reader.document.file
    if inside(file, root) then return reader, file end
end

---------------------------------------------------------------------------
-- The music folder (1.4.0)
---------------------------------------------------------------------------

--- Can music go in this folder? Makes it (and the folders above it) if needed, then tries writing
-- a file there. nil when fine, else what went wrong.
local function checkFolder(path)
    if type(path) ~= "string" or not path:match("^/") then return _("Type a full path, starting with /.") end
    if not isDir(path) then
        local ok = pcall(util.makePath, path)
        if not ok or not isDir(path) then return T(_("Couldn't make the folder %1."), path) end
    end
    local test = path .. "/.bandsync-test"
    local fh = io.open(test, "wb")
    if not fh then return T(_("Can't save files in %1."), path) end
    fh:write("ok")
    fh:close()
    os.remove(test)
end

--- Has this device's music folder been settled? A Kobo's is fixed; elsewhere it's asked once.
function BandSync:rootChosen()
    local r = self:get("local_root")
    return (r and r ~= "") or isKobo()
end

--- Choosing the music folder without typing a path (John, 14 Nov: a text box is too technical for most players):
-- the suggestion with "Use this folder", or KOReader's folder browser. done(path) gets a folder that checks out.
function BandSync:pickFolder(title, start, done, problem)
    local dialog
    local function browse()
        local ok, Folder = pcall(require, "bsfolder")
        if not ok then
            -- no folder browser in this KOReader: the old typed box, as a last resort
            return self:askText(title, start, start, false, function(p) done((Core.trim(p):gsub("/+$", ""))) end)
        end
        show(_("Tap a folder to open it. When you're in the folder you want, press and hold the first line, \"Long-press here to choose current folder\". To make a new folder, press and hold the folder it should go in."), nil, true)
        Folder.choose(start, function(path)
            local err = checkFolder(path)
            if err then return self:pickFolder(title, path, done, err) end
            done(path)
        end)
    end
    dialog = require("ui/widget/buttondialog"):new{
        title = (problem and (problem .. "\n\n") or "") .. title .. "\n\n" .. start,
        buttons = {
            {{ text = _("Use this folder"), callback = function()
                UIManager:close(dialog)
                local err = checkFolder(start)
                if err then return self:pickFolder(title, start, done, err) end
                done(start)
            end }},
            {{ text = _("Choose a different folder…"), callback = function() UIManager:close(dialog); browse() end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

--- The first sync on a device that isn't a Kobo: where should the music go? The guess is offered.
function BandSync:askRoot(cont, value, problem)
    local guess = value or self:guessRoot()
    self:pickFolder(_("Where should the band's music go on this device?"), guess, function(path)
        self:set("local_root", path)
        -- KOReader starts in the music folder, unless this device already has a home folder of its own
        pcall(function()
            if not G_reader_settings:readSetting("home_dir") then
                G_reader_settings:saveSetting("home_dir", path)
                G_reader_settings:flush()
            end
        end)
        cont()
    end, problem)
end

--- Settings → Music folder: a new folder, then move the music there or leave it where it is.
function BandSync:changeRoot(done, value, problem)
    local old = self:root()
    self:pickFolder(_("Music folder"), value or old, function(path)
        path = path:gsub("/+$", "")
        if path == "" or path == old then return end
        if inside(path, old) or inside(old, path) then
            return self:changeRoot(done, path, _("Choose a folder that isn't inside the old one (or the other way round)."))
        end
        local function leave()
            local err = checkFolder(path)
            if err then return self:changeRoot(done, path, err) end
            self:useRoot(old, path)
            if done then done() end
            show(T(_("Your next sync puts the music in %1 (downloading it again). The old folder %2 and its files are left as they are: delete them when you no longer need them."), path, old), nil, true)
        end
        if not isDir(old) or #listDir(old) == 0 then return leave() end
        local dialog
        dialog = require("ui/widget/buttondialog"):new{
            title = T(_("Move the music from %1 to %2?"), old, path),
            buttons = {
                { { text = _("Move the folders and files there (quicker, nothing downloaded again)"), callback = function()
                    UIManager:close(dialog)
                    local err = self:moveRoot(old, path)
                    if err then
                        show(err .. "\n\n" .. _("Nothing was moved. You can leave the music where it is and download it again into the new folder instead."), nil, true)
                        return
                    end
                    if done then done() end
                    show(T(_("The music is now in %1."), path), nil, true)
                end } },
                { { text = _("Leave the old folder and its files; download again into the new one"), callback = function()
                    UIManager:close(dialog)
                    leave()
                end } },
                { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
            },
        }
        UIManager:show(dialog)
    end, problem)
end

--- Start using a new music folder: remember it, and the home folder follows when it was the old one.
function BandSync:useRoot(old, new)
    self:set("local_root", new)
    pcall(function()
        local home = G_reader_settings:readSetting("home_dir")
        if home and home:gsub("/+$", "") == old then
            G_reader_settings:saveSetting("home_dir", new)
            G_reader_settings:flush()
        end
    end)
end

--- Move the whole music folder (one rename: quick, but only within one storage). nil when done.
function BandSync:moveRoot(old, new)
    local reader = openPieceIn(old)
    if reader then pcall(function() reader:onHome() end) end
    if isDir(new) then
        if #listDir(new) > 0 then return T(_("%1 already has files in it."), new) end
        lfs.rmdir(new)
    end
    local parent = new:match("^(.+)/[^/]+$")
    if parent and not isDir(parent) then pcall(util.makePath, parent) end
    local ok, err = os.rename(old, new)
    if not ok then
        logger.warn("Band Sync Tool: couldn't move the music folder:", err)
        return T(_("Couldn't move the music to %1 (it may be on different storage)."), new)
    end
    -- the index remembers where each built setlist is
    pcall(function()
        local ip = Core.index_path(new)
        local index = Core.load_index(ip)
        for _, e in pairs(index.ensembles or {}) do
            for _, b in pairs(e.built or {}) do
                if type(b.path) == "string" and inside(b.path, old) then b.path = new .. b.path:sub(#old + 1) end
            end
        end
        Core.save_index(ip, index)
    end)
    -- KOReader's history (Open previous document) follows the files
    pcall(function()
        local RH = require("readhistory")
        if type(RH.updateItemsByPath) == "function" then RH:updateItemsByPath(old, new) end
    end)
    self:useRoot(old, new)
    -- the file browser follows to the same place in the new folder
    pcall(function()
        local fm = require("apps/filemanager/filemanager").instance
        local fc = fm and fm.file_chooser
        if fc and type(fc.path) == "string" and (fc.path == old or inside(fc.path, old)) then
            fc:changeToPath(new .. fc.path:sub(#old + 1))
        end
    end)
    refreshFileBrowser()
end

--- Build one setlist this Kobo has just saved to the website, from the website's answer to the
-- save (`sync`: a sync answer holding only that setlist). Downloads only the pieces it needs.
function BandSync:buildSetlist(answer, ens_id, title)
    local root = self:root()
    local reader = openPieceIn(root)
    if reader then reader:onHome() end
    self:runOnline(function()
        Trapper:info(T(_("Getting your parts of “%1”…"), title))
        self:doSync(root, { data = answer, only = { ens = ens_id, title = title } })
    end, true)
end

function BandSync:syncNow()
    if not self:rootChosen() then
        return self:askRoot(function() self:syncNow() end)
    end
    local root = self:root()
    -- A piece from the music folder may be rebuilt or removed: close it first, sync from the
    -- file browser. (Never reopen documents from a message's dismiss callback: it crashes.)
    local reader = openPieceIn(root)
    if reader then
        reader:onHome()
        UIManager:nextTick(function() self:syncNow() end)
        return
    end
    self:ensureSignedIn(function()
        local player = self:getPlayer()
        local names = self:get("names", {})
        local known = false
        for _i, n in ipairs(names) do if n == player then known = true end end
        -- (1.6.16) a name set here but missing from the list it last saw may have been renamed on the
        -- website: the sync asks with it, the website still knows it and says what it's called now (a name
        -- that's really gone gets "isn't on the names list" and is asked for then)
        if type(player) == "string" and player ~= "" then known = true end
        if not known then
            return self:choosePlayer(function() self:syncNow() end)
        end
        self:runOnline(function() self:doSync(root) end, true)
    end)
end

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

--- given (optional) = {data = a sync answer, only = {ens, title}}: build just that setlist from an
-- answer the website has already sent (Band Online Setlist Builder, after saving it): no asking
-- what's new, no annotations or plugin checks, nothing removed, the offline catalog left as it is.
--- The site's title-page logos as of the last sync (1.5.0), [{name, size, hash, path}]: path is
-- the picture on this device, or nil when it isn't here (yet).
function BandSync:logosHere()
    local root = self:root()
    local index = Core.load_index(Core.index_path(root))
    local out = {}
    for _i, lg in ipairs(type(index.logos) == "table" and index.logos or {}) do
        local p = Core.logo_path(root, lg)
        table.insert(out, { name = lg.name, size = lg.size, hash = lg.hash,
                            path = lfs.attributes(p, "mode") == "file" and p or nil })
    end
    return out
end

--- (1.6.10) The site logo's picture on this device as of the last sync, or nil (none set on the
-- website, not synced since, or not fetched). Never goes online.
function BandSync:siteLogoFile()
    local ok, path = pcall(function()
        local root = self:root()
        local index = Core.load_index(Core.index_path(root))
        local lg = index.site_logo
        if type(lg) ~= "table" or type(lg.hash) ~= "string" then return nil end
        local p = Core.logo_path(root, lg)
        return lfs.attributes(p, "mode") == "file" and p or nil
    end)
    return ok and path or nil
end

--- (1.6.15) The small picture the website
-- offers as the Home button, kept in KOReader's custom icons folder as bandhome.logo.png (a fixed name:
-- Band Home uses it as an icon, once KOReader has restarted with it there).
function BandSync:homeIconPath()
    return DataStorage:getDataDir() .. "/icons/bandhome.logo.png"
end


--- (1.6.17) The music folder's Getting started guide, fetched again from the website (it fills in the band's name,
-- address and logo). Written beside it first, then moved over it, so a broken download never replaces a good guide.
local GUIDE_NAME = "Getting started.pdf"
function BandSync:fetchGuide(path)
    local site, key = self:get("site"), self:get("key")
    if not (site and key) then return false end
    local ok, code, body = pcall(Api.request, site, "/api/kobo/guide", { key = key, raw = true, no_retry = true })
    if not ok or code ~= 200 or type(body) ~= "string" or body:sub(1, 5) ~= "%PDF-" then
        logger.warn("Band Sync Tool: couldn't fetch the Getting started guide", code)
        return false
    end
    local f = io.open(path .. ".part", "wb")
    if not f then return false end
    f:write(body)
    f:close()
    return os.rename(path .. ".part", path) and true or false
end

--- Fetch the Home button picture (checked by size and PNG signature) into the icons folder.
function BandSync:fetchHomeButton(hb)
    local site, key = self:get("site"), self:get("key")
    if not (site and key) then return false end
    local ok, code, body = pcall(Api.request, site, "/api/kobo/home-button", { key = key, raw = true, no_retry = true })
    if not ok or code ~= 200 or type(body) ~= "string" or (hb.size and #body ~= hb.size)
            or body:sub(1, 8) ~= "\137PNG\r\n\26\n" then
        logger.warn("Band Sync Tool: couldn't fetch the Home button picture", code)
        return false
    end
    local path = self:homeIconPath()
    util.makePath(path:match("^(.*)/[^/]+$"))
    local f = io.open(path .. ".part", "wb")
    if not f then return false end
    f:write(body)
    f:close()
    return os.rename(path .. ".part", path) and true or false
end

--- A logo's picture on this device (fetched from the website if it isn't here and it can be), or nil.
function BandSync:logoFile(logo)
    if type(logo) ~= "table" or type(logo.hash) ~= "string" then return nil end
    self._logo_tried = self._logo_tried or {}
    self._logo_tried[logo.hash] = nil
    return self:titleLogo(self:root(), logo)
end

--- A title-page logo on this Kobo: its path, fetched from the website the first time (by name,
-- checked by size), or nil when it can't be had just now. Logos are small: old ones are left in place.
function BandSync:titleLogo(root, logo)
    local path = Core.logo_path(root, logo)
    if lfs.attributes(path, "mode") == "file" then return path end
    self._logo_tried = self._logo_tried or {}
    if self._logo_tried[logo.hash] then return nil end
    self._logo_tried[logo.hash] = true
    local site, key = self:get("site"), self:get("key")
    if not (site and key) then return nil end
    local ok, code, body = pcall(Api.request, site, "/api/kobo/logo?name=" .. logo.name:gsub("[^%w%-_%.~]", function(ch) return string.format("%%%02X", ch:byte()) end),
                                 { key = key, raw = true, no_retry = true })
    if not ok or code ~= 200 or type(body) ~= "string" or (logo.size and #body ~= logo.size)
            or body:sub(1, 8) ~= "\137PNG\r\n\26\n" then
        logger.warn("Band Sync Tool: couldn't fetch the logo", logo.name, code)
        return nil
    end
    util.makePath(path:match("^(.*)/[^/]+$"))
    local f = io.open(path .. ".part", "wb")
    if not f then return nil end
    f:write(body)
    f:close()
    os.rename(path .. ".part", path)
    return path
end

--- (1.6.16) Follow the website's renames (bmm/renames.py), oldest first, each once:
--   {id, kind = "player", from, to}                 a player renamed
--   {id, kind = "folder", ensemble, from, to}       a part folder given a new number
-- Everything here that holds the old one follows: who this Kobo is set to, each name's kept parts, the
-- hidden library's folders and index, Band Home's chosen instrument and Band PDF Annotator's records.
-- Built setlists of a renumbered part are made again at this sync (their file names hold the number).
function BandSync:applyRenames(list, root)
    local done = tonumber(self:get("renames_done")) or 0
    table.sort(list, function(a, b) return (tonumber(a.id) or 0) < (tonumber(b.id) or 0) end)
    local low = function(x) return tostring(x or ""):lower() end
    local index_path = root and Core.index_path(root)
    local index = index_path and Core.load_index(index_path)
    local index_changed = false
    for _i, r in ipairs(list) do
        local id = tonumber(r.id) or 0
        if id > done and type(r.from) == "string" and type(r.to) == "string" then
            if r.kind == "player" then
                if low(self:get("player")) == low(r.from) then self:set("player", r.to) end
                if low(self:get("last_player")) == low(r.from) then self:set("last_player", r.to) end
                if low(self:get("choices_for")) == low(r.from) then self:set("choices_for", r.to) end
                local all = self:get("name_choices")
                if type(all) == "table" then
                    for name, set in pairs(all) do
                        if low(name) == low(r.from) and name ~= r.to then
                            if all[r.to] == nil then all[r.to] = set end
                            all[name] = nil
                        end
                    end
                    self:set("name_choices", all)
                end
            elseif r.kind == "folder" and type(r.ensemble) == "string" then
                local e, from, to = r.ensemble, r.from, r.to
                local all = self:get("name_choices")
                if type(all) == "table" then
                    for _n, sets in pairs(all) do
                        local set = type(sets) == "table" and sets[e]
                        if type(set) == "table" and set[from] ~= nil then
                            if set[to] == nil then set[to] = set[from] end
                            set[from] = nil
                        end
                    end
                    self:set("name_choices", all)
                end
                local ch = self:get("choices")
                if type(ch) == "table" and type(ch[e]) == "table" and ch[e][from] ~= nil then
                    ch[e][to] = ch[e][to] == nil and ch[e][from] or ch[e][to]
                    ch[e][from] = nil
                    self:set("choices", ch)
                end
                -- the hidden library: the folder and its index entries (no downloading again)
                local ei = index and index.ensembles and index.ensembles[e]
                if ei and type(ei.files) == "table" then
                    local src = table.concat({ root, Core.LIBRARY, Core.safe_name(e), Core.safe_name(from) }, "/")
                    local dst = table.concat({ root, Core.LIBRARY, Core.safe_name(e), Core.safe_name(to) }, "/")
                    if isDir(src) and not lfs.attributes(dst, "mode") then os.rename(src, dst) end
                    local moved = {}
                    for rel, f in pairs(ei.files) do
                        local folder, file = rel:match("^([^/]+)/(.+)$")
                        if folder == from then moved[rel] = to .. "/" .. file end
                    end
                    for rel, nrel in pairs(moved) do
                        ei.files[nrel] = ei.files[nrel] or ei.files[rel]
                        ei.files[rel] = nil
                    end
                    index_changed = true
                end
            end
            -- the other band plugins
            for _j, name in ipairs({ "bandannotator", "bandhome" }) do
                local p = self.ui and self.ui[name]
                if p and type(p.followRename) == "function" then
                    local ok, err = pcall(p.followRename, p, r)
                    if not ok then logger.warn("Band Sync Tool: " .. name .. " couldn't follow a rename", err) end
                end
            end
            done = id
            self:set("renames_done", done)
        end
    end
    if index_changed then Core.save_index(index_path, index) end
end

function BandSync:doSync(root, given)
    local site, key, player = self:get("site"), self:get("key"), self:getPlayer()
    local code, data, err
    if given then
        code, data = 200, given.data
    else
        -- Parts this name has turned down on this Kobo: the website leaves their music out of its
        -- answer (much smaller and quicker to read for a player allowed many parts).
        local skip = {}
        for ens, set in pairs((self:nameChoices(player))) do
            if type(set) == "table" then
                local l = {}
                for f, on in pairs(set) do if on == false then l[#l + 1] = f end end
                if #l > 0 then table.sort(l) skip[ens] = l end
            end
        end
        local path = "/api/kobo/sync?player=" .. urlencode(player)
        if next(skip) then path = path .. "&skip=" .. urlencode(Api.encode(skip)) end
        path = path .. "&renames_done=" .. tostring(tonumber(self:get("renames_done")) or 0)
        code, data, err = Api.request_shown(site, path, { key = key },
            self:get("band_name") and T(_("Asking the %1 website what's new…"), self:get("band_name"))
                or _("Asking the band website what's new…"),
            _("Reading the website's answer…\n\n(A big library takes a few seconds.)"))
    end
    if code == 401 then
        Trapper:clear()
        self:signOut(true)
        show(_("This Kobo has been signed out of the band website.\n\nChoose Sync music now and enter the band password to set it up again."))
        return
    end
    if code == 403 and data and data.code == "unknown_player" then
        Trapper:clear()
        self:set("player", nil)
        show(T(_("%1 isn't on the band's names list any more.\n\nChoose Sync music now to pick your name again."), player))
        return
    end
    if err == "cancelled" then
        Trapper:clear()
        show(_("Sync stopped: nothing was changed."))
        return
    end
    if code ~= 200 or not data or type(data.ensembles) ~= "table" then
        Trapper:clear()
        show(Api.describe(code, data, err))
        return
    end
    if type(data.band_name) == "string" then self:set("band_name", data.band_name) end
    if type(data.names) == "table" then self:set("names", data.names) end
    -- (1.6.16) Players renamed and part folders renumbered on the website: followed here before anything
    -- else (annotations, choices, the library), so nothing is sent or asked under the old ones.
    if type(data.renames) == "table" then
        local ok, e = pcall(self.applyRenames, self, data.renames, root)
        if not ok then logger.warn("Band Sync Tool: couldn't apply renames", e) end
        player = self:getPlayer() or player
    end
    if tonumber(data.renames_last) and tonumber(self:get("renames_done")) == nil then
        self:set("renames_done", tonumber(data.renames_last))      -- nothing from before to follow
    end
    local only = given and given.only
    -- Remember each ensemble's parts (for Choose parts, offline).
    local known = only and {} or self:get("ensembles", {})
    for _i, e in ipairs(data.ensembles) do
        if e.online and type(e.parts) == "table" then known[e.id] = { name = e.name, parts = e.parts }
        elseif known[e.id] then known[e.id].name = e.name end
    end
    for id in pairs(only and {} or known) do
        local still = false
        for _i, e in ipairs(data.ensembles) do if e.id == id then still = true end end
        if not still then known[id] = nil end
    end
    if not only then self:set("ensembles", known) end

    util.makePath(root .. "/" .. Core.LIBRARY)
    local index_path = Core.index_path(root)
    local index = Core.load_index(index_path)
    local guide_updated = false     -- (1.6.17) the Getting started guide was fetched again
    -- Choices from the Set up a Kobo page answered every part allowed then (`__all`): the parts
    -- not ticked become "not kept", so a part given later is still asked about.
    local choices = self:nameChoices(player)
    local changed = false
    for _i, e in ipairs(data.ensembles) do
        local mine = choices[e.id]
        if e.online and type(mine) == "table" and mine.__all and type(e.parts) == "table" then
            for _j, p in ipairs(e.parts) do if mine[p.folder] == nil then mine[p.folder] = false end end
            mine.__all = nil
            changed = true
        end
    end
    if changed then self:saveNameChoices(player, choices) end
    local function makePlan()
        return Core.plan(data, index, {
            root = root, choices = choices, cache_parts = self:get("cache_parts", false), only = only,
            flat = self:get("flat") == true,
            exists = function(p) return lfs.attributes(p, "mode") == "file" end,
        })
    end
    local plan = makePlan()
    if #plan.need_choice > 0 then
        local e = plan.need_choice[1]
        Trapper:clear()
        show(T(_("There are more %1 parts for %2 to choose from.\n\nTick the ones this Kobo should keep, then tap the tick at the top right."), e.name, player), 4)
        UIManager:scheduleIn(1, function()
            self:askNewParts(e, function()
                self:runOnline(function() self:doSync(root, given) end, true)
            end)
        end)
        return
    end
    -- (1.6.0) Asked once, as JBs Cloud Storage did: someone keeping more than 3 parts chooses between a
    -- folder for each setlist and all of an ensemble's setlists in one folder. Fewer parts: one folder.
    -- A Kobo that already has setlists keeps the layout it has (a folder for each).
    if self:get("flat") == nil and not only then
        local kept = 0
        for _id, set in pairs(choices) do
            if type(set) == "table" then
                for f, on in pairs(set) do if on == true and f ~= "__all" then kept = kept + 1 end end
            end
        end
        local has_built = false
        for _id, e in pairs(index.ensembles or {}) do if next(e.built or {}) then has_built = true end end
        if has_built then
            self:set("flat", false)
        elseif kept <= 3 then
            self:set("flat", true)
            plan = makePlan()       -- planned with a folder for each setlist: plan again
        else
            Trapper:clear()
            UIManager:scheduleIn(0.5, function()
                UIManager:show(ConfirmBox:new{
                    text = T(_("You're keeping %1 parts.\n\nKeep each setlist's parts together in a folder of its own, or all of an ensemble's setlists in one folder?\n\nEach ensemble has its own folder either way. You can change this any time: Tools → Band Sync Tool → Settings → A folder for each setlist."), kept),
                    ok_text = _("A folder for each setlist"),
                    cancel_text = _("All in one folder"),
                    dismissable = false,
                    ok_callback = function()
                        self:set("flat", false)
                        self:runOnline(function() self:doSync(root, given) end, true)
                    end,
                    cancel_callback = function()
                        self:set("flat", true)
                        self:runOnline(function() self:doSync(root, given) end, true)
                    end,
                })
            end)
            return
        end
    end
    if not only then self:set("last_player", player) end

    local function ens_index(id, name)
        local e = index.ensembles[id]
        if not e then e = { name = name, files = {}, built = {} }; index.ensembles[id] = e end
        if name then e.name = name end
        e.files = e.files or {}
        e.built = e.built or {}
        return e
    end
    local names_by_id = {}
    for _i, e in ipairs(data.ensembles) do
        names_by_id[e.id] = e.name
        -- Keep each ensemble's part rules (who's in which folder, "Also include in builds") on the
        -- Kobo, so building offline (later: Band Offline Setlist Builder) follows them too.
        if e.online and type(e.parts) == "table" then ens_index(e.id, e.name).parts = e.parts end
    end
    -- What this sync learnt about each ensemble (its music for these parts, setlists, filters), for
    -- Band Offline Setlist Builder, which works with no Wi-Fi.
    for _i, e in ipairs(only and {} or data.ensembles) do
        if e.online and type(e.library) == "table" then
            local old = ens_index(e.id, e.name).catalog or {}
            -- Filters rarely change: the sync answer says when they last did (1.6.4), so they're only
            -- fetched when that differs from what this Kobo has (or an older website doesn't say).
            local changed = type(e.filters_changed) == "string" and e.filters_changed or nil
            local filters, filters_changed
            if changed and old.filters_changed == changed and type(old.filters) == "table" then
                filters, filters_changed = old.filters, changed
            else
                local fc, fdata = Api.request_shown(site, "/api/kobo/filters?ensemble=" .. urlencode(e.id),
                    { key = key, no_retry = true }, T(_("Getting %1's filters…"), e.name or ""))
                if fc == 200 and fdata and type(fdata.filters) == "table" then
                    filters, filters_changed = fdata.filters, changed
                else
                    filters = old.filters or {}
                end
            end
            local setlists = {}
            for _j, sl in ipairs(e.setlists or {}) do
                table.insert(setlists, { title = sl.title, pieces = sl.pieces, include_title = sl.include_title,
                                         include_index = sl.include_index,
                                         logo = type(sl.logo) == "table" and sl.logo.name or nil })
            end
            local lengths = {}
            for _j, sl in ipairs(e.setlists or {}) do
                for t, len in pairs(type(sl.lengths) == "table" and sl.lengths or {}) do lengths[t] = len end
            end
            ens_index(e.id, e.name).catalog = { library = e.library, setlists = setlists, filters = filters,
                                                filters_changed = filters_changed, lengths = lengths, at = os.date("%Y-%m-%d %H:%M") }
        end
    end
    -- Every title-page logo the site has (1.5.0; ten at most, small), so the setlist builders can
    -- offer them, Band Offline Setlist Builder with no Wi-Fi too.
    if not only and type(data.logos) == "table" then
        local kept = {}
        for _i, lg in ipairs(data.logos) do
            if type(lg) == "table" and type(lg.name) == "string" and type(lg.hash) == "string" then
                pcall(function() self:titleLogo(root, lg) end)
                table.insert(kept, { name = lg.name, size = lg.size, hash = lg.hash })
            end
        end
        index.logos = kept
        -- (1.6.10) which of them is the site logo (Band Home shows it); null/missing = none
        local sl = data.site_logo
        if type(sl) == "table" and type(sl.name) == "string" and type(sl.hash) == "string" then
            index.site_logo = { name = sl.name, size = sl.size, hash = sl.hash }
        elseif data.site_logo ~= nil or type(data.logos) == "table" then
            index.site_logo = nil
        end
        -- (1.6.15) the website's Home button picture: fetched when new, removed when the website
        -- is back to the treble clef; a website that doesn't say anything leaves it alone.
        local hb = data.home_button
        if type(hb) == "table" and type(hb.hash) == "string" then
            local have = type(index.home_button) == "table" and index.home_button.hash == hb.hash
                         and lfs.attributes(self:homeIconPath(), "mode") == "file"
            if have or self:fetchHomeButton(hb) then
                index.home_button = { size = hb.size, hash = hb.hash }
            end
        elseif hb ~= nil then
            index.home_button = nil
            pcall(os.remove, self:homeIconPath())
        end
        -- (1.6.17, John) the Getting started guide: a new copy when the website's changed (its wording, the band's
        -- name, address or logo). Only where the guide is already in the music folder: one deleted stays deleted.
        local g = data.guide
        if type(g) == "table" and type(g.fp) == "string" and g.fp ~= self:get("guide_fp") then
            local gpath = root .. "/" .. GUIDE_NAME
            if lfs.attributes(gpath, "mode") ~= "file" then
                self:set("guide_fp", g.fp)
            elseif self:fetchGuide(gpath) then
                self:set("guide_fp", g.fp)
                guide_updated = true
            end
        end
    end
    local stats = { downloaded = 0, built = 0, removed_sets = 0, removed_files = 0, waiting = 0, failed = {},
                    guide = guide_updated }
    local cancelled = false

    -- 0. Annotations first (Band PDF Annotator, if installed): send what was drawn here, fetch the rest.
    local annotator = not only and self.ui and self.ui.bandannotator
    if annotator and annotator.syncAnnotationsBlocking then
        Trapper:info(_("Syncing your annotations…"))
        local ok, text = pcall(annotator.syncAnnotationsBlocking, annotator, function(t) Trapper:info(t) end)
        stats.annotations = ok and text or nil
        if not ok then logger.warn("Band Sync Tool: annotations sync failed", text) end
    end
    -- Then plugin updates (Band Updater). Never stops the music; the summary only mentions
    -- them when something changed or went wrong.
    local updater = not only and self.ui and self.ui.bandupdater
    if updater and updater.checkAndInstall then
        Trapper:info(_("Checking for plugin updates…"))
        local ok, r = pcall(updater.checkAndInstall, updater, function(t) Trapper:info(t) end)
        stats.update = ok and type(r) == "table" and r or { line = _("Plugin updates: something went wrong."), restart = false }
    end

    -- 0b. Pieces the setup page loaded from a computer (.library/preloaded.json, written over USB):
    -- taken as downloaded when the file is there with the size and fingerprint the website lists.
    -- Entries used are taken out of the list; the rest wait until they're needed.
    local pre_path = root .. "/" .. Core.LIBRARY .. "/preloaded.json"
    local pre_text = readFile(pre_path)
    if pre_text then
        local okj, pre = pcall(require("json").decode, pre_text)
        if okj and type(pre) == "table" and type(pre.files) == "table" then
            local left, used = {}, 0
            for _i, d in ipairs(plan.downloads) do
                local e = type(pre.files[d.ens]) == "table" and pre.files[d.ens][d.rel] or nil
                if type(e) == "table" and e.hash == d.hash and lfs.attributes(d.dest, "size") == d.size then
                    ens_index(d.ens, names_by_id[d.ens]).files[d.rel] = { size = d.size, hash = d.hash }
                    pre.files[d.ens][d.rel] = nil
                    used = used + 1
                else
                    table.insert(left, d)
                end
            end
            plan.downloads = left
            stats.preloaded = used
            if used > 0 then Core.save_index(index_path, index) end
            local any = false
            for _id, list in pairs(pre.files) do
                if type(list) == "table" and next(list) then any = true break end
            end
            if not any then
                os.remove(pre_path)
            elseif used > 0 then
                local fh = io.open(pre_path, "w")
                if fh then fh:write(require("json").encode(pre)); fh:close() end
            end
        else
            logger.warn("Band Sync Tool: preloaded.json unreadable; ignored")
        end
    end

    -- 0c. (1.6.16) Renamed music: a file the website renamed (a piece renamed, a file renumbered, a part
    -- folder given a new number) keeps its contents, so a download whose contents (size and Dropbox content
    -- hash) match a library file this sync is removing is that file moved, not downloaded again. KOReader's
    -- own settings for it go with it. Band PDF Annotator's records for it are moved too (renamedFiles).
    if #plan.downloads > 0 and #plan.remove_files > 0 then
        local going = {}
        for _i, r in ipairs(plan.remove_files) do
            local e = ens_index(r.ens).files[r.rel]
            if type(e) == "table" and e.hash and lfs.attributes(r.path, "mode") == "file" then
                going[r.ens] = going[r.ens] or {}
                going[r.ens][e.hash .. "|" .. tostring(e.size)] = going[r.ens][e.hash .. "|" .. tostring(e.size)] or r
            end
        end
        local left, moved = {}, {}
        for _i, d in ipairs(plan.downloads) do
            local k = tostring(d.hash) .. "|" .. tostring(d.size)
            local r = going[d.ens] and going[d.ens][k]
            if r and lfs.attributes(r.path, "size") == d.size and moveDoc(r.path, d.dest) then
                going[d.ens][k] = nil
                ens_index(d.ens, names_by_id[d.ens]).files[d.rel] = { size = d.size, hash = d.hash }
                table.insert(moved, { ens = d.ens, from = r.rel, to = d.rel })
            else
                table.insert(left, d)
            end
        end
        if #moved > 0 then
            plan.downloads = left
            stats.renamed = #moved
            Core.save_index(index_path, index)
            local ann = self.ui and self.ui.bandannotator
            if ann and type(ann.renamedFiles) == "function" then
                local ok, err = pcall(ann.renamedFiles, ann, moved)
                if not ok then logger.warn("Band Sync Tool: annotator couldn't follow renamed files", err) end
            end
        end
    end

    -- 1. Download what's needed, one file at a time. Links are asked for in as few requests as
    -- makes sense (Core.link_chunks: up to 70 in one, else 50 at a time).
    local by_ens = {}
    for _i, d in ipairs(plan.downloads) do
        by_ens[d.ens] = by_ens[d.ens] or {}
        table.insert(by_ens[d.ens], d)
    end
    local total, done_n = #plan.downloads, 0
    local timing = { files = 0, seconds = 0, links = 0, screen = 0 }
    stats.timing = timing
    -- The screen is updated at most every 2 seconds (on e-ink each update is slow); a tap to stop
    -- is still noticed at the next one.
    local last_draw = 0
    local function progress(text, force)
        local now = socket.gettime()
        if not force and now - last_draw < 2 then return true end
        last_draw = now
        local ok = Trapper:info(text)
        timing.screen = timing.screen + (socket.gettime() - now)
        return ok
    end
    for ens_id, list in pairs(by_ens) do
        if cancelled then break end
        local started = socket.gettime()
        for _c, chunk in ipairs(Core.link_chunks(#list)) do
            if cancelled then break end
            local first, last = chunk[1], chunk[2]
            local batch = {}
            for i = first, last do
                table.insert(batch, { folder = list[i].folder, file = list[i].file })
            end
            local lc, ldata, lerr
            -- Asked twice if need be (the website may be busy with other Kobos, or Dropbox may
            -- ask it to slow down): only then is this ensemble left for the next sync.
            local t0 = socket.gettime()
            for try = 1, 2 do
                lc, ldata, lerr = Api.request_shown(site, "/api/kobo/links",
                    { key = key, body = { player = player, ensemble = ens_id, files = batch } },
                    T(_("Downloading music: %1 of %2\nGetting the next download links…"), done_n, total))
                if lerr == "cancelled" then cancelled = true break end
                if (lc == 200 and ldata and type(ldata.files) == "table") or lc == 401 or lc == 403 or try == 2 then break end
                if Trapper:info(_("The band website is busy. Trying again in a moment…\n\n(Tap to stop)")) == false then
                    cancelled = true
                    break
                end
                socket.sleep(8)
            end
            timing.links = timing.links + (socket.gettime() - t0)
            if cancelled then break end
            if lc ~= 200 or not ldata or type(ldata.files) ~= "table" then
                table.insert(stats.failed, { name = names_by_id[ens_id] or ens_id, err = Api.describe(lc, ldata, lerr) })
                break
            end
            local urls = {}
            for _i, l in ipairs(ldata.files) do
                if type(l.url) == "string" then urls[l.folder .. "/" .. l.file] = l.url end
            end
            -- An older website gives at most 25 links per request: the rest are asked for again.
            local got_all = true
            for i = first, last do
                local d = list[i]
                if not urls[d.rel] and #ldata.files < (last - first + 1) then got_all = false break end
            end
            if not got_all then
                local more = {}
                for i = first, last do
                    if not urls[list[i].rel] then table.insert(more, { folder = list[i].folder, file = list[i].file }) end
                end
                for k = 1, #more, 25 do
                    local part = {}
                    for j = k, math.min(#more, k + 24) do table.insert(part, more[j]) end
                    local mc, mdata = Api.request_shown(site, "/api/kobo/links",
                        { key = key, body = { player = player, ensemble = ens_id, files = part } },
                        T(_("Downloading music: %1 of %2\nGetting the next download links…"), done_n, total))
                    for _i, l in ipairs(mc == 200 and mdata and type(mdata.files) == "table" and mdata.files or {}) do
                        if type(l.url) == "string" then urls[l.folder .. "/" .. l.file] = l.url end
                    end
                end
            end
            for i = first, last do
                local d = list[i]
                done_n = done_n + 1
                if progress(T(_("Downloading music: %1 of %2\n%3\n\n(Tap to stop)"), done_n, total,
                        d.file:gsub("%.[Pp][Dd][Ff]$", ""))) == false then
                    cancelled = true
                    break
                end
                local url = urls[d.rel]
                if not url then
                    table.insert(stats.failed, { name = d.file, err = _("not available to you") })
                else
                    util.makePath(d.dest:match("^(.*)/[^/]+$"))
                    local ok, derr = Api.download(Api.absolute(site, url), d.dest, d.size, function(t) return Trapper:info(t) end)
                    if ok then
                        ens_index(d.ens, names_by_id[d.ens]).files[d.rel] = { size = d.size, hash = d.hash }
                        stats.downloaded = stats.downloaded + 1
                        timing.files = timing.files + 1
                        if stats.downloaded % 10 == 0 then Core.save_index(index_path, index) end
                    elseif derr == "cancelled" then
                        cancelled = true
                        break
                    else
                        table.insert(stats.failed, { name = d.file, err = derr })
                    end
                end
            end
        end
        timing.seconds = timing.seconds + (socket.gettime() - started)
    end
    Core.save_index(index_path, index)
    if timing.files > 0 then
        logger.warn(string.format("Band Sync Tool timing: %d pieces in %.1f s (links %.1f s, screen updates %.1f s)",
            timing.files, timing.seconds, timing.links, timing.screen))
    end

    if not cancelled then
        -- 2a. Built setlists that only change place (a folder for each setlist <-> one folder).
        for _i, mv in ipairs(plan.moves) do
            local e = ens_index(mv.ens)
            if moveDoc(mv.from, mv.to) and e.built[mv.key] then
                e.built[mv.key].path = mv.to
                pruneEmpty(mv.from:match("^(.*)/[^/]+$"), root)
                stats.moved = (stats.moved or 0) + 1
            end
        end
        -- 2. Old built setlists out (deleted setlists, dropped parts, renamed ensembles).
        for _i, r in ipairs(plan.remove_built) do
            if r.path then
                removeDoc(r.path)
                pruneEmpty(r.path:match("^(.*)/[^/]+$"), root)
            end
            if not r.replaced then stats.removed_sets = stats.removed_sets + 1 end
            ens_index(r.ens).built[r.key] = nil
        end
        -- 3. Build the setlists that are new or changed.
        local json = require("json")
        for i, b in ipairs(plan.builds) do
            local e = ens_index(b.ens, b.ens_name)
            local ready = true
            local items = {}
            for _j, it in ipairs(b.items) do
                if it.rel then
                    local have = e.files[it.rel]
                    local path = Core.library_path(root, b.ens, it.folder, it.file)
                    if not (have and have.hash == it.hash and lfs.attributes(path, "mode") == "file") then ready = false break end
                    table.insert(items, { title = it.title, path = path, file = it.file, folder = it.folder,
                                          size = it.size, hash = it.hash })
                else
                    table.insert(items, { title = it.title, divider = it.divider })
                end
            end
            if not ready then
                stats.waiting = stats.waiting + 1
            else
                if Trapper:info(T(_("Building setlists: %1 of %2\n%3 (%4)"), i, #plan.builds, b.title, b.part)) == false then
                    cancelled = true
                    break
                end
                util.makePath(b.dir)
                -- The title page's logo: fetched once (kept by its hash), then used by every part.
                local logo_path, logo_missing
                if b.logo then
                    logo_path = self:titleLogo(root, b.logo)
                    logo_missing = not logo_path
                end
                local res, merr = Make.make{
                    path = b.path, title = b.title, part = b.part, items = items,
                    include_title = b.include_title, include_index = b.include_index, lengths = b.lengths,
                    playlist = b.playlist, logo = logo_path,
                    ensemble = { id = b.ens, name = b.ens_name }, folder = b.folder, json_encode = json.encode,
                }
                if res then
                    -- made without its logo (couldn't fetch it): a different signature, so it's made again next time
                    e.built[b.key] = { path = b.path, sig = b.sig .. (logo_missing and "\nlogo-missing" or ""), inputs = b.inputs }
                    stats.built = stats.built + 1
                else
                    table.insert(stats.failed, { name = b.title .. " (" .. b.part .. ")", err = merr })
                end
            end
        end
        -- 4. Music no longer wanted, and ensembles gone from the website.
        for _i, r in ipairs(plan.remove_files) do
            removeDoc(r.path)
            pruneEmpty(r.path:match("^(.*)/[^/]+$"), root)
            ens_index(r.ens).files[r.rel] = nil
            stats.removed_files = stats.removed_files + 1
        end
        for _i, g in ipairs(plan.remove_ensembles) do
            local e = index.ensembles[g.id]
            for _k, b in pairs(e and e.built or {}) do
                if b.path then
                    removeDoc(b.path)
                    pruneEmpty(b.path:match("^(.*)/[^/]+$"), root)
                end
            end
            removeTree(root .. "/" .. Core.LIBRARY .. "/" .. Core.safe_name(g.id))
            index.ensembles[g.id] = nil
            stats.removed_sets = stats.removed_sets + 1
        end
    end
    if not cancelled and not only then self:tidySetlistFolders(root, index) end
    Core.save_index(index_path, index)
    if not only then self:set("last_sync", os.date("%Y-%m-%d %H:%M")) end
    Trapper:clear()
    refreshFileBrowser()
    self:showSummary(self:summary(stats, plan, cancelled, root), stats.update and stats.update.restart)
end

--- The sync summary. After a plugin update, where KOReader can restart itself (Kobo,
-- Kindle) it does so straight away and shows the summary once it's back
-- (show_after_restart); where it can't (Android) the summary says to close and reopen it.
--- (1.6.0) Settings → A folder for each setlist: the setlists already built here move straight away
-- (no Wi-Fi, nothing built again), each into <Ensemble>/<Setlist>/ or all into <Ensemble>/.
function BandSync:relayout(flat)
    self:set("flat", flat)
    local root = self:root()
    local reader = openPieceIn(root)
    if reader then pcall(function() reader:onHome() end) end
    local ip = Core.index_path(root)
    local ok, index = pcall(Core.load_index, ip)
    if not ok or type(index) ~= "table" then return 0 end
    local moved = 0
    for _id, e in pairs(index.ensembles or {}) do
        for key, b in pairs(e.built or {}) do
            local title = type(key) == "string" and key:match("^(.*)\n[^\n]*$")
            if title and e.name and type(b.path) == "string" then
                local to = Core.setlist_dir(root, e.name, title, flat) .. "/" .. (b.path:match("([^/]+)$") or "")
                if to ~= b.path and moveDoc(b.path, to) then
                    pruneEmpty(b.path:match("^(.*)/[^/]+$"), root)
                    b.path = to
                    moved = moved + 1
                end
            end
        end
    end
    Core.save_index(ip, index)
    pcall(self.tidySetlistFolders, self, root, index)
    refreshFileBrowser()
    return moved
end

--- Setlist folders left behind (a setlist deleted while KOReader kept its .sdr folder beside the
-- PDF; up to 0.7.x): removed when they hold nothing but .sdr folders. Folders of setlists still
-- on this Kobo, and anything holding other files, are left alone.
function BandSync:tidySetlistFolders(root, index)
    local in_use = {}
    for _id, e in pairs(index.ensembles or {}) do
        for _k, b in pairs(e.built or {}) do
            if b.path then in_use[b.path:match("^(.*)/[^/]+$") or ""] = true end
        end
    end
    for _id, e in pairs(index.ensembles or {}) do
        local dir = root .. "/" .. Core.safe_name(e.name or "")
        if e.name and lfs.attributes(dir, "mode") == "directory" then
            for _i, name in ipairs(listDir(dir)) do
                local p = dir .. "/" .. name
                if not name:match("^%.") and not in_use[p]
                        and lfs.attributes(p, "mode") == "directory" and onlySidecars(p) then
                    removeTree(p)
                end
            end
            pruneEmpty(dir, root)
        end
    end
end

function BandSync:showSummary(text, restart)
    if restart and Device:canRestart() then
        self:set("show_after_restart", text)
        show(_("Plugins updated. Restarting KOReader…"))
        UIManager:scheduleIn(1, function() UIManager:restartKOReader() end)
    elseif restart then
        show(text .. "\n\n" .. _("A plugin was updated. Close KOReader and open it again to start using it."))
    else
        show(text)
    end
end

--- The last sync's summary, if KOReader restarted itself to finish a plugin update.
function BandSync:showAfterRestart()
    local text = self:get("show_after_restart")
    if not text then return end
    self:set("show_after_restart", nil)
    show(text)
end

--- Band Updater fixes every other plugin; if a new version of the updater itself didn't
-- start, put its previous version (bandupdater.koplugin.old) back.
function BandSync:checkUpdaterLoaded()
    local PluginLoader = require("pluginloader")
    local loaded = PluginLoader.loaded_plugins
    if type(loaded) ~= "table" or loaded.bandupdater then return end
    local disabled = G_reader_settings:readSetting("plugins_disabled") or {}
    if disabled.bandupdater then return end
    local state = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandupdater.lua")
    local pending = state:readSetting("pending_check")
    local info = type(pending) == "table" and pending["bandupdater.koplugin"]
    if not info then return end
    for _i, dir in ipairs({ DataStorage:getDataDir() .. "/plugins", "plugins" }) do
        local target = dir .. "/bandupdater.koplugin"
        if lfs.attributes(target .. ".old", "mode") == "directory" then
            logger.warn("Band Sync Tool: Band Updater", info.version, "didn't start; putting the previous version back")
            if lfs.attributes(target .. ".bad", "mode") == "directory" then
                require("ffi/util").purgeDir(target .. ".bad")
            end
            if lfs.attributes(target, "mode") == "directory" then os.rename(target, target .. ".bad") end
            if os.rename(target .. ".old", target) then
                local bad = state:readSetting("bad") or {}
                bad["bandupdater.koplugin"] = info.version
                state:saveSetting("bad", bad)
                pending["bandupdater.koplugin"] = nil
                state:saveSetting("pending_check", next(pending) and pending or nil)
                state:flush()
                local msg = _("The update to Band Updater didn't start properly on this Kobo, so the previous version has been put back.")
                if Device:canRestart() then
                    UIManager:show(ConfirmBox:new{
                        text = msg .. "\n\n" .. _("Restart KOReader to use it."),
                        ok_text = _("Restart now"),
                        cancel_text = _("Later"),
                        ok_callback = function() UIManager:restartKOReader() end,
                    })
                else
                    show(msg .. "\n\n" .. _("Close KOReader and open it again to use it."))
                end
            end
            return
        end
    end
end

function BandSync:summary(s, plan, cancelled, root)
    local lines = {}
    if cancelled then table.insert(lines, _("Stopped. What was already done is kept; sync again to finish.")) end
    if s.guide then table.insert(lines, _("Getting started guide updated.")) end
    if (s.renamed or 0) > 0 then
        table.insert(lines, T(_("%1 renamed on the website: moved here, not downloaded again."), Core.plural(s.renamed, "piece")))
    end
    if (s.preloaded or 0) > 0 then
        table.insert(lines, T(_("Used %1 loaded from a computer."), Core.plural(s.preloaded, "piece")))
    end
    if s.downloaded > 0 then
        local t, took = s.timing, ""
        if t and (t.seconds or 0) >= 1 then
            local secs = math.floor(t.seconds + 0.5)
            took = " " .. (secs < 60 and T(_("in %1 s"), secs) or T(_("in %1 min %2 s"), math.floor(secs / 60), secs % 60))
        end
        table.insert(lines, T(_("Downloaded %1%2."), Core.plural(s.downloaded, "piece"), took))
    end
    if (s.moved or 0) > 0 then
        table.insert(lines, T(_("Moved %1."), Core.plural(s.moved, "setlist part")))
    end
    if (s.built or 0) > 0 then
        table.insert(lines, T(_("Built %1."), Core.plural(s.built, "setlist part")))
    end
    for _i, name in ipairs(plan.offline) do
        table.insert(lines, T(_("%1 couldn't be reached just now, so its music stays as it was."), name))
    end
    if #s.failed > 0 then
        table.insert(lines, "")
        table.insert(lines, _("Problems:"))
        for i, f in ipairs(s.failed) do
            if i > 5 then table.insert(lines, T(_("…and %1 more"), #s.failed - 5)) break end
            table.insert(lines, T("%1: %2", f.name, f.err))
        end
    end
    if #lines == 0 then table.insert(lines, _("Your music is up to date.")) end
    if s.annotations then table.insert(lines, s.annotations) end
    if s.update and s.update.line and not s.update.up_to_date then table.insert(lines, s.update.line) end
    table.insert(lines, "")
    table.insert(lines, T(_("Your setlists are in %1."), root:match("([^/]+)$") or root))
    return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

--- (1.6.22) The built band setlist a part file belongs to: {ens, title, parts = [{path, folder, name}]} (every part of
-- it this Kobo has built, in this ensemble), or nil when the file isn't one of the band's built setlists. For Band
-- Home's press-and-hold menu.
function BandSync:builtSetlistOf(path)
    if type(path) ~= "string" then return nil end
    local ok, index = pcall(Core.load_index, Core.index_path(self:root()))
    if not ok or type(index) ~= "table" then return nil end
    for id, e in pairs(index.ensembles or {}) do
        for key, b in pairs(e.built or {}) do
            if type(b) == "table" and b.path == path then
                local title = key:match("^(.*)\n[^\n]*$")
                if title then
                    local parts = {}
                    for k2, b2 in pairs(e.built) do
                        if type(b2) == "table" and b2.path and k2:match("^(.*)\n[^\n]*$") == title then
                            local folder = k2:match("\n([^\n]*)$")
                            local name = folder
                            for _i, p in ipairs(e.parts or {}) do if p.folder == folder then name = p.name or folder end end
                            table.insert(parts, { path = b2.path, folder = folder, name = name, key = k2 })
                        end
                    end
                    table.sort(parts, function(a, c) return tostring(a.folder) < tostring(c.folder) end)
                    return { ens = id, title = title, parts = parts }
                end
            end
        end
    end
    return nil
end

--- (1.6.22) Delete a built band setlist from this Kobo (every part of it built here): the files, KOReader's
-- settings and history for them, and the index entries. The music in the library and the annotations are untouched.
-- A later sync builds it again (it's still the band's). Returns how many parts were removed.
function BandSync:deleteBuiltSetlist(path)
    local info = self:builtSetlistOf(path)
    if not info then return 0 end
    local root = self:root()
    local index_path = Core.index_path(root)
    local index = Core.load_index(index_path)
    local e = index.ensembles and index.ensembles[info.ens]
    if not e then return 0 end
    local n = 0
    for _i, p in ipairs(info.parts) do
        if p.path then
            removeDoc(p.path)
            pruneEmpty(p.path:match("^(.*)/[^/]+$"), root)
            n = n + 1
        end
        if e.built then e.built[p.key] = nil end
    end
    self:tidySetlistFolders(root, index)
    Core.save_index(index_path, index)
    refreshFileBrowser()
    return n
end

--- For the other band plugins (Band Offline Setlist Builder) after they remove a folder.
function BandSync:refreshFiles()
    refreshFileBrowser()
end

function BandSync:emptyCache()
    local root = self:root()
    local index_path = Core.index_path(root)
    local index = Core.load_index(index_path)
    local unused = Core.unused_files(index, root)
    if #unused == 0 then
        show(_("Nothing to remove: every piece on this Kobo is in one of your setlists."))
        return
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("Remove %1 that none of your setlists use?\n\nThey're downloaded again if a setlist needs them."),
            Core.plural(#unused, "piece")),
        ok_text = _("Remove"),
        ok_callback = function()
            local folders = {}
            for _i, u in ipairs(unused) do
                removeFile(u.path)
                folders[u.path:match("^(.*)/[^/]+$") or ""] = true
                index.ensembles[u.ens].files[u.rel] = nil
            end
            Core.save_index(index_path, index)
            for dir in pairs(folders) do pcall(pruneEmpty, dir, root) end
            refreshFileBrowser()
            show(T(_("Removed %1."), Core.plural(#unused, "piece")), 3)
        end,
    })
end

function BandSync:about()
    show(T(_("Band Sync Tool %1\n\nKeeps the band's setlists on this Kobo: it downloads the pieces your parts need and builds each setlist here, so they work without Wi-Fi.\n\n%2"),
        self.version or "", CREDIT))
end

function BandSync:addToMainMenu(menu_items)
    menu_items[MENU_KEY] = {
        text = _("Band Sync Tool"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Sync music now"),
                callback = function() self:syncNow() end,
            },
            {
                text_func = function()
                    local p = self:getPlayer()
                    return p and T(_("Who are you: %1"), p) or _("Who are you: not chosen")
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    if #self:get("names", {}) == 0 then
                        return self:syncNow()
                    end
                    self:choosePlayer(function()
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end)
                end,
            },
            {
                text = _("Choose parts"),
                callback = function() self:choosePartsMenu() end,
                separator = true,
            },
            {
                text = _("Settings"),
                sub_item_table = {
                    {
                        text_func = function()
                            local site = self:get("site")
                            return site and T(_("Band website: %1"), (site:gsub("^https?://", ""))) or _("Band website: not set")
                        end,
                        keep_menu_open = true,
                        callback = function()
                            local site = self:get("site")
                            show(site and T(_("This Kobo is signed in to %1.\n\nTo use a different website, choose Sign out, then Sync music now."), site)
                                or _("Not signed in yet. Choose Sync music now to sign in."))
                        end,
                    },
                    {
                        text = _("Sign out"),
                        enabled_func = function() return self:get("key") ~= nil end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            UIManager:show(ConfirmBox:new{
                                text = _("Sign this Kobo out of the band website?\n\nYour music stays here. Sync again with the band password to sign back in."),
                                ok_text = _("Sign out"),
                                ok_callback = function()
                                    self:signOut(false)
                                    if touchmenu_instance then touchmenu_instance:updateItems() end
                                end,
                            })
                        end,
                        separator = true,
                    },
                    {
                        text = _("Download the whole library of my parts"),
                        help_text = _("Download every piece of your chosen parts, not just the ones in setlists, so you can play anything without Wi-Fi. Uses more space."),
                        checked_func = function() return self:get("cache_parts", false) == true end,
                        keep_menu_open = true,
                        callback = function()
                            local on = not self:get("cache_parts", false)
                            self:set("cache_parts", on)
                            show(on and _([[Your next sync downloads every piece of your chosen parts.

This can be a lot of music and take a long time. If a sync stops part way (Wi-Fi drops, the Kobo goes to sleep, it takes too long), just tap Sync music now again: everything already downloaded is kept, and it carries on from where it got to. It may take a few syncs to finish.

Tip: keep the Kobo plugged in to charge while it downloads.]])
                                or _("New syncs only download pieces your setlists use. Pieces already here are kept; Empty cache removes the unused ones."), nil, true)
                        end,
                    },
                    {
                        text = _("Pinch and spread to zoom"),
                        help_text = BandSync.PINCH_ZOOM_HELP,
                        checked_func = function() return self:pinchZoomOn() end,
                        keep_menu_open = true,
                        callback = function()
                            self:setPinchZoom(not self:pinchZoomOn())
                            if self:pinchZoomOn() then show(BandSync.PINCH_ZOOM_HELP) end
                        end,
                    },
                    {
                        text = _("Long press a page button to zoom (when touch is locked)"),
                        help_text = BandSync.HOLD_ZOOM_HELP,
                        checked_func = function() return self:holdZoomOn() end,
                        keep_menu_open = true,
                        callback = function()
                            self:setHoldZoom(not self:holdZoomOn())
                            if self:holdZoomOn() then show(BandSync.HOLD_ZOOM_HELP) end
                        end,
                    },
                    {
                        text = _("A folder for each setlist"),
                        help_text = _("On: each setlist's parts are in a folder of their own, inside the ensemble's folder. Off: all of an ensemble's setlists are in the ensemble's folder, side by side (their names start with the setlist's title)."),
                        checked_func = function() return self:get("flat") ~= true end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            local flat = self:get("flat") ~= true
                            local n = self:relayout(flat)
                            if touchmenu_instance then touchmenu_instance:updateItems() end
                            local where = flat and _("Each ensemble's setlists are now together in the ensemble's folder.")
                                or _("Each setlist now has a folder of its own, inside its ensemble's folder.")
                            show(where .. (n > 0 and ("\n\n" .. T(_("Moved %1."), Core.plural(n, "setlist part"))) or ""))
                        end,
                    },
                    {
                        text = _("Empty cache"),
                        keep_menu_open = true,
                        callback = function() self:emptyCache() end,
                    },
                    {
                        text_func = function()
                            return T(_("Music folder: %1"), self:root())
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu_instance)
                            self:changeRoot(function()
                                if touchmenu_instance then touchmenu_instance:updateItems() end
                            end)
                        end,
                        separator = true,
                    },
                    {
                        text = _("About"),
                        keep_menu_open = true,
                        callback = function() self:about() end,
                    },
                },
            },
        },
    }
end

return BandSync
