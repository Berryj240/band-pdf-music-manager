--[[--
The setlist builder screens shared by Band Online Setlist Builder and Band Offline Setlist
Builder, so the two look and work the same. Only where the music list comes from and what the
last button does differ: that's the "source" each plugin passes in.

  local Editor = require("bssetlist")
  Editor.open{
      name = "Band Online Setlist Builder",      -- screen title
      settings = { get = function(k, d) end, set = function(k, v) end },   -- the plugin's own
      source = src,
  }

The source:
  src:ensembles(done)          done(list [{id, name}] | nil, message, preferred ensemble id | nil)
  src:load(ens, done)          done(data | nil, message); data = {
                                   pieces = [titles A-Z], lengths = {title: "3:12"},
                                   filters = [{name, items [{piece} | {divider}]}],
                                   setlists = [{title, pieces, include_title, include_index, label}],
                                   note = function(title) -> text shown beside a piece, or nil }
                                   (and since 1.5.0: logos = [{name, size, hash}], the site's title-page
                                   logos; setlists may carry logo = <name>)
  src.make_text                the last button ("MAKE THE SETLIST FOR ALL BAND KOBOS" / "MAKE THE SETLIST")
  src:make(editor, state)      state = {ensemble = {id, name}, title, entries, include_title,
                               include_index, logo = <name> | nil}; calls editor:saved() when it worked
  src:loadedTitle(title, data) optional: the title a loaded setlist gets (default: its own)
  src:logoPath(logo)           optional: a logo's picture on this device (fetched if need be), or nil
  src:moreItems(editor)        optional: more lines for the main screen's ⋯ menu (1.5.0)
  src:extraItems(editor)       optional (older builders): more lines for the main screen
  src.about                    optional: the builder's About text, last in the ⋯ menu
  src.intro                    optional: a line at the top of the main screen (or function(ensemble) -> line)

Every screen has the band's top bar (bsbar, 1.5.0): ◀ Back to music (closes every builder screen
and goes back to the music: the last piece read is opened again when the builder was started from
the file browser), the screen's title, ⋯ (the screen's less-used things) and ✕ (this screen only).
On a KOReader whose lists can't take a custom bar, the old title bar and rows are used instead.

Entries are the website's: piece titles and "@divider:<name>".
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local Core = require("bssetcore")
local Screen = Device.screen

local Editor = {}
Editor.__index = Editor

local info

-- Every builder screen that's open, so Back to music can close them all.
local screens = {}

--- Can this KOReader's lists take our own top bar (Menu's custom_title_bar)? Tried once.
local bar_ok
local function barWorks()
    if bar_ok ~= nil then return bar_ok end
    bar_ok = false
    pcall(function()
        local Bar = require("bsbar")
        local bar = Bar:new{ width = Screen:getWidth(), title = "", on_back = function() end, on_close = function() end }
        local m = Menu:new{ title = "", item_table = {}, custom_title_bar = bar, covers_fullscreen = true,
                            is_borderless = true, is_popout = false, width = Screen:getWidth(), height = Screen:getHeight() }
        bar_ok = m.title_bar == bar
        pcall(function() m:free() end)
    end)
    if not bar_ok then logger.warn("Setlist builder: this KOReader can't show the band's top bar; using its own title bar") end
    return bar_ok
end

--- Back to music: close every builder screen; if no music is open underneath (the builder was
-- started from the file browser), open the last piece read again.
local function backToMusic()
    local list = {}
    for i = #screens, 1, -1 do list[#list + 1] = screens[i] end
    for _i, m in ipairs(list) do UIManager:close(m) end
    UIManager:nextTick(function()
        local okr, ReaderUI = pcall(require, "apps/reader/readerui")
        if okr and ReaderUI.instance then return end
        local last = G_reader_settings and G_reader_settings:readSetting("lastfile")
        local lfs = require("libs/libkoreader-lfs")
        if type(last) == "string" and lfs.attributes(last, "mode") == "file" then
            ReaderUI:showReader(last)
        end
    end)
end

--- (1.6.14) The clef button: close every builder screen and open Band Home. Only offered when Band Home is
-- installed (a plugin instance found through the file browser or the reader, wherever this was opened).
local function homePlugin()
    local ok, ui = pcall(function()
        local FM = require("apps/filemanager/filemanager")
        local RUI = require("apps/reader/readerui")
        return RUI.instance or FM.instance
    end)
    local h = ok and ui and ui.bandhome
    if type(h) == "table" and type(h.show) == "function" then return h end
end

local function goHome()
    local list = {}
    for i = #screens, 1, -1 do list[#list + 1] = screens[i] end
    for _i, m in ipairs(list) do UIManager:close(m) end
    UIManager:nextTick(function()
        local h = homePlugin()
        if h then pcall(function() h:show() end) end
    end)
end

--- A full-screen list with the band's top bar; on_closed runs when it's closed (✕ / Back to
-- music / back key), not after every tap. opts: more = function() (the ⋯ button), row = {
-- {text, callback}, … } (a row of buttons under the bar). Without the bar (older KOReader):
-- KOReader's own title bar, ⋯ on its left icon.
local function fullMenu(title, items, on_closed, opts)
    opts = opts or {}
    local menu, bar
    if barWorks() then
        local Bar = require("bsbar")
        bar = Bar:new{
            width = Screen:getWidth(), title = title, row = opts.row,
            on_back = backToMusic,
            on_home = homePlugin() and goHome or nil,
            home_icon = (function() local h = homePlugin(); return h and h.barIcon and h:barIcon() or nil end)(),
            on_more = opts.more,
            on_close = function() if menu then UIManager:close(menu) end end,
        }
    end
    menu = Menu:new{
        title = title, item_table = items, covers_fullscreen = true, is_borderless = true,
        is_popout = false, width = Screen:getWidth(), height = Screen:getHeight(),
        custom_title_bar = bar,
        title_bar_left_icon = (not bar and opts.more) and "appbar.menu" or nil,
        onLeftButtonTap = (not bar and opts.more) and function() opts.more() end or nil,
    }
    menu.band_bar = bar
    table.insert(screens, menu)
    local orig = menu.onCloseWidget
    menu.onCloseWidget = function(this, ...)
        local r
        if orig then r = orig(this, ...) end
        for i = #screens, 1, -1 do if screens[i] == this then table.remove(screens, i) end end
        -- The last builder screen gone: a flashing refresh, so nothing of it stays on the music.
        if #screens == 0 then UIManager:setDirty(nil, "full") end
        if on_closed then
            local ok, err = pcall(on_closed)
            if not ok then logger.warn("Setlist builder: close handler failed:", err) end
        end
        return r
    end
    if not bar then pcall(function() menu.title_bar:setRightIcon("check") end) end
    -- Opening: a flashing refresh of the whole screen (Menu's own is a quick one, which can leave
    -- parts of the music showing on e-ink).
    local orig_show = menu.onShow
    menu.onShow = function(this, ...)
        local r
        if orig_show then r = orig_show(this, ...) end
        UIManager:setDirty(this, "full")
        return r
    end
    return menu
end

--- A small menu of buttons (the ⋯ menu): items = { {text, callback} | nil, … }.
local function moreMenu(title, items)
    local buttons, dialog = {}, nil
    for _i, it in ipairs(items) do
        if it then
            table.insert(buttons, {{ text = it.text, callback = function()
                UIManager:close(dialog)
                UIManager:nextTick(it.callback)
            end }})
        end
    end
    table.insert(buttons, {{ text = _("Close"), callback = function() UIManager:close(dialog) end }})
    dialog = ButtonDialog:new{ title = title, buttons = buttons }
    UIManager:show(dialog)
end

info = function(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end
Editor.fullMenu = fullMenu
Editor.info = info
Editor.backToMusic = backToMusic

local function pieceCount(n)
    return n == 1 and _("1 piece") or T(_("%1 pieces"), n)
end

---------------------------------------------------------------------------
-- Opening
---------------------------------------------------------------------------

function Editor.open(opts)
    local self = setmetatable({ name = opts.name, settings = opts.settings, src = opts.source,
                                query = "", chosen = {} }, Editor)
    local draft = self.settings.get("draft", {})
    self.entries = type(draft.entries) == "table" and draft.entries or {}
    self.title = type(draft.title) == "string" and draft.title or Core.today_prefix()
    self.include_title = draft.include_title == true
    self.include_index = draft.include_index ~= false
    self.logo = type(draft.logo) == "string" and draft.logo or nil
    -- (1.6.24) A source may start the builder from a copy of a setlist: {ensemble = id, title, own}
    self.preload = type(opts.preload) == "table" and opts.preload or nil
    self.bar = barWorks()
    self.header_rows = self.bar and 0 or 3      -- without the bar, Search/Filters/Jump are list rows
    self.src:ensembles(function(list, err, prefer)
        if not list then return info(err or _("Couldn't find the band's ensembles.")) end
        if #list == 0 then return info(_("There's no music to build setlists from yet.")) end
        self.ensembles = list
        -- (1.6.21) A source may say which ensemble to open on (the offline builder: the one chosen on
        -- Band Home). A setlist begun in another ensemble can't carry over, so it's cleared, with a note.
        local drafted = type(draft.ensemble) == "table" and draft.ensemble.id
        local want = (self.preload and self.preload.ensemble) or prefer or drafted
        for _i, e in ipairs(list) do
            if e.id == want then
                if not self.preload and prefer and drafted and drafted ~= prefer and #self.entries > 0 then
                    self.entries = {}
                    info(T(_("The setlist you had begun for %1 was cleared: this builder opens on %2."),
                           type(draft.ensemble.name) == "string" and draft.ensemble.name or "?", e.name), 4)
                end
                return self:useEnsemble(e, true)
            end
        end
        if #list == 1 then return self:useEnsemble(list[1], true) end
        self:chooseEnsemble()
    end)
    return self
end

function Editor:saveDraft()
    self.settings.set("draft", { ensemble = self.ensemble, title = self.title, entries = self.entries,
                                 include_title = self.include_title, include_index = self.include_index,
                                 logo = self.logo })
end

function Editor:chooseEnsemble()
    local menu
    local items = {}
    for _i, e in ipairs(self.ensembles) do
        table.insert(items, {
            text = e.name,
            mandatory = (self.ensemble and self.ensemble.id == e.id) and "✓" or nil,
            callback = function()
                UIManager:close(menu)
                if self.ensemble and self.ensemble.id ~= e.id and #self.entries > 0 then
                    UIManager:show(ConfirmBox:new{
                        text = T(_("Change to %1?\n\nThe setlist so far (%2) is for %3, so it will be cleared."),
                                 e.name, pieceCount(Core.count_pieces(self.entries)), self.ensemble.name),
                        ok_text = _("Change"),
                        ok_callback = function() self.entries = {}; self:useEnsemble(e) end,
                    })
                else
                    self:useEnsemble(e)
                end
            end,
        })
    end
    menu = fullMenu(_("Which ensemble?"), items)
    UIManager:show(menu)
end

function Editor:useEnsemble(e, opening)
    self.src:load(e, function(data, err)
        if not data then return info(err or _("Couldn't load that ensemble's music.")) end
        self.ensemble = { id = e.id, name = e.name }
        self.data = data
        self.chosen = {}
        local note, long = self:applyPreload(e)
        self:saveDraft()
        if self.main_menu then self:refreshMain() else self:showMain() end
        if note then info(note, (not long) and 3 or nil) end
    end)
end

--- (1.6.24) Fill the builder from a copy of one of the ensemble's setlists (once). The copy gets a free title
-- ("<title> (my copy)"), so the original is never replaced. Returns a message to show, if any.
function Editor:applyPreload(e)
    local pl = self.preload
    self.preload = nil
    if not (pl and pl.ensemble == e.id and type(pl.title) == "string") then return nil end
    local found
    for _i, s in ipairs(self.data.setlists or {}) do
        if Core.key(s.title) == Core.key(pl.title) and (found == nil or (pl.own and s.made)) then
            found = s
            if (pl.own and s.made) or (not pl.own and not s.made) then break end
        end
    end
    if not found then return _("That setlist couldn't be found to copy.") end
    local entries, missing, missing_titles = Core.from_saved(found.pieces, self.data.pieces)
    local taken = {}
    for _i, s in ipairs(self.data.setlists or {}) do taken[#taken + 1] = s.title end
    self.entries = entries
    self.title = Core.free_title(T(_("%1 (my copy)"), found.title), taken)
    self.include_title = found.include_title == true
    self.include_index = found.include_index ~= false
    self.logo = type(found.logo) == "string" and found.logo or nil
    local msg = T(_("A copy of “%1” is ready. Change what you like, then make it."), found.title)
    if missing > 0 then
        msg = msg .. "\n\n" .. (self.src.missingText and self.src:missingText(missing_titles, self.data)
            or T(_("%1 of them aren't in the music any more: they'll get a page saying so. Take them out in Setlist: reorder or remove."), missing))
        return msg, true
    end
    return msg
end

---------------------------------------------------------------------------
-- The main screen
---------------------------------------------------------------------------

function Editor:showMain()
    self.main_menu = fullMenu(self.name, self:mainItems(), function()
        self.main_menu = nil
        self:saveDraft()
    end, { more = function() self:mainMore() end })
    UIManager:show(self.main_menu)
end

--- The main screen's ⋯ menu.
function Editor:mainMore()
    local items = {
        { text = _("Load a setlist"), callback = function() self:loadSetlist() end },
        { text = _("Add a divider…"), callback = function() self:addDivider() end },
        { text = _("Clear the setlist"), callback = function() self:confirmClear() end },
    }
    if self.src.moreItems then
        for _i, it in ipairs(self.src:moreItems(self) or {}) do table.insert(items, it) end
    end
    if self.src.about then
        table.insert(items, { text = _("About"), callback = function() info(self.src.about) end })
    end
    moreMenu(self.name, items)
end

--- The site's title-page logos this builder can offer (the source's data), [{name, size, hash}].
function Editor:logos()
    local list = {}
    for _i, lg in ipairs(type(self.data) == "table" and type(self.data.logos) == "table" and self.data.logos or {}) do
        if type(lg) == "table" and type(lg.name) == "string" then list[#list + 1] = lg end
    end
    return list
end

function Editor:logoNamed(name)
    for _i, lg in ipairs(self:logos()) do
        if name and lg.name:lower() == name:lower() then return lg end
    end
end

function Editor:refreshMain(select)
    if self.main_menu then self.main_menu:switchItemTable(self.name, self:mainItems(), select or -1) end
end

function Editor:mainItems()
    local n = Core.count_pieces(self.entries)
    local total = Core.total_length(self.entries, self.data.lengths)
    local items = {}
    local intro = self.src.intro
    if type(intro) == "function" then intro = intro(self.ensemble) end
    if intro then table.insert(items, { text = intro, dim = true, callback = function() end }) end
    if #self.ensembles > 1 then
        table.insert(items, { text = T(_("Ensemble: %1"), self.ensemble.name), callback = function() self:chooseEnsemble() end })
    end
    local function row(text, fn, extra)
        local it = { text = text, callback = fn }
        for k, v in pairs(extra or {}) do it[k] = v end
        table.insert(items, it)
        return #items
    end
    row(T(_("Title: %1"), self.title), function() self:editTitle() end)
    local i_title
    i_title = row(T(_("Title page: %1"), self.include_title and _("Yes") or _("No")), function()
        self.include_title = not self.include_title; self:saveDraft(); self:refreshMain(i_title) end)
    local i_index
    if self.include_title and #self:logos() > 0 then
        local lg = self:logoNamed(self.logo)
        row(T(_("Logo on the title page: %1"), lg and lg.name or _("none")), function() self:chooseLogo() end)
    end
    i_index = row(T(_("Index page: %1"), self.include_index and _("Yes") or _("No")), function()
        self.include_index = not self.include_index; self:saveDraft(); self:refreshMain(i_index) end)
    row(_("Add pieces"), function() self:showLibrary() end, { mandatory = T(_("%1 in the music"), #self.data.pieces) })
    row(_("Setlist: reorder or remove"), function() self:showSetlist() end,
        { mandatory = pieceCount(n) .. (total and (" · " .. total) or "") })
    if not self.bar then          -- no ⋯ button: these stay as rows, as before
        row(_("Add a divider…"), function() self:addDivider() end)
        row(_("Load a setlist"), function() self:loadSetlist() end)
        row(_("Clear the setlist"), function() self:confirmClear() end)
    end
    row(self.src.make_text, function() self:make() end, { bold = true })
    if self.src.extraItems then
        for _i, it in ipairs(self.src:extraItems(self) or {}) do table.insert(items, it) end
    end
    if not self.bar and self.src.moreItems then
        for _i, it in ipairs(self.src:moreItems(self) or {}) do table.insert(items, it) end
    end
    return items
end

function Editor:editTitle(after)
    local dialog
    dialog = InputDialog:new{
        title = _("Setlist title"),
        description = _("Start with the date, e.g. 20261017 - Summer Fete"),
        input = self.title,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                self.title = Core.trim(dialog:getInputText())
                if self.title == "" then self.title = Core.today_prefix() end
                UIManager:close(dialog)
                self:saveDraft()
                self:refreshMain()
                if after then UIManager:nextTick(after) end
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Editor:confirmClear()
    if #self.entries == 0 then return info(_("The setlist is already empty."), 2) end
    UIManager:show(ConfirmBox:new{
        text = T(_("Take everything out of the setlist (%1)?"), pieceCount(Core.count_pieces(self.entries))),
        ok_text = _("Clear"),
        ok_callback = function()
            self.entries = {}
            self:saveDraft()
            self:refreshMain()
            if self.set_menu then self.set_menu:switchItemTable(nil, self:setlistItems(), 1) end
        end,
    })
end

function Editor:addDivider()
    local dialog
    dialog = InputDialog:new{
        title = _("Add a divider"),
        description = _("A page with this name between sections, e.g. Second half. It's added at the end of the setlist."),
        input = "",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Add"), is_enter_default = true, callback = function()
                local d = Core.make_divider(dialog:getInputText())
                UIManager:close(dialog)
                if d then
                    table.insert(self.entries, d)
                    self:saveDraft()
                    self:refreshMain()
                    if self.set_menu then self.set_menu:switchItemTable(nil, self:setlistItems(), #self.entries) end
                    if self.lib_menu then self:refreshLibrary() end
                    info(T(_("Divider “%1” added as number %2. Move it in Setlist: reorder or remove."),
                           Core.divider_name(d), #self.entries), 3)
                end
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

---------------------------------------------------------------------------
-- Adding pieces
---------------------------------------------------------------------------

function Editor:filterLabel()
    if #self.chosen == 0 then return _("All pieces") end
    local names = {}
    for _i, f in ipairs(self.chosen) do names[#names + 1] = f.name end
    return table.concat(names, ", ")
end

function Editor:searchLabel()
    return self.query == "" and _("Search…") or T(_("Search: %1"), self.query)
end

function Editor:libraryItems()
    local list = Core.listing(self.data.pieces, self.chosen, self.query)
    self.lib_list = list
    local items = {}
    if not self.bar then
        items = {
            { text = self:searchLabel(),
              mandatory = self.query ~= "" and _("tap to change") or nil,
              callback = function() self:editSearch() end },
            { text = T(_("Filters: %1"), self:filterLabel()), callback = function() self:chooseFilters() end },
            { text = _("Jump to letter…"), mandatory = T(_("%1 shown"), #list), callback = function() self:jumpToLetter() end },
        }
    end
    for i, it in ipairs(list) do
        local row = i + self.header_rows
        if it.divider then
            table.insert(items, { text = "— " .. it.divider .. " —", mandatory = _("divider"),
                                  callback = function() self:addEntry(Core.make_divider(it.divider), row) end })
        else
            local pos = Core.positions_of(self.entries, it.title)
            local note = #pos > 0 and ("#" .. table.concat(pos, ", #")) or (self.data.note and self.data.note(it.title))
            table.insert(items, { text = it.title, mandatory = note, callback = function() self:tapPiece(it.title, row) end })
        end
    end
    if #list == 0 then table.insert(items, { text = _("(No pieces match)"), dim = true, callback = function() end }) end
    return items
end

function Editor:libraryTitle()
    if self.bar then
        return T(_("Add pieces · setlist: %1 · %2 shown"), Core.count_pieces(self.entries), #(self.lib_list or {}))
    end
    return T(_("Add pieces (setlist: %1)"), Core.count_pieces(self.entries))
end

function Editor:refreshLibrary(select)
    if not self.lib_menu then return end
    local items = self:libraryItems()
    local bar = self.lib_menu.band_bar
    if bar then bar:setRow({ self:searchLabel(), T(_("Filters: %1"), self:filterLabel()), _("Jump to letter") }) end
    self.lib_menu:switchItemTable(self:libraryTitle(), items, select or 1)
end

function Editor:showLibrary()
    local items = self:libraryItems()
    self.lib_menu = fullMenu(self:libraryTitle(), items, function()
        self.lib_menu = nil
        self:refreshMain()
    end, {
        more = function()
            moreMenu(_("Add pieces"), {
                { text = _("Add a divider…"), callback = function() self:addDivider() end },
                { text = _("Setlist: reorder or remove"), callback = function() self:showSetlist() end },
            })
        end,
        row = {
            { text = self:searchLabel(), callback = function() self:editSearch() end },
            { text = T(_("Filters: %1"), self:filterLabel()), callback = function() self:chooseFilters() end },
            { text = _("Jump to letter"), callback = function() self:jumpToLetter() end },
        },
    })
    UIManager:show(self.lib_menu)
end

function Editor:addEntry(e, row)
    if not e then return end
    table.insert(self.entries, e)
    self:saveDraft()
    self:refreshLibrary(row)
end

function Editor:tapPiece(title, row)
    local pos = Core.positions_of(self.entries, title)
    if #pos == 0 then return self:addEntry(title, row) end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("“%1” is already in the setlist (#%2)."), title, table.concat(pos, ", #")),
        buttons = {
            {{ text = _("Add it again"), callback = function() UIManager:close(dialog); self:addEntry(title, row) end }},
            {{ text = _("Take it out"), callback = function()
                UIManager:close(dialog)
                Core.remove(self.entries, pos[#pos])
                self:saveDraft()
                self:refreshLibrary(row)
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

function Editor:editSearch()
    local dialog
    dialog = InputDialog:new{
        title = _("Search pieces"),
        input = self.query,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Clear"), callback = function() UIManager:close(dialog); self.query = ""; self:refreshLibrary(1) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                self.query = Core.trim(dialog:getInputText())
                UIManager:close(dialog)
                self:refreshLibrary(1)
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Editor:jumpToLetter()
    local list = self.lib_list or {}
    local letters = Core.letters(list)
    if #letters == 0 then return end
    local buttons, row, dialog = {}, {}, nil
    for _i, letter in ipairs(letters) do
        table.insert(row, { text = letter, callback = function()
            UIManager:close(dialog)
            local idx = Core.first_with_letter(list, letter)
            if idx then self:refreshLibrary(idx + self.header_rows) end
        end })
        if #row == 6 then table.insert(buttons, row); row = {} end
    end
    if #row > 0 then table.insert(buttons, row) end
    dialog = ButtonDialog:new{ title = _("Jump to letter"), buttons = buttons }
    UIManager:show(dialog)
end

function Editor:chooseFilters()
    local filters = self.data.filters or {}
    if #filters == 0 then return info(_("This ensemble has no filters yet (they're made on the band website)."), 3) end
    local menu
    local function picked(f)
        for i, g in ipairs(self.chosen) do if g.name == f.name then return i end end
    end
    local function items()
        local list = {{ text = (#self.chosen == 0 and "☑ " or "☐ ") .. _("All pieces (no filter)"),
                        callback = function() self.chosen = {}; menu:switchItemTable(nil, items(), 1) end }}
        for i, f in ipairs(filters) do
            local n = 0
            for _j, it in ipairs(f.items or {}) do if it.piece then n = n + 1 end end
            table.insert(list, {
                text = (picked(f) and "☑ " or "☐ ") .. f.name,
                mandatory = pieceCount(n),
                callback = function()
                    local at = picked(f)
                    if at then table.remove(self.chosen, at) else table.insert(self.chosen, f) end
                    menu:switchItemTable(nil, items(), i + 1)
                end,
            })
        end
        return list
    end
    menu = fullMenu(_("Filters (tick one or more)"), items(), function() self:refreshLibrary(1) end)
    UIManager:show(menu)
end

---------------------------------------------------------------------------
-- The setlist: reorder or remove
---------------------------------------------------------------------------

function Editor:setlistItems()
    local items, n = {}, 0
    local lengths = {}
    for t, len in pairs(self.data.lengths or {}) do lengths[Core.key(t)] = len end
    for i, e in ipairs(self.entries) do
        if Core.is_divider(e) then
            table.insert(items, { text = "— " .. Core.divider_name(e) .. " —", mandatory = _("divider"),
                                  callback = function() self:entryActions(i) end })
        else
            n = n + 1
            table.insert(items, { text = n .. ". " .. e, mandatory = lengths[Core.key(e)],
                                  callback = function() self:entryActions(i) end })
        end
    end
    if #items == 0 then
        table.insert(items, { text = _("(Empty: use Add pieces or Load a setlist)"), dim = true, callback = function() end })
    end
    return items
end

function Editor:showSetlist()
    self.set_menu = fullMenu(_("Setlist (tap a line to move or remove it)"), self:setlistItems(), function()
        self.set_menu = nil
        self:refreshMain()
    end, {
        more = function()
            moreMenu(_("Setlist"), {
                { text = _("Add a divider…"), callback = function() self:addDivider() end },
                { text = _("Add pieces"), callback = function() self:showLibrary() end },
                { text = _("Clear the setlist"), callback = function() self:confirmClear() end },
            })
        end,
    })
    UIManager:show(self.set_menu)
end

function Editor:afterChange(select)
    self:saveDraft()
    if self.set_menu then self.set_menu:switchItemTable(nil, self:setlistItems(), select) end
end

function Editor:entryActions(i)
    local e = self.entries[i]
    if not e then return end
    local n = #self.entries
    local label = Core.is_divider(e) and ("— " .. Core.divider_name(e) .. " —") or e
    local dialog
    local function act(fn) return function() UIManager:close(dialog); self:afterChange(fn()) end end
    dialog = ButtonDialog:new{
        title = label,
        buttons = {
            { { text = _("Move up"), enabled = i > 1, callback = act(function() return Core.move(self.entries, i, i - 1) end) },
              { text = _("Move down"), enabled = i < n, callback = act(function() return Core.move(self.entries, i, i + 1) end) } },
            { { text = _("Move to the top"), enabled = i > 1, callback = act(function() return Core.move(self.entries, i, 1) end) },
              { text = _("Move to number…"), enabled = n > 1, callback = function() UIManager:close(dialog); self:moveToNumber(i) end } },
            { { text = _("Take it out"), callback = act(function() Core.remove(self.entries, i); return math.min(i, #self.entries) end) },
              { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
        },
    }
    UIManager:show(dialog)
end

function Editor:moveToNumber(i)
    local dialog
    dialog = InputDialog:new{
        title = T(_("Move to line (1 to %1)"), #self.entries),
        input = "",
        input_type = "number",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Move"), is_enter_default = true, callback = function()
                local to = tonumber(dialog:getInputText())
                UIManager:close(dialog)
                if to then self:afterChange(Core.move(self.entries, i, to)) end
            end },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

---------------------------------------------------------------------------
-- Loading a setlist
---------------------------------------------------------------------------

function Editor:loadSetlist()
    local list = self.data.setlists or {}
    if #list == 0 then return info(_("There are no setlists to load yet."), 3) end
    local menu
    local items = {}
    for _i, s in ipairs(list) do
        table.insert(items, { text = s.title, mandatory = s.label, callback = function() self:pickSetlist(s, menu) end })
    end
    menu = fullMenu(_("Load a setlist"), items)
    UIManager:show(menu)
end

function Editor:pickSetlist(s, menu)
    local entries, missing, missing_titles = Core.from_saved(s.pieces, self.data.pieces)
    local function apply(append)
        if not append then
            self.entries = {}
            self.title = self.src.loadedTitle and self.src:loadedTitle(s.title, self.data) or s.title
            self.include_title = s.include_title == true
            self.include_index = s.include_index ~= false
            self.logo = type(s.logo) == "string" and s.logo or nil
        end
        for _i, e in ipairs(entries) do table.insert(self.entries, e) end
        self:saveDraft()
        if menu then UIManager:close(menu) end
        self:refreshMain()
        local msg = T(_("Loaded %1 from “%2”."), pieceCount(Core.count_pieces(entries)), s.title)
        if not append and self.title ~= s.title then
            msg = msg .. "\n\n" .. T(_("Its title is now “%1”, as “%2” is already taken. Change it if you like."), self.title, s.title)
        end
        if missing > 0 then
            -- the source may say it its own way (Band Offline Setlist Builder: not on this Kobo)
            msg = msg .. "\n\n" .. (self.src.missingText and self.src:missingText(missing_titles, self.data)
                or T(_("%1 of them aren't in the music any more: they'll get a page saying so. Take them out in Setlist: reorder or remove."), missing))
        end
        info(msg, missing > 0 and nil or 3)
    end
    if #self.entries == 0 then return apply(false) end
    local dialog
    dialog = ButtonDialog:new{
        title = T(_("The setlist already has %1."), pieceCount(Core.count_pieces(self.entries))),
        buttons = {
            {{ text = T(_("Replace them with “%1”"), s.title), callback = function() UIManager:close(dialog); apply(false) end }},
            {{ text = _("Add to the end"), callback = function() UIManager:close(dialog); apply(true) end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

---------------------------------------------------------------------------
-- Making it
---------------------------------------------------------------------------

function Editor:state()
    local lg = self.include_title and self:logoNamed(self.logo)
    return { ensemble = self.ensemble, title = Core.check_title(self.title), entries = self.entries,
             include_title = self.include_title, include_index = self.include_index,
             logo = lg and lg.name or nil, logo_info = lg or nil }
end

function Editor:make()
    local title, why = Core.check_title(self.title)
    if not title then info(why, 3); return self:editTitle() end
    if Core.count_pieces(self.entries) == 0 then return info(_("Add some pieces first."), 3) end
    self.src:make(self, self:state())
end

--- The source calls this when the setlist was saved or made: a fresh draft for the next one.
function Editor:saved()
    self.entries = {}
    self.title = Core.today_prefix()
    self:saveDraft()
    self:refreshMain()
end

--- Close every builder screen (e.g. before syncing or opening a PDF).
function Editor:closeAll()
    local list = {}
    for i = #screens, 1, -1 do list[#list + 1] = screens[i] end
    for _i, m in ipairs(list) do UIManager:close(m) end
end

---------------------------------------------------------------------------
-- The title page's logo (1.5.0)
---------------------------------------------------------------------------

function Editor:chooseLogo()
    local logos = self:logos()
    local Pick = require("bslogopick")
    UIManager:show(Pick:new{
        title = _("Logo on the title page"),
        logos = logos,
        chosen = self.logo,
        path_of = function(lg) return self.src.logoPath and self.src:logoPath(lg) or nil end,
        on_pick = function(name)
            self.logo = name
            self:saveDraft()
            self:refreshMain()
        end,
    })
end

return Editor
