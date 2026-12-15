--[[--
Band Home's screen: a top bar, the chosen instrument's setlists and big tiles, laid out for the screen as it
is (landscape first). 1.1.0 (John, 13 Nov 2026): the setlist list replaced Newest setlist / Last opened /
Your music / Getting started.

    ┌───────────────────────────────────────────────────────────────────────┐
    │ logo Band name  [Who are you: Bob] [Instrument: Solo Cornet] [⋯] [✕] │  top bar (portrait: two rows)
    ├───────────────────────────────────────────────────────────────────────┤
    │ ┌───────────────────────────────────┐ ┌──────────────┐                │
    │ │ Solo Cornet: setlists             │ │ Sync         │                │
    │ │ Christmas Concert                 │ └──────────────┘                │
    │ │ Remembrance                       │ ┌──────────────┐                │  the list: two tiles wide,
    │ │ My own setlists                   │ │ Band setlist │                │  two tall (portrait: full
    │ │ Help · Getting started    ◀ 1/2 ▶ │ └──────────────┘                │  width), pages with ◀ ▶
    │ └───────────────────────────────────┘                                 │
    │ ┌──────────┐ ┌──────────┐ ┌──────────┐                                │  the other tiles, 3 a row
    │ │ My own   │ │ Chat     │ │ Switches │                                │  (2 in portrait)
    │ └──────────┘ └──────────┘ └──────────┘                                │
    │   Open this screen any time: top of the screen → treble clef   Kobo 4E2B │
    └───────────────────────────────────────────────────────────────────────┘

HomeScreen:new{ title, get_items = fn(screen) → { wide = {tile, ...}, list = {...}, tiles = {tile, ...},
                bar = {button, ...}, tip, code }, on_more, on_close }
tile = { title = "…", sub = "…" (optional), callback = fn, toggle = true|false (optional: an On/Off switch
instead of the line under the title), switches = { {label, on, callback}, ... } (optional: a tile of
switch rows, each tapped on its own) }; button = { text = "…", callback = fn } (top bar, left of ⋯).
list = { key = "<which instrument>" (its page is remembered while the screen is open), heading = "…",
empty = "…" (shown when there's nothing), rows = { {text, callback} | {text, header = true}, ... } }.
main.lua decides what a tap does (close first or not). Every tap that isn't on a tile is swallowed, so
nothing reaches the file browser or the music underneath. Opens and closes with a flashing refresh (e-ink).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local ImageWidget = require("ui/widget/imagewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Screen = Device.screen

---------------------------------------------------------------------------
-- One tile
---------------------------------------------------------------------------

local Tile = InputContainer:extend{
    width = nil,
    height = nil,
    title = "",
    sub = nil,
    callback = nil,
    title_size = 22,
    screen = nil,         -- the HomeScreen it's on
    toggle = nil,         -- true/false: draw an On / Off switch under the title
    switches = nil,       -- (1.0.2) { {label, on, callback}, ... }: rows of "label  [On|Off]", each tapped on its own
}

--- The On / Off switch: two boxes side by side, the one that's set filled black.
local function switchWidget(on, width, seg_h)
    local seg_w = math.floor(width / 2)
    seg_h = seg_h or Screen:scaleBySize(44)
    local function seg(label, chosen)
        return FrameContainer:new{
            width = seg_w, height = seg_h, padding = 0, margin = 0,
            bordersize = Size.border.thick,
            background = chosen and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
            CenterContainer:new{
                dimen = Geom:new{ w = seg_w - 2 * Size.border.thick, h = seg_h - 2 * Size.border.thick },
                TextWidget:new{
                    text = label, face = Font:getFace("cfont", 20), bold = true,
                    fgcolor = chosen and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
                },
            },
        }
    end
    return HorizontalGroup:new{ seg(_("On"), on == true), seg(_("Off"), on ~= true) }
end

function Tile:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        TapTile = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
    local pad = Size.padding.large
    local inner_w = self.width - 2 * (pad + Size.border.thick)
    local inner_h = self.height - 2 * (pad + Size.border.thick)
    if self.switches then
        self:initSwitches(inner_w, inner_h, pad)
        return
    end
    local group = VerticalGroup:new{ align = "center" }
    -- The title: one line if it fits, else two (a smaller size before it's cut short).
    local title_face = Font:getFace("cfont", self.title_size)
    local title = TextWidget:new{ text = self.title, face = title_face, bold = true, max_width = inner_w }
    if title:isTruncated() then
        title:free()
        title = TextBoxWidget:new{
            text = self.title,
            face = Font:getFace("cfont", math.max(16, self.title_size - 2)),
            bold = true,
            width = inner_w,
            alignment = "center",
            height = math.floor(inner_h * 0.6),
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    end
    table.insert(group, title)
    -- The line under it gets what's left, if that's at least one line.
    local sub_face = Font:getFace("cfont", 16)
    local gap = Size.padding.small
    local left = inner_h - title:getSize().h - gap
    if self.toggle ~= nil then
        table.insert(group, VerticalSpan:new{ width = 2 * gap })
        table.insert(group, switchWidget(self.toggle, math.min(inner_w, Screen:scaleBySize(260))))
    elseif self.sub and self.sub ~= "" and left >= sub_face.size * 1.3 then
        table.insert(group, VerticalSpan:new{ width = gap })
        table.insert(group, TextBoxWidget:new{
            text = self.sub,
            face = sub_face,
            width = inner_w,
            alignment = "center",
            height = left,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        })
    end
    self.frame = FrameContainer:new{
        width = self.width,
        height = self.height,
        padding = pad,
        margin = 0,
        bordersize = Size.border.thick,
        radius = Size.radius.window,
        background = Blitbuffer.COLOR_WHITE,
        CenterContainer:new{
            dimen = Geom:new{ w = inner_w, h = inner_h },
            group,
        },
    }
    self[1] = self.frame
end

--- (1.0.2) A tile of switch rows: "Start on this screen  [On|Off]", "Wi-Fi  [On|Off]", "Light  [On|Off]".
function Tile:initSwitches(inner_w, inner_h, pad)
    local n = #self.switches
    local gap = Size.padding.small
    self.row_h = math.floor((inner_h - (n - 1) * gap) / n)
    local seg_h = math.min(Screen:scaleBySize(40), self.row_h - 2)
    local sw_w = math.min(math.floor(inner_w * 0.38), Screen:scaleBySize(150))
    local label_w = inner_w - sw_w - gap
    local size = 20
    -- one size for every label, the biggest that fits them all on one line
    while size > 12 do
        local fits = true
        for _i, r in ipairs(self.switches) do
            local t = TextWidget:new{ text = r[1], face = Font:getFace("cfont", size), bold = true }
            if t:getSize().w > label_w then fits = false end
            t:free()
        end
        if fits then break end
        size = size - 1
    end
    local group = VerticalGroup:new{ align = "left" }
    for i, r in ipairs(self.switches) do
        if i > 1 then table.insert(group, VerticalSpan:new{ width = gap }) end
        table.insert(group, HorizontalGroup:new{
            align = "center",
            LeftContainer:new{
                dimen = Geom:new{ w = label_w, h = self.row_h },
                TextWidget:new{ text = r[1], face = Font:getFace("cfont", size), bold = true, max_width = label_w },
            },
            HorizontalSpan:new{ width = gap },
            switchWidget(r[2], sw_w, seg_h),
        })
    end
    self.inner_y = pad + Size.border.thick
    self.row_gap = gap
    self.frame = FrameContainer:new{
        width = self.width,
        height = self.height,
        padding = pad,
        margin = 0,
        bordersize = Size.border.thick,
        radius = Size.radius.window,
        background = Blitbuffer.COLOR_WHITE,
        CenterContainer:new{ dimen = Geom:new{ w = inner_w, h = inner_h }, group },
    }
    self[1] = self.frame
end

--- Which switch row a tap at screen y is on (nearest row, so the gaps count too).
function Tile:switchAt(y)
    local rel = y - self.dimen.y - self.inner_y
    local i = math.floor(rel / (self.row_h + self.row_gap)) + 1
    return math.max(1, math.min(#self.switches, i))
end

function Tile:onTapTile(_arg, ges)
    if self.switches then
        if self.tapped or not (ges and ges.pos) then return true end
        self.tapped = true
        local i = self:switchAt(ges.pos.y)
        local d = Geom:new{ x = self.dimen.x, w = self.dimen.w, h = self.row_h + self.row_gap,
            y = self.dimen.y + self.inner_y + (i - 1) * (self.row_h + self.row_gap) - math.floor(self.row_gap / 2) }
        UIManager:widgetInvert(self.frame, d.x, d.y, d.w, d.h)
        UIManager:setDirty(nil, "fast", d)
        UIManager:scheduleIn(0.15, function()
            self.tapped = false
            if self.screen and not self.screen.closing then UIManager:setDirty(self.screen, "ui", self.dimen) end
            local cb = self.switches[i] and self.switches[i][3]
            if cb then
                local ok, err = xpcall(cb, debug.traceback)
                if not ok then logger.warn("Band Home: a switch failed:", err) end
            end
        end)
        return true
    end
    if self.tapped then return true end
    self.tapped = true
    -- A quick dark flash on the tile, so the tap is seen on e-ink, then the action.
    local d = self.dimen
    UIManager:widgetInvert(self.frame, d.x, d.y, d.w, d.h)
    UIManager:setDirty(nil, "fast", d)
    UIManager:scheduleIn(0.15, function()
        self.tapped = false
        -- Put the tile back as it was (unless the action closed the screen).
        if self.screen and not self.screen.closing then UIManager:setDirty(self.screen, "ui", d) end
        if self.callback then
            local ok, err = xpcall(self.callback, debug.traceback)
            if not ok then logger.warn("Band Home: a tile's action failed:", err) end
        end
    end)
    return true
end

---------------------------------------------------------------------------
-- The setlist list (1.1.0): the chosen instrument's setlists, a page at a time
---------------------------------------------------------------------------

local SetList = InputContainer:extend{
    width = nil,
    height = nil,
    list = nil,           -- { heading, empty, rows = { {text, callback} | {text, header = true} } }
    page = 1,
    on_page = nil,        -- fn(page): the page changed (the screen remembers it and draws again)
    screen = nil,
}

function SetList:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        TapList = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldList = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
    }
    local pad = Size.padding.large
    local inner_w = self.width - 2 * (pad + Size.border.thick)
    local inner_h = self.height - 2 * (pad + Size.border.thick)
    self.inner_x = pad + Size.border.thick
    self.inner_y = pad + Size.border.thick
    self.inner_w = inner_w
    local list = self.list or {}
    local rows = list.rows or {}

    local heading = TextWidget:new{ text = list.heading or "", face = Font:getFace("cfont", 18), bold = true,
                                    fgcolor = Blitbuffer.COLOR_DARK_GRAY, max_width = inner_w }
    local head_h = heading:getSize().h + Size.padding.small
    -- rows as big as a finger, smaller only when the list is short of room
    local row_h = math.max(Screen:scaleBySize(36), math.min(Screen:scaleBySize(50),
        math.floor((inner_h - head_h) / math.max(1, math.min(#rows, 6)))))
    local per = math.max(1, math.floor((inner_h - head_h) / row_h))
    -- the pages: { {first, last}, ... }; a heading never ends a page (it goes over with its setlists)
    local spans = {}
    if #rows > per then
        per = math.max(2, math.floor((inner_h - head_h - row_h) / row_h))   -- room for ◀ page ▶
        local i = 1
        while i <= #rows do
            local last = math.min(#rows, i + per - 1)
            if last < #rows and rows[last].header and last > i then last = last - 1 end
            table.insert(spans, { i, last })
            i = last + 1
        end
    else
        spans = { { 1, #rows } }
    end
    local pages = #spans
    self.pages = pages
    self.page = math.max(1, math.min(self.page or 1, pages))
    self.row_h = row_h

    local group = VerticalGroup:new{ align = "left", heading, VerticalSpan:new{ width = Size.padding.small } }
    self.hits = {}         -- { {y0, y1, row} } relative to the inner top
    local y = head_h
    local first, last = spans[self.page][1], spans[self.page][2]
    if #rows == 0 then
        table.insert(group, TextBoxWidget:new{
            text = list.empty or "", face = Font:getFace("cfont", 18), width = inner_w,
            height = inner_h - head_h, height_adjust = true, height_overflow_show_ellipsis = true,
        })
    end
    for i = first, last do
        local r = rows[i]
        local text = TextWidget:new{
            text = r.text or "",
            face = Font:getFace("cfont", r.header and 16 or 21),
            bold = not r.header,
            fgcolor = r.header and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
            max_width = inner_w - Size.padding.default,     -- too long: cut at the end, never the start
        }
        local cell = LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = row_h - Size.line.thin },
            HorizontalGroup:new{ align = "center", HorizontalSpan:new{ width = Size.padding.default }, text } }
        table.insert(group, cell)
        table.insert(group, LineWidget:new{ dimen = Geom:new{ w = inner_w, h = Size.line.thin },
                                            background = Blitbuffer.COLOR_LIGHT_GRAY })
        if not r.header and r.callback then table.insert(self.hits, { y0 = y, y1 = y + row_h, row = r }) end
        y = y + row_h
    end
    local body = VerticalGroup:new{ align = "left", group }
    -- (1.1.2) LeftContainer centres what it holds up and down, so a short list sat lower than the row positions
    -- the taps were worked out from (wrong setlist opened, or nothing, on a phone). Fill the box to the top.
    if pages <= 1 and inner_h - y > 0 then table.insert(body, VerticalSpan:new{ width = inner_h - y }) end
    if pages > 1 then
        local pager_dimen = Geom:new{ w = inner_w, h = row_h }
        local arrow_face = Font:getFace("cfont", 26)
        self.pager_y = inner_h - row_h
        local fill = inner_h - y - row_h
        if fill > 0 then table.insert(body, VerticalSpan:new{ width = fill }) end
        table.insert(body, OverlapGroup:new{
            dimen = pager_dimen,
            LeftContainer:new{ dimen = pager_dimen:copy(), TextWidget:new{ text = "  ◀", face = arrow_face, bold = true,
                fgcolor = self.page > 1 and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY } },
            CenterContainer:new{ dimen = pager_dimen:copy(), TextWidget:new{
                text = T(_("Page %1 of %2"), self.page, pages), face = Font:getFace("cfont", 16),
                fgcolor = Blitbuffer.COLOR_DARK_GRAY } },
            RightContainer:new{ dimen = pager_dimen:copy(), TextWidget:new{ text = "▶  ", face = arrow_face, bold = true,
                fgcolor = self.page < pages and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY } },
        })
    end
    self.frame = FrameContainer:new{
        width = self.width, height = self.height, padding = pad, margin = 0,
        bordersize = Size.border.thick, radius = Size.radius.window, background = Blitbuffer.COLOR_WHITE,
        LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = inner_h }, body },
    }
    self[1] = self.frame
end

function SetList:onTapList(_arg, ges)
    if self.tapped or not (ges and ges.pos) then return true end
    local rx = ges.pos.x - self.dimen.x - self.inner_x
    local ry = ges.pos.y - self.dimen.y - self.inner_y
    -- the page buttons: the left / right thirds of the bottom row
    if self.pages > 1 and ry >= self.pager_y then
        local want = self.page
        if rx < self.inner_w / 3 then want = self.page - 1 elseif rx > self.inner_w * 2 / 3 then want = self.page + 1 end
        if want >= 1 and want <= self.pages and want ~= self.page and self.on_page then self.on_page(want) end
        return true
    end
    for _i, h in ipairs(self.hits) do
        if ry >= h.y0 and ry < h.y1 then
            self.tapped = true
            local d = Geom:new{ x = self.dimen.x + self.inner_x, y = self.dimen.y + self.inner_y + h.y0,
                                w = self.inner_w, h = h.y1 - h.y0 }
            UIManager:widgetInvert(self.frame, d.x, d.y, d.w, d.h)
            UIManager:setDirty(nil, "fast", d)
            UIManager:scheduleIn(0.15, function()
                self.tapped = false
                if self.screen and not self.screen.closing then UIManager:setDirty(self.screen, "ui", d) end
                local ok, err = xpcall(h.row.callback, debug.traceback)
                if not ok then logger.warn("Band Home: opening a setlist failed:", err) end
            end)
            return true
        end
    end
    return true
end

--- (1.4.0) Press and hold on a setlist: its own menu (a row's `hold` function: Open, Delete…).
function SetList:onHoldList(_arg, ges)
    if self.tapped or not (ges and ges.pos) then return true end
    local ry = ges.pos.y - self.dimen.y - self.inner_y
    for _i, h in ipairs(self.hits) do
        if ry >= h.y0 and ry < h.y1 then
            if type(h.row.hold) == "function" then
                local ok, err = xpcall(h.row.hold, debug.traceback)
                if not ok then logger.warn("Band Home: a setlist's menu failed:", err) end
            end
            return true
        end
    end
    return true
end

---------------------------------------------------------------------------
-- The status row (1.2.0): Wi-Fi, light, battery, sync, storage (1.3.5), time. Drawn here (no icon files, no font symbols);
-- the ones with an action are boxed and do it when tapped.
---------------------------------------------------------------------------

local BLACK, GRAY, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_DARK_GRAY, Blitbuffer.COLOR_WHITE

local function dot(bb, x, y, t, c)
    bb:paintRect(math.floor(x - t / 2), math.floor(y - t / 2), t, t, c)
end
local function line(bb, x1, y1, x2, y2, t, c)
    local n = math.max(math.abs(x2 - x1), math.abs(y2 - y1), 1)
    for i = 0, n do dot(bb, x1 + (x2 - x1) * i / n, y1 + (y2 - y1) * i / n, t, c) end
end
-- Round shapes are drawn from rectangles only: bb:paintCircle landed two thirds up the screen on a Kobo Libra (its
-- screen is a rotated view), while paintRect lands where it should everywhere.
local function disc(bb, cx, cy, r, c)
    cx, cy, r = math.floor(cx + 0.5), math.floor(cy + 0.5), math.max(1, math.floor(r))
    for dy = -r, r do
        local w = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        bb:paintRect(cx - w, cy + dy, 2 * w + 1, 1, c)
    end
end
local function ring(bb, cx, cy, r, t, c)
    cx, cy, r, t = math.floor(cx + 0.5), math.floor(cy + 0.5), math.max(2, math.floor(r)), math.max(1, math.floor(t))
    local ri = math.max(0, r - t)
    for dy = -r, r do
        local wo = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
        if math.abs(dy) < ri then
            local wi = math.floor(math.sqrt(ri * ri - dy * dy) + 0.5)
            local seg = wo - wi
            if seg < 1 then seg = 1 end
            bb:paintRect(cx - wo, cy + dy, seg, 1, c)
            bb:paintRect(cx + wo - seg + 1, cy + dy, seg, 1, c)
        else
            bb:paintRect(cx - wo, cy + dy, 2 * wo + 1, 1, c)
        end
    end
end

local Glyph = Widget:extend{ kind = nil, on = true, level = 0, size = 32 }

function Glyph:init()
    self.dimen = Geom:new{ w = self.size, h = self.size }
end

function Glyph:paintTo(bb, x, y)
    local s, k = self.size, self.kind
    local t = math.max(2, math.floor(s / 12))
    local cx, cy = x + s / 2, y + s / 2
    local function slash()
        line(bb, x + 1, y + s - 1, x + s - 1, y + 1, t + 4, WHITE)
        line(bb, x + 1, y + s - 1, x + s - 1, y + 1, t, BLACK)
    end
    if k == "wifi" then
        local c = self.on and BLACK or GRAY
        local bw = math.floor(s / 6)
        local gap = math.floor((s - 4 * bw) / 3)
        for i = 1, 4 do
            local bh = math.floor(s * (0.2 + 0.2 * i))
            bb:paintRect(x + (i - 1) * (bw + gap), y + s - bh, bw, bh, c)
        end
        if not self.on then slash() end
    elseif k == "light" then
        local c = self.on and BLACK or GRAY
        local r = math.floor(s * 0.2)
        if self.on then disc(bb, cx, cy, r, c) else ring(bb, cx, cy, r, t, c) end
        for i = 0, 7 do
            local a = i * math.pi / 4
            line(bb, cx + math.cos(a) * s * 0.34, cy + math.sin(a) * s * 0.34,
                 cx + math.cos(a) * s * 0.5, cy + math.sin(a) * s * 0.5, t, c)
        end
        if not self.on then slash() end
    elseif k == "battery" then
        local bw, bh = math.floor(s * 0.86), math.floor(s * 0.52)
        local by = math.floor(cy - bh / 2)
        bb:paintRect(x, by, bw, t, BLACK); bb:paintRect(x, by + bh - t, bw, t, BLACK)
        bb:paintRect(x, by, t, bh, BLACK); bb:paintRect(x + bw - t, by, t, bh, BLACK)
        bb:paintRect(x + bw, math.floor(cy - s * 0.12), math.max(2, math.floor(s * 0.1)), math.floor(s * 0.24), BLACK)
        local room = bw - 2 * (t + 2)
        local fill = math.max(1, math.floor(room * math.max(0, math.min(100, self.level or 0)) / 100))
        bb:paintRect(x + t + 2, by + t + 2, fill, bh - 2 * (t + 2), BLACK)
    elseif k == "sync" then
        -- a circle with a gap and an arrowhead pointing into it (as in 1.2.0; drawn with the rectangle-based ring)
        local r = math.floor(s * 0.38)
        ring(bb, cx, cy, r, t + 1, BLACK)
        bb:paintRect(math.floor(cx), math.floor(cy - r - t - 1), r + t + 3, math.floor(r * 0.62), WHITE)   -- the gap
        local head_w, head_h = math.floor(s * 0.3), math.floor(s * 0.4)
        for dx = 0, head_w do      -- an arrowhead pointing into the gap
            local hh = math.max(1, math.floor(head_h * (1 - dx / head_w)))
            bb:paintRect(math.floor(cx + dx), math.floor(cy - r - hh / 2), 1, hh, BLACK)
        end
    elseif k == "drive" then
        -- (1.3.5) a drive: a flat box with a strip along the bottom and a light in it
        local bw, bh = s, math.floor(s * 0.62)
        local bx, by = x, math.floor(cy - bh / 2)
        bb:paintRect(bx, by, bw, t, BLACK); bb:paintRect(bx, by + bh - t, bw, t, BLACK)
        bb:paintRect(bx, by, t, bh, BLACK); bb:paintRect(bx + bw - t, by, t, bh, BLACK)
        local sy = by + math.floor(bh * 0.6)
        bb:paintRect(bx, sy, bw, math.max(1, math.floor(t / 2)), BLACK)
        local d = math.max(2, math.floor(s * 0.1))
        bb:paintRect(bx + bw - t - 2 * d, sy + math.floor((by + bh - t - sy - d) / 2) + 1, d, d, BLACK)
    elseif k == "clock" then
        ring(bb, cx, cy, math.floor(s * 0.46), t, BLACK)
        line(bb, cx, cy, cx, cy - s * 0.28, t, BLACK)
        line(bb, cx, cy, cx + s * 0.2, cy + s * 0.1, t, BLACK)
    end
end

--- (1.3.5, John) The battery as a hollow outline with its percentage written inside, so it takes little room
-- and the number is always clear (no fill behind it).
local TextBattery = Widget:extend{ text = "", height = 32, bold = true }

function TextBattery:init()
    local t = math.max(2, math.floor(self.height / 14))
    self.t = t
    local size = 20
    local inner_h = self.height - 2 * t - 2
    while true do
        self.label = TextWidget:new{ text = self.text, face = Font:getFace("cfont", size), bold = self.bold }
        if self.label:getSize().h <= inner_h + 6 or size <= 11 then break end
        self.label:free(); size = size - 1
    end
    self.pad = math.max(4, math.floor(self.height * 0.18))
    self.nub = math.max(3, math.floor(self.height * 0.14))
    self.body_w = self.label:getSize().w + 2 * self.pad + 2 * t
    self.dimen = Geom:new{ w = self.body_w + self.nub, h = self.height }
end

function TextBattery:getSize() return self.dimen end

function TextBattery:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local t, w, h = self.t, self.body_w, self.height
    bb:paintRect(x, y, w, t, BLACK); bb:paintRect(x, y + h - t, w, t, BLACK)
    bb:paintRect(x, y, t, h, BLACK); bb:paintRect(x + w - t, y, t, h, BLACK)
    local nh = math.floor(h * 0.36)
    bb:paintRect(x + w, y + math.floor((h - nh) / 2), self.nub, nh, BLACK)
    local ls = self.label:getSize()
    self.label:paintTo(bb, x + math.floor((w - ls.w) / 2), y + math.floor((h - ls.h) / 2))
end

function TextBattery:free()
    if self.label then self.label:free() end
end

local StatusRow = InputContainer:extend{
    width = nil, height = nil, cells = nil, code = nil, screen = nil,
}

function StatusRow:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = { TapStatus = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } } }
    local gap = Screen:scaleBySize(8)
    local code, code_w = nil, 0
    if self.code then
        code = TextWidget:new{ text = self.code, face = Font:getFace("cfont", 13), fgcolor = GRAY }
        code_w = code:getSize().w + Screen:scaleBySize(16)
    end
    local cells = self.cells or {}
    local compact = self.width < Screen:scaleBySize(560) * 1.0 and true or false
    compact = Screen:getWidth() < Screen:getHeight()   -- portrait: short words
    local n = #cells
    local avail = self.width - code_w - (n - 1) * gap
    local glyph_s = math.floor(self.height * 0.5)
    local bat_h = math.floor(self.height * 0.62)
    -- (1.3.5) each cell as wide as what it shows, the room left shared out evenly; when that doesn't fit,
    -- equal widths with the words shrunk (or the picture dropped) as before
    local function label_of(c) return (compact and c.short) or c.text or "" end
    local function words(c, size) return TextWidget:new{ text = label_of(c), face = Font:getFace("cfont", size), bold = true } end
    local naturals, total = {}, 0
    for i, c in ipairs(cells) do
        local b = c.callback and Size.border.thin or 0
        local w
        if c.kind == "battery" then
            local tb = TextBattery:new{ text = c.inside or "", height = bat_h }
            w = tb:getSize().w
            tb:free()
            if c.outside then
                local tw = TextWidget:new{ text = c.outside, face = Font:getFace("cfont", 18), bold = true }
                w = w + gap + tw:getSize().w
                tw:free()
            end
        else
            local tw = words(c, 20)
            w = glyph_s + gap + tw:getSize().w
            tw:free()
        end
        naturals[i] = w + 2 * b + 2 * gap
        total = total + naturals[i]
    end
    local widths = {}
    if n > 0 and total <= avail then
        local extra = math.floor((avail - total) / n)
        for i = 1, n do widths[i] = naturals[i] + extra end
    else
        for i = 1, n do widths[i] = n > 0 and math.floor(avail / n) or 0 end
    end
    local group = HorizontalGroup:new{ align = "center" }
    self.hits = {}
    local x = 0
    for i, c in ipairs(cells) do
        local cell_w = widths[i]
        local b = c.callback and Size.border.thin or 0
        local inner = HorizontalGroup:new{ align = "center" }
        if c.kind == "battery" then
            table.insert(inner, TextBattery:new{ text = c.inside or "", height = bat_h })
            if c.outside then
                table.insert(inner, HorizontalSpan:new{ width = gap })
                table.insert(inner, TextWidget:new{ text = c.outside, face = Font:getFace("cfont", 18), bold = true,
                                                    max_width = math.max(10, cell_w - naturals[i]) + 0 })
            end
        else
            local label = label_of(c)
            local show_glyph = true
            local room = cell_w - 2 * b - glyph_s - 3 * gap
            local size, text = 20, nil
            local function fit(r)
                size = 20
                while true do
                    text = TextWidget:new{ text = label, face = Font:getFace("cfont", size), bold = true }
                    if text:getSize().w <= r or size <= 12 then break end
                    text:free(); size = size - 1
                end
                return text:getSize().w <= r
            end
            if not fit(room) then
                -- the words matter more than the picture: drop the picture to give them its room
                text:free()
                show_glyph = false
                room = cell_w - 2 * b - 2 * gap
                if not fit(room) then
                    text:free()
                    text = TextWidget:new{ text = label, face = Font:getFace("cfont", 12), bold = true, max_width = math.max(10, room) }
                end
            end
            if show_glyph then
                table.insert(inner, Glyph:new{ kind = c.kind, on = c.on ~= false, level = c.level, size = glyph_s })
                table.insert(inner, HorizontalSpan:new{ width = gap })
            end
            table.insert(inner, text)
        end
        table.insert(group, FrameContainer:new{
            width = cell_w, height = self.height, padding = 0, margin = 0, bordersize = b,
            radius = Size.radius.button, background = WHITE,
            CenterContainer:new{ dimen = Geom:new{ w = cell_w - 2 * b, h = self.height - 2 * b }, inner },
        })
        if c.callback then table.insert(self.hits, { x0 = x, x1 = x + cell_w, cell = c }) end
        x = x + cell_w
        if i < n then table.insert(group, HorizontalSpan:new{ width = gap }); x = x + gap end
    end
    if code then
        table.insert(group, CenterContainer:new{ dimen = Geom:new{ w = code_w, h = self.height }, code })
    end
    self[1] = group
end

function StatusRow:onTapStatus(_arg, ges)
    if self.tapped or not (ges and ges.pos) then return true end
    local rx = ges.pos.x - self.dimen.x
    for _i, h in ipairs(self.hits) do
        if rx >= h.x0 and rx < h.x1 then
            self.tapped = true
            local d = Geom:new{ x = self.dimen.x + h.x0, y = self.dimen.y, w = h.x1 - h.x0, h = self.dimen.h }
            UIManager:widgetInvert(self[1], d.x, d.y, d.w, d.h)
            UIManager:setDirty(nil, "fast", d)
            UIManager:scheduleIn(0.15, function()
                self.tapped = false
                if self.screen and not self.screen.closing then UIManager:setDirty(self.screen, "ui", d) end
                local ok, err = xpcall(h.cell.callback, debug.traceback)
                if not ok then logger.warn("Band Home: a status icon's action failed:", err) end
            end)
            return true
        end
    end
    return true
end

---------------------------------------------------------------------------
-- The screen
---------------------------------------------------------------------------

local HomeScreen = InputContainer:extend{
    name = "bandhome_screen",
    title = "",
    get_items = nil,
    on_more = nil,
    on_close = nil,       -- called after the screen has gone
    covers_fullscreen = true,
}

function HomeScreen:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    local everywhere = GestureRange:new{ ges = "tap", range = self.dimen }
    self.ges_events = {
        AnyTap = { everywhere },
        AnySwipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        AnyHold = { GestureRange:new{ ges = "hold", range = self.dimen } },
        AnyPan = { GestureRange:new{ ges = "pan", range = self.dimen } },
    }
    self:rebuild()
end

-- Taps and swipes nothing on the screen used: the light gestures (bhlight.lua) still work here.
function HomeScreen:onAnyTap(_arg, ges)
    pcall(function() require("bhlight").handle(self.ui, ges) end)
    return true
end
function HomeScreen:onAnySwipe(_arg, ges)
    pcall(function() require("bhlight").handle(self.ui, ges) end)
    return true
end
function HomeScreen:onAnyHold() return true end
function HomeScreen:onAnyPan() return true end

function HomeScreen:rowHeight()
    return Screen:scaleBySize(60)
end

--- The top bar: the band's name, the screen's own buttons (Instrument, Who are you), ⋯ and ✕.
-- When they don't all fit beside the name (portrait, or a long name), the screen's own buttons
-- go on a second row of their own.
function HomeScreen:topBar(w, bar_buttons)
    local row_h = self:rowHeight()
    local pad = Size.padding.large
    local btn_h = row_h - 2 * Size.padding.default
    local function small(text, cb)
        return Button:new{
            text = text, text_font_size = 26, width = Screen:scaleBySize(70), height = btn_h,
            bordersize = Size.border.button, radius = Size.radius.button, callback = cb, show_parent = self,
        }
    end
    local more = small("⋯", function() if self.on_more then self.on_more() end end)
    local close = small("✕", function() self:close() end)
    local function own(b, max_w)
        return Button:new{
            text = b.text, text_font_size = 20, max_width = max_w, height = btn_h,
            padding_h = Size.padding.large, bordersize = Size.border.button, radius = Size.radius.button,
            callback = b.callback, show_parent = self,
        }
    end
    local fixed_w = more:getSize().w + close:getSize().w + 3 * pad
    local mine, mine_w = {}, 0
    for _i, b in ipairs(bar_buttons or {}) do
        local btn = own(b, math.floor(w * 0.4))
        table.insert(mine, btn)
        mine_w = mine_w + btn:getSize().w + pad
    end
    -- (1.0.3) the site logo, as tall as the buttons, beside the band's name
    local logo = self:logoWidget(btn_h, math.floor(w * 0.25))
    local logo_w = logo and (logo:getSize().w + pad) or 0
    -- One row when the band's name fits whole beside every button; else the screen's buttons go below.
    local probe = TextWidget:new{ text = self.title, face = Font:getFace("tfont", 26), bold = true }
    local title_w = probe:getSize().w + logo_w
    probe:free()
    local one_row = (#mine == 0) or (w - fixed_w - mine_w - 3 * pad >= title_w)

    local function rightGroup(list)
        local g = HorizontalGroup:new{}
        for _i, btn in ipairs(list) do
            table.insert(g, btn)
            table.insert(g, HorizontalSpan:new{ width = pad })
        end
        return g
    end
    local right = {}
    if one_row then for _i, btn in ipairs(mine) do table.insert(right, btn) end end
    table.insert(right, more)
    table.insert(right, close)
    local right_w = fixed_w + (one_row and mine_w or 0)
    local title = TextWidget:new{
        text = self.title,
        face = Font:getFace("tfont", 26),
        bold = true,
        max_width = math.max(Screen:scaleBySize(80), w - right_w - 3 * pad - logo_w),
    }
    local dimen = Geom:new{ w = w, h = row_h }
    local left = HorizontalGroup:new{ align = "center", HorizontalSpan:new{ width = 2 * pad } }
    if logo then
        table.insert(left, logo)
        table.insert(left, HorizontalSpan:new{ width = pad })
    end
    table.insert(left, title)
    local first = OverlapGroup:new{
        dimen = dimen,
        LeftContainer:new{ dimen = dimen:copy(), left },
        RightContainer:new{ dimen = dimen:copy(), rightGroup(right) },
    }
    if one_row then return first, row_h end
    -- second row: the screen's own buttons, sharing the width
    local share = math.floor((w - (#mine + 1) * pad) / #mine)
    local second = HorizontalGroup:new{ HorizontalSpan:new{ width = pad } }
    for _i, b in ipairs(bar_buttons) do
        local btn = Button:new{
            text = b.text, text_font_size = 20, width = share, height = btn_h,
            bordersize = Size.border.button, radius = Size.radius.button, callback = b.callback, show_parent = self,
        }
        table.insert(second, btn)
        table.insert(second, HorizontalSpan:new{ width = pad })
    end
    return VerticalGroup:new{
        align = "left",
        first,
        CenterContainer:new{ dimen = Geom:new{ w = w, h = row_h }, second },
    }, 2 * row_h
end

function HomeScreen:body(w, h, items)
    local tiles, list, status = items.tiles or {}, items.list, items.status or {}
    local landscape = w > h
    local gap = Screen:scaleBySize(16)
    local margin = Screen:scaleBySize(24)
    local inner_w = w - 2 * margin
    local sr_h = Screen:scaleBySize(60)
    local avail_h = h - 2 * margin - sr_h - gap
    local n = #tiles
    local group = VerticalGroup:new{ align = "left" }
    table.insert(group, VerticalSpan:new{ width = margin })

    local function tile(t, tw, th)
        return Tile:new{ width = tw, height = th, title = t.title, sub = t.sub, callback = t.callback,
                         toggle = t.toggle, switches = t.switches, screen = self }
    end
    local function setlist(sw, sh)
        self.list_pages = self.list_pages or {}
        local key = list.key or ""
        return SetList:new{
            width = sw, height = sh, list = list, page = self.list_pages[key] or 1, screen = self,
            on_page = function(p) self.list_pages[key] = p; self:refresh() end,
        }
    end

    if landscape then
        -- the list on the left, the tiles stacked in a column beside it, both as tall as the room
        local col_w = n > 0 and math.floor(inner_w * 0.3) or 0
        local list_w = inner_w - (n > 0 and (col_w + gap) or 0)
        local row = HorizontalGroup:new{ align = "top" }
        if list then table.insert(row, setlist(list_w, avail_h)) else table.insert(row, HorizontalSpan:new{ width = list_w }) end
        if n > 0 then
            local th = math.max(Screen:scaleBySize(70), math.floor((avail_h - (n - 1) * gap) / n))
            local col = VerticalGroup:new{ align = "left" }
            for i, t in ipairs(tiles) do
                if i > 1 then table.insert(col, VerticalSpan:new{ width = gap }) end
                table.insert(col, tile(t, col_w, th))
            end
            table.insert(row, HorizontalSpan:new{ width = gap })
            table.insert(row, col)
        end
        table.insert(group, LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = avail_h }, row })
    else
        -- the list on top, the tiles in a short row under it (three across)
        local per = math.max(1, math.min(n, 3))
        local rows = n > 0 and math.ceil(n / per) or 0
        local th = Screen:scaleBySize(120)
        local tiles_h = rows > 0 and (rows * th + (rows - 1) * gap) or 0
        local list_h = avail_h - (rows > 0 and (tiles_h + gap) or 0)
        if list then table.insert(group, LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = list_h }, setlist(inner_w, list_h) }) end
        local tw = n > 0 and math.floor((inner_w - (per - 1) * gap) / per) or 0
        for r = 1, rows do
            table.insert(group, VerticalSpan:new{ width = gap })
            local row = HorizontalGroup:new{}
            for c = 1, per do
                local t = tiles[(r - 1) * per + c]
                if t then
                    if c > 1 then table.insert(row, HorizontalSpan:new{ width = gap }) end
                    table.insert(row, tile(t, tw, th))
                end
            end
            table.insert(group, LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = th }, row })
        end
    end
    -- the status row along the bottom
    table.insert(group, VerticalSpan:new{ width = gap })
    table.insert(group, LeftContainer:new{ dimen = Geom:new{ w = inner_w, h = sr_h },
        StatusRow:new{ width = inner_w, height = sr_h, cells = status, code = items.code, screen = self } })
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, group }
end

function HomeScreen:rebuild()
    local w, h = self.dimen.w, self.dimen.h
    local ok, items = pcall(self.get_items, self)
    if not ok or type(items) ~= "table" then
        logger.warn("Band Home: couldn't list the tiles:", items)
        items = { wide = {}, tiles = {} }
    end
    local line_h = Size.line.thick
    local bar, bar_h = self:topBar(w, items.bar)
    local body_h = h - bar_h - line_h
    self[1] = FrameContainer:new{
        padding = 0, margin = 0, bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        width = w, height = h,
        VerticalGroup:new{
            align = "left",
            bar,
            LineWidget:new{ dimen = Geom:new{ w = w, h = line_h } },
            self:body(w, body_h, items),
        },
    }
end

--- Draw again (e.g. after Who are you changed the name).
function HomeScreen:refresh()
    if self.closing then return end
    self:rebuild()
    UIManager:setDirty(self, "ui")
end

function HomeScreen:onShow()
    -- A flashing refresh of the whole screen, so nothing underneath is left showing on e-ink.
    UIManager:setDirty(self, "full")
    return true
end

--- Close, then run after (next tick) if given.
function HomeScreen:close(after)
    if self.closing then return end
    self.closing = true
    UIManager:close(self, "full")
    if after then UIManager:nextTick(after) end
end

--- However it was closed (here, or by anything else closing windows), it's gone.
--- (1.0.3) The site logo (a PNG Band Sync Tool fetched from the website) at the given height, at
-- most max_w wide, keeping its shape; nil when there isn't one or it can't be read. Read once a screen.
function HomeScreen:logoWidget(h, max_w)
    if not self.logo then return nil end
    if self.logo_bb == nil then
        self.logo_bb = false
        local ok, bb = pcall(function()
            return require("ui/renderimage"):renderImageFile(self.logo, false)
        end)
        if ok and bb and bb.getWidth and bb:getWidth() > 0 and bb:getHeight() > 0 then
            self.logo_bb = bb
        else
            logger.warn("Band Home: couldn't read the site logo", self.logo, ok and "" or bb)
        end
    end
    if not self.logo_bb then return nil end
    local iw, ih = self.logo_bb:getWidth(), self.logo_bb:getHeight()
    local lw = math.max(1, math.min(max_w, math.floor(iw * h / ih)))
    local lh = math.max(1, math.min(h, math.floor(ih * lw / iw)))
    local ok, widget = pcall(function()
        return ImageWidget:new{ image = self.logo_bb, image_disposable = false, width = lw, height = lh, scale_factor = 0 }
    end)
    return ok and widget or nil
end

function HomeScreen:onCloseWidget()
    if self.logo_bb then
        pcall(function() self.logo_bb:free() end)
        self.logo_bb = false
    end
    self.closing = true
    if self.on_close and not self.close_told then
        self.close_told = true
        pcall(self.on_close)
    end
end

function HomeScreen:onClose()
    self:close()
    return true
end

--- The window changed size (Android, or a desktop window): lay it out again.
function HomeScreen:onSetDimensions(dimen)
    self.dimen.w, self.dimen.h = Screen:getWidth(), Screen:getHeight()
    self:rebuild()
    UIManager:setDirty(self, "full")
end

return HomeScreen
