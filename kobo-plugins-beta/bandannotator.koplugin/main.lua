--[[--
Band PDF Annotator: a player's annotations on the music, on the Kobo. (From JBs PDF Annotator
1.6.1, for Band Music Manager.)

Pen, line, arrow, eraser and undo, drawn with a finger (or a pen) over the open PDF, and
painted over the page whenever it is shown (the PDF itself is never changed). Annotations belong
to the PLAYER (Band Sync Tool's "Who are you?") and to the piece: the exact music file in
the ensemble's library, found from the piece list Band Sync Tool puts inside each setlist
it builds (/BandPieces), or from the library path when a piece is opened on its own. So
they show in every setlist with that piece (a part that includes another folder's music
shares that folder's annotations), and sync with the band website, where the Annotate page
shows and edits the same annotations: "Sync my annotations now", or every Band Sync Tool sync. Annotations
made offline wait on the Kobo and go up at the next sync. Every name used on this Kobo is
synced, except names taken off the band's list.

Any other PDF can be annotated too: annotations are kept on this device by its file name
("named"; pieces of a setlist made by Band Raw PDF Merger by their own file names), or,
for a PDF that already has annotations kept with it alone, in its .sdr settings. Never synced.

On its own: a device without Band Sync Tool signed in to a band website gets none of the
band parts; every PDF is annotated like "any other PDF", with nothing about a band in the
menus or messages. Signing in switches the band parts on by themselves (checked every
few seconds). Annotations made on a band setlist before that are shown in grey ("Show earlier
annotations") and never moved, as other copies of the music may not line up.
]]

local Blitbuffer = require("ffi/blitbuffer")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local lfs = require("libs/libkoreader-lfs")
local T = require("ffi/util").template
local _ = require("gettext")
local N_ = _.ngettext

local AndroidPen = require("bannpen")
local Api = require("bannapi")
local Core = require("banncore")
local PhoneQR = require("bannqr")
local DrawMode = require("banndraw")
local Render = require("bannrender")
local Store = require("bannstore")
local Sync = require("bannsync")
local KOVersion = require("bannversion")

local MENU_KEY = "band_annotator"
local CREDIT = "Band Music Manager · created by John Berry"

-- Kobos with a pen (KOReader model names): Sage, Elipsa, Elipsa 2E, Libra Colour.
local PEN_KOBOS_LIST = { Kobo_cadmus = true, Kobo_europa = true, Kobo_condor = true, Kobo_monza = true }

local Editor = WidgetContainer:extend{
    name = "bandannotator",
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

function Editor:onDispatcherRegisterActions()
    Dispatcher:registerAction("bandannotator_phone", {
        category = "none", event = "BandAnnotatorPhone", title = _("Band PDF Annotator: annotate this piece on your phone"),
        reader = true,
    })
    Dispatcher:registerAction("bandannotator_draw", {
        category = "none", event = "BandAnnotatorDraw", title = _("Band PDF Annotator: draw on this page"),
        reader = true,
    })
end

-- The status bar the setup page asked for (1.1.1): the public setup page (no Band Sync Tool) leaves it
-- as "band_footer"; merged into KOReader's own "footer" here with this KOReader's defaults for
-- anything not given, as Band Sync Tool 1.3.1 does (whichever starts first does it, once). A part
-- "footer" table on a KOReader that has already started crashes its status bar, hence the merge.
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

function Editor:init()
    guardPreviousDoc()
    applyBandFooter()
    placeInToolsMenu()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandannotator.lua")
    self.store = Store
    self.store:init()
    local current = self:getPlayer()
    if current then self:rememberPlayer(current) end
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
    self:checkKOReaderSoon()
end

-- Is this KOReader new enough? (1.4.2) Checked once per run, a few seconds after
-- start, so the message comes after anything shown as KOReader starts.
local koreader_checked = false
function Editor:checkKOReaderSoon()
    if koreader_checked then return end
    koreader_checked = true
    UIManager:scheduleIn(3, function()
        local ok, err = pcall(function() self:checkKOReader() end)
        if not ok then logger.warn("Band PDF Annotator: KOReader version check failed", err) end
    end)
end

function Editor:checkKOReader()
    local ffi = require("ffi")
    local facts = {
        has_loadlib = type(ffi.loadlib) == "function",   -- KOReader 2024.11+
        kobo_pen = Device:isKobo() and PEN_KOBOS_LIST[Device.model] == true,
        has_stylus = Device.input ~= nil and Device.input.registerStylusCallback ~= nil,
    }
    local problem = KOVersion.problem(facts)
    local note = self:getSetting("koreader_note")
    local now = os.time()
    if not KOVersion.shouldShow(problem, note, self.version, now) then return end
    local short
    local okv, Version = pcall(require, "version")
    if okv and Version and Version.getShortVersion then
        local okr, v = pcall(Version.getShortVersion, Version)
        if okr and v and v ~= "unknown" then short = v end
    end
    logger.info("Band PDF Annotator: KOReader", short, "needs updating for", problem)
    self:setSetting("koreader_note", { for_version = self.version, problem = problem, at = now })
    UIManager:show(InfoMessage:new{ text = KOVersion.text(problem, short, self:inBand()) })
end

function Editor:inReader()
    return self.ui and self.ui.document ~= nil and self.view ~= nil
end

function Editor:onReaderReady()
    self.piece_map = nil
    self.simple_map = nil
    self.library_info = nil
    self.file_size = nil
    if self.ui.paging and self.view then
        -- Paints saved annotations over the page every time KOReader draws it.
        local editor = self
        self.view:registerViewModule("bandannotator", {
            paintTo = function(_, bb, x, y) editor:paintOverlay(bb, x, y) end,
        })
    end
    -- Android (Boox etc.): hear when the pen comes near, and its side button (1.1.0).
    -- Never on a Kobo.
    if Device:isAndroid() and AndroidPen.install() then
        AndroidPen.listener = self
    end
    -- Pen touch on the music opens draw mode (1.1.0; off by default on Kobo).
    self:hookReaderPen()
end

function Editor:dropPenListener()
    if AndroidPen.listener == self then AndroidPen.listener = nil end
end

function Editor:onCloseDocument() self:dropPenListener(); self:unhookReaderPen() end
function Editor:onCloseWidget() self:dropPenListener(); self:unhookReaderPen() end

local PEN_KOBOS = PEN_KOBOS_LIST

--- KOReader can hand the pen to plugins (2026.07+).
local function stylusApi()
    local input = Device.input
    return input ~= nil and input.registerStylusCallback ~= nil
end

--- Is "Pen opens drawing" offered on this device? Android: always (hover, and pen
-- touches with a KOReader that reports the pen). Kobo: a pen model (or a pen already
-- seen here) on a KOReader with the stylus API. Other Kobos never see it.
function Editor:penMenuShown()
    if Device:isAndroid() then return true end
    if not stylusApi() then return false end
    return PEN_KOBOS[Device.model] == true or self:getSetting("pen_seen", false) == true
end

--- Does the pen open draw mode? Android: on unless turned off. Kobo: off unless
-- turned on, so Kobos behave as before until someone ticks it.
function Editor:penOpens()
    if not self:penMenuShown() then return false end
    local v = self:getSetting("pen_opens")
    if v == true or v == false then return v end
    return Device:isAndroid()
end

--- Android only (1.4.1): send pen ink to the screen in batches (see banndraw.lua). On
-- unless turned off. Kobos never batch.
function Editor:fastInk()
    return Device:isAndroid() and self:getSetting("fast_ink") ~= false
end

function Editor:setPenOpens(on)
    self:setSetting("pen_opens", on)
    if on then self:hookReaderPen() else self:unhookReaderPen() end
end

--- Could the pen open draw mode right now, with no question or message popping up?
-- Only over a markable music page, with the music itself showing.
function Editor:penMayOpen()
    if not self:penOpens() or self.draw_mode then return false end
    if not self:inReader() or not self.ui.paging or not self:isPdf() then return false end
    if self.view.state and (self.view.state.rotation or 0) ~= 0 then return false end
    -- Only over the music itself: not while a menu or message is open.
    local ok, top = pcall(UIManager.getTopmostVisibleWidget, UIManager)
    if ok and top and top ~= self.ui and top ~= self.ui.dialog then return false end
    local loc = self:locate(self:currentPage())
    if not loc then return false end
    if loc.kind == "none" and loc.reason ~= "player" then return false end -- contents / missing piece
    if (loc.kind == "local" or loc.kind == "named") and self:inBand() then
        -- Not a band setlist: only if annotating it was already agreed (no question pops up).
        if not self:offBandAgreed() then return false end
    end
    return true
end

--- Band device, PDF that isn't a band setlist: may it be annotated without asking?
-- (Agreed before, has annotations already, or a merged setlist from JBs Raw PDF Merger.)
function Editor:offBandAgreed()
    local ds = self.ui.doc_settings
    if self:simpleMap() then return true end
    if ds and (ds:isTrue("bandannotator_local_ok") or self.store:hasLocalAnnotations(ds)) then return true end
    return self.store:namedCount(Core.namedKey(self.ui.document.file)) > 0
end

--- Android: the pen has just come near the screen (no messages: this happens every
-- time the pen comes near).
function Editor:onPenNear()
    if self:penMayOpen() then self:openDrawMode() end
end

--- While reading (draw mode shut), listen for the pen: its first touch on the music
-- opens draw mode. That touch is kept from KOReader (no page turn) and draws nothing.
-- Draw mode takes the pen over while open and hands it back here when it closes.
function Editor:hookReaderPen()
    if self.reader_pen_hooked or not stylusApi() or not self:penOpens() then return end
    if not (self.ui and self.ui.document) then return end
    local input = Device.input
    self.reader_prev_stylus = input.stylus_callback
    self.reader_pen_cb = function(_input, slot)
        local ok, take = pcall(self.onReaderPenSlot, self, slot)
        if not ok then
            logger.warn("Band PDF Annotator: pen while reading:", take)
            return false
        end
        if take then return true end
        if self.reader_prev_stylus then return self.reader_prev_stylus(_input, slot) end
        return false
    end
    input:registerStylusCallback(self.reader_pen_cb)
    self.reader_pen_hooked = true
end

function Editor:unhookReaderPen()
    if not self.reader_pen_hooked then return end
    self.reader_pen_hooked = nil
    self.reader_pen_down = nil
    local input = Device.input
    -- Only undo our own hook (draw mode puts ours back when it closes).
    if input.stylus_callback == self.reader_pen_cb then
        if self.reader_prev_stylus then
            input:registerStylusCallback(self.reader_prev_stylus)
        elseif input.unregisterStylusCallback then
            input:unregisterStylusCallback()
        end
    end
    self.reader_prev_stylus = nil
    self.reader_pen_cb = nil
end

--- One pen frame while reading. True = it's ours (kept from KOReader's gestures).
function Editor:onReaderPenSlot(slot)
    local down = slot.id ~= nil and slot.id >= 0
    if self.reader_pen_down then
        -- The touch that opened draw mode: keep the rest of it, up to the lift.
        if not down then self.reader_pen_down = nil end
        return true
    end
    if not down or not self:penMayOpen() then return false end
    self.reader_pen_down = true
    self:notePen()
    UIManager:nextTick(function()
        if self.draw_mode or not self:penMayOpen() then return end
        self:openDrawMode()
    end)
    return true
end

function Editor:getSetting(key, default)
    local v = self.settings:readSetting(key)
    if v == nil then return default end
    return v
end

function Editor:setSetting(key, value)
    self.settings:saveSetting(key, value)
    self.settings:flush()
end

---------------------------------------------------------------------------
-- Pages
---------------------------------------------------------------------------

--- Raw /BandPieces text from the open PDF's document info ("" if none).
-- KOReader's own metadata call only returns the standard fields, so this asks
-- MuPDF directly for our custom key. info_key: another key ("JBSimplePieces").
local function readPieceMapText(document, info_key)
    info_key = "info:" .. (info_key or "BandPieces")
    local mdoc = document and document._document
    if not (mdoc and mdoc.ctx and mdoc.doc) then return "" end
    local ok, text = pcall(function()
        local ffi = require("ffi")
        require("ffi/mupdf_h")
        local W = ffi.loadlib("wrap-mupdf")
        local n = W.fz_lookup_metadata(mdoc.ctx, mdoc.doc, info_key, nil, 0)
        if not n or n <= 1 then return "" end
        local buf = ffi.new("char[?]", n)
        W.fz_lookup_metadata(mdoc.ctx, mdoc.doc, info_key, buf, n)
        return ffi.string(buf, n - 1)
    end)
    if not ok then
        logger.warn("Band PDF Annotator: could not read the piece map", text)
        return ""
    end
    return text
end

--- The piece map the build put in this PDF (read once per document), or false.
function Editor:pieceMap()
    if self.piece_map == nil then
        local ok, JSON = pcall(require, "json")
        self.piece_map = Core.decodePieceMap(readPieceMapText(self.ui.document), ok and JSON.decode or nil) or false
    end
    return self.piece_map or nil
end

--- The piece list a Raw PDF Merger put in this PDF (read once per document), or nil.
function Editor:simpleMap()
    if self.simple_map == nil then
        local ok, JSON = pcall(require, "json")
        self.simple_map = Core.decodeNamedMap(readPieceMapText(self.ui.document, "JBSimplePieces"),
            ok and JSON.decode or nil) or false
    end
    return self.simple_map or nil
end

--- The open PDF's size in bytes (once per document).
function Editor:fileSize()
    if self.file_size == nil then
        self.file_size = lfs.attributes(self.ui.document.file, "size") or false
    end
    return self.file_size or nil
end

---------------------------------------------------------------------------
-- Player
---------------------------------------------------------------------------

--- Band Sync Tool, if it's installed (it holds the website, this Kobo's key and the name).
function Editor:bandSync()
    local bs = self.ui and self.ui.bandsync
    if type(bs) == "table" and bs.get then return bs end
end

--- The player's name: Band Sync Tool's "Who are you?", shared.
function Editor:getPlayer()
    local bs = self:bandSync()
    local name = bs and bs:get("player")
    if type(name) == "string" and name ~= "" then return name end
end

--- Names chosen on this Kobo at some point (all are synced).
function Editor:usedPlayers()
    local seen, out = {}, {}
    local function add(n)
        if type(n) == "string" and n ~= "" and not seen[n] then
            seen[n] = true
            out[#out + 1] = n
        end
    end
    add(self:getPlayer())
    for _i, n in ipairs(self:getSetting("used_players", {})) do add(n) end
    for _i, n in ipairs(self.store:players()) do add(n) end   -- annotations already here
    return out
end

function Editor:rememberPlayer(name)
    local used = self:getSetting("used_players", {})
    for _i, n in ipairs(used) do
        if n == name then return end
    end
    table.insert(used, name)
    self:setSetting("used_players", used)
end

function Editor:apiConfig()
    local bs = self:bandSync()
    local site, key = bs and bs:get("site"), bs and bs:get("key")
    if type(site) ~= "string" or site == "" or type(key) ~= "string" or key == "" then
        return nil, _("This Kobo isn't signed in to the band website yet. Choose Tools → Band Sync Tool → Sync music now.")
    end
    return { base_url = (site:gsub("/+$", "")), key = key }
end

--- Is this device set up for the band? Yes when Band Sync Tool is signed in to a band
-- website: exactly what syncing needs. Otherwise the Annotator works on its own (see the top
-- of this file). Looked up again every few seconds, so signing in switches it over.
local BAND_CHECK_SECONDS = 5
function Editor:inBand()
    local now = os.time()
    if self.band_known == nil or math.abs(now - (self.band_checked_at or 0)) >= BAND_CHECK_SECONDS then
        self.band_known = self:apiConfig() ~= nil
        self.band_checked_at = now
    end
    return self.band_known
end

--- "Who are you?" (Band Sync Tool's list). done(name) once a name is chosen.
function Editor:choosePlayer(done)
    done = done or function() end
    local bs = self:bandSync()
    if not bs or not bs.choosePlayer then
        UIManager:show(InfoMessage:new{ text = _("Choose your name in Tools → Band Sync Tool first.") })
        return
    end
    bs:choosePlayer(function()
        local name = self:getPlayer()
        if name then
            self:rememberPlayer(name)
            self.changed_warned = {}
            if self:inReader() then UIManager:setDirty(self.ui.dialog, "ui") end
        end
        done(name)
    end)
end

---------------------------------------------------------------------------
-- Syncing annotations
---------------------------------------------------------------------------

--- Sync now (blocking; call inside Trapper with the network up). Returns text for the player.
-- Syncs every name used on this Kobo that's still on the band's list.
-- progress(text) shows status (optional). Used by Band Sync Tool before it downloads music.
--- (1.2.3) Band Sync Tool moved library files the website renamed (same contents, new name): their
-- annotation records follow. moved = { {ens, from = "<folder>/<file>", to = "<folder>/<file>"} }.
function Editor:renamedFiles(moved)
    local map = {}
    for _i, m in ipairs(moved or {}) do
        local ff, fn = tostring(m.from):match("^([^/]+)/(.+)$")
        local tf, tn = tostring(m.to):match("^([^/]+)/(.+)$")
        if ff and tf then map[m.ens .. "|" .. ff .. "|" .. fn] = { folder = tf, file = tn } end
    end
    if not next(map) then return 0 end
    return self.store:moveRecords(function(r)
        return map[tostring(r.ensemble) .. "|" .. tostring(r.folder) .. "|" .. tostring(r.file)]
    end)
end

--- (1.2.3) A rename from the website, passed on by Band Sync Tool 1.6.16 before it syncs annotations:
-- {kind = "player", from, to} or {kind = "folder", ensemble, from, to}. Records, the sync position and the
-- names used here follow, so nothing is sent or kept under the old one.
function Editor:followRename(r)
    local low = function(x) return tostring(x or ""):lower() end
    if r.kind == "player" then
        self.store:moveRecords(function(rec)
            if low(rec.player) == low(r.from) then return { player = r.to } end
        end)
        for _i, n in ipairs(self:getSetting("used_players", {})) do
            if low(n) == low(r.from) then
                local cur = self.settings:readSetting("cursor|" .. n)
                if cur and not self.settings:readSetting("cursor|" .. r.to) then
                    self.settings:saveSetting("cursor|" .. r.to, cur)
                end
                self.settings:delSetting("cursor|" .. n)
            end
        end
        local used, out, seen = self:getSetting("used_players", {}), {}, {}
        for _i, n in ipairs(used) do
            local m = low(n) == low(r.from) and r.to or n
            if not seen[low(m)] then seen[low(m)] = true; out[#out + 1] = m end
        end
        self:setSetting("used_players", out)
    elseif r.kind == "folder" then
        self.store:moveRecords(function(rec)
            if rec.ensemble == r.ensemble and rec.folder == r.from then return { folder = r.to } end
        end)
    end
end

function Editor:syncAnnotationsBlocking(progress)
    -- the latest status is also the text over the moving line while a request is under way (1.2.0)
    local shown = progress or function() end
    progress = function(text) Api.wait_text = text; shown(text) end
    Api.cancelled = false
    local ok, out = pcall(self.syncAnnotationsInner, self, progress)
    Api.wait_text, Api.cancelled = nil, false
    if not ok then error(out, 0) end
    return out
end

function Editor:syncAnnotationsInner(progress)
    local current = self:getPlayer()
    local names = self:usedPlayers()
    if #names == 0 then return _("Annotations: not synced (no name chosen).") end
    local cfg, err = self:apiConfig()
    if not cfg then return T(_("Annotations not synced: %1"), err) end
    progress(_("Checking the band's list of names…"))
    local band, players_err = Api.players(cfg)
    if not band then return T(_("Annotations not synced: %1"), players_err) end
    local current_ok = false
    for _i, n in ipairs(band) do if n == current then current_ok = true end end
    if current and current_ok then self:rememberPlayer(current) end
    if #band > 0 then self:setSetting("players_cache", band) end
    local ok, summary = pcall(Sync.runAll, cfg, names, current, band, self.store, self.settings, progress)
    if not ok then
        logger.warn("Band PDF Annotator: sync failed", summary)
        return _("Annotations not synced: something went wrong. Please try again.")
    end
    self.last_sync = os.time()
    if not summary.err then
        self:setSetting("phone_opened", nil)   -- anything saved on a phone has been fetched
    end
    if self:inReader() then UIManager:setDirty(self.ui.dialog, "ui") end
    local lines = {}
    if summary.synced > 0 or summary.err then lines[#lines + 1] = Sync.describe(summary) end
    if summary.gone_current then
        lines[#lines + 1] = T(_("\"%1\" isn't on the band's list any more. Their annotations are kept but won't sync. Choose who you are to carry on (Band Sync Tool → Who are you)."), current)
    end
    if #lines == 0 then return _("Annotations: nothing to sync.") end
    return table.concat(lines, "\n")
end

--- How many pieces have annotations (or rub-outs) on this Kobo not yet sent to the website, for
-- every name used here.
function Editor:unsentPieces()
    local n = 0
    for _i, name in ipairs(self:usedPlayers()) do
        local _p, _m, unsent = self.store:counts(name)
        n = n + unsent
    end
    return n
end

--- Menu "Sync my annotations now".
function Editor:syncAnnotations()
    if #self:usedPlayers() == 0 then
        return self:choosePlayer(function(name) if name then self:syncAnnotations() end end)
    end
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            Trapper:info(_("Syncing your annotations…"))
            local text = self:syncAnnotationsBlocking(function(t) Trapper:info(t) end)
            Trapper:clear()
            UIManager:show(InfoMessage:new{ text = text, timeout = 4 })
        end)
    end)
end

---------------------------------------------------------------------------
-- Removing other people's annotations from this Kobo (1.3.0)
---------------------------------------------------------------------------

local function notice(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

--- Everyone used on this Kobo except the current name, A–Z.
function Editor:otherPlayers()
    local current, out = self:getPlayer(), {}
    for _i, n in ipairs(self:usedPlayers()) do
        if n ~= current then out[#out + 1] = n end
    end
    table.sort(out, function(a, b) return a:lower() < b:lower() end)
    return out
end

--- "Sam (14 pieces)", "Sam (14 pieces, 2 not sent)", "Sam (no annotations)".
function Editor:otherPlayerLabel(name)
    local pieces, _annotations, unsent = self.store:counts(name)
    if pieces == 0 and unsent == 0 then return T(_("%1 (no annotations)"), name) end
    local what = pieces == 1 and _("1 piece") or T(_("%1 pieces"), pieces)
    if unsent > 0 then what = T(_("%1, %2 not sent"), what, unsent) end
    return T(_("%1 (%2)"), name, what)
end

--- Take names off this Kobo: their records, and the Kobo's memory of them, so the
-- next sync doesn't fetch everything back. Never the current name. The website keeps
-- their annotations; if they choose their name here again, the next sync brings them back.
function Editor:forgetPlayers(names)
    local current = self:getPlayer()
    local gone = {}
    for _i, n in ipairs(names) do
        if n ~= current then gone[n] = true end
    end
    for n in pairs(gone) do
        self.store:forgetPlayer(n)
        self.settings:delSetting("cursor|" .. n)   -- else a later sync would only fetch changes since
    end
    local used, kept = self:getSetting("used_players", {}), {}
    for _i, n in ipairs(used) do
        if not gone[n] then kept[#kept + 1] = n end
    end
    self:setSetting("used_players", kept)   -- also flushes the cursor removal
end

local function nameList(names)
    if #names <= 6 then return table.concat(names, ", ") end
    local first = {}
    for i = 1, 5 do first[i] = names[i] end
    return T(_("%1 and %2 others"), table.concat(first, ", "), #names - 5)
end

--- Names (of `names`) with annotations not yet sent to the website.
function Editor:withUnsent(names)
    local out = {}
    for _i, n in ipairs(names) do
        local _p, _m, unsent = self.store:counts(n)
        if unsent > 0 then out[#out + 1] = n end
    end
    return out
end

function Editor:doForget(names, done)
    self:forgetPlayers(names)
    notice(#names == 1 and T(_("Removed %1's annotations from this Kobo."), names[1])
        or T(_("Removed the annotations of %1 people from this Kobo."), #names), 3)
    if done then done() end
end

--[[--
Menus "Remove everyone else's annotations" / "Remove one person's annotations". Asks first.
Annotations not yet sent to the website would be lost for good, so for those names it
offers to sync first; whoever still has unsent annotations afterwards is asked about
again (remove anyway, or keep them).
]]
function Editor:removePeople(names, done)
    if #names == 0 then return end
    local everyone = #names > 1 or nil
    local text
    if everyone then
        text = T(_("Remove the annotations of %1 other people from this Kobo?\n\n%2\n\nYour own annotations are kept. Their annotations stay on the band website, and come back if they choose their name on this Kobo again."),
            #names, nameList(names))
    else
        local pieces = self.store:counts(names[1])
        text = T(_("Remove %1's annotations from this Kobo?\n\n%2\n\nTheir annotations stay on the band website, and come back if they choose their name on this Kobo again."),
            names[1], pieces == 1 and _("1 piece") or T(_("%1 pieces"), pieces))
    end
    local unsent = self:withUnsent(names)
    if #unsent == 0 then
        UIManager:show(ConfirmBox:new{
            text = text,
            ok_text = _("Remove"),
            ok_callback = function() self:doForget(names, done) end,
        })
        return
    end
    -- Some of them have annotations the website hasn't got yet.
    local dialog
    dialog = ButtonDialog:new{
        title = text .. "\n\n" .. T(_("%1 also drew annotations here that haven't been sent to the website yet. Send them first, so they're not lost?"), nameList(unsent)),
        buttons = {
            {{ text = _("Send first, then remove"), callback = function()
                UIManager:close(dialog)
                self:syncThenRemove(names, done)
            end }},
            {{ text = _("Remove without sending"), callback = function()
                UIManager:close(dialog)
                UIManager:show(ConfirmBox:new{
                    text = T(_("The annotations %1 drew here that haven't been sent will be lost for good. Remove anyway?"), nameList(unsent)),
                    ok_text = _("Remove anyway"),
                    ok_callback = function() self:doForget(names, done) end,
                })
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
end

function Editor:syncThenRemove(names, done)
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            Trapper:info(_("Sending annotations first…"))
            local text = self:syncAnnotationsBlocking(function(t) Trapper:info(t) end)
            Trapper:clear()
            local still, clean = self:withUnsent(names), {}
            local stuck = {}
            for _i, n in ipairs(still) do stuck[n] = true end
            for _i, n in ipairs(names) do
                if not stuck[n] then clean[#clean + 1] = n end
            end
            if #clean > 0 then self:forgetPlayers(clean) end
            if #still == 0 then
                notice(#clean == 1 and T(_("Annotations sent. Removed %1's annotations from this Kobo."), clean[1])
                    or T(_("Annotations sent. Removed the annotations of %1 people from this Kobo."), #clean), 3)
                if done then done() end
                return
            end
            local removed = #clean > 0 and (T(_("Removed: %1."), nameList(clean)) .. "\n\n") or ""
            UIManager:show(ConfirmBox:new{
                text = removed .. T(_("Still not sent to the website: annotations drawn here by %1.\n%2\n\nRemove them anyway? Those annotations will be lost for good."), nameList(still), text),
                ok_text = _("Remove anyway"),
                cancel_text = _("Keep them"),
                ok_callback = function() self:doForget(still, done) end,
                cancel_callback = function() if done then done() end end,
            })
        end)
    end)
end

---------------------------------------------------------------------------
-- Where annotations go
---------------------------------------------------------------------------

--- Where annotations for a page of the open PDF are kept (see Core.resolvePage):
-- setlist music for the current player (loc.key, loc.player; reason "player"
-- if no name is chosen), or this PDF's own settings (kind "local").
function Editor:locate(page)
    if not page or not self.ui.document then return nil end
    -- Band music only on a band device (on its own, it's like any PDF).
    local band = self:inBand()
    local loc = Core.resolvePage(self.ui.document.file, page, band and self:pieceMap() or nil)
    if loc.kind == "local" and band then
        -- A piece opened on its own from Band Sync Tool's library.
        loc = Core.libraryLoc(self:libraryInfo(), page) or loc
    end
    if loc.kind == "local" then
        -- 1.6.0: by file name, so the same PDF shares annotations wherever it is: pieces of a
        -- merged setlist (JBs Raw PDF Merger) by their own file names, any other PDF
        -- by its name. A PDF that already had annotations kept with it alone keeps them so.
        local smap = self:simpleMap()
        if smap then return Core.resolveNamed(smap, page) end
        if self.store:hasLocalAnnotations(self.ui.doc_settings) then
            loc.doc_settings = self.ui.doc_settings
            return loc
        end
        return Core.namedLoc(self.ui.document.file, page, self:fileSize())
    end
    local player = self:getPlayer()
    if loc.kind ~= "none" then
        if not player then return { kind = "none", reason = "player" } end
        loc.player = player
        loc.key = Core.recordKey(player, loc)
    end
    return loc
end

--- The open PDF as a piece of Band Sync Tool's library ({ensemble, folder, file, size, hash}),
-- or nil (looked up once per document).
function Editor:libraryInfo()
    if self.library_info == nil then
        local bs = self:bandSync()
        local info = bs and bs.libraryPiece and bs:libraryPiece(self.ui.document.file) or nil
        self.library_info = type(info) == "table" and info or false
    end
    return self.library_info or nil
end

--- Is the open PDF band music (a setlist Band Sync Tool built, or a piece from its library)?
function Editor:isBandMusic()
    return (Core.mapEnsemble(self:pieceMap()) ~= nil) or self:libraryInfo() ~= nil
end

--- This PDF's own annotations for a page (kept with the PDF on this device, never synced).
function Editor:localLoc(page)
    local loc = Core.resolvePage(self.ui.document.file, page, nil)
    loc.doc_settings = self.ui.doc_settings
    return loc
end

--- The whole PDF's annotations by its file name (1.6.0), for a page.
function Editor:namedWholeLoc(page)
    return Core.namedLoc(self.ui.document.file, page, self:fileSize())
end

--- Band device, band setlist open, and annotations made on it before (on its own): 1.5.0.
-- Those are kept with the PDF (before 1.6.0) or by its file name (1.6.0).
function Editor:hasEarlierAnnotations()
    if not self:inReader() or not self:inBand() or not self:isBandMusic() then return false end
    return self.store:hasLocalAnnotations(self.ui.doc_settings)
        or self.store:namedCount(Core.namedKey(self.ui.document.file)) > 0
end

function Editor:isPdf()
    local file = self.ui.document and self.ui.document.file
    return type(file) == "string" and file:lower():match("%.pdf$") ~= nil
end

--- Can this page be annotated? Returns loc, or nil plus a message for the player.
function Editor:markable(page)
    local loc = self:locate(page)
    if not loc then return nil, _("Nothing to annotate here.") end
    if loc.reason == "player" then
        return nil, _("Choose your name first (Band Sync Tool → Who are you).")
    end
    if loc.kind ~= "none" then return loc end
    if loc.reason == "missing" then
        return nil, _("This page stands in for a missing piece, so there's nothing to annotate.")
    end
    if loc.reason == "front" then
        return nil, _("This is a title, index or divider page. Annotations go on the music pages.")
    end
    return nil, _("This is a title, index or divider page. Annotations go on the music pages.")
end

--- Screen position of a page: page point (px, py) is at (ox + px*zoom, oy + py*zoom).
-- clip = the part of the screen showing that page. nil if the page isn't on screen.
function Editor:pageGeom(page)
    local ok, dims = pcall(function() return self.ui.document:getNativePageDimensions(page) end)
    if not ok or not dims or not dims.w or dims.w <= 0 then return nil end
    local rect = self.view:pageToScreenTransform(page, Geom:new{ x = 0, y = 0, w = dims.w, h = dims.h })
    if not rect or not rect.w or rect.w <= 0 then return nil end
    local area = self.view:getScreenPageArea(page)
    local clip = area and { x = area.x, y = area.y, w = area.w, h = area.h } or nil
    return { ox = rect.x, oy = rect.y, zoom = rect.w / dims.w, clip = clip }
end

---------------------------------------------------------------------------
-- Zoom while drawing (page view only)
---------------------------------------------------------------------------

--- Zoom that fits the whole page on screen (above/below the draw-mode bar while drawing).
function Editor:fitZoom(page)
    local ok, dims = pcall(function() return self.ui.document:getNativePageDimensions(page) end)
    if not ok or not dims or dims.w <= 0 or dims.h <= 0 then return nil end
    local _top, avail = self:pageSpace()
    return math.min(self.view.dimen.w / dims.w, avail / dims.h)
end

--- Is the whole page showing (Fit has nothing to do)?
function Editor:isFitted()
    local state = self.view and self.view.state
    local fit = state and state.page and self:fitZoom(state.page)
    return fit ~= nil and state.zoom ~= nil and math.abs(state.zoom - fit) < 0.001
end

---------------------------------------------------------------------------
-- Keeping the page clear of the draw-mode bar (since 0.7.0)
---------------------------------------------------------------------------
--[[--
While drawing, the bar covers a strip at the bottom (or top) of the screen. As
KOReader does for its own status bar, the page area then stops at the bar: this
view's recalculate is wrapped so the visible part of the page is shortened by the
bar (and starts below it when the bar is at the top). So two-finger drag can bring
every part of the page clear of the bar, at any zoom, and Fit fits the page in the
space left. reserveBar(nil) when draw mode closes puts KOReader's own back.
]]
function Editor:reserveBar(top, height)
    local view = self.view
    if not view then return end
    self.bar_reserve = height and { top = top, h = height } or nil
    if self.bar_reserve and not self.recalc_wrapped then
        local class_recalculate = view.recalculate
        local editor = self
        view.recalculate = function(v, ...)
            class_recalculate(v, ...)
            editor:applyBarReserve(v)
        end
        self.recalc_wrapped = true
    elseif not self.bar_reserve and self.recalc_wrapped then
        rawset(view, "recalculate", nil)
        self.recalc_wrapped = nil
    end
    if self.ui.paging and view.state and view.state.page then view:recalculate() end
end

--- Where the page can go on screen: top y and height (screen px), leaving out
-- KOReader's status bar and, while drawing, the draw-mode bar.
function Editor:pageSpace()
    local v = self.view
    local footer = v.footer
    local footer_h = (v.footer_visible and footer and not (footer.settings and footer.settings.reclaim_height))
        and footer:getHeight() or 0
    local r = self.bar_reserve
    if not r then return 0, v.dimen.h - footer_h end
    if r.top then return r.h, v.dimen.h - footer_h - r.h end
    return 0, v.dimen.h - math.max(footer_h, r.h)   -- a bottom bar covers the status bar
end

function Editor:applyBarReserve(v)
    if not self.bar_reserve or not self.ui.paging or v.page_scroll or not (v.state and v.state.page) or not v.page_area then
        return
    end
    local top, avail = self:pageSpace()
    if avail < 50 then return end
    v.visible_area.h = math.min(v.visible_area.h, avail)
    v.visible_area:offsetWithin(v.page_area, 0, 0)
    v.state.offset.y = top + math.max(0, math.floor((avail - v.visible_area.h) / 2))
    v.ui:handleEvent(Event:new("ViewRecalculate", v.visible_area, v.page_area))
end

--[[--
Show the page at `zoom` (KOReader's "free" zoom). While drawing, the whole page
can be zoomed and panned, margins included: KOReader would otherwise crop free
zoom to the page's ink (bbox), so ReaderZooming:getZoom is overridden on this
document's instance until resetZoom(). The reader's own zoom mode is remembered
(orig_zoom_mode, which is what ReaderZooming saves) and put back afterwards.
]]
function Editor:setFreeZoom(zoom)
    local z = self.ui.zooming
    if not z then return false end
    if not self.free_zoom then
        self.saved_zoom_mode = z.zoom_mode
        self.saved_orig_zoom_mode = z.orig_zoom_mode
        z.orig_zoom_mode = z.orig_zoom_mode or z.zoom_mode
        local class_getZoom = z.getZoom
        local editor = self
        z.getZoom = function(zs, pageno)
            if zs.zoom_mode == "free" and editor.free_zoom then
                zs.view:onBBoxUpdate(nil)
                return editor.free_zoom, editor.free_zoom, editor.free_zoom
            end
            return class_getZoom(zs, pageno)
        end
    end
    self.free_zoom = zoom
    z.zoom = zoom
    if z.zoom_mode ~= "free" then
        self.ui:handleEvent(Event:new("SetZoomMode", "free"))
    else
        z:setZoom()
    end
    return true
end

--- Back to the reader's own zoom mode (Fit button, or leaving draw mode).
function Editor:resetZoom()
    if not self.free_zoom then return end
    local z = self.ui.zooming
    self.free_zoom = nil
    rawset(z, "getZoom", nil)
    z.orig_zoom_mode = self.saved_orig_zoom_mode
    self.ui:handleEvent(Event:new("SetZoomMode", self.saved_zoom_mode or "page"))
    self.saved_zoom_mode, self.saved_orig_zoom_mode = nil, nil
end

function Editor:visiblePages()
    local pages = {}
    if self.view.page_scroll then
        for _, state in ipairs(self.view.page_states or {}) do
            pages[#pages + 1] = state.page
        end
    elseif self.view.state and self.view.state.page then
        pages[1] = self.view.state.page
    end
    return pages
end

function Editor:paintOverlay(bb, x, y)
    if not self.ui.paging or self:getSetting("hide_annotations", false) then return end
    -- 1.5.0: annotations made on a band setlist before this device joined the band, in grey.
    local earlier = self:getSetting("show_earlier", true) and self:hasEarlierAnnotations()
    for _, page in ipairs(self:visiblePages()) do
        local loc = self:locate(page)
        local layers = {}
        if earlier and loc and loc.kind ~= "local" then
            layers[#layers + 1] = { ops = self.store:ops(self:localLoc(page)), color = Blitbuffer.COLOR_DARK_GRAY }
            layers[#layers + 1] = { ops = self.store:ops(self:namedWholeLoc(page)), color = Blitbuffer.COLOR_DARK_GRAY }
        end
        if loc and loc.kind ~= "none" then
            layers[#layers + 1] = { ops = self.store:ops(loc), color = Blitbuffer.COLOR_BLACK }
        end
        local g
        for _, layer in ipairs(layers) do
            if layer.ops and #layer.ops > 0 then
                g = g or self:pageGeom(page)
                if g then
                    local clip = g.clip and { x = g.clip.x + x, y = g.clip.y + y, w = g.clip.w, h = g.clip.h }
                    for _, op in ipairs(layer.ops) do
                        local ok, err = pcall(Render.op, bb, op, g.ox + x, g.oy + y, g.zoom, layer.color, clip)
                        if not ok then logger.warn("Band PDF Annotator: could not draw an annotation", err) end
                    end
                end
            end
        end
    end
end

--- Band device (1.5.0): take the annotations made on this band setlist before off it, for good.
function Editor:removeEarlierAnnotations(done)
    if not self:hasEarlierAnnotations() then return end
    UIManager:show(ConfirmBox:new{
        text = _("Remove the earlier (grey) annotations on this setlist?\n\nThey were drawn before this Kobo was set up for the band, and were only ever on this Kobo, so they'll be gone for good. Your band annotations aren't affected."),
        ok_text = _("Remove"),
        ok_callback = function()
            local ds = self.ui.doc_settings
            ds:delSetting("bandannotator_annotations")
            ds:flush()
            self.store:deleteNamed(Core.namedKey(self.ui.document.file))
            UIManager:setDirty(self.ui.dialog, "ui")
            if done then done() end
        end,
    })
end

---------------------------------------------------------------------------
-- Actions
---------------------------------------------------------------------------

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

function Editor:onBandAnnotatorDraw()
    self:openDrawMode()
    return true
end

function Editor:openDrawMode()
    if not self:inReader() or not self.ui.paging or not self:isPdf() then
        info(_("Band PDF Annotator only works with PDFs."), 3)
        return
    end
    if not Device:isTouchDevice() then
        info(_("Band PDF Annotator needs a touch screen."), 3)
        return
    end
    if self.draw_mode then return end
    if self.view.state and (self.view.state.rotation or 0) ~= 0 then
        info(_("Turn off page rotation before drawing."), 3)
        return
    end
    -- On its own (1.5.0) every PDF's annotations stay with it on this device: nothing to ask.
    local band = self:inBand()
    if band and not self:isBandMusic() then
        -- No piece map: annotations stay on this Kobo. Ask once per file (not for setlists
        -- made by a Raw PDF Merger, whose annotations are kept per piece).
        local ds = self.ui.doc_settings
        if ds and not self:offBandAgreed() then
            UIManager:show(ConfirmBox:new{
                text = _("This PDF isn't one of the band's setlists, so annotations on it are kept on this Kobo only and won't sync.\n\nAnnotate it anyway?"),
                ok_text = _("Annotate anyway"),
                ok_callback = function()
                    ds:makeTrue("bandannotator_local_ok")
                    ds:flush()
                    self:openDrawMode()
                end,
            })
            return
        end
    elseif band and not self:getPlayer() then
        return self:choosePlayer(function(name) if name then self:openDrawMode() end end)
    end
    if band and not self.phone_checked then
        local loc = self:locate(self:currentPage())
        if loc and loc.kind == "piece" then
            local opened = self:getSetting("phone_opened", {})
            if opened[loc.key] then
                return self:checkPhoneFirst(loc, function()
                    self.phone_checked = true
                    self:openDrawMode()
                    self.phone_checked = nil
                end)
            end
        end
    end
    -- A pen touch that opened draw mode (still down) draws nothing.
    self.draw_mode = DrawMode:new{ editor = self, ignore_pen_contact = self.reader_pen_down == true }
    self.reader_pen_down = nil -- draw mode follows that touch to its lift from here
    UIManager:show(self.draw_mode)
    -- Messages a moment later, once the bar is on screen (shown in the same tick,
    -- the dialog's refresh can swallow the bar's).
    UIManager:scheduleIn(0.3, function() self:checkChanged(self:currentPage()) end)
    local intro_key = self:inBand() and "intro_shown" or "intro_shown_alone"
    if not self:getSetting(intro_key, false) then
        self:setSetting(intro_key, true)
        UIManager:scheduleIn(0.3, function()
            info(self:inBand()
                and _("Draw with your finger (or the pen on a Kobo that has one). Tap Done when finished.\n\nYour annotations go to the band website the next time you sync (Band Sync Tool → Sync music now, or Band PDF Annotator → Sync my annotations now).")
                or _("Draw with your finger (or the pen, on a device that has one). Tap Done when finished.\n\nAnnotations are kept on this device by the PDF's file name, so they show wherever that PDF is, including in merged setlists. The PDF itself isn't changed."), 7)
        end)
    end
end

---------------------------------------------------------------------------
-- Annotating one piece on a phone (QR code)
---------------------------------------------------------------------------

local PHONE_HOURS = 12   -- as the website's kobo.PHONE_HOURS

--- The address for annotating `loc` (a "piece") on a phone: the website's /p page with the piece,
-- the name and when it was made, signed with this Kobo's key (HMAC-SHA256 keyed with the
-- SHA-256 of the key; the website keeps that hash). No Wi-Fi needed. nil + message if it can't.
function Editor:phoneLink(loc)
    local bs = self:bandSync()
    local cfg, err = self:apiConfig()
    if not cfg then return nil, err end
    local kobo_id = bs and bs:get("kobo_id")
    if type(kobo_id) ~= "string" or kobo_id == "" then
        return nil, _("This Kobo needs signing in to the band website again first (Band Sync Tool → Settings → Sign out, then Sync music now).")
    end
    local ok, sha2 = pcall(require, "ffi/sha2")
    if not ok or not sha2.hmac or not sha2.sha256 then
        return nil, _("This KOReader is too old to make phone links. Please update KOReader.")
    end
    local made = tostring(os.time() + (tonumber(self:getSetting("clock_offset")) or 0))
    local fields = { kobo_id, loc.ensemble, loc.folder, loc.file, loc.player, made }
    local sig = sha2.hmac(sha2.sha256, sha2.hex_to_bin(sha2.sha256(cfg.key)),
        "bmm-phone-1\n" .. table.concat(fields, "\n")):sub(1, 32)
    local e = Api.url_encode
    return string.format("%s/p?k=%s&e=%s&n=%s&f=%s&p=%s&t=%s&s=%s", cfg.base_url, e(kobo_id), e(loc.ensemble),
        e(loc.folder), e(loc.file), e(loc.player), made, sig)
end

--- Menu "Annotate on your phone": a QR code that opens the piece on this page on a phone.
function Editor:showPhoneQR()
    if not self:inReader() or not self.ui.paging or not self:isPdf() then
        info(_("Band PDF Annotator only works with PDFs."), 3)
        return
    end
    if not self:inBand() then
        info(_("Annotating on a phone needs this Kobo signed in to the band website (Band Sync Tool). You can still draw here."), 5)
        return
    end
    local loc, why = self:markable(self:currentPage())
    if not loc then
        if why and why:find(_("Choose your name"), 1, true) then
            return self:choosePlayer(function(name) if name then self:showPhoneQR() end end)
        end
        info(why, 4)
        return
    end
    if loc.kind ~= "piece" then
        info(_("Only the band's music can be annotated on a phone. Annotations on this PDF stay on this Kobo (you can still draw here)."), 5)
        return
    end
    local record = self.store:get(loc)
    if Core.hasPending(record) then
        UIManager:show(ConfirmBox:new{
            text = T(_("You've drawn annotations on \"%1\" that haven't been sent to the band website yet, so your phone won't show them.\n\nSend them first? (Needs Wi-Fi.)"), loc.title or loc.file),
            ok_text = _("Send first"),
            cancel_text = _("Show the code anyway"),
            ok_callback = function()
                NetworkMgr:runWhenOnline(function()
                    Trapper:wrap(function()
                        Trapper:info(_("Sending your annotations…"))
                        local text = self:syncAnnotationsBlocking(function(t) Trapper:info(t) end)
                        Trapper:clear()
                        if Core.hasPending(self.store:get(loc)) then info(text, 4) end
                        self:showPhoneCode(loc)
                    end)
                end)
            end,
            cancel_callback = function() self:showPhoneCode(loc) end,
        })
        return
    end
    self:showPhoneCode(loc)
end

function Editor:showPhoneCode(loc)
    local link, err = self:phoneLink(loc)
    if not link then
        info(err, 5)
        return
    end
    local opened = self:getSetting("phone_opened", {})
    opened[loc.key] = os.time()
    self:setSetting("phone_opened", opened)
    local widget = PhoneQR:new{
        link = link,
        title = _("Annotate on your phone"),
        details = T(_("%1\n%2"), loc.title or loc.file, loc.player),
        help = T(_("Scan with your phone's camera: it opens this piece for %1, no login needed, for %2 hours.\n\nWhen you've finished, tap Save on the phone, then Get my annotations now here."),
            loc.player, PHONE_HOURS),
        on_sync = function() self:syncAnnotations() end,
        on_close = function()
            info(_("When you've saved your annotations on the phone, bring them to this Kobo with Band PDF Annotator → Sync my annotations now (or Band Sync Tool → Sync music now)."), 6)
        end,
    }
    UIManager:show(widget)
    return widget
end

function Editor:onBandAnnotatorPhone()
    self:showPhoneQR()
    return true
end

--- Before drawing on a piece that was opened on a phone since the last sync: offer to fetch
-- what was saved there first. done() carries on to drawing. Asked once per QR code.
function Editor:checkPhoneFirst(loc, done)
    local opened = self:getSetting("phone_opened", {})
    local at = loc and opened[loc.key]
    if not at or os.time() - at > PHONE_HOURS * 3600 then return done() end
    opened[loc.key] = nil
    self:setSetting("phone_opened", opened)
    UIManager:show(ConfirmBox:new{
        text = T(_("You opened \"%1\" on your phone. Get any annotations you saved there first? (Needs Wi-Fi.)"), loc.title or loc.file),
        ok_text = _("Get them now"),
        cancel_text = _("Not now"),
        ok_callback = function()
            NetworkMgr:runWhenOnline(function()
                Trapper:wrap(function()
                    Trapper:info(_("Getting your annotations…"))
                    local text = self:syncAnnotationsBlocking(function(t) Trapper:info(t) end)
                    Trapper:clear()
                    UIManager:show(InfoMessage:new{ text = text, timeout = 3 })
                    UIManager:scheduleIn(0.5, done)
                end)
            end)
        end,
        cancel_callback = done,
    })
end

--- If the piece on this page has annotations made when its music was different (the
-- librarian replaced the source file), warn once per piece per session.
function Editor:checkChanged(page)
    local loc = page and self:locate(page)
    if loc and loc.kind == "named" then return self:checkNamedChanged(loc) end
    if not loc or loc.kind ~= "piece" or not loc.hash then return end
    local record = self.store:get(loc)
    if not Core.musicChanged(record, loc.hash) then return end
    self.changed_warned = self.changed_warned or {}
    if self.changed_warned[loc.key] then return end
    self.changed_warned[loc.key] = true
    UIManager:show(ConfirmBox:new{
        text = T(_("The music for \"%1\" has changed since you annotated it.\n\nCheck your annotations still line up with the music, and rub out and redraw any that don't."), loc.title or loc.file),
        ok_text = _("I've checked"),
        cancel_text = _("Later"),
        ok_callback = function() self.store:acknowledge(loc) end,
    })
end

--- 1.6.0: annotations kept by file name, made on a file of another size (a different
-- version of that PDF, or another PDF with the same name): say so once per session.
function Editor:checkNamedChanged(loc)
    local record = self.store:get(loc)
    if not Core.namedChanged(record, loc.size) then return end
    self.changed_warned = self.changed_warned or {}
    if self.changed_warned[loc.key] then return end
    self.changed_warned[loc.key] = true
    UIManager:show(ConfirmBox:new{
        text = T(_("\"%1\" has changed since it was annotated (the PDF is a different size).\n\nCheck the annotations still line up, and rub out and redraw any that don't."), loc.title or loc.file),
        ok_text = _("I've checked"),
        cancel_text = _("Later"),
        ok_callback = function() self.store:acknowledge(loc) end,
    })
end

function Editor:currentPage()
    if not self:inReader() then return nil end
    if self.view.page_scroll then
        local pages = self:visiblePages()
        return pages[1]
    end
    return self.view.state and self.view.state.page
end

function Editor:clearThisPage()
    local loc, why = self:markable(self:currentPage())
    if not loc then
        info(why, 3)
        return
    end
    local n = #self.store:ops(loc)
    if n == 0 then
        info(_("There are no annotations on this page."), 2)
        return
    end
    UIManager:show(ConfirmBox:new{
        text = loc.kind == "local"
            and T(_("Remove the %1 annotation(s) on this page?"), n)
            or T(_("Remove your %1 annotation(s) on this page?\n\nThey'll be removed from the website too when you next sync."), n),
        ok_text = _("Remove"),
        ok_callback = function()
            self.store:clearPage(loc)
            UIManager:setDirty(self.ui.dialog, "ui")
        end,
    })
end

function Editor:aboutText()
    if not self:inBand() then
        local lines = { T(_("Band PDF Annotator %1"), self.version or "?"), "",
            _("Draw on any PDF with your finger, or the pen on a device that has one. Annotations are kept on this device by the PDF's file name, so the same PDF shows them wherever it is, including in setlists made by Band Raw PDF Merger. The PDF itself isn't changed. (Renaming a PDF unlinks its annotations.)") }
        if self:inReader() and self.ui.paging then
            local loc = self:locate(self:currentPage())
            if loc and loc.kind ~= "none" then
                table.insert(lines, "")
                table.insert(lines, T(_("This page: page %1 of %2 (%3 annotations)"), loc.page, loc.file, #self.store:ops(loc)))
            end
        end
        table.insert(lines, "")
        table.insert(lines, CREDIT)
        return table.concat(lines, "\n")
    end
    local player = self:getPlayer()
    local lines = { T(_("Band PDF Annotator %1"), self.version or "?"), "" }
    if player then
        local pieces, annotations, unsent = self.store:counts(player)
        table.insert(lines, T(_("%1: %2 annotation(s) on %3 piece(s) on this Kobo."), player, annotations, pieces))
        table.insert(lines, unsent > 0 and T(_("%1 piece(s) with changes not sent yet."), unsent) or _("Everything has been sent."))
    else
        table.insert(lines, _("No name chosen yet."))
    end
    local others = {}
    for _i, n in ipairs(self:usedPlayers()) do
        if n ~= player then others[#others + 1] = n end
    end
    if #others > 0 then
        table.insert(lines, T(_("Also synced on this Kobo: %1"), table.concat(others, ", ")))
    end
    if self:inReader() and self.ui.paging then
        local loc, why = self:markable(self:currentPage())
        table.insert(lines, "")
        if loc and loc.kind == "piece" then
            table.insert(lines, T(_("This page: page %1 of %2\n(part folder %3)"), loc.page, loc.file, loc.folder))
        elseif loc then
            table.insert(lines, T(_("This page: page %1 of %2\n(annotations kept with this PDF on this Kobo only, not synced)"), loc.page, loc.file))
        else
            table.insert(lines, why or "")
        end
    end
    table.insert(lines, "")
    table.insert(lines, CREDIT)
    return table.concat(lines, "\n")
end

--- Fingers draw unless the player turned it off (1.5.0: also on a device with a pen,
-- as most people start without a pen and buy one later; before 1.5.0 a pen turned
-- finger drawing off by itself). While the pen is in use, fingers never draw.
function Editor:fingersDraw()
    local v = self:getSetting("fingers_draw")
    if v == true or v == false then return v end
    return true
end

--- The pen was used (remembered once per Kobo).
function Editor:notePen()
    if self.pen_noted then return end
    self.pen_noted = true
    if not self:getSetting("pen_seen", false) then
        self:setSetting("pen_seen", true)
        self.pen_note_due = self:getSetting("fingers_draw") == nil
    end
end

--- The first time a pen is used, say once how to make only the pen draw.
function Editor:maybeShowPenNote()
    if not self.pen_note_due then return end
    self.pen_note_due = nil
    UIManager:scheduleIn(0.5, function()
        info(_("Pen found. The pen draws, and so do fingers.\n\nIf your hand leaves annotations while you write, untick Tools → Band PDF Annotator → Fingers draw too. Then only the pen draws; fingers still zoom, move the page and press the buttons.\n\nThe eraser end of the pen, or holding a pen button, rubs out."), 10)
    end)
end

function Editor:addToMainMenu(menu_items)
    menu_items[MENU_KEY] = {
        text = _("Band PDF Annotator"),
        sorting_hint = "tools",
        -- Built each time it opens (1.5.0): the band items appear as soon as this device
        -- gets the band setup, with no restart.
        sub_item_table_func = function() return self:menuItems() end,
    }
end

function Editor:menuItems()
    local band = self:inBand()
    local items = {}
    if self:inReader() then
        table.insert(items, {
            text = _("Draw on this page"),
            callback = function() self:openDrawMode() end,
        })
        if band then
            table.insert(items, {
                text = _("Annotate on your phone (QR code)"),
                help_text = _("Shows a QR code that opens the piece on this page on your phone, for your name, without logging in. Annotations saved there come to this Kobo at the next sync."),
                callback = function() self:showPhoneQR() end,
            })
        end
        table.insert(items, {
            text = band and _("Show my annotations") or _("Show annotations"),
            checked_func = function() return not self:getSetting("hide_annotations", false) end,
            callback = function()
                self:setSetting("hide_annotations", not self:getSetting("hide_annotations", false))
                UIManager:setDirty(self.ui.dialog, "ui")
            end,
        })
        table.insert(items, {
            text = _("Fingers draw too"),
            help_text = _("Ticked: fingers draw as well as the pen. If you use a pen and your hand resting on the screen leaves annotations, untick this: then only the pen draws, and fingers still zoom, move the page and press the buttons."),
            checked_func = function() return self:fingersDraw() end,
            callback = function() self:setSetting("fingers_draw", not self:fingersDraw()) end,
        })
        if self:penMenuShown() then
            table.insert(items, {
                text = _("Pen opens drawing"),
                help_text = Device:isAndroid()
                    and _("Bring the pen near the screen (or touch the music with it) and drawing starts on that page, without opening the menu. Turn this off if you'd rather start drawing from the menu or a gesture.")
                    or _("Touch the music with the pen and drawing starts on that page, without opening the menu. That first touch only opens drawing: it doesn't draw or turn the page."),
                checked_func = function() return self:penOpens() end,
                callback = function() self:setPenOpens(not self:penOpens()) end,
            })
        end
        if Device:isAndroid() then
            table.insert(items, {
                text = _("Faster pen drawing"),
                help_text = _("Shows your ink a few times a second in one go, instead of after every tiny movement. On Android every screen update is slow, so this keeps up better. Untick it to compare."),
                checked_func = function() return self:fastInk() end,
                callback = function() self:setSetting("fast_ink", not self:fastInk()) end,
            })
            table.insert(items, {
                text = _("Show drawing speed (testing)"),
                help_text = _("When you tap Done, shows how fast the pen and the screen were while you drew. For testing only."),
                checked_func = function() return self:getSetting("speed_readout", false) == true end,
                callback = function() self:setSetting("speed_readout", not self:getSetting("speed_readout", false)) end,
            })
        end
        if self:hasEarlierAnnotations() then
            -- 1.5.0: annotations drawn on this setlist before the device joined the band.
            table.insert(items, {
                text = _("Show earlier annotations (grey)"),
                help_text = _("Annotations drawn on this setlist before this Kobo was set up for the band. They're kept with this PDF on this Kobo only, never synced, and shown in grey. They can't be changed, as they may not line up with other copies of the music."),
                checked_func = function() return self:getSetting("show_earlier", true) end,
                callback = function()
                    self:setSetting("show_earlier", not self:getSetting("show_earlier", true))
                    UIManager:setDirty(self.ui.dialog, "ui")
                end,
            })
            table.insert(items, {
                text = _("Remove earlier annotations on this setlist"),
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    self:removeEarlierAnnotations(function()
                        if touchmenu_instance then touchmenu_instance:backToUpperMenu() end
                    end)
                end,
            })
        end
        table.insert(items, {
            text = band and _("Remove my annotations on this page") or _("Remove the annotations on this page"),
            keep_menu_open = true,
            callback = function() self:clearThisPage() end,
            separator = true,
        })
    end
    if not band then
        table.insert(items, {
            text = _("About"),
            keep_menu_open = true,
            callback = function() info(self:aboutText()) end,
        })
        return items
    end
    table.insert(items, {
        -- Says how many pieces have annotations waiting to go to the website, if any.
        text_func = function()
            local n = self:unsentPieces()
            if n == 0 then return _("Sync my annotations now") end
            return T(N_("Sync my annotations now (1 piece to send)", "Sync my annotations now (%1 pieces to send)", n), n)
        end,
        callback = function() self:syncAnnotations() end,
    })
    table.insert(items, {
        text_func = function()
            local p = self:getPlayer()
            return p and T(_("Who are you: %1"), p) or _("Who are you: not chosen")
        end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            self:choosePlayer(function()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end)
        end,
    })
    -- 1.3.0: clear other people's annotations off this Kobo (the website keeps them).
    table.insert(items, {
        text = _("Remove everyone else's annotations"),
        help_text = _("Takes the annotations of everyone except you off this Kobo. They stay on the band website, and come back if that person chooses their name on this Kobo again."),
        enabled_func = function() return #self:otherPlayers() > 0 end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            self:removePeople(self:otherPlayers(), function()
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end)
        end,
    })
    table.insert(items, {
        text = _("Remove one person's annotations"),
        enabled_func = function() return #self:otherPlayers() > 0 end,
        sub_item_table_func = function()
            local sub = {}
            for _i, name in ipairs(self:otherPlayers()) do
                sub[#sub + 1] = {
                    text = self:otherPlayerLabel(name),
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        self:removePeople({ name }, function()
                            -- the person's line is gone now: back to the menu above
                            if touchmenu_instance then touchmenu_instance:backToUpperMenu() end
                        end)
                    end,
                }
            end
            return sub
        end,
        separator = true,
    })
    table.insert(items, {
        text = _("About"),
        keep_menu_open = true,
        callback = function() info(self:aboutText()) end,
    })
    return items
end

return Editor
