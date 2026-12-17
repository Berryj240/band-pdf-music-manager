--[[--
Band Home: the band's home screen, with big tiles for the things players do most.

Shown once each time KOReader starts, when it starts in the file browser (not when it opens
straight into a piece of music), unless something else is due first: the Getting started guide
the setup page put on (Band Sync Tool opens it). A sync or update summary after a restart shows on
top of it (messages stay above other screens). Players can turn that off (the On / Off switch on the screen), and open it any
time from the treble clef button in the top menu bar, or a gesture (Dispatcher action "bandhome_show").
Tools → Band Home only appears where the clef couldn't be put in the bar (0.2.1).

Top bar: the band's name, Who are you: <name> (Band Sync Tool's names list), Instrument: <part>[ · <ensemble>]
(the parts this Kobo keeps for the player, grouped by ensemble; it picks which setlists the list shows,
nothing is downloaded or removed; last item: Choose more parts and sync…), ⋯ (Band Updater's check for
updates / add or remove / restore band settings, About), ✕. Portrait (or a long band name): Who are you and
Instrument get a row of their own.
The setlist list (1.1.0, John, 13 Nov 2026; replaced Newest setlist, Last opened, Your music and Getting
started): the instrument's setlists A–Z (names without the part), the band's (Band Sync Tool's index of
what it built, wherever it put them: a folder each or all together) then "My own setlists" (Band Offline
Setlist Builder's), then "Help" with Getting started (<music folder>/Getting started.pdf, whichever
instrument). Pages with ◀ ▶ when they don't fit. A tap opens it.
Tiles, each only when it can work (its plugin installed):
  New cloud setlist / New device setlist   Band Online / Offline Setlist Builders
  Band Tools & Games    its list of tools and games
  Switches              big On / Off switches (always last): Start on this screen (open it when KOReader
                        starts), Wi-Fi and Light (where the device has them; 1.0.2)

Any other plugin can add a tile with a `band_home` table on its WidgetContainer (found by looking
through self.ui, as Band Tools & Games finds games):
    band_home = { title = "…", sub = "…", order = 50, callback = function(plugin, ui) … end }
Tiles are in order of `order` (built-in 10–60; the switch is always last). The screen is
closed before a tile's action runs.

Treble clef button (0.2.0; 0.2.2: icons/bandhome.clef.svg from Noto Music, OFL, copied into KOReader's icons
folder; the pokeball until KOReader has started once with that folder): in the top menu bar, beside
KOReader's file browser button in a piece and before the main menu button in the file browser; opens
this screen.

Settings: koreader/settings/bandhome.lua (show_at_start, default true; instrument = {[player] =
"<ensemble id>\n<part folder>"}). Prefix bh*.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local CREDIT = "Band Music Manager · created by John Berry"
local MENU_KEY = "band_home"
local NAME = _("Band Home")

local BandHome = WidgetContainer:extend{
    name = "bandhome",
    is_doc_only = false,
}

-- Once per KOReader run: the first user interface KOReader makes decides whether the screen shows.
local session_started = false
local tools_settled = false
local open_screen = nil     -- the screen on show, so it's never opened twice
local syncing_since    -- (1.2.0) when a sync started from the screen began (module-wide: the screen can move between file browser and reader)
local want_back = nil       -- os.time() of a sync started from this screen (it comes back after)

--- Our Tools line, first in the band plugins' block (the other band plugins keep the rest of the
-- block in alphabetical order; their copies of this don't know "band_home", so it stays just before
-- the first of theirs). Run again once every plugin has started, so load order doesn't matter.
local function placeInToolsMenu()
    local BAND_TOOLS = { "band_home", "band_chat", "band_offline_setlist", "band_online_setlist", "band_annotator",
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
    pcall(place, "ui/elements/filemanager_menu_order", { "cloud_storage" })
    pcall(place, "ui/elements/reader_menu_order", { "statistics" })
end

---------------------------------------------------------------------------
-- The treble clef button in the top menu bar (0.2.0, John: one tap from a piece of music, beside
-- KOReader's file browser button; in the file browser's menu bar too)
---------------------------------------------------------------------------

local MENU_TAB = "band_home_tab"
-- (0.2.2, John) A treble clef, from the Noto Music font (SIL Open Font License; icons/OFL.txt), shipped as
-- icons/bandhome.clef.svg. KOReader looks for custom icons in <KOReader>/icons, but only if that folder
-- already existed when it started, so the clef is copied there and used from the next start on; until
-- then (the first start after installing, which Band Updater follows with a restart anyway) KOReader's
-- own pokeball stands in.
local CLEF = "bandhome.clef"
local STAND_IN = "appbar.pokeball"
local menu_icon = nil      -- worked out once per KOReader run

local function menuIconName(plugin_path)
    if menu_icon then return menu_icon end
    menu_icon = STAND_IN
    pcall(function()
        local dir = DataStorage:getDataDir() .. "/icons"
        local dest = dir .. "/" .. CLEF .. ".svg"
        local src = (plugin_path or "") .. "/icons/" .. CLEF .. ".svg"
        local existed = lfs.attributes(dir, "mode") == "directory"
        if not existed then lfs.mkdir(dir) end
        if lfs.attributes(src, "mode") == "file"
                and lfs.attributes(dest, "size") ~= lfs.attributes(src, "size") then
            local fi = io.open(src, "rb")
            local data = fi and fi:read("*a")
            if fi then fi:close() end
            if data and #data > 0 then
                local fo = io.open(dest, "wb")
                if fo then fo:write(data); fo:close() end
            end
        end
        if existed and lfs.attributes(dest, "mode") == "file" then menu_icon = CLEF end
    end)
    return menu_icon
end

--- Put the clef button in the menu bars' order: in a piece, just before KOReader's file browser button;
-- in the file browser, just before its last (main menu) button. Returns whether it's there.
local function placeMenuTab(module_name, before)
    local ok, order = pcall(require, module_name)
    local bar = ok and type(order) == "table" and order["KOMenu:menu_buttons"]
    if type(bar) ~= "table" then return false end
    -- a bar button needs its own (empty) entry, like KOReader's own file browser button
    if order[MENU_TAB] == nil then order[MENU_TAB] = {} end
    for _i, k in ipairs(bar) do if k == MENU_TAB then return true end end
    local at
    for i, k in ipairs(bar) do if k == before then at = i end end
    table.insert(bar, at or #bar, MENU_TAB)
    return true
end

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

local function isFile(p) return type(p) == "string" and p ~= "" and lfs.attributes(p, "mode") == "file" end
local function isDir(p) return type(p) == "string" and p ~= "" and lfs.attributes(p, "mode") == "directory" end

--- A file's name without its folder and .pdf, for a tile.
local function shortName(path)
    local name = tostring(path):match("([^/]+)$") or tostring(path)
    return (name:gsub("%.[Pp][Dd][Ff]$", ""))
end

-- (1.2.5) The band's own small picture for
-- the Home button, put in KOReader's icons folder by Band Sync Tool as bandhome.logo.png. As with the clef,
-- KOReader only knows icon files that were there when it started, so it's used only if it was there at start.
local LOGO_ICON = "bandhome.logo"
local logo_at_start   -- nil = not looked yet this run

local function logoIconFile()
    return DataStorage:getDataDir() .. "/icons/" .. LOGO_ICON .. ".png"
end

local function noteLogoAtStart()
    if logo_at_start == nil then
        logo_at_start = lfs.attributes(logoIconFile(), "mode") == "file"
    end
end

--- The icon name to use for the Home button: the band's picture when the website offers one, it was
-- there at start and is still there; else the clef (or its stand-in).
function BandHome:homeIcon()
    local bs = self.ui and self.ui.bandsync
    local wanted = false
    if type(bs) == "table" and type(bs.homeIconPath) == "function" then
        local ok, idx = pcall(function()
            local Core = require("bscore")
            return Core.load_index(Core.index_path(bs:root()))
        end)
        wanted = ok and type(idx) == "table" and type(idx.home_button) == "table"
    end
    if wanted and logo_at_start and lfs.attributes(logoIconFile(), "mode") == "file" then
        return LOGO_ICON, true
    end
    return menuIconName(self.path), false
end

function BandHome:init()
    noteLogoAtStart()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandhome.lua")
    placeInToolsMenu()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    if not tools_settled then
        tools_settled = true
        UIManager:nextTick(function() placeInToolsMenu() end)
    end
    if not session_started then
        session_started = true
        if self:showsAtStart() and not self.ui.document and not self:somethingElseFirst() then
            -- After the other plugins' own start-up work (they use nextTick).
            UIManager:scheduleIn(0.4, function() self:showAtStart() end)
        end
    end
end

function BandHome:get(key, default)
    local v = self.settings:readSetting(key)
    if v == nil then return default end
    return v
end

function BandHome:set(key, value)
    self.settings:saveSetting(key, value)
    self.settings:flush()
end

function BandHome:showsAtStart()
    return self:get("show_at_start", true) == true
end

--- Something else is about to fill the screen at start-up, and should be seen first.
function BandHome:somethingElseFirst()
    local ok, first = pcall(function()
        -- KOReader set to start with History, Favorites or Folder shortcuts: that's the player's choice
        local start_with = G_reader_settings:readSetting("start_with")
        if start_with ~= nil and start_with ~= "filemanager" then return true end
        if G_reader_settings:readSetting("band_open_first") ~= nil then return true end   -- the guide
        -- (0.2.0) A sync or update summary after a restart no longer stops it: the summary is a
        -- message, which KOReader keeps on top, so Band Home opens underneath it.
        return false
    end)
    return ok and first
end

function BandHome:showAtStart()
    -- Only if the file browser this was meant for is still the one on show, with no music open.
    local ok, fine = pcall(function()
        local FileManager = require("apps/filemanager/filemanager")
        local ReaderUI = require("apps/reader/readerui")
        return FileManager.instance == self.ui and ReaderUI.instance == nil
    end)
    if ok and fine then self:show() end
end

function BandHome:onDispatcherRegisterActions()
    Dispatcher:registerAction("bandhome_show", {
        category = "none", event = "BandHomeShow", title = _("Band Home: show the band's home screen"),
        general = true,
    })
end

--- (1.2.4) The clef's icon name, for the Home button in other plugins' top bars (Band Home's own clef once
-- KOReader has restarted with it, else its stand-in).
function BandHome:barIcon()
    return (self:homeIcon())
end

function BandHome:onBandHomeShow()
    self:show()
    return true
end

---------------------------------------------------------------------------
-- What the tiles do
---------------------------------------------------------------------------

function BandHome:bandSync()
    local bs = self.ui and self.ui.bandsync
    if type(bs) == "table" and type(bs.syncNow) == "function" then return bs end
end

function BandHome:musicFolder()
    local bs = self:bandSync()
    local root
    if bs and type(bs.root) == "function" then
        local ok, r = pcall(bs.root, bs)
        if ok then root = r end
    end
    if isDir(root) then return root end
    local home = G_reader_settings:readSetting("home_dir")
    if isDir(home) then return home end
end

local function openDocument(path)
    -- It may have gone since the screen was drawn (a sync removed it, or it was deleted).
    if not isFile(path) then
        return info(_("That music isn't on this device any more. A sync may have removed or rebuilt it."))
    end
    local ReaderUI = require("apps/reader/readerui")
    ReaderUI:showReader(path)
end

--- A music file's name for a button, without the part when it's in the name: built setlists and
-- library pieces are named "<setlist or piece> - <folder> - <part>.pdf", and the instrument
-- button already says which part. Anything else keeps its whole name (without .pdf).
local function musicName(path, folder)
    local name = shortName(path)
    local cut
    if folder then
        local mark = " - " .. tostring(folder) .. " - "
        local from = 1
        while true do
            local i = name:find(mark, from, true)
            if not i then break end
            cut, from = i, i + 1           -- the last one: a title may hold " - 04 - " itself
        end
    end
    if not cut then cut = name:find(" %- %d+ %- [^-]+$") end
    if cut and cut > 1 then return name:sub(1, cut - 1) end
    return name
end

function BandHome:guidePath()
    local folder = self:musicFolder()
    local path = folder and (folder .. "/Getting started.pdf")
    if isFile(path) then return path end
    local home = G_reader_settings:readSetting("home_dir")
    path = home and (home .. "/Getting started.pdf")
    if isFile(path) then return path end
end

---------------------------------------------------------------------------
-- Instruments (the parts this Kobo keeps for the player) and their setlists
---------------------------------------------------------------------------

--- Every directory entry's name (the folder read to the end: never stop part way through lfs.dir).
local function listDir(dir)
    local out = {}
    local ok = pcall(function()
        for name in lfs.dir(dir) do
            if name ~= "." and name ~= ".." then table.insert(out, name) end
        end
    end)
    return ok and out or {}
end

local function mtime(path)
    return lfs.attributes(path, "modification") or 0
end

--- Band Sync Tool's index of the music here (nil if it can't be read).
function BandHome:libraryIndex()
    local bs = self:bandSync()
    if not bs then return nil end
    local okc, Core = pcall(require, "bscore")
    if not (okc and type(Core) == "table" and Core.load_index and Core.index_path) then return nil end
    local ok, index = pcall(function() return Core.load_index(Core.index_path(bs:root())) end)
    if ok and type(index) == "table" then return index, Core end
end

--- The parts this Kobo keeps for the player now, A–Z by ensemble then folder:
-- { {ens, ens_name, folder, name, key = "<ens>\n<folder>"}, ... }.
function BandHome:instruments()
    local bs = self:bandSync()
    if not (bs and type(bs.chosenParts) == "function") then return {} end
    local out = {}
    local known = bs:get("ensembles", {})
    for id, e in pairs(type(known) == "table" and known or {}) do
        if type(e) == "table" and type(e.parts) == "table" then
            local ok, kept = pcall(bs.chosenParts, bs, id)
            kept = ok and kept or {}
            for _i, part in ipairs(e.parts) do
                if type(part) == "table" and part.folder and kept[part.folder] then
                    table.insert(out, { ens = id, ens_name = e.name or id, folder = part.folder,
                                        name = part.name or part.folder, key = id .. "\n" .. part.folder })
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.ens_name ~= b.ens_name then return tostring(a.ens_name):lower() < tostring(b.ens_name):lower() end
        return tostring(a.folder) < tostring(b.folder)
    end)
    return out
end

--- The setlist parts built for an instrument: { {path, time, own}, ... } newest first. The band's setlists
-- (Band Sync Tool's index: whatever folder layout it used) and the player's own (Band Offline Setlist
-- Builder's folder, own = true).
function BandHome:builtFor(inst)
    local out, seen = {}, {}
    local function add(path, own)
        if isFile(path) and not seen[path] then
            seen[path] = true
            table.insert(out, { path = path, time = mtime(path), own = own or false })
        end
    end
    local index, Core = self:libraryIndex()
    local e = index and index.ensembles and index.ensembles[inst.ens]
    for key, b in pairs(e and e.built or {}) do
        if type(key) == "string" and key:match("\n(.*)$") == inst.folder and type(b) == "table" then add(b.path) end
    end
    -- My Offline Setlists/<Ensemble>/<Title>/<Title> - <folder> - <Part>.pdf
    local root = self:musicFolder()
    if root and Core and Core.safe_name then
        local ens_dir = root .. "/My Offline Setlists/" .. Core.safe_name(e and e.name or inst.ens_name or "")
        local mark = " - " .. Core.safe_name(inst.folder) .. " - "
        for _i, title in ipairs(listDir(ens_dir)) do
            local dir = ens_dir .. "/" .. title
            if isDir(dir) then
                for _j, f in ipairs(listDir(dir)) do
                    if f:find(mark, 1, true) and f:lower():match("%.pdf$") then add(dir .. "/" .. f, true) end
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.time > b.time end)
    return out
end

--- The instrument chosen on this screen for the player (one of instruments()), or nil if they keep none.
-- Not chosen yet (or no longer kept): the one with the newest setlist, else the first.
function BandHome:instrument(list)
    list = list or self:instruments()
    if #list == 0 then return nil end
    local bs = self:bandSync()
    local player = bs and bs:getPlayer() or ""
    local chosen = self:get("instrument", {})
    local want = type(chosen) == "table" and chosen[player] or nil
    for _i, inst in ipairs(list) do if inst.key == want then return inst end end
    local best, best_t = list[1], -1
    for _i, inst in ipairs(list) do
        local b = self:builtFor(inst)[1]
        if b and b.time > best_t then best, best_t = inst, b.time end
    end
    return best
end

function BandHome:setInstrument(inst)
    local bs = self:bandSync()
    local player = bs and bs:getPlayer() or ""
    local chosen = self:get("instrument", {})
    if type(chosen) ~= "table" then chosen = {} end
    chosen[player] = inst.key
    self:set("instrument", chosen)
end

--- (1.3.3) A rename from the website, passed on by Band Sync Tool 1.6.16: the instrument chosen here
-- follows a renamed player ({kind = "player", from, to}) and a renumbered part folder
-- ({kind = "folder", ensemble, from, to}; the choice is kept as "<ensemble id>\n<folder>").
function BandHome:followRename(r)
    local chosen = self:get("instrument", {})
    if type(chosen) ~= "table" then return end
    local changed = false
    if r.kind == "player" then
        for name, v in pairs(chosen) do
            if tostring(name):lower() == tostring(r.from):lower() and name ~= r.to then
                if chosen[r.to] == nil then chosen[r.to] = v end
                chosen[name] = nil
                changed = true
            end
        end
    elseif r.kind == "folder" then
        local old = tostring(r.ensemble) .. "\n" .. tostring(r.from)
        for name, v in pairs(chosen) do
            if v == old then chosen[name] = tostring(r.ensemble) .. "\n" .. tostring(r.to); changed = true end
        end
    end
    if changed then self:set("instrument", chosen) end
end

--- Instrument: the parts kept here (tap = choose), then "Choose more parts and sync…".
function BandHome:chooseInstrumentDialog(screen)
    local bs = self:bandSync()
    local list = self:instruments()
    local current = self:instrument(list)
    local several_ens = false
    for _i, inst in ipairs(list) do if inst.ens ~= list[1].ens then several_ens = true end end
    local dialog
    local rows = {}
    for _i, inst in ipairs(list) do
        local label = several_ens and (inst.ens_name .. ": " .. inst.name) or inst.name
        local count = #self:builtFor(inst)
        local note = count == 0 and _("waiting for a sync") or count == 1 and _("1 setlist here")
            or T(_("%1 setlists here"), count)
        label = label .. "  (" .. note .. ")"
        if current and inst.key == current.key then label = "✓  " .. label end
        table.insert(rows, { { text = label, align = "left", callback = function()
            UIManager:close(dialog)
            self:setInstrument(inst)
            screen:refresh()
        end } })
    end
    if bs then
        table.insert(rows, { { text = _("Choose more parts and sync…"), callback = function()
            UIManager:close(dialog)
            self:choosePartsThenSync(screen)
        end } })
    end
    table.insert(rows, { { text = _("Close"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{
        title = #list > 0 and _("Your part on this Kobo") or _("No parts on this Kobo yet"),
        title_align = "center",
        buttons = rows,
    }
    UIManager:show(dialog)
end

--- (1.3.0) Instrument picker as a full screen with the band's top bar: clef (back to Band Home) at the left,
-- tick (use the highlighted instrument) and cross (leave it as it was) at the right. Tapping a line only
-- moves the ✓; the tick makes it the choice. Falls back to the old dialog where Menu can't take our bar.
function BandHome:chooseInstrument(screen)
    local list = self:instruments()
    if #list == 0 then return self:chooseInstrumentDialog(screen) end
    local Menu = require("ui/widget/menu")
    local Screen = Device.screen
    local current = self:instrument(list)
    local picked = current and current.key or nil
    local several_ens = false
    for _i, inst in ipairs(list) do if inst.ens ~= list[1].ens then several_ens = true end end
    local menu
    local function items()
        local t = {}
        for _i, inst in ipairs(list) do
            local label = several_ens and (inst.ens_name .. ": " .. inst.name) or inst.name
            local count = #self:builtFor(inst)
            local note = count == 0 and _("waiting for a sync") or count == 1 and _("1 setlist here")
                or T(_("%1 setlists here"), count)
            label = (inst.key == picked and "✓  " or "      ") .. label .. "  (" .. note .. ")"
            table.insert(t, { text = label, callback = function()
                picked = inst.key
                menu:switchItemTable(nil, items(), _i)
            end })
        end
        if self:bandSync() then
            table.insert(t, { text = _("Choose more parts and sync…"), callback = function()
                UIManager:close(menu)
                self:choosePartsThenSync(screen)
            end })
        end
        return t
    end
    local ok_bar, bar = pcall(function()
        return require("bhbar"):new{
            width = Screen:getWidth(), title = _("Your part"),
            on_home = function() UIManager:close(menu) end,
            home_icon = self:barIcon(),
            on_ok = function()
                for _i, inst in ipairs(list) do
                    if inst.key == picked and not (current and current.key == picked) then self:setInstrument(inst) end
                end
                UIManager:close(menu)
            end,
            on_close = function() UIManager:close(menu) end,
        }
    end)
    if not ok_bar then return self:chooseInstrumentDialog(screen) end
    local ok_menu
    ok_menu, menu = pcall(Menu.new, Menu, {
        title = _("Your part"), item_table = items(), covers_fullscreen = true, is_borderless = true,
        is_popout = false, width = Screen:getWidth(), height = Screen:getHeight(), custom_title_bar = bar,
    })
    if not ok_menu or menu.title_bar ~= bar then return self:chooseInstrumentDialog(screen) end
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
        UIManager:nextTick(function() pcall(function() screen:refresh() end) end)
        return r
    end
    UIManager:show(menu)
end

--- Band Sync Tool's Choose parts, then a sync to get them.
function BandHome:choosePartsThenSync(screen)
    local bs = self:bandSync()
    if not bs then return end
    local known = bs:get("ensembles", {})
    local list = {}
    for id, e in pairs(type(known) == "table" and known or {}) do
        if type(e) == "table" and type(e.parts) == "table" and #e.parts > 0 then
            table.insert(list, { id = id, name = e.name or id, parts = e.parts })
        end
    end
    table.sort(list, function(a, b) return tostring(a.name):lower() < tostring(b.name):lower() end)
    local function syncNow() screen:close(function() bs:syncNow() end) end
    if #list == 0 or type(bs.chooseParts) ~= "function" then
        -- never synced: the first sync asks which parts to keep
        return syncNow()
    end
    local function afterChoosing()
        local ConfirmBox = require("ui/widget/confirmbox")
        UIManager:show(ConfirmBox:new{
            text = _("Sync now to put the parts you ticked on this Kobo?"),
            ok_text = _("Sync now"),
            cancel_text = _("Later"),
            ok_callback = syncNow,
            cancel_callback = function() screen:refresh() end,
        })
    end
    if #list == 1 then
        return bs:chooseParts(list[1].id, list[1].name, list[1].parts, afterChoosing)
    end
    local dialog
    local rows = {}
    for _i, e in ipairs(list) do
        table.insert(rows, { { text = e.name, callback = function()
            UIManager:close(dialog)
            bs:chooseParts(e.id, e.name, e.parts, afterChoosing)
        end } })
    end
    table.insert(rows, { { text = _("Close"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = _("Which ensemble?"), title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

function BandHome:instrumentText(inst, several_ens)
    if inst then
        if several_ens then return T(_("Part: %1 · %2"), inst.name, inst.ens_name) end
        return T(_("Part: %1"), inst.name)
    end
    return _("Part: choose…")
end

--- (1.1.0) The list of the instrument's setlists for the screen: the band's A–Z, then the player's own, then
-- Getting started.
function BandHome:setlistList(inst, closeThen, screen)
    local rows = {}
    local function sortKey(r) return (r.text or ""):lower() end
    local band, own = {}, {}
    if inst then
        for _i, b in ipairs(self:builtFor(inst)) do
            local path = b.path
            local row = { text = musicName(path, inst.folder), callback = closeThen(function() openDocument(path) end) }
            if screen then
                row.hold = function() self:setlistMenu(screen, row, path, b.own) end
            end
            table.insert(b.own and own or band, row)
        end
    end
    table.sort(band, function(a, b) return sortKey(a) < sortKey(b) end)
    table.sort(own, function(a, b) return sortKey(a) < sortKey(b) end)
    for _i, r in ipairs(band) do table.insert(rows, r) end
    if #own > 0 then
        table.insert(rows, { text = _("My own setlists"), header = true })
        for _i, r in ipairs(own) do table.insert(rows, r) end
    end
    local guide = self:guidePath()
    if guide then
        table.insert(rows, { text = _("Help"), header = true })
        table.insert(rows, { text = _("Getting started"), callback = closeThen(function() openDocument(guide) end) })
    end
    local heading, empty
    if inst then
        heading = T(_("%1: setlists"), inst.name)
        empty = T(_("No setlists for %1 on this Kobo yet. Sync music now to get the band's setlists."), inst.name)
    else
        heading = _("Setlists")
        empty = _("Choose your part at the top, or Sync music now to get the band's music.")
    end
    -- nothing but the guide: say so above it
    if #band == 0 and #own == 0 then
        if guide then table.insert(rows, 1, { text = inst and _("No setlists here yet: Sync music now") or
            _("Choose your part at the top"), header = true }) end
    end
    return { key = inst and inst.key or "", heading = heading, empty = empty, rows = rows }
end

--- (1.5.0) The part's name from a built file's name: what follows the last " - NN - ".
local function partNameOf(file)
    local name = (tostring(file):gsub("%.[Pp][Dd][Ff]$", ""))
    local last, from = nil, 1
    while true do
        local s, e = name:find(" %- %d+ %- ", from)
        if not s then break end
        last, from = e, s + 1
    end
    if last then return name:sub(last + 1) end
    return name
end

--- (1.5.0) The other parts of a setlist that are built on this Kobo, for "Open another part…": [{path, name}]
-- (the band's from Band Sync Tool's index, in Parts sheet order; an own setlist's from its folder). Files are
-- checked only now, when the menu opens.
function BandHome:otherParts(path, own)
    local out = {}
    if own then
        local dir = path:match("^(.*)/[^/]+$")
        if dir then
            for _i, f in ipairs(listDir(dir)) do
                local p = dir .. "/" .. f
                if f:lower():match("%.pdf$") and p ~= path and isFile(p) then
                    table.insert(out, { path = p, name = partNameOf(f) })
                end
            end
            table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
        end
    else
        local bs = self:bandSync()
        if bs and type(bs.builtSetlistOf) == "function" then
            local info = bs:builtSetlistOf(path)
            for _i, p in ipairs(info and info.parts or {}) do
                if p.path and p.path ~= path and isFile(p.path) then
                    table.insert(out, { path = p.path, name = p.name or partNameOf(p.path) })
                end
            end
        end
    end
    return out
end

--- (1.5.0) A full-screen list of a setlist's other parts; a tap opens that part's file. The Home button (clef)
-- and the cross go back to Band Home.
function BandHome:openOtherPart(screen, row, others)
    local Menu = require("ui/widget/menu")
    local Screen = Device.screen
    local menu, opened
    local items = {}
    for _i, o in ipairs(others) do
        table.insert(items, { text = o.name, callback = function()
            opened = true
            UIManager:close(menu)
            screen:close(function() openDocument(o.path) end)
        end })
    end
    local title = T(_("%1: other parts"), row.text)
    local ok_bar, bar = pcall(function()
        return require("bhbar"):new{
            width = Screen:getWidth(), title = title,
            on_home = function() UIManager:close(menu) end,
            home_icon = self:barIcon(),
            on_close = function() UIManager:close(menu) end,
        }
    end)
    local opts = { title = title, item_table = items, covers_fullscreen = true, is_borderless = true,
                   is_popout = false, width = Screen:getWidth(), height = Screen:getHeight() }
    if ok_bar then opts.custom_title_bar = bar end
    menu = Menu:new(opts)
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
        if not opened then UIManager:nextTick(function() pcall(function() screen:refresh() end) end) end
        return r
    end
    UIManager:show(menu)
end

--- (1.4.0) Press and hold on a setlist: Open, or Delete (the whole setlist: every part of it on this Kobo, the band's
-- or your own; the band's comes back at the next sync if it's still on the website). The music and annotations stay.
function BandHome:setlistMenu(screen, row, path, own)
    local bs = self:bandSync()
    local names, count, delete
    if own then
        local off = self.ui and self.ui.bandofflinesetlist
        if type(off) == "table" and type(off.deleteSetlistAt) == "function" then
            delete = function() return off:deleteSetlistAt(path) end
            count = 0
            local dir = path:match("^(.*)/[^/]+$")
            for _i, f in ipairs(listDir(dir or "")) do if f:lower():match("%.pdf$") then count = count + 1 end end
        end
    elseif bs and type(bs.builtSetlistOf) == "function" and type(bs.deleteBuiltSetlist) == "function" then
        local info = bs:builtSetlistOf(path)
        if info then
            names, count = {}, #info.parts
            for _i, p in ipairs(info.parts) do names[#names + 1] = p.name end
            delete = function() return bs:deleteBuiltSetlist(path) end
        end
    end
    local dialog
    local buttons = {{{ text = _("Open"), callback = function() UIManager:close(dialog); row.callback() end }}}
    -- (1.6.0) Edit a copy: the offline builder, filled in from this setlist
    local off = self.ui and self.ui.bandofflinesetlist
    if type(off) == "table" and type(off.open) == "function" and type(off.setlistAt) == "function" then
        local what
        if own then
            local m = off:setlistAt(path)
            what = m and { ensemble = m.ensemble, title = m.title, own = true }
        elseif bs and type(bs.builtSetlistOf) == "function" then
            local b = bs:builtSetlistOf(path)
            what = b and { ensemble = b.ens, title = b.title }
        end
        if what then
            table.insert(buttons, {{ text = _("Edit a copy…"), callback = function()
                UIManager:close(dialog)
                screen:close(function() off:open(what) end)
            end }})
        end
    end
    local others = self:otherParts(path, own)
    if #others > 0 then
        table.insert(buttons, {{ text = _("Open another part…"), callback = function()
            UIManager:close(dialog)
            self:openOtherPart(screen, row, others)
        end }})
    end
    if delete then
        table.insert(buttons, {{ text = _("Delete from this Kobo…"), callback = function()
            UIManager:close(dialog)
            local ConfirmBox = require("ui/widget/confirmbox")
            local what = names and T(_("All %1 parts of it on this Kobo go: %2."), count, table.concat(names, ", "))
                or T(_("All %1 parts of it on this Kobo go."), count)
            if count == 1 then what = _("Its one part on this Kobo goes.") end
            UIManager:show(ConfirmBox:new{
                text = T(_("Delete “%1” from this Kobo?\n\n%2\n\nOnly this Kobo's copy: the band's music and your annotations aren't touched."),
                         row.text, what),
                ok_text = _("Delete"),
                ok_callback = function()
                    local ok, n = pcall(delete)
                    if not ok or not n or n == 0 then
                        UIManager:show(InfoMessage:new{ text = _("That setlist couldn't be deleted.") })
                    end
                    screen:refresh()
                end,
            })
        end }})
    end
    table.insert(buttons, {{ text = _("Close"), callback = function() UIManager:close(dialog) end }})
    dialog = ButtonDialog:new{ title = row.text, title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

--- The tiles, worked out afresh each time the screen is drawn.
function BandHome:items(screen)
    local ui = self.ui
    local bs = self:bandSync()
    local function closeThen(fn) return function() screen:close(fn) end end
    local wide, tiles = {}, {}

    -- (1.1.0) The chosen instrument's setlists (1.1.1: no Back to music strip; the file browser is on show).
    local instruments = bs and self:instruments() or {}
    local inst = bs and self:instrument(instruments) or nil
    local several_ens = false
    for _i, x in ipairs(instruments) do if x.ens ~= instruments[1].ens then several_ens = true end end
    local setlists = bs and self:setlistList(inst, closeThen, screen) or nil

    local bar = {}
    if bs then
        if type(bs.choosePlayer) == "function" then
            table.insert(bar, { text = self:whoText(), callback = function() self:chooseWho(screen) end })
        end
        table.insert(bar, { text = self:instrumentText(inst, several_ens), callback = function() self:chooseInstrument(screen) end })
    end

    local list = {}
    local function add(order, t) t.order = order; table.insert(list, t) end
    local online = ui.bandonlinesetlist
    if type(online) == "table" and type(online.open) == "function" then
        add(20, { title = _("New cloud setlist"), sub = _("Shared with the band (needs Wi-Fi)"),
                  callback = closeThen(function() online:open() end) })
    end
    local offline = ui.bandofflinesetlist
    if type(offline) == "table" and type(offline.open) == "function" then
        add(30, { title = _("New device setlist"), sub = _("Just for you (no Wi-Fi)"),
                  callback = closeThen(function() offline:open() end) })
    end
    local chat = ui.bandchat
    if type(chat) == "table" and type(chat.showGameList) == "function" then
        add(40, { title = _("Band Tools & Games"), sub = _("Metronome, speech timer and games"),
                  callback = closeThen(function() chat:showGameList() end) })
    end
    -- Tiles from other plugins (a `band_home` table), each plugin once.
    local seen = {}
    for _k, p in pairs(ui or {}) do
        if type(p) == "table" and type(p.band_home) == "table" and type(p.name) == "string" and not seen[p.name] then
            seen[p.name] = true
            local h = p.band_home
            if type(h.title) == "string" and type(h.callback) == "function" then
                add(math.min(tonumber(h.order) or 75, 79), { title = h.title, sub = h.sub,
                    callback = closeThen(function() h.callback(p, ui) end) })
            end
        end
    end
    table.sort(list, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return tostring(a.title) < tostring(b.title)
    end)
    for _i, t in ipairs(list) do table.insert(tiles, t) end
    return { wide = wide, list = setlists, tiles = tiles, bar = bar, status = self:statusItems(screen), code = self:statusShown("code") and self:koboCode() or nil }
end

--- This Kobo's short code (1.0.4, John: to tell Kobos apart, matching the website's Kobos page): the last four
--- characters of the id the website gave it when it signed in, in capitals ("Kobo 4E2B"), or nil.
--- Battery: percent (0-100) and whether it's charging, or nil on a device with no reading.
function BandHome:batteryState()
    local ok, pct, charging = pcall(function()
        local p = Device:getPowerDevice()
        local cap = p and p.getCapacity and p:getCapacity()
        if type(cap) ~= "number" then return nil end
        return math.max(0, math.min(100, math.floor(cap))), (p.isCharging and p:isCharging()) and true or false
    end)
    if ok then return pct, charging end
    return nil
end

--- The light's brightness as a percent (0 when off), or nil with no light.
function BandHome:lightPercent()
    local ok, pct = pcall(function()
        if not Device:hasFrontlight() then return nil end
        local p = Device:getPowerDevice()
        if not p:isFrontlightOn() then return 0 end
        local cur, max = p:frontlightIntensity(), p.fl_max
        if type(cur) == "number" and type(max) == "number" and max > 0 then return math.max(1, math.floor(cur * 100 / max + 0.5)) end
        return nil
    end)
    if ok then return pct end
    return nil
end

--- "2 days ago" for the last good sync (Band Sync Tool's `last_sync`, "YYYY-MM-DD HH:MM"), or "Never".
function BandHome:syncAgo()
    local bs = self:bandSync()
    local stamp = bs and type(bs.get) == "function" and bs:get("last_sync") or nil
    local y, mo, d, h, mi = tostring(stamp or ""):match("^(%d+)-(%d+)-(%d+) (%d+):(%d+)")
    if not y then return _("Never synced") end
    local t = os.time({ year = tonumber(y), month = tonumber(mo), day = tonumber(d), hour = tonumber(h), min = tonumber(mi) })
    local secs = os.time() - (t or 0)
    if secs < 120 then return _("Just now") end
    if secs < 3600 then return T(_("%1 min ago"), math.floor(secs / 60)) end
    if secs < 86400 then return T(_("%1 h ago"), math.floor(secs / 3600)) end
    local days = math.floor(secs / 86400)
    if days == 1 then return _("Yesterday") end
    return T(_("%1 days ago"), days)
end

--- "380 MB", "4.2 GB", "28 GB"
local function sizeText(bytes)
    bytes = tonumber(bytes) or 0
    local gb = bytes / (1024 * 1024 * 1024)
    if gb >= 10 then return string.format("%d GB", math.floor(gb + 0.5)) end
    if gb >= 1 then return string.format("%.1f GB", gb) end
    if bytes > 0 and bytes < 1024 * 1024 then return "<1 MB" end
    return string.format("%d MB", math.floor(bytes / (1024 * 1024) + 0.5))
end

local function clockText()
    local ok, text = pcall(function()
        local twelve = G_reader_settings and G_reader_settings:isTrue("twelve_hour_clock")
        return require("datetime").secondsToHour(os.time(), twelve)
    end)
    if ok and type(text) == "string" then return text end
    return os.date("%H:%M")
end

--- Is a sync (started from here) still running? A sync that never reported back stops counting after 15 min.
-- A sync can only be running once the Kobo is online: if Wi-Fi is off, or the Wi-Fi question was answered No, the sync
-- never began (and never reports back), so the flag is dropped instead of locking the Wi-Fi and Sync icons.
function BandHome:isSyncing()
    if syncing_since == nil then return false end
    if os.time() - syncing_since >= 900 then syncing_since = nil; return false end
    local ok, online = pcall(function() return NetworkMgr:isOnline() end)
    if ok and not online then syncing_since = nil; return false end
    return true
end

--- (1.2.0, John) The row of status icons along the bottom: each tappable one does its action.
function BandHome:statusItems(screen)
    local out = {}
    local function wait() info(_("A sync is running: wait for it to finish. To stop it, tap the screen while the moving line shows."), 4) end
    local wifi = self:wifiState()
    if wifi ~= nil then
        table.insert(out, { kind = "wifi", on = wifi, text = wifi and _("Wi-Fi on") or _("Wi-Fi off"), short = wifi and _("On") or _("Off"),
            callback = function() if self:isSyncing() then return wait() end self:toggleWifi(screen) end })
    end
    local light = self:lightPercent()
    if light ~= nil then
        table.insert(out, { kind = "light", on = light > 0, short = light > 0 and (light .. "%") or _("Off"), text = light > 0 and (light .. "%") or _("Light off"),
            callback = function() self:toggleLight(screen) end })
    end
    local pct, charging = self:batteryState()
    if pct then
        -- (1.3.5) the percentage is written inside the battery; "charging" beside it only while charging
        table.insert(out, { kind = "battery", level = pct, charging = charging, inside = pct .. "%",
            outside = charging and _("charging") or nil })
    end
    if self:bandSync() then
        local syncing = self:isSyncing()
        local ago = self:syncAgo()
        local short_ago = ago:gsub(" ago$", ""):gsub("^Yesterday$", "1 d"):gsub(" days$", " d"):gsub("^Just now$", "Now"):gsub("^Never synced$", "Never")
        table.insert(out, { kind = "sync", on = syncing, text = syncing and _("Syncing…") or ago,
            short = syncing and _("Wait") or short_ago,
            callback = function()
                if self:isSyncing() then return wait() end
                syncing_since = os.time()
                screen:refresh()
                self:syncFromHere(screen)
            end })
    end
    -- (1.3.5, John) free space where the band's music is kept; tap for the storage pop-up
    local space = self:diskSpace()
    if space then
        local low = space.free < 500 * 1024 * 1024 or space.free < space.total * 0.1
        table.insert(out, { kind = "drive",
            text = low and T(_("Low: %1"), sizeText(space.free)) or T(_("%1 free"), sizeText(space.free)),
            short = sizeText(space.free),
            callback = function() self:showStorage(screen) end })
    end
    table.insert(out, { kind = "clock", text = clockText() })
    local shown = {}
    for _i, it in ipairs(out) do
        if self:statusShown(it.kind) then table.insert(shown, it) end
    end
    return shown
end

--- (1.3.7, John: seven icons looked cluttered on some screens) Which icons the bottom row shows, chosen under the
-- three dots → Icons along the bottom. Storage and the Kobo's code start hidden; the rest start shown.
local STATUS_KINDS = {
    { kind = "wifi", name = _("Wi-Fi") }, { kind = "light", name = _("Light") }, { kind = "sync", name = _("Sync") },
    { kind = "battery", name = _("Battery") }, { kind = "drive", name = _("Storage (space free)") },
    { kind = "clock", name = _("Time") }, { kind = "code", name = _("This Kobo's code") },
}
local STATUS_DEFAULT = { wifi = true, light = true, sync = true, battery = true, drive = false, clock = true, code = false }

function BandHome:statusShown(kind)
    local set = self:get("status_icons")
    if type(set) == "table" and set[kind] ~= nil then return set[kind] == true end
    return STATUS_DEFAULT[kind] ~= false
end

function BandHome:showStatusChoices(screen)
    local dialog
    local rows = {}
    for _i, k in ipairs(STATUS_KINDS) do
        local on = self:statusShown(k.kind)
        table.insert(rows, { { text = (on and "☑  " or "☐  ") .. k.name, align = "left", callback = function()
            UIManager:close(dialog)
            local set = self:get("status_icons")
            if type(set) ~= "table" then set = {} end
            set[k.kind] = not on
            self:set("status_icons", set)
            if screen and not screen.closing then pcall(function() screen:refresh() end) end
            UIManager:scheduleIn(0.2, function() self:showStatusChoices(screen) end)
        end } })
    end
    table.insert(rows, { { text = _("◀ Back"), callback = function() UIManager:close(dialog); self:showMore(screen) end } })
    dialog = ButtonDialog:new{ title = _("Icons along the bottom"), title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

--- (1.3.5) Free and total space on the drive that holds the band's music (Band Sync Tool's music folder, so on an
-- Android device with a memory card it's the card when the music is there), or nil if it can't be told.
function BandHome:diskSpace()
    local bs = self:bandSync()
    local dir
    pcall(function() dir = bs and bs:root() end)
    if type(dir) ~= "string" or lfs.attributes(dir, "mode") ~= "directory" then
        dir = G_reader_settings and G_reader_settings:readSetting("home_dir") or nil
    end
    if type(dir) ~= "string" or lfs.attributes(dir, "mode") ~= "directory" then return nil end
    local ok, total, free = pcall(function()
        local ffi = require("ffi")
        require("ffi/posix_h")
        local st = ffi.new("struct statvfs")
        if ffi.C.statvfs(dir, st) ~= 0 then return nil end
        local unit = tonumber(st.f_frsize) > 0 and tonumber(st.f_frsize) or tonumber(st.f_bsize)
        return tonumber(st.f_blocks) * unit, tonumber(st.f_bavail) * unit
    end)
    if not ok or not total or total <= 0 then
        local ok2, du = pcall(function() return require("util").diskUsage(dir) end)
        if ok2 and type(du) == "table" and du.total and du.available then total, free = du.total, du.available
        else return nil end
    end
    return { total = total, free = free, dir = dir }
end

--- (1.3.6, John) How much of the whole library of this name's parts is here. From Band Sync Tool's index, so no
-- Wi-Fi: for each ensemble, the kept parts (Choose parts) and the folders they include, the last sync's listing of
-- those folders (every file, with its size) against the files downloaded. Built setlists are counted apart (they're
-- made from the pieces). Returns {have, whole, setlists, pieces, known}; known = false before any sync.
function BandHome:libraryTotals()
    local t = { have = 0, whole = 0, setlists = 0, pieces = 0, known = false }
    local bs = self:bandSync()
    if not bs then return t end
    pcall(function()
        local Core = require("bscore")
        local index = Core.load_index(Core.index_path(bs:root()))
        for id, e in pairs(type(index.ensembles) == "table" and index.ensembles or {}) do
            local files = type(e.files) == "table" and e.files or {}
            local lib = type(e.catalog) == "table" and type(e.catalog.library) == "table" and e.catalog.library
            if lib then
                t.known = true
                local chosen = {}
                pcall(function() chosen = bs:chosenParts(id) or {} end)
                local folders
                if type(Core.needed_folders) == "function" then
                    folders = Core.needed_folders({ parts = e.parts }, chosen)
                else
                    folders = chosen
                end
                for folder in pairs(folders) do
                    for _i, f in ipairs(type(lib[folder]) == "table" and lib[folder] or {}) do
                        local size = tonumber(f.size) or 0
                        t.whole = t.whole + size
                        if f.file and files[folder .. "/" .. f.file] then t.have = t.have + size end
                    end
                end
            end
            for _rel, f in pairs(files) do
                t.pieces = t.pieces + 1
                if not lib then t.have = t.have + (tonumber(f.size) or 0) end
            end
            for _k, built in pairs(type(e.built) == "table" and e.built or {}) do
                t.setlists = t.setlists + (built.path and lfs.attributes(built.path, "size") or 0)
            end
        end
    end)
    if t.whole < t.have then t.whole = t.have end
    return t
end

--- (1.3.5, John) The storage pop-up: the space free, how much of the whole library of the player's parts is here,
-- and the two things a player can do about it: Get the whole library (every piece of their parts, then a sync) or,
-- when they don't, Empty cache. (1.3.6: "Synced files: 903 MB of 1.8 GB", and the size of what's left to get.)
function BandHome:showStorage(screen)
    local bs = self:bandSync()
    local space = self:diskSpace()
    local t = self:libraryTotals()
    local whole = bs and bs:get("cache_parts", false) == true
    local missing = math.max(0, t.whole - t.have)
    local lines = {}
    if space then table.insert(lines, T(_("Device free: %1 of %2"), sizeText(space.free), sizeText(space.total))) end
    if t.known then
        table.insert(lines, T(_("Synced files: %1 of %2"), sizeText(t.have), sizeText(t.whole)))
    else
        table.insert(lines, T(_("Synced files: %1"), sizeText(t.have)))
    end
    if t.setlists > 0 then table.insert(lines, T(_("Setlists made from them: %1"), sizeText(t.setlists))) end
    table.insert(lines, "")
    if whole then
        table.insert(lines, missing > 0
            and T(_("Whole library: on. The other %1 comes at the next sync."), sizeText(missing))
            or _("Whole library: on. Every piece of your parts is here."))
    elseif t.known then
        table.insert(lines, T(_("Only the pieces your setlists use are kept here. The whole library of your parts is %1."),
            sizeText(t.whole)))
    else
        table.insert(lines, _("Only the pieces your setlists use are kept here."))
    end
    local dialog
    local rows = {}
    if bs then
        if not whole then
            table.insert(rows, { { text = _("Get the whole library"), callback = function()
                UIManager:close(dialog)
                local size_line = ""
                if t.known then
                    size_line = T(_("That's about %1 more to download."), sizeText(missing))
                    if space then
                        if missing > space.free - 100 * 1024 * 1024 then
                            size_line = size_line .. " " .. T(_("Only %1 is free on this device, so it won't all fit: free some space first, or keep to the setlist music."), sizeText(space.free))
                        else
                            size_line = size_line .. " " .. T(_("%1 is free."), sizeText(space.free))
                        end
                    end
                    size_line = size_line .. "\n\n"
                end
                local ConfirmBox = require("ui/widget/confirmbox")
                UIManager:show(ConfirmBox:new{
                    text = _("Download every piece of your parts, not just the ones in setlists, so you can play anything without Wi-Fi?") .. "\n\n" .. size_line
                        .. _("It can take a while: if a sync stops part way, sync again and it carries on. Keep the Kobo plugged in."),
                    ok_text = _("Get it all"),
                    ok_callback = function()
                        bs:set("cache_parts", true)
                        syncing_since = os.time()
                        if screen then screen:refresh() end
                        self:syncFromHere(screen)
                    end,
                })
            end } })
            if type(bs.emptyCache) == "function" then
                table.insert(rows, { { text = _("Empty cache"), callback = function()
                    UIManager:close(dialog)
                    bs:emptyCache()
                    if screen then UIManager:scheduleIn(1, function() pcall(function() screen:refresh() end) end) end
                end } })
            end
        else
            table.insert(rows, { { text = _("Setlist music only"), callback = function()
                UIManager:close(dialog)
                bs:set("cache_parts", false)
                info(_("From the next sync only the pieces your setlists use are downloaded. To free the space now, tap the storage icon again and choose Empty cache."), 6)
                if screen then screen:refresh() end
            end } })
        end
    end
    table.insert(rows, { { text = _("Close"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = table.concat(lines, "\n"), title_align = "left", buttons = rows }
    UIManager:show(dialog)
end

function BandHome:koboCode()
    local bs = self:bandSync()
    if not bs or type(bs.get) ~= "function" then return nil end
    local ok, id = pcall(bs.get, bs, "kobo_id")
    if not ok or type(id) ~= "string" or #id < 4 then return nil end
    return T(_("Kobo %1"), id:sub(-4):upper())
end

---------------------------------------------------------------------------
-- Syncing from this screen (0.2.0, John: the Wi-Fi question and the sync's own screens should
-- appear in front of Band Home, and the player should end up back here, not in the file browser)
---------------------------------------------------------------------------

local BACK_FOR = 15 * 60          -- a sync started here brings the screen back if it ends within this

--- The screen stays open while syncing: KOReader keeps messages and questions (Wi-Fi, "Connecting…",
-- the sync summary) above it, and the sync's own screens open on top of it. Over a piece of music,
-- the piece is closed first (a sync may rebuild it; Band Sync Tool would close it anyway), then the
-- screen opens again over the file browser and the sync starts from there. When the sync ends, the
-- screen shows what it brought (Band Sync Tool 1.6.8's BandSyncFinished), or comes back if it was
-- closed meanwhile.
function BandHome:syncFromHere(screen)
    local bs = self:bandSync()
    if not bs then return end
    want_back = os.time()
    if not self.ui.document then
        return bs:syncNow()
    end
    screen:close(function()
        local reader = self.ui
        pcall(function() reader:onHome() end)
        UIManager:scheduleIn(0.3, function()
            local ok, FileManager = pcall(require, "apps/filemanager/filemanager")
            local fm = ok and FileManager.instance
            local home = fm and fm.bandhome
            local fbs = fm and fm.bandsync
            if home and fbs then
                home:show()
                want_back = os.time()
                fbs:syncNow()
            else
                bs:syncNow()
            end
        end)
    end)
end

--- Nothing but the file browser under any messages: no other screen (a parts question, a builder)
-- that Band Home would cover.
local function onlyFileBrowserShowing()
    local ok, yes = pcall(function()
        local FileManager = require("apps/filemanager/filemanager")
        local stack = UIManager._window_stack or {}
        for i = #stack, 1, -1 do
            local w = stack[i].widget
            if not (w.modal or w.toast) then
                return w == FileManager.instance
            end
        end
        return false
    end)
    return ok and yes
end

function BandHome:onBandSyncFinished()
    syncing_since = nil
    if open_screen and not open_screen.closing then
        -- still open (synced from the file browser): show what the sync brought
        want_back = nil
        UIManager:scheduleIn(0.3, function()
            if open_screen and not open_screen.closing then pcall(open_screen.refresh, open_screen) end
        end)
        return
    end
    if not (want_back and os.time() - want_back < BACK_FOR) then return end
    UIManager:scheduleIn(0.5, function()
        if open_screen and not open_screen.closing then return end
        -- opened under the summary (KOReader keeps messages on top); not over another screen
        if onlyFileBrowserShowing() then
            want_back = nil
            self:show()
        end
    end)
end

---------------------------------------------------------------------------
-- The screen
---------------------------------------------------------------------------

function BandHome:title()
    local bs = self:bandSync()
    local band = bs and type(bs.get) == "function" and bs:get("band_name") or nil
    return (type(band) == "string" and band ~= "") and band or NAME
end

function BandHome:whoText()
    local bs = self:bandSync()
    if not (bs and type(bs.choosePlayer) == "function") then return nil end
    local p = type(bs.getPlayer) == "function" and bs:getPlayer() or nil
    return p and T(_("Who are you: %1"), p) or _("Who are you?")
end

--- Who are you (Band Sync Tool's list); not signed in yet → the first sync, which asks.
function BandHome:chooseWho(screen)
    local bs = self:bandSync()
    if not bs then return end
    local names = type(bs.get) == "function" and bs:get("names", {}) or {}
    if type(names) ~= "table" or #names == 0 then
        return screen:close(function() bs:syncNow() end)
    end
    bs:choosePlayer(function() screen:refresh() end)
end

--- Wi-Fi on (true) / off (false), or nil where KOReader can't switch it (Android: the system does).
function BandHome:wifiState()
    local ok, on = pcall(function()
        if not (Device:hasWifiToggle() and NetworkMgr and type(NetworkMgr.isWifiOn) == "function") then return nil end
        return NetworkMgr:isWifiOn() and true or false
    end)
    if ok then return on end
    return nil
end

function BandHome:toggleWifi(screen)
    local function done() if screen and not screen.closing then screen:refresh() end end
    local ok, err = pcall(function()
        if NetworkMgr:isWifiOn() then
            NetworkMgr:toggleWifiOff(done, true)
        else
            -- interactive: KOReader asks which network when it needs to (its messages show on top)
            NetworkMgr:toggleWifiOn(done, false, true)
        end
    end)
    if not ok then logger.warn("Band Home: Wi-Fi switch failed:", err) end
    done()
end

-- Wi-Fi changing by itself (or finishing connecting) updates the switch.
function BandHome:onNetworkConnected() if open_screen and not open_screen.closing then open_screen:refresh() end end
function BandHome:onNetworkDisconnected() if open_screen and not open_screen.closing then open_screen:refresh() end end

-- (1.6.1) Waking from sleep or standby: the screen shows what it showed when the Kobo went to sleep (battery, time,
-- Wi-Fi, light), so draw it again. A moment later, so the Kobo has settled and the readings are fresh.
function BandHome:wakeRefresh()
    if self._wake_job then UIManager:unschedule(self._wake_job) end
    self._wake_job = function()
        self._wake_job = nil
        if open_screen and not open_screen.closing then open_screen:refresh() end
    end
    UIManager:scheduleIn(1.5, self._wake_job)
end
function BandHome:onResume() self:wakeRefresh() end
function BandHome:onLeaveStandby() self:wakeRefresh() end

--- The light on / off, or nil on a device without one.
function BandHome:lightState()
    local ok, on = pcall(function()
        if not Device:hasFrontlight() then return nil end
        return Device:getPowerDevice():isFrontlightOn() and true or false
    end)
    if ok then return on end
    return nil
end

function BandHome:toggleLight(screen)
    local ok, err = pcall(function()
        local powerd = Device:getPowerDevice()
        powerd:toggleFrontlight(function() if screen and not screen.closing then screen:refresh() end end)
    end)
    if not ok then logger.warn("Band Home: light switch failed:", err) end
    if screen and not screen.closing then screen:refresh() end
end

function BandHome:show()
    if open_screen and not open_screen.closing then return end
    local ok, HomeScreen = pcall(require, "bhscreen")
    if not ok then
        logger.warn("Band Home: couldn't load its screen:", HomeScreen)
        return info(_("Band Home couldn't start (details in crash.log)."))
    end
    local screen
    local bs = self.ui and self.ui.bandsync
    screen = HomeScreen:new{
        ui = self.ui,
        title = self:title(),
        -- (1.0.3) the website's site logo beside the band's name, when the last sync brought one
        -- (1.2.5) not when the band's picture is already the Home button: it would show twice
        logo = bs and type(bs.siteLogoFile) == "function" and bs:siteLogoFile() or nil,
        get_items = function(scr) return self:items(scr) end,
        on_more = function() self:showMore(screen) end,
        on_close = function() if open_screen == screen then open_screen = nil end end,
    }
    open_screen = screen
    UIManager:show(screen)
end

function BandHome:aboutText()
    return T(_("%1 %2\n\nThe band's home screen: big buttons for the things you do most. It opens when KOReader starts (not when it opens straight into your music) unless Start on this screen is off (under the three dots), and any time from the band logo at the top of the menu (tap the top of the screen).%3\n\n%4"),
        NAME, self.version or "", self:koboCode() and ("\n\n" .. T(_("This Kobo's code on the band website: %1"), self:koboCode())) or "", CREDIT)
end

-- (1.2.0, John) The ⋯ menu is the one place for settings: each installed band plugin's own Tools menu is shown
-- here (found through self.ui, so a new plugin appears without Band Home knowing it). Band Updater's few things
-- are listed by hand; the two setlist builders, Raw PDF Merger and the games have nothing to set.
local NOT_SETTINGS = { bandhome = true, bandupdater = true, bandrawmerger = true,
                       bandonlinesetlist = true, bandofflinesetlist = true }

function BandHome:pluginMenus()
    local out, seen = {}, {}
    for _k, p in pairs(self.ui or {}) do
        if type(p) == "table" and type(_k) == "string" and _k:match("^band") and not NOT_SETTINGS[_k]
                and not seen[_k] and type(p.addToMainMenu) == "function" and type(p.band_game) ~= "table" then
            seen[_k] = true
            local tmp = {}
            local ok_m, err_m = pcall(p.addToMainMenu, p, tmp)
            if not ok_m then logger.warn("Band Home: no menu from", _k, err_m) end
            if ok_m then
                for _key, item in pairs(tmp) do
                    if type(item) == "table" and type(item.sub_item_table_func) == "function" and type(item.sub_item_table) ~= "table" then
                        local okf, tbl = pcall(item.sub_item_table_func)
                        if okf and type(tbl) == "table" then item.sub_item_table = tbl end
                    end
                    if type(item) == "table" and type(item.sub_item_table) == "table" then
                        local text = item.text
                        if type(item.text_func) == "function" then local ok, t = pcall(item.text_func); if ok and t then text = t end end
                        table.insert(out, { text = text or _k, items = item.sub_item_table })
                    end
                end
            end
        end
    end
    table.sort(out, function(a, b) return tostring(a.text) < tostring(b.text) end)
    return out
end

--- A plugin's menu table shown as a list of buttons (sub menus open the next list, ◀ Back returns). Items that
-- keep KOReader's menu open (settings) come back with their new state; the rest just run.
function BandHome:showMenuList(screen, title, items, back)
    local dialog
    local rows = {}
    local function again() self:showMenuList(screen, title, items, back) end
    local function label(it)
        local text = it.text
        if type(it.text_func) == "function" then local ok, t = pcall(it.text_func); if ok and t then text = t end end
        text = tostring(text or "")
        if type(it.checked_func) == "function" then
            local ok, c = pcall(it.checked_func)
            if ok then text = text .. (c and _(": On") or _(": Off")) end
        end
        return text
    end
    local fake = { updateItems = function() end }
    for _i, it in ipairs(items) do
        local enabled = true
        if type(it.enabled_func) == "function" then local ok, e = pcall(it.enabled_func); if ok and not e then enabled = false end end
        if it.enabled == false then enabled = false end
        if type(it.sub_item_table) == "table" then
            table.insert(rows, { { text = label(it) .. "  ›", enabled = enabled, callback = function()
                UIManager:close(dialog)
                self:showMenuList(screen, label(it), it.sub_item_table, again)
            end } })
        elseif type(it.callback) == "function" then
            table.insert(rows, { { text = label(it), enabled = enabled, callback = function()
                UIManager:close(dialog)
                local ok, err = xpcall(it.callback, debug.traceback, fake)
                if not ok then logger.warn("Band Home: a settings item failed:", err) end
                if it.keep_menu_open then UIManager:scheduleIn(0.4, again) end
            end } })
        end
    end
    table.insert(rows, { { text = _("◀ Back"), callback = function() UIManager:close(dialog); if back then back() else self:showMore(screen) end end } })
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

function BandHome:showMore(screen)
    local dialog
    local rows = {}
    local function row(text, fn)
        table.insert(rows, { { text = text, callback = function() UIManager:close(dialog); fn() end } })
    end
    row(self:showsAtStart() and _("Start on this screen: On") or _("Start on this screen: Off"), function()
        self:set("show_at_start", not self:showsAtStart())
        UIManager:scheduleIn(0.2, function() if screen and not screen.closing then self:showMore(screen) end end)
    end)
    local bs = self:bandSync()
    if type(bs) == "table" and type(bs.pinchZoomOn) == "function" and type(bs.setPinchZoom) == "function" then
        row(bs:pinchZoomOn() and _("Pinch and spread to zoom: On") or _("Pinch and spread to zoom: Off"), function()
            bs:setPinchZoom(not bs:pinchZoomOn())
            if bs:pinchZoomOn() and bs.PINCH_ZOOM_HELP then info(bs.PINCH_ZOOM_HELP) return end
            UIManager:scheduleIn(0.2, function() if screen and not screen.closing then self:showMore(screen) end end)
        end)
    end
    if type(bs) == "table" and type(bs.holdZoomOn) == "function" and type(bs.setHoldZoom) == "function" then
        row(bs:holdZoomOn() and _("Long press a page button to zoom: On") or _("Long press a page button to zoom: Off"), function()
            bs:setHoldZoom(not bs:holdZoomOn())
            if bs:holdZoomOn() and bs.HOLD_ZOOM_HELP then info(bs.HOLD_ZOOM_HELP) return end
            UIManager:scheduleIn(0.2, function() if screen and not screen.closing then self:showMore(screen) end end)
        end)
    end
    row(_("Icons along the bottom  ›"), function() self:showStatusChoices(screen) end)
    if self:bandSync() then
        row(_("Storage and the whole library…"), function() self:showStorage(screen) end)
    end
    for _i, m in ipairs(self:pluginMenus()) do
        row(tostring(m.text) .. "  ›", function()
            self:showMenuList(screen, tostring(m.text), m.items, function() self:showMore(screen) end)
        end)
    end
    -- Band Updater's things, by hand
    local up = self.ui.bandupdater
    if type(up) == "table" then
        if type(up.checkNow) == "function" then
            row(_("Check for band plugin updates now"), function() screen:close(function() up:checkNow() end) end)
        end
        if type(up.showManage) == "function" then
            row(_("Add or remove band plugins"), function() screen:close(function() up:showManage() end) end)
        end
        if type(up.restoreBandSettings) == "function" then
            row(_("Restore band taps, gestures, sleep and view settings…"),
                function() screen:close(function() up:restoreBandSettings() end) end)
        end
    end
    row(_("About Band Home"), function() info(self:aboutText()) end)
    table.insert(rows, { { text = _("Close"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = NAME .. _(" settings"), title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

--- Is the clef button in this screen's menu bar (or can it be put there)?
function BandHome:clefInBar()
    if self.ui and self.ui.document ~= nil then
        return placeMenuTab("ui/elements/reader_menu_order", "filemanager")
    end
    return placeMenuTab("ui/elements/filemanager_menu_order", "main")
end

function BandHome:addToMainMenu(menu_items)
    local placed = self:clefInBar()
    if placed then
        menu_items[MENU_TAB] = {
            icon = (self:homeIcon()),
            remember = false,
            callback = function()
                local menu = self.ui and self.ui.menu
                pcall(function()
                    if menu.onTapCloseMenu then menu:onTapCloseMenu()
                    elseif menu.onCloseFileManagerMenu then menu:onCloseFileManagerMenu() end
                end)
                UIManager:nextTick(function() self:show() end)
            end,
        }
    end
    -- (0.2.1, John) The clef button replaces the Tools line, and the On / Off switch is on the screen.
    -- The Tools line stays only where the clef couldn't be put in the bar, so Band Home can always be
    -- opened (with the switch off, nothing else would open it).
    if placed then return end
    menu_items[MENU_KEY] = {
        text = NAME,
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Open Band Home"), callback = function() self:show() end },
            {
                text = _("Show Band Home when KOReader starts"),
                checked_func = function() return self:showsAtStart() end,
                keep_menu_open = true,
                callback = function() self:set("show_at_start", not self:showsAtStart()) end,
            },
            { text = _("About"), keep_menu_open = true, callback = function() info(self:aboutText()) end },
        },
    }
end

return BandHome
