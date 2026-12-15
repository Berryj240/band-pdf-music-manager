--[[--
Band Raw PDF Merger: put PDFs from a folder on the reader into a setlist and merge
them into one PDF, with no Wi-Fi and without any other plugin.

Settings → Source folder is where the PDFs are (subfolders are offered as filters,
e.g. Marches, Christmas); Settings → Output folder is where merged setlists go
("Merged Setlists" inside the source folder by default; it's never listed as music).
Each piece is a whole PDF; its pages are copied byte for byte, so nothing is redrawn.
The merged PDF has a bookmark per piece and, if wanted, a title page and an index page.
Setlists are remembered so they can be loaded, changed and made again.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")
local Screen = Device.screen
local lfs = require("libs/libkoreader-lfs")

local Core = require("brmcore")
local Folder = require("brmfolder")
local Make = require("brmmake")

local MENU_KEY = "band_raw_pdf_merger"
local NAME = _("Band Raw PDF Merger")

local Merger = WidgetContainer:extend{
    name = "bandrawmerger",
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

function Merger:init()
    placeInToolsMenu()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandrawmerger.lua")
    self.ui.menu:registerToMainMenu(self)
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

function Merger:get(key, default)
    local v = self.settings:readSetting(key)
    if v == nil then return default end
    return v
end

function Merger:set(key, value)
    self.settings:saveSetting(key, value)
    self.settings:flush()
end

function Merger:saveDraft()
    self:set("setlist", self.setlist)
    self:set("title", self.title)
    self:set("include_index", self.include_index)
    self:set("include_title", self.include_title)
end

--- The source folder, or nil when it hasn't been chosen yet.
function Merger:sourceFolder()
    local v = self:get("source_folder")
    if type(v) == "string" and v ~= "" then return Core.strip(v) end
end

--- The output folder and whether it was chosen (false = the usual one).
function Merger:outputFolder()
    local v = self:get("output_folder")
    if type(v) == "string" and v ~= "" then return Core.strip(v), true end
    local src = self:sourceFolder()
    if src then return Core.default_output(src), false end
    return nil, false
end

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

--- A full-screen list. on_closed runs when it is closed (X / back), not on every tap.
local function fullscreenMenu(title, items, on_closed)
    local menu = Menu:new{
        title = title,
        item_table = items,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
    }
    -- A flashing refresh when it opens, so no music is left showing on e-ink.
    local orig_show = menu.onShow
    menu.onShow = function(this, ...)
        local r
        if orig_show then r = orig_show(this, ...) end
        UIManager:setDirty(this, "full")
        return r
    end
    if on_closed then
        local orig = menu.onCloseWidget
        menu.onCloseWidget = function(this, ...)
            local r
            if orig then r = orig(this, ...) end
            local ok, err = pcall(on_closed)
            if not ok then logger.warn("BandRawMerger: close handler failed:", err) end
            return r
        end
    end
    return menu
end

--- Run fn inside Trapper (for progress messages), showing any unexpected error.
local function trapped(fn)
    Trapper:wrap(function()
        local ok, err = xpcall(fn, debug.traceback)
        if not ok then
            logger.warn("BandRawMerger: unexpected error:", err)
            Trapper:clear()
            info(T(_("Unexpected error:\n%1\n\n(Details are in crash.log)"),
                tostring(err):match("^[^\n]*") or "?"))
        end
    end)
end

local pieceCount = Core.piece_count

local function today_prefix() return os.date("%Y%m%d - ") end

local function is_prefix_only(title)
    local t = Core.trim(title)
    return t == "" or t:match("^%d+%s*%-?$") ~= nil
end

local function refreshFileManager()
    pcall(function()
        local fm = require("apps/filemanager/filemanager").instance
        if fm and fm.file_chooser then fm.file_chooser:refreshPath() end
    end)
end

---------------------------------------------------------------------------
-- The source folder
---------------------------------------------------------------------------

--- PDFs under folder and its subfolders (up to 8 deep), leaving out skip (the output
-- folder), hidden folders and KOReader's .sdr folders.
local function findPdfs(folder, skip)
    local out = {}
    local function walk(dir, depth)
        if depth > 8 or (skip and Core.inside(dir, skip)) then return end
        local ok, iter, obj = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, obj do
            if name ~= "." and name ~= ".." and name:sub(1, 1) ~= "." then
                local path = dir .. "/" .. name
                local attr = lfs.attributes(path)
                if attr and attr.mode == "directory" then
                    if not name:match("%.sdr$") then walk(path, depth + 1) end
                elseif attr and attr.mode == "file" and name:match("%.[Pp][Dd][Ff]$") then
                    table.insert(out, { name = name, path = path, size = attr.size, mtime = attr.modification })
                end
            end
        end
    end
    walk(folder, 0)
    return out
end

--- Look through the source folder again (quick: only names are read, not the PDFs).
function Merger:loadLibrary()
    local src = self:sourceFolder()
    local files = findPdfs(src, (self:outputFolder()))
    self.library, self.folders = Core.build_library(files, src)
    self.bykey = Core.index_by_key(self.library)
    self.is_duplicate = Core.duplicate_titles(self.library)
    if self.filter_folder then
        local still = false
        for _i, f in ipairs(self.folders) do
            if f.path == self.filter_folder then still = true end
        end
        if not still then self.filter_folder = nil end
    end
end

---------------------------------------------------------------------------
-- Opening
---------------------------------------------------------------------------

--- Is Band Sync Tool installed here (band music from the website)? Only then does the
-- note about Band Offline Setlist Builder make sense; public users never see it.
function Merger:hasBandSync()
    return self.ui ~= nil and self.ui.bandsync ~= nil
end

local SYNC_NOTE = _("Using band music from Band Sync Tool?\n\nBand Offline Setlist Builder works better for that music: it builds from the pieces Band Sync Tool downloads, and the annotations you draw sync with your band.\n\nThis merger is best for PDFs you've sourced yourself. Annotations on its setlists stay on this device.")

--- Shown once, the first time Make a setlist opens on a device with Band Sync Tool.
function Merger:maybeShowSyncNote()
    if not self:hasBandSync() or self:get("sync_note_shown", false) then return end
    self:set("sync_note_shown", true)
    UIManager:show(InfoMessage:new{ text = SYNC_NOTE })
end

function Merger:openMerger()
    if self.main_menu then return end
    local src = self:sourceFolder()
    if not src then
        return UIManager:show(ConfirmBox:new{
            text = _("First, choose the folder that holds your PDFs (the source folder).\n\nSubfolders inside it become filters when you add pieces, e.g. Marches, Hymns, Christmas."),
            ok_text = _("Choose folder"),
            ok_callback = function()
                self:chooseSource(function() self:openMerger() end)
            end,
        })
    end
    if lfs.attributes(src, "mode") ~= "directory" then
        return info(T(_("Can't find the source folder:\n%1\n\nChoose it again in Settings → Source folder."), src))
    end
    self.setlist = Core.copy_list(self:get("setlist", {}))
    local saved_title = self:get("title")
    self.title = (saved_title == nil or is_prefix_only(saved_title)) and today_prefix() or saved_title
    self.include_index = self:get("include_index", true)
    self.include_title = self:get("include_title", false)
    self.query = ""
    self.filter_folder = self:get("filter_folder")
    self:loadLibrary()
    if #self.library == 0 then
        return info(T(_("There are no PDFs in\n%1\n\nCopy your PDFs into it (subfolders are fine), or choose another folder in Settings → Source folder."), src))
    end
    self:showMain()
    self:maybeShowSyncNote()
end

---------------------------------------------------------------------------
-- Main screen
---------------------------------------------------------------------------

function Merger:showMain()
    self.main_menu = fullscreenMenu(NAME, self:mainItems(), function()
        self.main_menu = nil
        self:saveDraft()
    end)
    UIManager:show(self.main_menu)
end

function Merger:refreshMain(select)
    if not self.main_menu then return end
    self.main_menu:switchItemTable(nil, self:mainItems(), select or -1)
end

function Merger:missingCount()
    return Core.count_missing(self.setlist, self.bykey or {})
end

local function yesNo(v) return v and _("Yes") or _("No") end

function Merger:mainItems()
    local n = #self.setlist
    local missing = self:missingCount()
    return {
        {
            text = T(_("Title: %1"), self.title),
            callback = function() self:editTitle() end,
        },
        {
            text = T(_("Title page: %1"), yesNo(self.include_title)),
            callback = function()
                self.include_title = not self.include_title
                self:saveDraft()
                self:refreshMain(2)
            end,
        },
        {
            text = T(_("Index page: %1"), yesNo(self.include_index)),
            callback = function()
                self.include_index = not self.include_index
                self:saveDraft()
                self:refreshMain(3)
            end,
        },
        {
            text = _("Add pieces"),
            mandatory = T(_("%1 PDFs"), #self.library),
            callback = function() self:showLibrary() end,
        },
        {
            text = _("Setlist: reorder or remove"),
            mandatory = missing > 0 and T(_("%1 (%2 not found)"), pieceCount(n), missing) or pieceCount(n),
            callback = function() self:showSetlist() end,
        },
        {
            text = _("Clear setlist"),
            callback = function() self:confirmClear() end,
        },
        {
            text = _("Save setlist (without making the PDF)"),
            callback = function() self:saveSetlist() end,
        },
        {
            text = _("Load a saved setlist"),
            mandatory = #self:get("saved", {}) > 0 and tostring(#self:get("saved", {})) or nil,
            callback = function() self:loadSetlist() end,
        },
        {
            text = _("MAKE PDF"),
            bold = true,
            callback = function() self:confirmMake() end,
        },
        {
            text = _("Merged setlists"),
            callback = function() self:showMade() end,
        },
    }
end

function Merger:editTitle(after)
    local dialog
    dialog = InputDialog:new{
        title = _("Setlist title"),
        description = _("Also the name of the PDF. Starting with the date keeps them in order, e.g. 20261028 - Summer Fete"),
        input = self.title,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    self.title = Core.trim(dialog:getInputText())
                    if self.title == "" then self.title = today_prefix() end
                    UIManager:close(dialog)
                    self:saveDraft()
                    self:refreshMain(1)
                    if after then after() end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

--- The title is usable; otherwise says why and opens the title box (then runs after).
function Merger:checkTitle(after)
    if is_prefix_only(self.title) then
        info(_("Please give the setlist a name first, e.g. 20261028 - Summer Fete"), 3)
        self:editTitle(after)
        return false
    end
    return true
end

function Merger:confirmClear()
    if #self.setlist == 0 then return info(_("The setlist is already empty."), 2) end
    UIManager:show(ConfirmBox:new{
        text = T(_("Remove all of the setlist (%1)?\n\nSaved setlists aren't affected."), pieceCount(#self.setlist)),
        ok_text = _("Clear"),
        ok_callback = function()
            self.setlist = {}
            self:saveDraft()
            self:refreshMain(6)
        end,
    })
end

---------------------------------------------------------------------------
-- Adding pieces
---------------------------------------------------------------------------

local HEADER_ROWS = 3

function Merger:filtered()
    return Core.filter(self.library, self.query, self.filter_folder)
end

function Merger:folderLabel(path)
    return (path:gsub("/", " / "))
end

function Merger:libraryItems()
    local list = self:filtered()
    self.lib_list = list
    local items = {
        {
            text = self.query == "" and _("Search…") or T(_("Search: %1"), self.query),
            mandatory = self.query ~= "" and _("tap to change") or nil,
            callback = function() self:editSearch() end,
        },
        {
            text = self.filter_folder and T(_("Show: %1"), self:folderLabel(self.filter_folder)) or _("Show: all PDFs"),
            mandatory = #self.folders > 0 and _("tap to change") or nil,
            callback = function() self:chooseFilter() end,
        },
        {
            text = _("Jump to letter…"),
            mandatory = T(_("%1 shown"), #list),
            callback = function() self:jumpToLetter() end,
        },
    }
    for i, e in ipairs(list) do
        local pos = Core.positions_of(self.setlist, e.key)
        local text = e.display
        -- Same name in two folders: say which one this is.
        if e.folder ~= "" and self.is_duplicate(e) then
            text = text .. "  (" .. self:folderLabel(e.folder) .. ")"
        end
        table.insert(items, {
            text = text,
            mandatory = #pos > 0 and ("#" .. table.concat(pos, ", #")) or nil,
            callback = function() self:tapPiece(e, i + HEADER_ROWS) end,
        })
    end
    if #list == 0 then
        table.insert(items, { text = _("(No PDFs match)"), dim = true, callback = function() end })
    end
    return items
end

function Merger:libraryTitle()
    return T(_("Add pieces (setlist: %1)"), #self.setlist)
end

function Merger:refreshLibrary(select)
    if not self.lib_menu then return end
    self.lib_menu:switchItemTable(self:libraryTitle(), self:libraryItems(), select or 1)
end

function Merger:showLibrary()
    self.lib_menu = fullscreenMenu(self:libraryTitle(), self:libraryItems(), function()
        self.lib_menu = nil
        self:refreshMain(4)
    end)
    pcall(function() self.lib_menu.title_bar:setRightIcon("check") end)
    UIManager:show(self.lib_menu)
end

function Merger:addPiece(e, row)
    table.insert(self.setlist, { key = e.key, title = e.title })
    self:saveDraft()
    self:refreshLibrary(row)
end

function Merger:tapPiece(e, row)
    local pos = Core.positions_of(self.setlist, e.key)
    if #pos == 0 then return self:addPiece(e, row) end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("'%1' is already in the setlist (#%2)."), e.display, table.concat(pos, ", #")),
        buttons = {
            {{ text = _("Add it again"), callback = function()
                UIManager:close(dialog); self:addPiece(e, row) end }},
            {{ text = _("Remove it"), callback = function()
                UIManager:close(dialog)
                Core.remove(self.setlist, pos[#pos])
                self:saveDraft()
                self:refreshLibrary(row)
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

function Merger:editSearch()
    local dialog
    dialog = InputDialog:new{
        title = _("Search pieces"),
        input = self.query,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Clear"), callback = function()
                UIManager:close(dialog); self.query = ""; self:refreshLibrary(1) end },
            {
                text = _("Search"),
                is_enter_default = true,
                callback = function()
                    self.query = Core.trim(dialog:getInputText())
                    UIManager:close(dialog)
                    self:refreshLibrary(1)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Merger:jumpToLetter()
    local list = self.lib_list or {}
    local letters = Core.letters_present(list)
    if #letters == 0 then return end
    local buttons, row = {}, {}
    local dialog
    for _i, letter in ipairs(letters) do
        table.insert(row, {
            text = letter,
            callback = function()
                UIManager:close(dialog)
                local idx = Core.first_index_for_letter(list, letter)
                if idx then self:refreshLibrary(idx + HEADER_ROWS) end
            end,
        })
        if #row == 6 then table.insert(buttons, row); row = {} end
    end
    if #row > 0 then table.insert(buttons, row) end
    dialog = ButtonDialog:new{ title = _("Jump to letter"), buttons = buttons }
    UIManager:show(dialog)
end

--- Filters = the source folder's subfolders (a folder includes the folders inside it).
function Merger:chooseFilter()
    if #self.folders == 0 then
        return info(_("There are no subfolders in the source folder.\n\nPut PDFs into subfolders (e.g. Marches, Christmas) to filter by them here."))
    end
    local menu
    local function pick(path)
        self.filter_folder = path
        self:set("filter_folder", path)
        UIManager:close(menu)
        self:refreshLibrary(1)
    end
    local items = {{
        text = (self.filter_folder == nil and "[x] " or "[ ] ") .. _("All PDFs"),
        mandatory = tostring(#self.library),
        callback = function() pick(nil) end,
    }}
    for _i, f in ipairs(self.folders) do
        local depth = select(2, f.path:gsub("/", ""))
        table.insert(items, {
            text = (self.filter_folder == f.path and "[x] " or "[ ] ") .. string.rep("    ", depth) ..
                (f.path:match("([^/]+)$") or f.path),
            mandatory = tostring(f.count),
            callback = function() pick(f.path) end,
        })
    end
    menu = fullscreenMenu(_("Show PDFs from"), items)
    UIManager:show(menu)
end

---------------------------------------------------------------------------
-- Editing the setlist
---------------------------------------------------------------------------

function Merger:entryText(i, s)
    local e = self.bykey[s.key]
    if e then return i .. ". " .. e.display end
    return i .. ". " .. (s.title or "?") .. " " .. _("(not found)")
end

function Merger:setlistItems()
    local items = {}
    for i, s in ipairs(self.setlist) do
        local e = self.bykey[s.key]
        table.insert(items, {
            text = self:entryText(i, s),
            mandatory = not e and _("missing") or (e.folder ~= "" and self:folderLabel(e.folder) or nil),
            callback = function() self:pieceActions(i) end,
        })
    end
    if #items == 0 then
        table.insert(items, { text = _("(Empty: use Add pieces or Load a saved setlist)"), dim = true, callback = function() end })
    end
    return items
end

function Merger:showSetlist()
    self.set_menu = fullscreenMenu(_("Setlist (tap a piece to move or remove it)"), self:setlistItems(), function()
        self.set_menu = nil
        self:refreshMain(5)
    end)
    pcall(function() self.set_menu.title_bar:setRightIcon("check") end)
    UIManager:show(self.set_menu)
end

function Merger:afterSetlistChange(select)
    self:saveDraft()
    if self.set_menu then self.set_menu:switchItemTable(nil, self:setlistItems(), select) end
end

function Merger:pieceActions(i)
    local s = self.setlist[i]
    if not s then return end
    local n = #self.setlist
    local dialog
    local function act(fn)
        return function()
            UIManager:close(dialog)
            self:afterSetlistChange(fn())
        end
    end
    dialog = ButtonDialog:new{
        title = self:entryText(i, s),
        buttons = {
            {
                { text = _("Move up"), enabled = i > 1, callback = act(function() return Core.move(self.setlist, i, i - 1) end) },
                { text = _("Move down"), enabled = i < n, callback = act(function() return Core.move(self.setlist, i, i + 1) end) },
            },
            {
                { text = _("Move to top"), enabled = i > 1, callback = act(function() return Core.move(self.setlist, i, 1) end) },
                { text = _("Move to number…"), enabled = n > 1, callback = function()
                    UIManager:close(dialog); self:moveToNumber(i) end },
            },
            {
                { text = _("Remove"), callback = act(function()
                    Core.remove(self.setlist, i); return math.min(i, #self.setlist) end) },
                { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
            },
        },
    }
    UIManager:show(dialog)
end

function Merger:moveToNumber(i)
    local dialog
    dialog = InputDialog:new{
        title = T(_("Move '%1' to number (1 to %2)"), self.setlist[i].title or "?", #self.setlist),
        input = "",
        input_type = "number",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            {
                text = _("Move"),
                is_enter_default = true,
                callback = function()
                    local to = tonumber(dialog:getInputText())
                    UIManager:close(dialog)
                    if to then self:afterSetlistChange(Core.move(self.setlist, i, to)) end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

---------------------------------------------------------------------------
-- Saved setlists
---------------------------------------------------------------------------

--- Remember the current setlist under its title (replacing one with the same title).
function Merger:remember(file)
    local title = Core.trim(self.title)
    local old
    for _i, s in ipairs(self:get("saved", {})) do
        if type(s) == "table" and type(s.title) == "string" and s.title:lower() == title:lower() then old = s end
    end
    self:set("saved", Core.remember(self:get("saved", {}), {
        title = title,
        setlist = Core.copy_list(self.setlist),
        include_index = self.include_index,
        include_title = self.include_title,
        source = self:sourceFolder(),
        file = file or (old and old.file) or nil,
        saved = os.date("%Y-%m-%d %H:%M"),
    }))
end

function Merger:saveSetlist()
    if #self.setlist == 0 then return info(_("Add some pieces first."), 3) end
    if not self:checkTitle(function() self:saveSetlist() end) then return end
    self:remember()
    self:refreshMain(7)
    info(T(_("Saved '%1' (%2).\n\nLoad it again from Load a saved setlist."), Core.trim(self.title),
        pieceCount(#self.setlist)), 3)
end

function Merger:savedByTitle(title)
    for _i, s in ipairs(self:get("saved", {})) do
        if type(s) == "table" and s.title == title then return s end
    end
end

function Merger:loadSetlist()
    local saved = Core.sort_saved(self:get("saved", {}))
    if #saved == 0 then
        return info(_("There are no saved setlists yet.\n\nA setlist is saved whenever you make its PDF, or with Save setlist."), 4)
    end
    local items, menu = {}, nil
    for _i, s in ipairs(saved) do
        local list = Core.copy_list(s.setlist)
        local missing = Core.count_missing(list, self.bykey or {})
        table.insert(items, {
            text = s.title,
            mandatory = missing > 0 and T(_("%1, %2 not found"), pieceCount(#list), missing) or pieceCount(#list),
            callback = function() self:savedActions(s, menu) end,
        })
    end
    menu = fullscreenMenu(_("Load a saved setlist"), items)
    self.load_menu = menu
    UIManager:show(menu)
end

function Merger:savedActions(s, menu)
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("'%1'\n%2, saved %3"), s.title, pieceCount(#Core.copy_list(s.setlist)), s.saved or s.made or "?"),
        buttons = {
            {{ text = _("Load it"), callback = function()
                UIManager:close(dialog); self:applyLoaded(s, menu) end }},
            {{ text = _("Forget it"), callback = function()
                UIManager:close(dialog)
                UIManager:show(ConfirmBox:new{
                    text = T(_("Forget the saved setlist '%1'?\n\nIts PDF (if you made one) and your PDFs aren't affected."), s.title),
                    ok_text = _("Forget"),
                    ok_callback = function()
                        self:set("saved", Core.forget(self:get("saved", {}), s.title))
                        if menu then UIManager:close(menu) end
                        self:refreshMain(8)
                        if #self:get("saved", {}) > 0 then self:loadSetlist() end
                    end,
                })
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

function Merger:applyLoaded(s, menu)
    local list = Core.copy_list(s.setlist)
    local function apply(append)
        if not append then
            self.setlist = {}
            self.title = s.title
            if type(s.include_index) == "boolean" then self.include_index = s.include_index end
            if type(s.include_title) == "boolean" then self.include_title = s.include_title end
        end
        for _i, e in ipairs(list) do table.insert(self.setlist, e) end
        self:saveDraft()
        if menu then UIManager:close(menu) end
        self:refreshMain(5)
        local msg = T(_("Loaded %1 from '%2'."), pieceCount(#list), s.title)
        local missing = Core.count_missing(list, self.bykey or {})
        if missing > 0 then
            msg = msg .. "\n\n" .. T(_("%1 of them aren't in the source folder any more (marked 'not found'). They'll be left out of the PDF unless you put them back."), missing)
        end
        info(msg, missing > 0 and nil or 3)
    end
    if #self.setlist == 0 then return apply(false) end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("The setlist already has %1."), pieceCount(#self.setlist)),
        buttons = {
            {{ text = T(_("Replace them with '%1'"), s.title), callback = function() UIManager:close(dialog); apply(false) end }},
            {{ text = _("Add to the end"), callback = function() UIManager:close(dialog); apply(true) end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

---------------------------------------------------------------------------
-- Making the PDF
---------------------------------------------------------------------------

function Merger:outputPath()
    return self:outputFolder() .. "/" .. Core.output_name(self.title)
end

--- The setlist entries that can be merged, and the titles of those not found.
function Merger:mergeItems()
    local items, missing = {}, {}
    for _i, s in ipairs(self.setlist) do
        local e = self.bykey[s.key]
        if e and lfs.attributes(e.path, "mode") == "file" then
            table.insert(items, { title = e.title, path = e.path, size = lfs.attributes(e.path, "size") })
        else
            table.insert(missing, s.title or s.key)
        end
    end
    return items, missing
end

function Merger:confirmMake()
    if #self.setlist == 0 then return info(_("Add some pieces first."), 3) end
    if not self:checkTitle(function() self:confirmMake() end) then return end
    self:loadLibrary()  -- in case PDFs were added or removed since opening
    local items, missing = self:mergeItems()
    if #items == 0 then
        return info(_("None of the setlist's pieces are in the source folder any more."))
    end
    local path = self:outputPath()
    local extras = {}
    if self.include_title then table.insert(extras, _("title page")) end
    if self.include_index then table.insert(extras, _("index page")) end
    local lines = { pieceCount(#items) .. (#extras > 0 and (", " .. table.concat(extras, ", ")) or "") }
    if #missing > 0 then
        table.insert(lines, T(_("Left out (not found): %1"), table.concat(missing, ", ")))
    end
    table.insert(lines, T(_("Saved in %1"), self:outputFolder()))
    local text, ok_text
    if lfs.attributes(path, "mode") == "file" then
        local annotated = ""
        if self:hasOwnAnnotations(path) then
            annotated = "\n\n" .. _("It has annotations drawn on it that belong to that PDF only, and making it again removes them. (Setlists made from now on don't lose annotations this way: they stay with each piece.)")
        end
        text = T(_("There's already a PDF called '%1'.\n\nMaking it again replaces it.%3\n\n%2"),
            Core.trim(self.title), table.concat(lines, "\n"), annotated)
        ok_text = _("Replace it")
    else
        text = T(_("Make '%1'?\n\n%2"), Core.trim(self.title), table.concat(lines, "\n"))
        ok_text = _("Make it")
    end
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = ok_text,
        ok_callback = function() self:make(items, missing) end,
    })
end

--- Has this PDF annotations kept with it alone (in its book settings, as drawn by a PDF
-- Annotator on PDFs without a piece list)? Remaking the PDF clears those settings.
-- Only reads settings: nothing here needs an Annotator. Keys: JBs PDF Annotator
-- ("jbpdfeditor_marks") and Band PDF Annotator ("bandannotator_annotations").
local OWN_ANNOTATIONS_KEYS = { "jbpdfeditor_marks", "bandannotator_annotations" }
function Merger:hasOwnAnnotations(path)
    local ok, annotated = pcall(function()
        local ds = require("docsettings"):open(path)
        for _k, key in ipairs(OWN_ANNOTATIONS_KEYS) do
            if self:annotationsIn(ds:readSetting(key)) then return true end
        end
        return false
    end)
    return ok and annotated or false
end

--- Does an Annotator's per-PDF annotations record hold any annotations?
function Merger:annotationsIn(data)
    if type(data) ~= "table" then return false end
    for _i, part in ipairs({ data.server, data.pending }) do
        local pages = type(part) == "table" and (part.pages or part.add)
        if type(pages) == "table" then
            for _k, ops in pairs(pages) do
                if type(ops) == "table" and next(ops) ~= nil then return true end
            end
        end
    end
    return false
end

function Merger:make(items, missing)
    trapped(function()
        local folder = self:outputFolder()
        util.makePath(folder)
        if lfs.attributes(folder, "mode") ~= "directory" then
            return info(T(_("Can't create the folder\n%1\n\nChoose another one in Settings → Output folder."), folder))
        end
        local path = self:outputPath()
        local ReaderUI = require("apps/reader/readerui")
        local open = ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.document.file
        if open == path then
            return info(_("That PDF is open. Close it first, then make it again."), 4)
        end
        Trapper:setPausedText(_("Stop making the PDF?"), _("Stop"), _("Carry on"))
        Trapper:info(_("Making your PDF…"))
        local okj, JSON = pcall(require, "json")
        local res, err = Make.make{
            path = path, title = Core.trim(self.title), items = items,
            json_encode = okj and JSON and JSON.encode or nil,
            include_index = self.include_index, include_title = self.include_title,
            progress = function(i, n, piece)
                return Trapper:info(T(_("Making your PDF…\n\n%1 of %2: %3"), i, n, piece), true)
            end,
        }
        Trapper:setPausedText()
        Trapper:clear()
        if not res then
            if err == "stopped" then return info(_("Stopped. Nothing was saved."), 3) end
            return info(T(_("Couldn't make the PDF.\n\n%1"), tostring(err)))
        end
        self:remember(path)
        refreshFileManager()
        -- KOReader may remember a page from an older PDF of the same name: start at the top.
        pcall(function() require("docsettings"):open(path):purge() end)
        local text = T(_("Made '%1'\n%2, %3 pages\n\nSaved in %4"), Core.trim(self.title),
            pieceCount(res.pieces), res.pages, folder)
        if #missing > 0 then
            text = text .. "\n\n" .. T(_("Left out (not found): %1"), table.concat(missing, ", "))
        end
        local dialog
        dialog = ButtonDialog:new{
            title = text,
            buttons = {
                {{ text = _("Open it"), callback = function() UIManager:close(dialog); self:openFile(path) end }},
                {{ text = _("Close"), callback = function() UIManager:close(dialog) end }},
            },
        }
        UIManager:show(dialog)
    end)
end

function Merger:closeScreens()
    for _i, key in ipairs({ "lib_menu", "set_menu", "made_menu", "load_menu", "main_menu" }) do
        if self[key] then UIManager:close(self[key]) end
    end
end

function Merger:openFile(path)
    self:closeScreens()
    UIManager:nextTick(function()
        local ReaderUI = require("apps/reader/readerui")
        ReaderUI:showReader(path)
    end)
end

---------------------------------------------------------------------------
-- Merged setlists (the PDFs in the output folder)
---------------------------------------------------------------------------

function Merger:madeFiles()
    local folder = self:outputFolder()
    local out = {}
    if not folder then return out end
    local ok, iter, obj = pcall(lfs.dir, folder)
    if not ok then return out end
    for name in iter, obj do
        if name:match("%.[Pp][Dd][Ff]$") and name:sub(1, 1) ~= "." then
            table.insert(out, { title = Core.title_of(name), name = name, path = folder .. "/" .. name })
        end
    end
    return Core.sort_saved(out)
end

function Merger:madeItems()
    local items = {}
    for _i, f in ipairs(self:madeFiles()) do
        table.insert(items, { text = f.title, callback = function() self:madeActions(f) end })
    end
    if #items == 0 then
        table.insert(items, { text = _("(None yet: they'll appear here once you've made one)"), dim = true,
                              callback = function() end })
    end
    return items
end

function Merger:showMade()
    if not self:sourceFolder() then
        return info(_("Choose your source folder first (Settings → Source folder)."), 3)
    end
    self.made_menu = fullscreenMenu(_("Merged setlists"), self:madeItems(), function()
        self.made_menu = nil
    end)
    UIManager:show(self.made_menu)
end

function Merger:madeActions(f)
    local dialog
    local saved
    for _i, s in ipairs(self:get("saved", {})) do
        if type(s) == "table" and (s.file == f.path or Core.output_name(s.title or "") == f.name) then saved = s end
    end
    local buttons = {{{ text = _("Open it"), callback = function() UIManager:close(dialog); self:openFile(f.path) end }}}
    if saved and self.main_menu then
        table.insert(buttons, {{ text = _("Load its setlist to change it"), callback = function()
            UIManager:close(dialog)
            if self.made_menu then UIManager:close(self.made_menu) end
            self:applyLoaded(saved)
        end }})
    end
    table.insert(buttons, {{ text = _("Delete the PDF"), callback = function()
        UIManager:close(dialog)
        self:confirmDelete(f, saved ~= nil)
    end }})
    table.insert(buttons, {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }})
    dialog = ButtonDialog:new{ title = f.title, buttons = buttons }
    UIManager:show(dialog)
end

function Merger:confirmDelete(f, has_saved)
    UIManager:show(ConfirmBox:new{
        text = T(_("Delete the PDF '%1'?\n\nYour source PDFs aren't affected.%2"), f.title,
            has_saved and ("\n\n" .. _("Its setlist stays in Load a saved setlist, so you can make it again.")) or ""),
        ok_text = _("Delete"),
        ok_callback = function()
            local ReaderUI = require("apps/reader/readerui")
            local open = ReaderUI.instance and ReaderUI.instance.document and ReaderUI.instance.document.file
            if open == f.path then return info(_("Close this PDF first, then delete it."), 3) end
            pcall(function() require("docsettings"):open(f.path):purge() end)
            pcall(function() require("readhistory"):removeItemByPath(f.path) end)
            local ok, err = os.remove(f.path)
            if self.made_menu then self.made_menu:switchItemTable(nil, self:madeItems(), 1) end
            refreshFileManager()
            if not ok then return info(T(_("Couldn't delete:\n%1"), tostring(err))) end
            info(_("Deleted."), 2)
        end,
    })
end

---------------------------------------------------------------------------
-- Settings screens
---------------------------------------------------------------------------

--- Why a folder can't be the source/output pair, or nil when it's fine.
local function pairProblem(source, output)
    if not source or not output then return nil end
    if output == source then
        return _("The output folder can't be the source folder itself: choose a folder inside it (or anywhere else).")
    end
    if Core.inside(source, output) then
        return _("The source folder can't be inside the output folder.")
    end
end

function Merger:chooseSource(after)
    local start = self:sourceFolder()
    if not start then
        local ok, fmu = pcall(require, "apps/filemanager/filemanagerutil")
        start = ok and fmu.getHomeFolder and fmu.getHomeFolder() or "/mnt/onboard"
    end
    Folder.choose(start, function(path)
        path = Core.strip(path)
        local out, own = self:outputFolder()
        if own then
            local why = pairProblem(path, out)
            if why then return info(why) end
        end
        self:set("source_folder", path)
        self:set("filter_folder", nil)
        self.filter_folder = nil
        if after then after() end
    end, _("Long-press the folder that holds your PDFs to choose it"))
end

function Merger:sourceFolderSettings(touchmenu)
    local src = self:sourceFolder()
    if not src then
        return self:chooseSource(function() if touchmenu then touchmenu:updateItems() end end)
    end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Source folder (your PDFs):\n%1\n\nIts subfolders are offered as filters when you add pieces."), src),
        buttons = {
            {{ text = _("Choose another folder…"), callback = function()
                UIManager:close(dialog)
                self:chooseSource(function() if touchmenu then touchmenu:updateItems() end end)
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

function Merger:outputFolderSettings(touchmenu)
    local folder, own = self:outputFolder()
    if not folder then return info(_("Choose your source folder first."), 3) end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("Merged setlists are saved in:\n%1\n\n(PDFs in this folder are never listed as pieces.)"), folder),
        buttons = {
            {{ text = _("Choose a folder…"), callback = function()
                UIManager:close(dialog)
                Folder.choose(folder, function(path)
                    path = Core.strip(path)
                    local why = pairProblem(self:sourceFolder(), path)
                    if why then return info(why) end
                    self:set("output_folder", path)
                    if touchmenu then touchmenu:updateItems() end
                end)
            end }},
            {{ text = T(_("Back to the usual folder (%1)"), Core.OUTPUT_NAME), enabled = own, callback = function()
                UIManager:close(dialog)
                self.settings:delSetting("output_folder")
                self.settings:flush()
                if touchmenu then touchmenu:updateItems() end
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

---------------------------------------------------------------------------
-- Tools menu
---------------------------------------------------------------------------

function Merger:addToMainMenu(menu_items)
    menu_items[MENU_KEY] = {
        text = NAME,
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Make a setlist"),
                callback = function() self:openMerger() end,
            },
            {
                text = _("Merged setlists"),
                callback = function() self:showMade() end,
            },
            {
                text = _("Settings"),
                separator = true,
                sub_item_table = {
                    {
                        text_func = function()
                            return T(_("Source folder: %1"), self:sourceFolder() or _("not chosen yet"))
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu) self:sourceFolderSettings(touchmenu) end,
                    },
                    {
                        text_func = function()
                            return T(_("Output folder: %1"), (self:outputFolder()) or _("not chosen yet"))
                        end,
                        keep_menu_open = true,
                        callback = function(touchmenu) self:outputFolderSettings(touchmenu) end,
                    },
                    {
                        text = _("About"),
                        keep_menu_open = true,
                        callback = function()
                            info(T(_("Band Raw PDF Merger %1\n\nPick PDFs from your source folder, put them in order and merge them into one PDF, with bookmarks and an optional title page and index page. Works with no Wi-Fi.\n\nSubfolders of the source folder are filters (e.g. Marches, Christmas). Setlists are remembered so you can change them and make them again.%2\n\nBand Music Manager · created by John Berry"),
                                self.version or "?",
                                self:hasBandSync() and ("\n\n" .. SYNC_NOTE) or ""))
                        end,
                    },
                },
            },
        },
    }
end

return Merger
