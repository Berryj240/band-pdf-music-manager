--[[--
Band Offline Setlist Builder: make your own setlist on the Kobo, with no Wi-Fi, from the band's
music already here (what Band Sync Tool has downloaded), in the parts this Kobo keeps.

The screens are Band Sync Tool's (bssetlist.lua), shared with Band Online Setlist Builder; this
plugin says where the music list comes from (what the last sync learnt, kept in Band Sync Tool's
index) and what making does: each part is built with Band Sync Tool's part maker (bsmake), so it
looks like the band's setlists and carries the same piece list (/BandPieces), so annotations show and
sync. Nothing is sent to the band website.

Made setlists: <music folder>/My Offline Setlists/<Ensemble>/<Title>/<Title> - NN - <Part>.pdf.
Settings (the draft, what's been made): koreader/settings/bandofflinesetlist.lua.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local T = require("ffi/util").template
local _ = require("gettext")

local CREDIT = "Band Music Manager · created by John Berry"
local MENU_KEY = "band_offline_setlist"
local NAME = _("Band Offline Setlist Builder")
local OUT_DIR = "My Offline Setlists"

local Offline = WidgetContainer:extend{
    name = "bandofflinesetlist",
    is_doc_only = false,
}

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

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

function Offline:init()
    placeInToolsMenu()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandofflinesetlist.lua")
    self.ui.menu:registerToMainMenu(self)
end

function Offline:get(k, d)
    local v = self.settings:readSetting(k)
    if v == nil then return d end
    return v
end

function Offline:set(k, v)
    self.settings:saveSetting(k, v)
    self.settings:flush()
end

local function removeTree(dir)
    if lfs.attributes(dir, "mode") ~= "directory" then return end
    for name in lfs.dir(dir) do
        if name ~= "." and name ~= ".." then
            local p = dir .. "/" .. name
            if lfs.attributes(p, "mode") == "directory" then removeTree(p)
            else
                if name:match("%.[Pp][Dd][Ff]$") then
                    pcall(function() require("docsettings"):open(p):purge() end)
                    pcall(function() require("readhistory"):removeItemByPath(p) end)
                end
                os.remove(p)
            end
        end
    end
    lfs.rmdir(dir)
end

--- Band Sync Tool and its modules, or nil + why.
function Offline:sync()
    local bs = self.ui and self.ui.bandsync
    local mods = {}
    for _i, m in ipairs({ "bssetlist", "bssetcore", "bscore", "bsmake" }) do
        local ok, mod = pcall(require, m)
        if not ok then mods = nil break end
        mods[m] = mod
    end
    if not (bs and bs.offlineEnsembles and mods) then
        return nil, _("This needs Band Sync Tool 0.8.0 or later. Sync your music once so Band Updater brings it.")
    end
    return bs, mods
end

--- (1.3.0) The instrument chosen on Band Home for this player ({ens, folder, name, ...}), or nil when
-- Band Home isn't there (or has none): the builder then works from every part this Kobo keeps.
function Offline:instrument()
    local h = self.ui and self.ui.bandhome
    if type(h) ~= "table" or type(h.instrument) ~= "function" then return nil end
    local ok, inst = pcall(h.instrument, h)
    if ok and type(inst) == "table" and inst.ens and inst.folder then return inst end
end

--- The parts this Kobo keeps for an ensemble, in Parts sheet order: [{folder, name, include}].
local function myParts(bs, e)
    local chosen = bs:chosenParts(e.id)
    local out = {}
    for _i, p in ipairs(e.parts or {}) do
        if chosen[p.folder] then table.insert(out, p) end
    end
    return out
end

function Offline:outRoot(bs)
    return bs:root() .. "/" .. OUT_DIR
end

function Offline:source(bs, M)
    local Core, BS = M.bssetcore, M.bscore
    local root = bs:root()
    local by_id = {}
    local src = { online = false, make_text = _("MAKE THE SETLIST"),
                  intro = _("No Wi-Fi needed: uses the band's music already on this Kobo.") }
    local this = self

    function src:ensembles(done)
        local all, synced = bs:offlineEnsembles()
        local who = bs.getPlayer and bs:getPlayer() or _("This Kobo's player")
        -- only ensembles where this Kobo keeps at least one part for the player now (1.1.0)
        local list, asked = {}, false
        for _i, e in ipairs(all) do
            if #myParts(bs, e) > 0 then list[#list + 1] = e end
            if bs.nameChoices and type(bs:nameChoices()[e.id]) == "table" then asked = true end
        end
        if #list == 0 and #all > 0 then
            if asked then
                return done(nil, T(_("This Kobo isn't keeping any of %1's parts yet, so there's no music on it to make a setlist from.\n\nChoose them in Band Sync Tool → Choose parts, then sync with Wi-Fi."), who))
            end
            return done(nil, T(_("Sync once with Wi-Fi as %1 first (Tools → Band Sync Tool → Sync music now): it asks which of %1's parts this Kobo should keep."), who))
        end
        if #list == 0 and synced then
            return done(nil, T(_("No parts have been set up for %1 in any of the band's ensembles yet, so there's no music on this Kobo to make a setlist from.\n\nIf that's not right, ask whoever looks after the band's music, then sync again."), who))
        end
        if #list == 0 then
            return done(nil, _("Sync your music once with Wi-Fi first (Tools → Band Sync Tool → Sync music now): this builder uses the music it puts on this Kobo."))
        end
        local out = {}
        for _i, e in ipairs(list) do
            by_id[e.id] = e
            table.insert(out, { id = e.id, name = e.name })
        end
        -- (1.3.0) Open on the ensemble of the instrument chosen on Band Home (a part this Kobo keeps).
        local prefer
        local inst = this:instrument()
        if inst and by_id[inst.ens] then prefer = inst.ens end
        done(out, nil, prefer)
    end

    --- (1.3.0) The ensemble's music listing grouped once: {folder = {key = [files A-Z by name]}} and each
    -- folder's titles {key = title}. Every file name is read once here, so asking about a piece in a
    -- part afterwards is a lookup (it used to read every file name again for every piece and part).
    local function indexOf(e)
        if e._idx then return e._idx end
        local idx = { files = {}, titles = {} }
        for folder, list in pairs(e.catalog.library or {}) do
            local f, t = {}, {}
            for _i, x in ipairs(list) do
                local piece = Core.split_music_name(x.file)
                if piece then
                    local k = Core.key(piece)
                    f[k] = f[k] or {}
                    table.insert(f[k], x)
                    if not t[k] then t[k] = piece end
                end
            end
            for _k, l in pairs(f) do
                table.sort(l, function(a, b) return a.file:lower() < b.file:lower() end)
            end
            idx.files[folder], idx.titles[folder] = f, t
        end
        e._idx = idx
        return idx
    end

    --- The files a part's setlist uses for a piece (the rule of Core.part_files, from the grouped listing):
    -- the part's "Also include" folders first, then its own, the same file (same hash) once.
    local function partFiles(e, part, key)
        local idx = indexOf(e)
        local out, seen = {}, {}
        local sources = {}
        for _i, f in ipairs(part.include or {}) do sources[#sources + 1] = f end
        sources[#sources + 1] = part.folder
        for _i, f in ipairs(sources) do
            for _j, x in ipairs((idx.files[f] or {})[key] or {}) do
                local same = x.hash or (f .. "/" .. x.file)
                if not seen[same] then
                    seen[same] = true
                    out[#out + 1] = { folder = f, file = x.file, size = x.size, hash = x.hash }
                end
            end
        end
        return out
    end
    src.partFiles = partFiles

    --- Is the piece's music on this Kobo for the parts given? "here" (every part that has it), "partial"
    -- (some: the rest listed in the second value), "missing" (none downloaded yet) or "none" (no music in
    -- these parts). check_disk: also ask the storage whether each file is there (building does; opening
    -- doesn't: it trusts Band Sync Tool's record of what it downloaded, which is what made opening slow).
    local function have(e, parts, title, cache, check_disk)
        local key = Core.key(title)
        if cache[key] then return cache[key][1], cache[key][2] end
        local with, ready, lacking = 0, 0, {}
        for _i, p in ipairs(parts) do
            local files = partFiles(e, p, key)
            if #files > 0 then
                with = with + 1
                local all = true
                for _j, f in ipairs(files) do
                    local here = e.files[f.folder .. "/" .. f.file]
                    if not here then all = false
                    elseif check_disk and lfs.attributes(BS.library_path(root, e.id, f.folder, f.file), "mode") ~= "file" then
                        all = false
                    end
                end
                if all then ready = ready + 1 else lacking[#lacking + 1] = p.name end
            end
        end
        local r = with == 0 and "none" or (ready == with and "here" or (ready > 0 and "partial" or "missing"))
        cache[key] = { r, lacking }
        return r, lacking
    end
    src.have = have

    --- (1.3.0) The parts the piece list is made from: the instrument chosen on Band Home when it's in this
    -- ensemble and kept here, else every part this Kobo keeps for it. Making still builds every kept part.
    local function scopeOf(e)
        local kept = myParts(bs, e)
        local inst = this:instrument()
        if inst and inst.ens == e.id then
            for _i, p in ipairs(kept) do
                if p.folder == inst.folder then return { p }, p.name end
            end
        end
        return kept, nil
    end
    local labels = {}
    function src.intro(ens)
        return _("No Wi-Fi needed.")
    end

    function src:load(ens, done)
        local e = by_id[ens.id]
        if not e then return done(nil, _("That ensemble isn't on this Kobo any more.")) end
        local parts, label = scopeOf(e)
        labels[e.id] = label
        local cache = {}
        local setlists = {}
        for _i, s in ipairs(this:get("made", {})) do
            if s.ensemble and s.ensemble.id == e.id then
                table.insert(setlists, { title = s.title, pieces = s.entries, include_title = s.include_title,
                                         include_index = s.include_index, logo = s.logo, label = _("made on this Kobo"), made = true })
            end
        end
        for _i, s in ipairs(e.catalog.setlists or {}) do
            table.insert(setlists, { title = s.title, pieces = s.pieces, include_title = s.include_title,
                                     include_index = s.include_index, logo = s.logo, label = _("band setlist") })
        end
        -- Only pieces this Kobo can put in a setlist: on it for at least one of the parts in scope. The
        -- titles come from the folders those parts use (their own and the ones they include), A-Z.
        local idx = indexOf(e)
        local seen, titles = {}, {}
        for _i, p in ipairs(parts) do
            local sources = {}
            for _j, f in ipairs(p.include or {}) do sources[#sources + 1] = f end
            sources[#sources + 1] = p.folder
            for _j, f in ipairs(sources) do
                for k, t in pairs(idx.titles[f] or {}) do
                    if not seen[k] then seen[k] = true; titles[#titles + 1] = t end
                end
            end
        end
        table.sort(titles, function(a, b) return a:lower() < b:lower() end)
        local pieces, waiting = {}, 0
        for _i, t in ipairs(titles) do
            local h = have(e, parts, t, cache)
            if h == "here" or h == "partial" then pieces[#pieces + 1] = t
            elseif h == "missing" then waiting = waiting + 1 end
        end
        local here_key = {}
        for _i, t in ipairs(pieces) do here_key[Core.key(t)] = true end
        local filters = {}
        for _i, f in ipairs(e.catalog.filters or {}) do
            local items = {}
            for _j, it in ipairs(f.items or {}) do
                if type(it.divider) == "string" or (type(it.piece) == "string" and here_key[Core.key(it.piece)]) then
                    items[#items + 1] = it
                end
            end
            filters[#filters + 1] = { name = f.name, items = items }
        end
        this.waiting = waiting
        done({
            pieces = pieces,
            lengths = e.catalog.lengths or {},
            filters = filters,
            setlists = setlists,
            -- only logos whose pictures are on this Kobo (no Wi-Fi here to fetch the others)
            logos = (function()
                local out = {}
                for _i, lg in ipairs(bs.logosHere and bs:logosHere() or {}) do
                    if lg.path then out[#out + 1] = lg end
                end
                return out
            end)(),
            note = function(title)
                if #parts == 0 then return nil end
                local h, lacking = have(e, parts, title, cache)
                if h == "partial" then return T(_("not for %1"), table.concat(lacking, ", ")) end
            end,
        })
        if waiting > 0 then
            info(waiting == 1
                and T(_("1 of %1's pieces isn't on this Kobo yet, so it isn't listed. Sync with Wi-Fi to get it."), e.name)
                or T(_("%1 of %2's pieces aren't on this Kobo yet, so they aren't listed. Sync with Wi-Fi to get them."),
                     waiting, e.name), 5)
        end
    end

    --- Loading a setlist with pieces this Kobo hasn't got: list them; each gets a page saying so.
    function src:missingText(titles)
        local shown = {}
        for i = 1, math.min(#titles, 12) do shown[i] = "• " .. titles[i] end
        if #titles > 12 then shown[#shown + 1] = T(_("…and %1 more"), #titles - 12) end
        return T(_("These pieces aren't on this Kobo:\n%1\n\nEach gets a “Not on this Kobo yet” page in the setlist you make, unless you take it out (Setlist: reorder or remove). Sync with Wi-Fi to get them."),
                 table.concat(shown, "\n"))
    end

    function src:make(editor, state)
        local e = by_id[state.ensemble.id]
        local parts = e and myParts(bs, e) or {}
        if #parts == 0 then
            return info(_("Choose the parts this Kobo keeps first: Tools → Band Sync Tool → Choose parts."))
        end
        local dir = this:outRoot(bs) .. "/" .. BS.safe_name(e.name) .. "/" .. BS.safe_name(state.title)
        local cache, missing = {}, 0
        for _i, x in ipairs(state.entries) do
            if not Core.is_divider(x) and have(e, parts, x, cache, true) ~= "here" then missing = missing + 1 end
        end
        -- (a piece on this Kobo for only some of the parts counts too: the others get a page)
        local names = {}
        for _i, p in ipairs(parts) do names[#names + 1] = p.name end
        local text = T(_("Make “%1” on this Kobo?\n\nParts: %2.\n\nIt stays on this Kobo: the band website isn't changed."),
                       state.title, table.concat(names, ", "))
        if missing > 0 then
            text = text .. "\n\n" .. (missing == 1
                and _("1 of the pieces isn't on this Kobo (or isn't in your parts): it gets a page saying so.")
                or T(_("%1 of the pieces aren't on this Kobo (or aren't in your parts): each gets a page saying so."), missing))
        end
        local exists = lfs.attributes(dir, "mode") == "directory"
        if exists then
            text = text .. "\n\n" .. T(_("You've already made a setlist called “%1” here: it will be replaced."), state.title)
        end
        UIManager:show(ConfirmBox:new{
            text = text,
            ok_text = exists and _("Replace it") or _("Make it"),
            ok_callback = function() this:makeNow(bs, M, editor, state, e, parts, dir, src.partFiles) end,
        })
    end

    -- My offline setlists: in the ⋯ menu with Band Sync Tool 1.5.0's top bar, else a line on the main screen.
    local function madeItems()
        local made = this:madeList(bs)
        return {{ text = #made > 0 and T(_("My offline setlists (%1)"), #made) or _("My offline setlists"),
                  callback = function() this:showMade(bs, src.editor) end }}
    end
    if M.bssetlist.backToMusic then
        function src:moreItems(editor) src.editor = editor; return madeItems() end
    else
        function src:extraItems(editor) src.editor = editor; return madeItems() end
    end

    -- The site's logos that are on this Kobo (each sync brings them all; Band Sync Tool 1.5.0).
    function src:logoPath(logo)
        return logo and logo.path or nil
    end
    src.about = this:aboutText()

    return src
end

--- Build every part of the setlist (in Trapper, so the screen shows progress).
function Offline:makeNow(bs, M, editor, state, e, parts, dir, partfiles)
    local Core, BS, Make = M.bssetcore, M.bscore, M.bsmake
    local root = bs:root()
    Trapper:wrap(function()
        local ok, err = xpcall(function()
            removeTree(dir)
            util.makePath(dir)
            local json = require("json")
            local made, failed = {}, {}
            for i, p in ipairs(parts) do
                if Trapper:info(T(_("Making %1\n%2 (%3 of %4)"), state.title, p.name, i, #parts)) == false then break end
                local items = {}
                for _j, x in ipairs(state.entries) do
                    if Core.is_divider(x) then
                        table.insert(items, { title = Core.divider_name(x), divider = true })
                    else
                        local files = partfiles(e, p, Core.key(x))
                        if #files == 0 then
                            table.insert(items, { title = x })      -- "Not in the <part> music yet"
                        end
                        for _k, f in ipairs(files) do
                            local path = BS.library_path(root, e.id, f.folder, f.file)
                            if e.files[f.folder .. "/" .. f.file] and lfs.attributes(path, "mode") == "file" then
                                table.insert(items, { title = x, path = path, file = f.file, folder = f.folder,
                                                      size = f.size, hash = f.hash })
                            else
                                table.insert(items, { title = x, missing_text = "Not on this Kobo yet: sync with Wi-Fi to get it" })
                            end
                        end
                    end
                end
                local path = dir .. "/" .. BS.part_file(state.title, p.folder, p.name)
                local res, merr = Make.make{
                    path = path, title = state.title, part = p.name, items = items,
                    include_title = state.include_title, include_index = state.include_index,
                    logo = state.include_title and state.logo_info and state.logo_info.path or nil,
                    lengths = e.catalog.lengths or {}, ensemble = { id = e.id, name = e.name }, folder = p.folder,
                    json_encode = json.encode, made_by = "Band Offline Setlist Builder",
                }
                if res then table.insert(made, { path = path, part = p.name })
                else table.insert(failed, p.name .. ": " .. tostring(merr)) end
            end
            Trapper:clear()
            if #made > 0 then
                local list = self:get("made", {})
                for k = #list, 1, -1 do
                    if list[k].dir == dir then table.remove(list, k) end
                end
                table.insert(list, 1, { ensemble = state.ensemble, title = state.title, entries = state.entries,
                                        include_title = state.include_title, include_index = state.include_index,
                                        logo = state.logo, dir = dir, files = made, made = os.date("%Y-%m-%d %H:%M") })
                self:set("made", list)
                editor:saved()
            end
            local text = #made > 0 and T(_("Made “%1”: %2 in %3."), state.title,
                                          #made == 1 and _("1 part") or T(_("%1 parts"), #made), OUT_DIR) or _("Nothing was made.")
            if #failed > 0 then text = text .. "\n\n" .. _("These couldn't be made:") .. "\n" .. table.concat(failed, "\n") end
            if #made == 0 then return info(text) end
            self:offerOpen(text, made, editor)
            self:refreshFiles()
        end, debug.traceback)
        if not ok then
            logger.warn("Band Offline Setlist Builder:", err)
            Trapper:clear()
            info(T(_("Something went wrong:\n%1"), tostring(err):match("^[^\n]*") or "?"))
        end
    end)
end

--- Refresh the file browser after making or deleting a setlist. Band Sync Tool 1.2.2+ also moves
-- it up if the folder it was showing has just been deleted (going "Up" from there crashed).
function Offline:refreshFiles()
    local bs = self.ui and self.ui.bandsync
    if bs and bs.refreshFiles then return bs:refreshFiles() end
    pcall(function() require("apps/filemanager/filemanager").instance:onRefresh() end)
end

function Offline:openPdf(path, editor)
    if editor then editor:closeAll() end
    UIManager:nextTick(function() require("apps/reader/readerui"):showReader(path) end)
end

function Offline:offerOpen(text, files, editor)
    local dialog
    local buttons = {}
    for _i, f in ipairs(files) do
        table.insert(buttons, {{ text = T(_("Open %1"), f.part), callback = function()
            UIManager:close(dialog); self:openPdf(f.path, editor) end }})
    end
    table.insert(buttons, {{ text = _("Close"), callback = function() UIManager:close(dialog) end }})
    dialog = ButtonDialog:new{ title = text, buttons = buttons }
    UIManager:show(dialog)
end

--- (1.3.1) Delete a setlist made here, given any one of its part files (Band Home's press-and-hold menu): every
-- part of it goes, with KOReader's settings and history for them, and it comes off the My offline setlists list.
-- Returns how many parts were removed (0 when the file isn't in one of our setlist folders).
function Offline:deleteSetlistAt(path)
    local bs = self.ui and self.ui.bandsync
    if not (bs and type(path) == "string") then return 0 end
    local out = self:outRoot(bs) .. "/"
    if path:sub(1, #out) ~= out then return 0 end
    local dir = path:match("^(.*)/[^/]+$")
    if not dir or not dir:sub(#out + 1):match("^[^/]+/[^/]+$") or lfs.attributes(dir, "mode") ~= "directory" then
        return 0
    end
    local n = 0
    for name in lfs.dir(dir) do
        if name:lower():match("%.pdf$") then n = n + 1 end
    end
    removeTree(dir)
    local all = self:get("made", {})
    for k = #all, 1, -1 do if all[k].dir == dir then table.remove(all, k) end end
    self:set("made", all)
    lfs.rmdir(dir:match("^(.*)/[^/]+$"))        -- the ensemble's folder, only if nothing is left in it
    self:refreshFiles()
    return n
end

--- Setlists made here that are still on the Kobo (newest first).
function Offline:madeList(bs)
    local out = {}
    for _i, s in ipairs(self:get("made", {})) do
        if s.dir and lfs.attributes(s.dir, "mode") == "directory" then table.insert(out, s) end
    end
    return out
end

function Offline:showMade(bs, editor)
    local list = self:madeList(bs)
    if #list == 0 then return info(_("You haven't made any setlists on this Kobo yet."), 3) end
    local Editor = require("bssetlist")
    local menu
    local items = {}
    for _i, s in ipairs(list) do
        table.insert(items, {
            text = s.title,
            mandatory = s.ensemble and s.ensemble.name or nil,
            callback = function()
                local dialog
                local buttons = {}
                for _j, f in ipairs(s.files or {}) do
                    if lfs.attributes(f.path, "mode") == "file" then
                        table.insert(buttons, {{ text = T(_("Open %1"), f.part), callback = function()
                            UIManager:close(dialog); UIManager:close(menu); self:openPdf(f.path, editor) end }})
                    end
                end
                table.insert(buttons, {{ text = _("Delete it from this Kobo"), callback = function()
                    UIManager:close(dialog)
                    UIManager:show(ConfirmBox:new{
                        text = T(_("Delete “%1” from this Kobo?\n\nOnly this Kobo's copy: the band's music, the website and your annotations aren't touched."), s.title),
                        ok_text = _("Delete"),
                        ok_callback = function()
                            removeTree(s.dir)
                            local all = self:get("made", {})
                            for k = #all, 1, -1 do if all[k].dir == s.dir then table.remove(all, k) end end
                            self:set("made", all)
                            UIManager:close(menu)
                            if editor then editor:refreshMain() end
                            self:refreshFiles()
                        end,
                    })
                end }})
                table.insert(buttons, {{ text = _("Close"), callback = function() UIManager:close(dialog) end }})
                dialog = ButtonDialog:new{ title = T(_("%1\nmade %2"), s.title, s.made or "?"), buttons = buttons }
                UIManager:show(dialog)
            end,
        })
    end
    menu = Editor.fullMenu(_("My offline setlists"), items)
    UIManager:show(menu)
end

--- (1.4.0) Which setlist a built file belongs to, for Band Home's "Edit a copy…": {ensemble = id, title}
-- for one of the setlists made here, else nil.
function Offline:setlistAt(path)
    local dir = type(path) == "string" and path:match("^(.*)/[^/]+$")
    if not dir then return nil end
    for _i, s in ipairs(self:get("made", {})) do
        if s.dir == dir and s.ensemble and s.title then return { ensemble = s.ensemble.id, title = s.title } end
    end
    return nil
end

--- `preload` = {ensemble = id, title, own} opens the builder filled in from a copy of that setlist.
function Offline:open(preload)
    local bs, M = self:sync()
    if not bs then return info(M) end
    local settings = self.settings
    M.bssetlist.open{
        name = NAME,
        settings = {
            get = function(k, d) local v = settings:readSetting(k); if v == nil then return d end; return v end,
            set = function(k, v) settings:saveSetting(k, v); settings:flush() end,
        },
        source = self:source(bs, M),
        preload = type(preload) == "table" and preload or nil,
    }
end

function Offline:addToMainMenu(menu_items)
    menu_items[MENU_KEY] = {
        text = NAME,
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Make a setlist"), callback = function() self:open() end },
            { text = _("My offline setlists"), callback = function()
                local bs = self:sync()
                if bs then self:showMade(bs) else info(_("This needs Band Sync Tool 0.8.0 or later.")) end
            end },
            { text = _("About"), keep_menu_open = true, callback = function()
                info(self:aboutText())
            end },
        },
    }
end

function Offline:aboutText()
    return T(_("%1 %2\n\nMake your own setlist with no Wi-Fi, from the band's music already on this Kobo, in the parts this Kobo keeps. It stays on this Kobo (in Band Music/%3): the band website isn't changed. Your annotations show on it, as on the band's setlists.\n\nPieces not on this Kobo get a page saying so: sync with Wi-Fi to get them (or turn on Band Sync Tool → Settings → Download the whole library of my parts).\n\nTo make a setlist for the whole band, use Band Online Setlist Builder.\n\n%4"),
                       NAME, self.version or "", OUT_DIR, CREDIT)
end

return Offline
