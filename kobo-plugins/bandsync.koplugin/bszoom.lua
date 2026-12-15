--[[
Band Sync Tool: pinch and spread to zoom (1.7.0, John, 12 Dec 2026).

Setting `pinch_zoom` in settings/bandsync.lua (off unless a player turns it on: Band Sync Tool's
Settings, or the top of Band Home's ⋯ menu). When it's on, in a PDF:
  spread (fingers apart)    the page fills the width; a sheet that is really two portrait pages side
                            by side is shown one page at a time, each filling the width, either way
                            round the device is held; a page turn moves down almost a whole screen,
                            then to the right-hand page, then the next sheet.
  pinch (fingers together)  back to the whole page (the zoom the piece had before the spread).
Remembered per file (KOReader's own per-document zoom), so each setlist keeps its own.

How: zoom mode "pagewidth" plus, on a two-up sheet, a wrapped ReaderZooming.getZoom that zooms so
the wider half fills the width; while zoomed the reader pans down first (zoom_direction_vertical)
with a 5 % overlap. Nothing of KOReader's is changed when the setting is off and no file is zoomed.
Two-up sheets are found as the Web Reader finds them (findGap: a blank strip 35-65 % across, each
half taller than wide), once per page, remembered in the file's settings (`band_zoom_gaps`).
Everything is in pcall: a KOReader without these internals just doesn't zoom.
]]

local logger = require("logger")

local Z = {}

local WIDE = 1.15          -- wider than this × its height = may be two pages
local OVERLAP_V = 5        -- % of a screen kept when a turn moves down the page
-- Saved answers per page. (1.7.1) A new name, so answers from 1.7.0's stricter check are asked again.
local GAPS_KEY = "band_zoom_gaps3"   -- (1.8.2) new key: answers made under the stricter rule are asked again

local function docSettings(ui) return ui and ui.doc_settings end

function Z.zoomed(ui)
    local ds = docSettings(ui)
    return ds and ds:isTrue("band_zoom") or false
end

-- (1.8.1, John, 14 Dec: divider pages were split) The pages of real music in a setlist Band Sync Tool or Band Offline
-- Setlist Builder built: its /BandPieces list (as Band PDF Annotator reads it) gives each piece's first page and page
-- count, dividers and missing pieces flagged; the title and index pages come before the first piece. Only those music
-- pages may be split. A set {[page] = true}, or false for any other PDF (then the picture check alone decides).
local function readInfo(doc, key)
    local mdoc = doc and doc._document
    if not (mdoc and mdoc.ctx and mdoc.doc) then return "" end
    local ffi = require("ffi")
    require("ffi/mupdf_h")
    local W = ffi.loadlib("wrap-mupdf")
    local k = "info:" .. key
    local n = W.fz_lookup_metadata(mdoc.ctx, mdoc.doc, k, nil, 0)
    if not n or n <= 1 then return "" end
    local buf = ffi.new("char[?]", n)
    W.fz_lookup_metadata(mdoc.ctx, mdoc.doc, k, buf, n)
    return ffi.string(buf, n - 1)
end
function Z.musicPages(ui)
    local doc = ui and ui.document
    if not doc then return false end
    if ui._band_music_pages ~= nil and ui._band_music_file == doc.file then return ui._band_music_pages end
    local set = false
    local ok, err = pcall(function()
        local text = readInfo(doc, "BandPieces")
        if text == "" then return end
        local JSON = require("json")
        local map = JSON.decode(text)
        if type(map) ~= "table" or type(map.pieces) ~= "table" then return end
        set = {}
        for _, p in ipairs(map.pieces) do
            if type(p) == "table" and not p.divider and not p.missing and tonumber(p.first) then
                for n = p.first, p.first + (tonumber(p.pages) or 1) - 1 do set[n] = true end
            end
        end
    end)
    if not ok then logger.warn("Band Sync Tool: couldn't read the setlist's page list", err); set = false end
    ui._band_music_pages, ui._band_music_file = set, doc.file
    return set
end

-- The page's gap as a fraction of its width, or 0 (not two pages).
local function findGap(ui, pageno)
    local doc = ui.document
    local dims = doc:getNativePageDimensions(pageno)
    if not dims or dims.w <= dims.h * WIDE then return 0 end
    local zoom = 600 / dims.w
    -- (1.7.1) KOReader 2026.07 added `saturation` before `hinting` (renderPage(pageno, rect, zoom, rotation, gamma,
    -- saturation, hinting)); 1.0 fits both: saturation there, a harmless hint on 2026.03.
    local tile = doc:renderPage(pageno, nil, zoom, 0, 1.0, 1.0)
    local bb = tile and tile.bb
    if not bb then return 0 end
    local W, H = bb:getWidth(), bb:getHeight()
    if W < 50 or H < 20 then return 0 end
    local a, b = math.floor(W * 0.35), math.min(W - 1, math.ceil(W * 0.65))
    local best_x, best_run, run = 0, 0, 0
    local limit = H * 0.02     -- (1.7.1) a page number or a speck in the gap no longer spoils it
    for x = a, b do
        local dark = 0
        for y = 0, H - 1 do
            if bb:getPixel(x, y):getColor8().a < 230 then
                dark = dark + 1
                if dark > limit then break end
            end
        end
        run = dark <= limit and run + 1 or 0
        if run > best_run then best_x, best_run = x, run end
    end
    if best_run < math.max(3, W * 0.008) then return 0 end
    local g = (best_x - (best_run - 1) / 2 + 0.5) / W
    -- each half no more than a little wider than tall (1.8.2: was 5 % taller; a tightly cropped two-page sheet has
    -- near-square halves); the blank strip is the real guard, as real landscape music runs across the middle
    if dims.w * math.max(g, 1 - g) >= dims.h * 1.1 then return 0 end
    return g
end

function Z.gap(ui, pageno)
    local ds = docSettings(ui)
    if not ds or not pageno then return 0 end
    local music = Z.musicPages(ui)
    if music and not music[pageno] then return 0 end   -- title, index, divider or missing page: never split
    local gaps = ds:readSetting(GAPS_KEY) or {}
    local key = tostring(pageno)
    if gaps[key] == nil then
        local ok, g = pcall(findGap, ui, pageno)
        if not ok then
            logger.warn("Band Sync Tool: two-page check failed", g)
            Z.last_error = tostring(g)
            g = 0
            if not Z.error_shown then          -- once a run, so a fault on a device can be reported
                Z.error_shown = true
                pcall(function()
                    local UIManager = require("ui/uimanager")
                    local InfoMessage = require("ui/widget/infomessage")
                    UIManager:show(InfoMessage:new{ text = "Couldn't check whether this sheet is two pages:\n" .. Z.last_error })
                end)
            end
        else
            logger.info("Band Sync Tool: page", pageno, "two pages at", g)
        end
        gaps[key] = math.floor(g * 1000 + 0.5) / 1000
        ds:saveSetting(GAPS_KEY, gaps)
    end
    return gaps[key]
end

-- While zoomed: pan down first, keep 5 % of a screen.
local function panDown(ui, on)
    local z = ui.zooming
    if on then
        if not z.__band_zoom_saved then
            z.__band_zoom_saved = { z.zoom_direction_vertical, z.zoom_bottom_to_top, z.zoom_overlap_h, z.zoom_overlap_v }
        end
        z.zoom_direction_vertical, z.zoom_bottom_to_top, z.zoom_overlap_h, z.zoom_overlap_v = true, false, 0, OVERLAP_V
    elseif z.__band_zoom_saved then
        local s = z.__band_zoom_saved
        z.zoom_direction_vertical, z.zoom_bottom_to_top, z.zoom_overlap_h, z.zoom_overlap_v = s[1], s[2], s[3], s[4]
        z.__band_zoom_saved = nil
    end
end

local function wrapZoom(ui)
    local z = ui.zooming
    if z.__band_zoom_wrapped or type(z.getZoom) ~= "function" then return end
    local orig = z.getZoom
    z.getZoom = function(self, pageno)
        local zoom, zoom_w, zoom_h = orig(self, pageno)
        if self.zoom_mode == "pagewidth" and zoom_w and Z.zoomed(ui) then
            local ok, g = pcall(Z.gap, ui, pageno)
            if ok and g and g > 0 then zoom = zoom_w / math.max(g, 1 - g) end
        end
        return zoom, zoom_w, zoom_h
    end
    z.__band_zoom_wrapped = true
end

function Z.spread(ui)
    local ds = docSettings(ui)
    if not ds then return end
    if not Z.zoomed(ui) then
        ds:saveSetting("band_zoom_prev", ui.zooming.zoom_mode or "page")
        ds:makeTrue("band_zoom")
    end
    wrapZoom(ui)
    panDown(ui, true)
    if ui.zooming.zoom_mode == "pagewidth" then
        ui.zooming.zoom_mode = nil      -- so the same mode is set again (and the page redrawn)
    end
    ui.zooming:setZoomMode("pagewidth", true)
end

function Z.pinch(ui)
    local ds = docSettings(ui)
    if not ds then return end
    local prev = ds:readSetting("band_zoom_prev")
    if prev == nil or prev == "pagewidth" then prev = "page" end
    Z.unzoom(ui)
    ui.zooming:setZoomMode(prev, true)
end

function Z.unzoom(ui)
    local ds = docSettings(ui)
    if ds then
        ds:delSetting("band_zoom")
        ds:delSetting("band_zoom_prev")
    end
    panDown(ui, false)
end

-- Called once per reader (BandSync:init in a ReaderUI showing a PDF-like document).
function Z.attach(plugin)
    local ui = plugin.ui
    if not (ui and ui.document and ui.zooming and ui.registerTouchZones) then return end
    if ui.document.info and ui.document.info.has_pages == false then return end
    wrapZoom(ui)
    local function handler(kind)
        return function(ges)
            if plugin:get("pinch_zoom", false) ~= true then return false end
            local ok, err = pcall(kind == "spread" and Z.spread or Z.pinch, ui)
            if not ok then logger.warn("Band Sync Tool: zoom failed", err) end
            return true
        end
    end
    local all = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }
    ui:registerTouchZones({
        { id = "bandsync_spread", ges = "spread", screen_zone = all, handler = handler("spread"),
          overrides = { "spread_gesture" } },
        { id = "bandsync_pinch", ges = "pinch", screen_zone = all, handler = handler("pinch"),
          overrides = { "pinch_gesture" } },
    })
    pcall(Z.attachKeys, plugin)
    -- A file left zoomed: carry on as it was.
    if ui.registerPostReaderReadyCallback then
        ui:registerPostReaderReadyCallback(function()
            if Z.zoomed(ui) then
                if ui.zooming.zoom_mode == "pagewidth" then
                    pcall(panDown, ui, true)
                    ui.zooming.zoom_mode = nil
                    pcall(ui.zooming.setZoomMode, ui.zooming, "pagewidth", true)
                else
                    Z.unzoom(ui)
                end
            end
        end)
    end
end

-- (1.8.0, John 13 Dec: playing in the rain with touch locked by the top-edge swipe) Setting `hold_zoom`: while touch is
-- locked, a long press (HOLD_SECONDS) on a page button zooms: back = out (whole page), forward = in (width, split).
-- KOReader turns pages on the press, so while locked the plugin takes the page buttons over: a short press turns the
-- page when it's let go. Unlocked, or with the setting off, the buttons are untouched. The notice shows on release,
-- as KOReader closes notices on the repeats a held button sends.
Z.HOLD_SECONDS = 0.8

local function touchLocked()
    local ok, UIManager = pcall(require, "ui/uimanager")
    return ok and UIManager._input_gestures_disabled == true
end

-- 1 = a forward page key, -1 = back, nil = anything else (as ReaderPaging's own key bindings say)
local function pageDir(ui, key)
    local ke = ui.paging and ui.paging.key_events
    if not ke or not key or type(key.match) ~= "function" then return end
    for name, dir in pairs({ GotoNextPage = 1, GotoPrevPage = -1 }) do
        local seq = ke[name]
        if seq and not seq.is_inactive then
            for _, one in ipairs(seq) do
                local ok, hit = pcall(key.match, key, one)
                if ok and hit then return dir end
            end
        end
    end
end

-- KOReader's UIManager:show turns touch back on while a widget is shown (until it closes); a notice mustn't, as the
-- screen is locked against rain, so the lock is put straight back.
local function notify(text)
    pcall(function()
        local UIManager = require("ui/uimanager")
        local Notification = require("ui/widget/notification")
        local was_locked = touchLocked()
        local w = Notification:new{ text = text }
        UIManager:show(w)
        if was_locked and not touchLocked() then
            UIManager:setIgnoreTouchInput(true)
            w._restored_input_gestures = nil
        end
    end)
end

function Z.holdZoom(ui, dir)
    if dir > 0 then
        if Z.zoomed(ui) then return "Already zoomed in" end
        Z.spread(ui)
        return "Zoomed in"
    end
    if not Z.zoomed(ui) then return "Already zoomed out" end
    Z.pinch(ui)
    return "Zoomed out"
end

function Z.attachKeys(plugin)
    local ui = plugin.ui
    local p = ui and ui.paging
    if not p or p.__band_keys or type(p.onKeyPress) ~= "function" then return end
    p.__band_keys = true
    local UIManager = require("ui/uimanager")
    local origPress, origRepeat = p.onKeyPress, p.onKeyRepeat
    local held
    local function active() return plugin:get("hold_zoom", false) == true and touchLocked() end
    p.onKeyPress = function(self, key)
        if not held and active() then
            local dir = pageDir(ui, key)
            if dir then
                local h = { key = key, dir = dir }
                h.timer = function()
                    if held ~= h then return end
                    h.used = true
                    local ok, msg = pcall(Z.holdZoom, ui, dir)
                    h.msg = ok and msg or nil
                    if not ok then logger.warn("Band Sync Tool: hold zoom failed", msg) end
                end
                held = h
                UIManager:scheduleIn(Z.HOLD_SECONDS, h.timer)
                return true
            end
        elseif held and pageDir(ui, key) then
            return true
        end
        return origPress(self, key)
    end
    p.onKeyRepeat = function(self, key)
        if held and pageDir(ui, key) then return true end
        if origRepeat then return origRepeat(self, key) end
    end
    p.onKeyRelease = function(self, key)
        local h = held
        if not h or not pageDir(ui, key) then return end
        held = nil
        UIManager:unschedule(h.timer)
        if h.used then
            if h.msg then notify(h.msg) end
        else
            origPress(self, h.key)
        end
        return true
    end
end

-- Any other zoom chosen (KOReader's own menu) ends ours.
function Z.onZoomModeUpdate(ui, mode)
    if mode and mode ~= "pagewidth" and Z.zoomed(ui) then pcall(Z.unzoom, ui) end
end

return Z
