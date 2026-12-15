--[[--
Band PDF Annotator: draw mode. A see-through layer over the open PDF with a tool bar.

Ink is painted straight onto the screen as the finger moves (quick "fast"
refreshes), and each finished annotation is saved at once. The page itself is drawn by
KOReader underneath; saved annotations are painted on it by the plugin's overlay.

Pen (0.9.0): on KOReader 2026.07+ (Input:registerStylusCallback) a stylus on a Kobo
Sage, Elipsa, Elipsa 2E or Libra Colour comes straight here, apart from finger
touches: the tip draws with the chosen tool; the eraser end, or either pen button
held, rubs out. Pen taps on the bar press its buttons. Palm rejection: once this
Kobo has seen a pen, fingers don't draw (they still zoom, move the page and press
the bar; "Fingers draw too" in the menu turns finger drawing back on), and while
the pen is down, and for a moment after it lifts, every finger touch is ignored.
On older KOReader the pen just acts like a finger, as before.

Android (1.1.0): the same pen path works once KOReader's Android build reports the
pen (nightlies from August 2026). The pen's side button, which KOReader doesn't
pass on there, is read by bannpen.lua: held when a pen stroke starts = rub out.

Android ink (1.4.1): there every screen update, however small, copies KOReader's
whole screen picture into Android's window (framebuffer_android.lua _updateWindow:
~14 MB on a Boox Max Lumi), so updating after every bit of pen movement is slow.
"Faster pen drawing" (on by default, Android only) still paints the ink into the
picture at once but sends it to the screen at most every INK_BATCH_S, as one
update of the changed area. "Show drawing speed (testing)" times it and says, when
drawing is closed, how fast pen points arrive, how long updates take and whether
KOReader drives the e-ink itself. Kobos: unchanged (every move refreshed as before).
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local Device = require("device")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

local okt, ktime = pcall(require, "ui/time")
local function now_s()
    if okt and ktime and ktime.now and ktime.to_s then return ktime.to_s(ktime.now()) end
    return os.time()
end

-- Seconds after the pen lifts during which fingers (a resting palm) are ignored.
local PEN_QUIET = 1.0
-- KOReader's stylus tool types (Input.TOOL_TYPE_*; same numbers as the kernel's).
local TOOL_ERASER = 2
local TOOL_HIGHLIGHTER = 3

local Core = require("banncore")
local AndroidPen = require("bannpen")
local Render = require("bannrender")

-- Android (1.4.1): send ink to the screen at most this often (seconds).
local INK_BATCH_S = 0.04

local INK = Blitbuffer.COLOR_BLACK
local TRAIL = Blitbuffer.COLOR_GRAY

local DrawMode = InputContainer:extend{
    name = "bandannotator_draw",
    editor = nil,        -- the plugin (gives ui, view, store)
    covers_fullscreen = false,
}

function DrawMode:init()
    self.ui = self.editor.ui
    self.view = self.editor.view
    self.tool = self.editor:getSetting("tool", "pen")
    self.size_idx = self.editor:getSetting("size_idx", Core.DEFAULT_SIZE)
    self.bar_top = self.editor:getSetting("bar_top", false)
    self.undo_stack, self.redo_stack = {}, {}

    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local range = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {}
    for name, ges in pairs({
        Touch = "touch", Pan = "pan", PanRelease = "pan_release", Swipe = "swipe",
        MultiSwipe = "multiswipe",
        Tap = "tap", Hold = "hold", HoldPan = "hold_pan", HoldRelease = "hold_release",
    }) do
        self.ges_events[name] = { GestureRange:new{ ges = ges, range = range } }
    end
    if Device:hasKeys() then
        self.key_events = {
            NextPg = { { Device.input.group.PgFwd } },
            PrevPg = { { Device.input.group.PgBack } },
            Done = { { "Back" } },
        }
    end

    -- Start a stroke as soon as the finger moves a little, instead of KOReader's usual
    -- swipe distance (put back when draw mode closes).
    local gd = Device.input and Device.input.gesture_detector
    if gd and gd.PAN_THRESHOLD then
        self.saved_pan_threshold = gd.PAN_THRESHOLD
        gd.PAN_THRESHOLD = math.max(2, Screen:scaleBySize(4))
    end

    self:buildBar()
    -- Keep the page clear of the bar (drag can bring any part of it into view).
    self.editor:reserveBar(self.bar_top, self.bar_rect.h)
    self:hookPen()

    -- Android only (1.4.1): batched ink and the speed readout. Kobos: both off.
    self.batch_ink = Device:isAndroid() and self.editor:fastInk() or false
    self.flush_ink = function() self:flushInk() end
    if Device:isAndroid() and self.editor:getSetting("speed_readout", false) then
        self:startReadout()
    end
end

---------------------------------------------------------------------------
-- Pen (KOReader 2026.07+: raw stylus input, kept apart from fingers)
---------------------------------------------------------------------------

--- Take the pen while draw mode is open (whoever had it before, e.g. Pencil, gets it back).
function DrawMode:hookPen()
    local input = Device.input
    if not (input and input.registerStylusCallback) then return end
    self.prev_stylus = input.stylus_callback
    input:registerStylusCallback(function(_input, slot)
        local ok, dominate = pcall(self.onPenSlot, self, slot)
        if not ok then
            logger.warn("Band PDF Annotator: pen input:", dominate)
            return false
        end
        return dominate
    end)
    self.pen_hooked = true
end

function DrawMode:unhookPen()
    if not self.pen_hooked then return end
    self.pen_hooked = nil
    local input = Device.input
    if self.prev_stylus then
        input:registerStylusCallback(self.prev_stylus)
    elseif input.unregisterStylusCallback then
        input:unregisterStylusCallback()
    end
    self.prev_stylus = nil
end

--- True while draw mode is what's on screen (a message on top gets the pen instead).
function DrawMode:isOnTop()
    local ok, top = pcall(UIManager.getTopmostVisibleWidget, UIManager)
    if not ok or not top then return true end
    return top == self
end

--- Screen position of a stylus slot (its x/y are the panel's; turn them like a touch).
function DrawMode:penPos(slot)
    local ges = { ges = "touch", pos = Geom:new{ x = slot.x or 0, y = slot.y or 0, w = 0, h = 0 } }
    local gd = Device.input and Device.input.gesture_detector
    if gd and gd.adjustGesCoordinate then pcall(gd.adjustGesCoordinate, gd, ges) end
    return ges.pos
end

--- Pen busy: down now, or lifted less than PEN_QUIET seconds ago (palm still resting).
function DrawMode:penBusy()
    local c = self.pen_contact
    if c then
        -- A lift that never arrived (pen taken out of range mid-stroke): give up after a while.
        if now_s() - (c.t or 0) < 5 then return true end
        self.pen_contact = nil
        self.pen_lift_t = now_s()
    end
    return self.pen_lift_t ~= nil and (now_s() - self.pen_lift_t) < PEN_QUIET
end

--- One stylus input frame. Returns true to keep it away from KOReader's gestures.
function DrawMode:onPenSlot(slot)
    if not self:isOnTop() then
        -- A message is on top: it gets the pen. Forget any contact we were following.
        if self.pen_contact then
            self.pen_contact = nil
            self.pen_lift_t = now_s()
        end
        return false
    end
    self.editor:notePen()
    local down = slot.id ~= nil and slot.id >= 0
    if down then
        local pos = self:penPos(slot)
        local rubber = slot.tool == TOOL_ERASER or slot.tool == TOOL_HIGHLIGHTER
            or AndroidPen.side_button   -- Android only (always false on a Kobo)
        local c = self.pen_contact
        if not c and self.ignore_pen_contact then
            -- The pen touch that opened draw mode (1.1.0): follow it, but draw nothing.
            self.ignore_pen_contact = nil
            c = { ignore = true }
            self.pen_contact = c
        elseif not c then
            c = { bar = self:inBar(pos) }
            self.pen_contact = c
            if not c.bar then
                if self.stroke then self:cancelStroke() end   -- a finger stroke in progress
                self:startStroke(pos, rubber and "eraser" or nil, true)
            end
        elseif not c.bar and not c.ignore and self.stroke and self.stroke.by_pen then
            if self.stats then self.stats.frames = self.stats.frames + 1 end
            self:moveStroke(pos)
        end
        c.last = pos
        c.t = now_s()
    else
        -- The opening touch lifted before draw mode saw it move: the next touch draws.
        self.ignore_pen_contact = nil
        local c = self.pen_contact
        if c then
            self.pen_contact = nil
            self.pen_lift_t = now_s()
            if c.ignore then
                -- lifted: the next pen touch draws
            elseif c.bar then
                self:tapBar(c.last)
            elseif self.stroke and self.stroke.by_pen then
                self:endStroke(nil)
            end
            self.editor:maybeShowPenNote()
        end
    end
    return true
end

--- A pen tap on the bar: press the button under it, like a finger tap.
function DrawMode:tapBar(pos)
    if not pos or not self:inBar(pos) then return end
    local ges = { ges = "tap", pos = Geom:new{ x = pos.x, y = pos.y, w = 0, h = 0 } }
    pcall(function() self.bar:handleEvent(Event:new("Gesture", ges)) end)
end

--- Finger strokes: only when fingers draw on this Kobo, and never near pen use.
function DrawMode:fingerMayDraw()
    return not self:penBusy() and self.editor:fingersDraw()
end

-- While the pen is in use, finger and palm touches go nowhere (not even the bar).
function DrawMode:handleEvent(event)
    if event and event.name == "Gesture" and self:penBusy() then return true end
    return InputContainer.handleEvent(self, event)
end

---------------------------------------------------------------------------
-- Tool bar
---------------------------------------------------------------------------

function DrawMode:buildBar()
    local function toolBtn(id, text)
        return {
            text = text,
            font_bold = self.tool == id,
            callback = function() self:setTool(id) end,
        }
    end
    local sizes = { _("Thin"), _("Medium"), _("Thick") }
    local size_row = {}
    for i, label in ipairs(sizes) do
        size_row[#size_row + 1] = {
            text = label,
            font_bold = self.size_idx == i,
            callback = function() self:setSize(i) end,
        }
    end
    local width = Screen:getWidth() - 2 * (Size.border.window + Size.padding.small)
    local buttons = ButtonTable:new{
        width = width,
        shrink_unneeded_width = false,
        show_parent = self,
        buttons = {
            {
                toolBtn("pen", "✎ " .. _("Pen")),
                toolBtn("line", _("Line")),
                toolBtn("arrow", _("Arrow")),
                toolBtn("eraser", _("Eraser")),
                { text = _("Undo"), enabled = #self.undo_stack > 0, callback = function() self:undo() end },
                { text = _("Redo"), enabled = #self.redo_stack > 0, callback = function() self:redo() end },
                { text = _("Fit"), enabled = not self.editor:isFitted(), callback = function() self:fitPage() end },
            },
            {
                size_row[1], size_row[2], size_row[3],
                { text = "◀", callback = function() self:turnPage(-1) end },
                { text = "▶", callback = function() self:turnPage(1) end },
                { text = self.bar_top and "⇩" or "⇧", callback = function() self:moveBar() end },
                { text = _("Done"), font_bold = true, callback = function() self:close() end },
            },
        },
    }
    self.bar = FrameContainer:new{
        bordersize = Size.border.window,
        padding = Size.padding.small,
        margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        buttons,
    }
    self[1] = self.bar
    local size = self.bar:getSize()
    self.bar_rect = Geom:new{
        x = math.floor((Screen:getWidth() - size.w) / 2),
        y = self.bar_top and 0 or (Screen:getHeight() - size.h),
        w = size.w, h = size.h,
    }
end

function DrawMode:paintTo(bb, x, y)
    self.bar:paintTo(bb, x + self.bar_rect.x, y + self.bar_rect.y)
end

--- Rebuild the bar (after a tool/size/undo change) and repaint just the bar.
function DrawMode:refreshBar()
    local old = self.bar_rect
    self:buildBar()
    if old and (old.y ~= self.bar_rect.y) then
        -- The bar moved: the reader has to repaint where it was.
        UIManager:setDirty(self.ui.dialog, "ui")
    else
        UIManager:setDirty(self, "ui", self.bar_rect)
    end
end

function DrawMode:setTool(id)
    self.tool = id
    self.editor:setSetting("tool", id)
    self:refreshBar()
end

function DrawMode:setSize(i)
    self.size_idx = i
    self.editor:setSetting("size_idx", i)
    self:refreshBar()
end

function DrawMode:moveBar()
    self.bar_top = not self.bar_top
    self.editor:setSetting("bar_top", self.bar_top)
    self:refreshBar()
    self.editor:reserveBar(self.bar_top, self.bar_rect.h)
    UIManager:setDirty(self.ui.dialog, "ui")
end

function DrawMode:inBar(pos)
    local r = self.bar_rect
    return r and pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h
end

function DrawMode:turnPage(n)
    self:cancelStroke()
    self.ui:handleEvent(Event:new("GotoViewRel", n))
    UIManager:scheduleIn(0.5, function() self.editor:checkChanged(self.editor:currentPage()) end)
end

function DrawMode:onNextPg() self:turnPage(1) return true end
function DrawMode:onPrevPg() self:turnPage(-1) return true end
function DrawMode:onDone() self:close() return true end

function DrawMode:close()
    self:cancelStroke()
    self:endPan()
    self.editor:reserveBar(nil)
    self.editor:resetZoom()
    UIManager:close(self)
    UIManager:setDirty(self.ui.dialog, "ui")
end

function DrawMode:onCloseWidget()
    self:dropInk()
    if self.stats or self.timed then self:stopReadout() end
    self:unhookPen()
    local gd = Device.input and Device.input.gesture_detector
    if gd and self.saved_pan_threshold then
        gd.PAN_THRESHOLD = self.saved_pan_threshold
        self.saved_pan_threshold = nil
    end
    self:freeBackup()
    if self.editor.bar_reserve then self.editor:reserveBar(nil) end
    self.editor.draw_mode = nil
end

-- Screen rotated/resized: just leave draw mode.
function DrawMode:onSetDimensions() self:close() end

---------------------------------------------------------------------------
-- Strokes
---------------------------------------------------------------------------

function DrawMode:penWidth()
    return Core.PEN_SIZES[self.size_idx] or 3
end

local function refreshRect(rect)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local x, y = math.max(0, rect.x), math.max(0, rect.y)
    local w = math.min(sw, rect.x + rect.w) - x
    local h = math.min(sh, rect.y + rect.h) - y
    if w <= 0 or h <= 0 then return end
    local region = Geom:new{ x = x, y = y, w = w, h = h }
    UIManager:setDirty(nil, function() return "fast", region end)
end

local function union(a, b)
    if not a then return b end
    if not b then return a end
    local x, y = math.min(a.x, b.x), math.min(a.y, b.y)
    return { x = x, y = y, w = math.max(a.x + a.w, b.x + b.w) - x, h = math.max(a.y + a.h, b.y + b.h) - y }
end

--- Show new ink (1.4.1). Kobo, or Android with "Faster pen drawing" off: at once,
-- exactly as before. Android: gathered, then sent as one update (see the top).
function DrawMode:inkRefresh(rect)
    if not self.batch_ink then return refreshRect(rect) end
    self.ink_rect = union(self.ink_rect, rect)
    if not self.ink_due then
        self.ink_due = true
        UIManager:scheduleIn(INK_BATCH_S, self.flush_ink)
    end
end

function DrawMode:flushInk()
    if self.ink_due then
        self.ink_due = false
        UIManager:unschedule(self.flush_ink)
    end
    local rect = self.ink_rect
    self.ink_rect = nil
    if rect then refreshRect(rect) end
end

--- Forget ink waiting to be shown (the whole page is being redrawn anyway).
function DrawMode:dropInk()
    if self.ink_due then
        self.ink_due = false
        UIManager:unschedule(self.flush_ink)
    end
    self.ink_rect = nil
end

---------------------------------------------------------------------------
-- Speed readout (1.4.1, Android, for testing): times screen updates while drawing
---------------------------------------------------------------------------

local function wrapTimed(fb, name, on_time)
    local orig = fb[name]
    if type(orig) ~= "function" then return nil end
    local had = rawget(fb, name)
    rawset(fb, name, function(...)
        local t = now_s()
        local a, b, c = orig(...)
        on_time(now_s() - t)
        return a, b, c
    end)
    return { name = name, had = had }
end

function DrawMode:startReadout()
    local st = { strokes = 0, stroke_s = 0, frames = 0, moves = 0,
                 updates = 0, update_s = 0, copies = 0, copy_s = 0 }
    self.stats = st
    self.timed = {}
    local function keep(w) if w then self.timed[#self.timed + 1] = w end end
    keep(wrapTimed(Screen, "refreshFastImp", function(d) st.updates = st.updates + 1; st.update_s = st.update_s + d end))
    keep(wrapTimed(Screen, "_updateWindow", function(d) st.copies = st.copies + 1; st.copy_s = st.copy_s + d end))
end

function DrawMode:stopReadout()
    for _, w in ipairs(self.timed or {}) do rawset(Screen, w.name, w.had) end
    self.timed = nil
    local st = self.stats
    self.stats = nil
    if not st or st.strokes == 0 or st.stroke_s <= 0 then return end
    local eink, platform, full = "?", "", "?"
    local ok, android = pcall(require, "android")
    if ok and android then
        local ok1, e, p = pcall(function() return android.isEink() end)
        if ok1 then eink, platform = e and _("yes") or _("no"), p and (" (" .. tostring(p) .. ")") or "" end
        local ok2, f = pcall(function() return android.isEinkFull() end)
        if ok2 then full = f and _("yes") or _("no") end
    end
    local function per_s(n) return string.format("%.0f", n / st.stroke_s) end
    local function ms(total, n) return n > 0 and string.format("%.0f", total / n * 1000) or "–" end
    local text = T(_([[Drawing speed (testing)

Strokes: %1 (%2 s of drawing)
Pen points: %3 a second (%4 a second used)
Screen updates: %5 a second, %6 ms each
Copying to the screen: %7 ms each
E-ink: %8%9; KOReader chooses the refresh: %10
Faster pen drawing: %11]]),
        st.strokes, string.format("%.1f", st.stroke_s), per_s(st.frames), per_s(st.moves),
        per_s(st.updates), ms(st.update_s, st.updates), ms(st.copy_s, st.copies),
        eink, platform, full, self.batch_ink and _("on") or _("off"))
    logger.info("Band PDF Annotator speed:", text)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text })
end

function DrawMode:freeBackup()
    if self.backup then
        self.backup:free()
        self.backup = nil
    end
end

--- Page point for a screen point, using the stroke's page geometry.
function DrawMode:toPage(s, sx, sy)
    return Core.round2((sx - s.ox) / s.zoom), Core.round2((sy - s.oy) / s.zoom)
end

--- tool: nil = the bar's tool ("eraser" for the pen's eraser end / buttons); by_pen: a pen stroke.
function DrawMode:startStroke(pos, tool, by_pen)
    self:cancelStroke()
    if self:inBar(pos) then return end
    local hit = self.view:screenToPageTransform({ x = pos.x, y = pos.y })
    if not hit or not hit.page then return end
    local loc, why = self.editor:markable(hit.page)
    if not loc then
        -- Contents page / missing-piece page: say why once per page.
        if self.warned_page ~= hit.page then
            self.warned_page = hit.page
            UIManager:show(require("ui/widget/infomessage"):new{ text = why, timeout = 3 })
        end
        return
    end
    local geom = self.editor:pageGeom(hit.page)
    if not geom then return end
    local s = {
        tool = tool or self.tool, page = hit.page, by_pen = by_pen or nil,
        ox = geom.ox, oy = geom.oy, zoom = geom.zoom, clip = geom.clip,
        w = self:penWidth(),
        start = { pos.x, pos.y }, last = { pos.x, pos.y },
        moved = false,
    }
    local px, py = self:toPage(s, pos.x, pos.y)
    s.pts = { { px, py } }
    self.stroke = s
    if self.stats then s.t0 = now_s() end

    if s.tool == "pen" then
        local r = Render.radius(s.w, s.zoom)
        Render.disc(Screen.bb, pos.x, pos.y, r, INK, s.clip)
        self:inkRefresh(Render.segmentRect(pos.x, pos.y, pos.x, pos.y, r))
    elseif s.tool == "line" or s.tool == "arrow" then
        -- Keep a copy of the screen so the line preview can follow the finger.
        local ok, copy = pcall(function() return Screen.bb:copy() end)
        self.backup = ok and copy or nil
    elseif s.tool == "eraser" then
        s.hits, s.hit_ids = {}, {}
        s.radius_px = math.max(Screen:scaleBySize(Core.ERASER_SIZES[self.size_idx] or 13), 4)
        self:eraseAt(s, pos.x, pos.y)
        Render.disc(Screen.bb, pos.x, pos.y, s.radius_px, TRAIL, s.clip)
        self:inkRefresh(Render.segmentRect(pos.x, pos.y, pos.x, pos.y, s.radius_px))
    end
end

function DrawMode:moveStroke(pos)
    local s = self.stroke
    if not s or not pos then return end
    local x, y = pos.x, pos.y
    if math.abs(x - s.last[1]) < 1 and math.abs(y - s.last[2]) < 1 then return end
    s.moved = true
    if self.stats then self.stats.moves = self.stats.moves + 1 end

    if s.tool == "pen" then
        local r = Render.radius(s.w, s.zoom)
        Render.segment(Screen.bb, s.last[1], s.last[2], x, y, r, INK, s.clip)
        self:inkRefresh(Render.segmentRect(s.last[1], s.last[2], x, y, r))
        local px, py = self:toPage(s, x, y)
        s.pts[#s.pts + 1] = { px, py }
    elseif s.tool == "line" or s.tool == "arrow" then
        local op = self:lineOp(s, x, y)
        local rect = self:opScreenRect(s, op)
        if self.backup and s.preview_rect then
            local r = s.preview_rect
            Screen.bb:blitFrom(self.backup, r.x, r.y, r.x, r.y, r.w, r.h)
        end
        Render.op(Screen.bb, op, s.ox, s.oy, s.zoom, INK, s.clip)
        self:inkRefresh(union(s.preview_rect, rect))
        s.preview_rect = self:clipToScreen(rect)
    elseif s.tool == "eraser" then
        Render.segment(Screen.bb, s.last[1], s.last[2], x, y, s.radius_px, TRAIL, s.clip)
        self:inkRefresh(Render.segmentRect(s.last[1], s.last[2], x, y, s.radius_px))
        for _, p in ipairs(Core.stampPoints(s.last[1], s.last[2], x, y, s.radius_px)) do
            self:eraseAt(s, p[1], p[2])
        end
    end
    s.last = { x, y }
end

function DrawMode:clipToScreen(r)
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local x, y = math.max(0, r.x), math.max(0, r.y)
    return { x = x, y = y, w = math.max(0, math.min(sw, r.x + r.w) - x), h = math.max(0, math.min(sh, r.y + r.h) - y) }
end

function DrawMode:lineOp(s, x, y)
    local ax, ay = self:toPage(s, s.start[1], s.start[2])
    local bx, by = self:toPage(s, x, y)
    return { t = "line", w = s.w, a = { ax, ay }, b = { bx, by }, arrow = (s.tool == "arrow") }
end

--- Screen rectangle covering an annotation (page coords -> screen).
function DrawMode:opScreenRect(s, op)
    local rect
    local r = Render.radius(op.w, s.zoom)
    for _, line in ipairs(Core.opPolylines(op)) do
        for i = 1, #line do
            local a = line[i]
            local b = line[i + 1] or a
            rect = union(rect, Render.segmentRect(s.ox + a[1] * s.zoom, s.oy + a[2] * s.zoom,
                s.ox + b[1] * s.zoom, s.oy + b[2] * s.zoom, r))
        end
    end
    return rect or { x = 0, y = 0, w = 0, h = 0 }
end

function DrawMode:eraseAt(s, sx, sy)
    local px, py = (sx - s.ox) / s.zoom, (sy - s.oy) / s.zoom
    local radius = s.radius_px / s.zoom
    local loc = self.editor:locate(s.page)
    if not loc then return end
    for _, op in ipairs(self.editor.store:ops(loc)) do
        if not s.hit_ids[op.id] and Core.opHit(op, px, py, radius, Render.textWidth) then
            s.hit_ids[op.id] = true
            s.hits[#s.hits + 1] = op
        end
    end
end

function DrawMode:endStroke(pos)
    local s = self.stroke
    if not s then return end
    if pos then self:moveStroke(pos) end
    self.stroke = nil
    self:flushInk()
    if self.stats and s.t0 then
        self.stats.strokes = self.stats.strokes + 1
        self.stats.stroke_s = self.stats.stroke_s + (now_s() - s.t0)
    end
    local loc = self.editor:locate(s.page)
    if not loc then
        self:freeBackup()
        UIManager:setDirty(self.ui.dialog, "ui")
        return
    end

    if s.tool == "pen" then
        local op = { t = "path", id = Core.newId(), w = s.w, c = os.time(),
                     pts = Core.simplify(s.pts, 0.4) }
        self.editor.store:add(loc, op)
        self:pushUndo({ kind = "add", loc = loc, op = op })
    elseif s.tool == "line" or s.tool == "arrow" then
        local op = self:lineOp(s, s.last[1], s.last[2])
        local len = math.sqrt((op.b[1] - op.a[1]) ^ 2 + (op.b[2] - op.a[2]) ^ 2)
        if len >= 3 then
            op.id, op.c = Core.newId(), os.time()
            self.editor.store:add(loc, op)
            self:pushUndo({ kind = "add", loc = loc, op = op })
        elseif s.preview_rect and self.backup then
            local r = s.preview_rect
            Screen.bb:blitFrom(self.backup, r.x, r.y, r.x, r.y, r.w, r.h)
            refreshRect(r)
        end
        self:freeBackup()
    elseif s.tool == "eraser" then
        local items = {}
        for _, op in ipairs(s.hits) do
            local token = self.editor.store:remove(loc, op.id)
            if token then items[#items + 1] = { loc = loc, token = token } end
        end
        if #items > 0 then self:pushUndo({ kind = "remove", items = items }) end
        -- Repaint the page to clear the eraser trail (and the rubbed-out annotations).
        UIManager:setDirty(self.ui.dialog, "ui")
    end
end

--- Drop an unfinished stroke (page turn, close). Ink already shown is repainted away.
function DrawMode:cancelStroke()
    if not self.stroke then return end
    self.stroke = nil
    self:dropInk()
    self:freeBackup()
    UIManager:setDirty(self.ui.dialog, "ui")
end

---------------------------------------------------------------------------
-- Undo / redo (this session only)
---------------------------------------------------------------------------

function DrawMode:pushUndo(action)
    self.undo_stack[#self.undo_stack + 1] = action
    self.redo_stack = {}
    if #self.undo_stack > 200 then table.remove(self.undo_stack, 1) end
    self:refreshBar()
end

local function apply(store, action, reverse)
    if action.kind == "add" then
        if reverse then store:remove(action.loc, action.op.id) else store:add(action.loc, action.op) end
    else
        if reverse then
            -- put rubbed-out annotations back (in reverse order so positions hold)
            for i = #action.items, 1, -1 do
                local it = action.items[i]
                store:restore(it.loc, it.token)
            end
        else
            for _, it in ipairs(action.items) do
                it.token = store:remove(it.loc, it.token.op.id) or it.token
            end
        end
    end
end

function DrawMode:undo()
    local action = table.remove(self.undo_stack)
    if not action then return end
    apply(self.editor.store, action, true)
    self.redo_stack[#self.redo_stack + 1] = action
    self:buildBar()
    UIManager:setDirty(self.ui.dialog, "ui")
end

function DrawMode:redo()
    local action = table.remove(self.redo_stack)
    if not action then return end
    apply(self.editor.store, action, false)
    self.undo_stack[#self.undo_stack + 1] = action
    self:buildBar()
    UIManager:setDirty(self.ui.dialog, "ui")
end

---------------------------------------------------------------------------
-- Gestures
---------------------------------------------------------------------------

-- Finger strokes (a pen stroke is never touched from here).
function DrawMode:fingerStroke()
    return self.stroke and not self.stroke.by_pen
end

function DrawMode:onTouch(_, ges)
    if self:fingerMayDraw() and not self.pen_contact then self:startStroke(ges.pos) end
    return true
end

function DrawMode:onPan(_, ges)
    if self:fingerStroke() then self:moveStroke(ges.pos) end
    return true
end
DrawMode.onHoldPan = DrawMode.onPan

function DrawMode:onPanRelease(_, ges)
    if self:fingerStroke() then self:endStroke(ges.pos) end
    return true
end
DrawMode.onHoldRelease = DrawMode.onPanRelease

function DrawMode:onSwipe(_, ges)
    -- A quick stroke: KOReader reports the lift point separately.
    if self:fingerStroke() then self:endStroke(ges.end_pos) end
    return true
end
DrawMode.onMultiSwipe = DrawMode.onSwipe

function DrawMode:onTap(_, ges)
    -- A tap without movement: a dot with the pen (buttons in the bar handle their own taps).
    if self:fingerStroke() then self:endStroke(nil) end
    return true
end

function DrawMode:onHold()
    return true
end

---------------------------------------------------------------------------
-- Two fingers: pinch/spread to zoom, drag to move around the zoomed page
---------------------------------------------------------------------------

local TWO_FINGER = {
    two_finger_pan = true, two_finger_hold_pan = true, two_finger_swipe = true,
    two_finger_pan_release = true, two_finger_hold_release = true, two_finger_tap = true,
    inward_pan = true, outward_pan = true, pinch = true, spread = true, rotate = true,
}

function DrawMode:canZoom()
    return self.ui.paging and not self.view.page_scroll and self.ui.zooming ~= nil
end

function DrawMode:onTwoFinger(ev)
    -- The first finger may already have started a stroke: drop it.
    if self:fingerStroke() then self:cancelStroke() end
    local g = ev.ges
    if not self:canZoom() then
        if self.view.page_scroll and (g == "two_finger_pan" or g == "two_finger_hold_pan" or g == "two_finger_swipe") then
            -- Continuous view: two-finger drag scrolls the pages (e.g. out from under the bar).
            local rel = ev.relative or (ev.end_pos and ev.pos and { x = ev.end_pos.x - ev.pos.x, y = ev.end_pos.y - ev.pos.y })
            if rel then
                local last = self.scroll_rel_y or 0
                local diff = -(rel.y - last)
                self.scroll_rel_y = (g == "two_finger_swipe") and nil or rel.y
                if diff ~= 0 and self.ui.paging then self.ui.paging:onPanningRel(diff) end
            end
            return
        end
        if g == "two_finger_pan_release" or g == "two_finger_hold_release" then
            self.scroll_rel_y = nil
            return
        end
        if (g == "pinch" or g == "spread" or g == "inward_pan" or g == "outward_pan") and not self.scroll_warned then
            self.scroll_warned = true
            UIManager:show(require("ui/widget/infomessage"):new{
                text = _("Zooming while drawing works in page view, not continuous view."), timeout = 3 })
        end
        return
    end
    if g == "inward_pan" or g == "outward_pan" then
        -- Fingers still moving apart/together: remember, zoom when they lift.
        self.pinch = { start_span = ev.start_span, span = ev.span, pos = ev.pos }
    elseif g == "pinch" or g == "spread" then
        self.pinch = nil
        self:endPan()
        self:zoomAt(ev.start_span, ev.span, ev.pos)
    elseif g == "two_finger_pan" or g == "two_finger_hold_pan" then
        if ev.relative then
            self.panning = true
            self.view:PanningStart(-ev.relative.x, -ev.relative.y)
        end
    elseif g == "two_finger_swipe" then
        if ev.end_pos and ev.pos then
            self.view:PanningStart(-(ev.end_pos.x - ev.pos.x), -(ev.end_pos.y - ev.pos.y))
            self.panning = true
        end
        self:endPan()
    elseif g == "two_finger_pan_release" or g == "two_finger_hold_release" then
        local p = self.pinch
        self.pinch = nil
        self:endPan()
        if p then self:zoomAt(p.start_span, p.span, p.pos) end
    end
end

function DrawMode:endPan()
    if self.panning then
        self.panning = false
        self.view:PanningStop()
    end
end

--- Zoom by end_span/start_span, keeping the page point under `focus` where it is.
function DrawMode:zoomAt(start_span, end_span, focus)
    local state = self.view.state
    local page = state and state.page
    local fit = page and self.editor:fitZoom(page)
    local zoom = Core.pinchZoom(state and state.zoom, start_span, end_span, fit)
    if not zoom then return end
    focus = focus or { x = Screen:getWidth() / 2, y = Screen:getHeight() / 2 }
    local hit = self.view:screenToPageTransform({ x = focus.x, y = focus.y })
    if not self.editor:setFreeZoom(zoom) then return end
    if hit and hit.x then
        local va, off = self.view.visible_area, self.view.state.offset
        self.view:SetZoomCenter(hit.x * zoom - (focus.x - off.x) + va.w / 2,
                                hit.y * zoom - (focus.y - off.y) + va.h / 2)
    end
    self:buildBar()
    UIManager:setDirty(self.ui.dialog, "partial")
end

--- Fit: the whole page in the space the bar leaves.
function DrawMode:fitPage()
    self:cancelStroke()
    self:endPan()
    local page = self.view.state and self.view.state.page
    local fit = page and self.editor:fitZoom(page)
    if fit then self.editor:setFreeZoom(fit) end
    self:buildBar()
    UIManager:setDirty(self.ui.dialog, "partial")
end

-- Two-finger gestures go to zoom/pan; everything else is swallowed so the reader
-- underneath doesn't react while drawing.
function DrawMode:onGesture(ev)
    if ev and TWO_FINGER[ev.ges] then
        self:onTwoFinger(ev)
        return true
    end
    InputContainer.onGesture(self, ev)
    return true
end

logger.dbg("Band PDF Annotator draw mode loaded")
return DrawMode
