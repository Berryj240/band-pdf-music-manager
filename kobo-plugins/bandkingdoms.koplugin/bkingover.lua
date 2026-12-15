--[[--
Band Kingdoms: the end-of-game screen (0.10.0). What the game says (who won), then a few black-and-white charts
you page through: score and cities over the turns (lines), units and cities made, and battles (bars). Each
kingdom has its own marker and line style (● solid, ■ dashed, ◆ dotted), so nothing depends on colour.
Buttons: ◀ ▶ to change chart, Keep playing (only when the turns ran out), Close.

    Over.show{ game = game, after = fn | nil, keep = fn | nil }
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local Core = require("bkingcore")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Widget = require("ui/widget/widget")
local logger = require("logger")
local Screen = Device.screen
local _ = require("gettext")

local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local GRAY = Blitbuffer.COLOR_GRAY

local M = {}

---------------------------------------------------------------------------
-- Drawing bits (rectangles only: no circles, no greys that e-ink can't hold)
---------------------------------------------------------------------------

local function rect(bb, x, y, w, h, c) if w > 0 and h > 0 then bb:paintRect(x, y, w, h, c or BLACK) end end

--- A marker for side k centred on cx, cy: ● disc, ■ square, ◆ diamond (as on the map).
local function marker(bb, k, cx, cy, r)
    if k == 1 then   -- a disc, from rows (never paintCircle)
        for d = -r, r do
            local half = math.floor(math.sqrt(r * r - d * d) + 0.5)
            rect(bb, cx - half, cy + d, 2 * half + 1, 1, BLACK)
        end
    elseif k == 2 then
        rect(bb, cx - r, cy - r, 2 * r + 1, 2 * r + 1, BLACK)
    else
        for d = -r, r do
            local half = r - math.abs(d)
            rect(bb, cx - half, cy + d, 2 * half + 1, 1, BLACK)
        end
    end
end

--- A thick line from (x1, y1) to (x2, y2), solid, dashed (k = 2) or dotted (k = 3).
local function line(bb, x1, y1, x2, y2, k, t)
    local dx, dy = x2 - x1, y2 - y1
    local n = math.max(math.abs(dx), math.abs(dy))
    if n == 0 then return end
    local on, off = 1e9, 0
    if k == 2 then on, off = 9, 5 elseif k == 3 then on, off = 3, 5 end
    for step = 0, n do
        if step % (on + off) < on then
            rect(bb, math.floor(x1 + dx * step / n + 0.5), math.floor(y1 + dy * step / n + 0.5), t, t, BLACK)
        end
    end
end

--- A bar for side k from the baseline up: solid, outlined, or striped.
local function bar(bb, k, x, y, w, h)
    if h <= 0 then return end
    local b = 2
    if k == 1 then
        rect(bb, x, y, w, h, BLACK)
    elseif k == 2 then
        rect(bb, x, y, w, h, BLACK)
        if w > 2 * b and h > 2 * b then rect(bb, x + b, y + b, w - 2 * b, h - 2 * b, WHITE) end
    else
        rect(bb, x, y, w, b, BLACK)
        rect(bb, x, y, b, h, BLACK)
        rect(bb, x + w - b, y, b, h, BLACK)
        for sx = x, x + w - 1, 6 do rect(bb, sx, y, 2, h, BLACK) end
    end
end

local function label(bb, text, x, y, size, bold, max_w)
    local tw = TextWidget:new{ text = text, face = Font:getFace("cfont", size or 16), bold = bold, max_width = max_w }
    local sz = tw:getSize()
    tw:paintTo(bb, x, y)
    tw:free()
    return sz.w, sz.h
end

local function textSize(text, size, bold)
    local tw = TextWidget:new{ text = text, face = Font:getFace("cfont", size or 16), bold = bold }
    local sz = tw:getSize()
    tw:free()
    return sz.w, sz.h
end

---------------------------------------------------------------------------
-- The chart widget
---------------------------------------------------------------------------

local Chart = Widget:extend{
    kind = "lines",   -- "lines" | "bars"
    width = 100, height = 100,
    names = nil,      -- { [side] = "Catterick" }
    lines = nil,      -- { [side] = { values by turn } }
    groups = nil,     -- bars: { { name = "Units made", values = { [side] = n } }, ... }
    sides = nil,      -- the sides drawn (list of numbers)
    note = nil,       -- shown instead of a chart when there's nothing to draw
}

function Chart:getSize() return Geom:new{ w = self.width, h = self.height } end

function Chart:legend(bb, x, y)
    local cx = x
    for _i, k in ipairs(self.sides) do
        marker(bb, k, cx + 8, y + 12, 6)
        if self.kind == "bars" then
            bar(bb, k, cx + 20, y + 4, 22, 16)
            cx = cx + 50
        else
            line(bb, cx + 20, y + 12, cx + 48, y + 12, k, 3)
            cx = cx + 56
        end
        local w = label(bb, self.names[k] or "", cx, y, 17, false)
        cx = cx + w + Screen:scaleBySize(26)
    end
end

function Chart:paintTo(bb, x, y)
    local W, H = self.width, self.height
    local _w, lh = textSize("0", 16)
    local legend_h = lh + 14
    local pad_l = Screen:scaleBySize(46)
    local pad_b = lh + 8
    local px, py = x + pad_l, y + 6
    local pw, ph = W - pad_l - 10, H - legend_h - pad_b - 10
    self:legend(bb, x + pad_l, y + H - legend_h)
    if self.note then
        label(bb, self.note, px + 10, py + math.floor(ph / 2) - 10, 18, false, pw - 20)
        return
    end
    -- axes
    rect(bb, px, py, 2, ph + 2, BLACK)
    rect(bb, px, py + ph, pw, 2, BLACK)
    if self.kind == "lines" then
        local maxv, turns = 1, 0
        for _i, k in ipairs(self.sides) do
            local v = self.lines[k] or {}
            for t = 1, #v do if v[t] and v[t] > maxv then maxv = v[t] end end
            turns = math.max(turns, #v)
        end
        local top = maxv
        local function X(t) return px + 2 + math.floor((pw - 12) * (t - 1) / math.max(1, turns - 1)) end
        local function Y(v) return py + ph - math.floor((ph - 6) * v / top) end
        for g = 1, 3 do   -- light guide ticks on the left axis
            local v = math.floor(top * g / 3 + 0.5)
            rect(bb, px - 5, Y(v), 5, 2, BLACK)
            local w = textSize(tostring(v), 15)
            label(bb, tostring(v), px - 8 - w, Y(v) - 10, 15, false)
        end
        label(bb, "0", px - 8 - textSize("0", 15), py + ph - 12, 15, false)
        label(bb, _("Turn 1"), px, py + ph + 6, 15, false)
        local tl = _("Turn ") .. tostring(turns)
        label(bb, tl, px + pw - textSize(tl, 15) - 6, py + ph + 6, 15, false)
        local marks = math.max(1, math.floor(turns / 12))
        for _i, k in ipairs(self.sides) do
            local v = self.lines[k] or {}
            local lx, ly
            for t = 1, #v do
                if v[t] then
                    local cx, cy = X(t), Y(v[t])
                    if lx then line(bb, lx, ly, cx, cy, k, 3) end
                    lx, ly = cx, cy
                end
            end
            for t = 1, #v do
                if v[t] and (t % marks == 0 or t == #v) then marker(bb, k, X(t), Y(v[t]), 5) end
            end
        end
    else
        local maxv = 1
        for _i, g in ipairs(self.groups) do
            for _j, k in ipairs(self.sides) do maxv = math.max(maxv, g.values[k] or 0) end
        end
        local gw = math.floor((pw - 12) / #self.groups)
        local bw = math.max(12, math.floor((gw - 24) / #self.sides))
        for gi, g in ipairs(self.groups) do
            local gx = px + 6 + (gi - 1) * gw + math.floor((gw - bw * #self.sides) / 2)
            for ki, k in ipairs(self.sides) do
                local v = g.values[k] or 0
                local bh = math.floor((ph - 30) * v / maxv)
                local bx = gx + (ki - 1) * bw
                bar(bb, k, bx + 2, py + ph - bh, bw - 4, bh)
                local s = tostring(v)
                label(bb, s, bx + math.floor((bw - textSize(s, 17, true)) / 2), py + ph - bh - 24, 17, true)
            end
            local nw = textSize(g.name, 16)
            label(bb, g.name, px + 6 + (gi - 1) * gw + math.floor((gw - math.min(nw, gw)) / 2), py + ph + 6, 16, false, gw - 4)
        end
    end
end

---------------------------------------------------------------------------
-- The pages
---------------------------------------------------------------------------

local function sidesOf(s)
    local list = {}
    for k = 1, #s.players do list[#list + 1] = k end
    return list
end

local function names(s)
    local n = {}
    for k, p in ipairs(s.players) do n[k] = Core.Cap(p.name) end
    return n
end

local function historyLines(s, key)
    local out, any = {}, false
    for k = 1, #s.players do
        local h = s.hist and s.hist[k]
        out[k] = h and h[key] or {}
        if #out[k] > 1 then any = true end
    end
    return out, any
end

--- The charts: { title, make(width, height) → Chart }.
local function pages(s)
    local sides, nm = sidesOf(s), names(s)
    local function lineChart(title, key, nothing)
        return { title = title, make = function(w, h)
            local lines, any = historyLines(s, key)
            return Chart:new{ kind = "lines", width = w, height = h, names = nm, lines = lines, sides = sides,
                note = (not any) and nothing or nil }
        end }
    end
    local function barChart(title, defs)
        return { title = title, make = function(w, h)
            local groups = {}
            for _i, d in ipairs(defs) do
                local vals = {}
                for k = 1, #s.players do vals[k] = (s.stats and s.stats[k] and s.stats[k][d[1]]) or 0 end
                groups[#groups + 1] = { name = d[2], values = vals }
            end
            return Chart:new{ kind = "bars", width = w, height = h, names = nm, groups = groups, sides = sides }
        end }
    end
    local none = _("This game was started before the turns were recorded: the graph fills in from here.")
    return {
        lineChart(_("Score, turn by turn"), "score", none),
        lineChart(_("Cities, turn by turn"), "cities", none),
        lineChart(_("Units, turn by turn"), "units", none),
        barChart(_("What each kingdom made"), { { "built", _("Units made") }, { "founded", _("Cities founded") },
            { "captured", _("Cities captured") } }),
        barChart(_("Battles"), { { "won", _("Battles won") }, { "lost", _("Battles lost") },
            { "cityLost", _("Cities lost") } }),
    }
end

---------------------------------------------------------------------------
-- The screen
---------------------------------------------------------------------------

local Screen_ = InputContainer:extend{ name = "bandkingdoms_over", covers_fullscreen = true }

function Screen_:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.page = self.page or 1
    self.ges_events = {}   -- everything is a button; taps elsewhere do nothing
    if Device:hasKeys() then self.key_events.Close = { { Device.input.group.Back } } end
    self:rebuild()
end

function Screen_:summary()
    local s = self.game.s
    local viewer = self.game:viewer()
    local lines = { Core.overText(s, viewer) or "" }
    -- the table: each kingdom's score, cities and techs
    local rows = {}
    for k, p in ipairs(s.players) do
        local cities = 0
        for _i, c in ipairs(s.cities) do if c.owner == k then cities = cities + 1 end end
        local mark = ({ "●", "■", "◆" })[k] or ""
        rows[#rows + 1] = { k = k, text = string.format("%s %s%s: %s · %s · %s", mark, Core.Cap(p.name),
            p.out and " (" .. _("beaten") .. ")" or "",
            Core.score(s, k) .. " " .. _("points"),
            cities == 1 and _("1 city") or (cities .. " " .. _("cities")),
            Core.knownCount(p) == 1 and _("1 tech") or (Core.knownCount(p) .. " " .. _("techs"))) }
    end
    table.sort(rows, function(a, b) return Core.score(s, a.k) > Core.score(s, b.k) end)
    for _i, r in ipairs(rows) do lines[#lines + 1] = r.text end
    return table.concat(lines, "\n")
end

function Screen_:rebuild()
    local w, h = self.dimen.w, self.dimen.h
    local pad = Size.padding.large * 2
    local inner = w - 2 * pad
    local ps = pages(self.game.s)
    if self.page > #ps then self.page = 1 end
    local landscape = w > h
    local group = VerticalGroup:new{ align = "left" }
    local head = TextBoxWidget:new{ text = self:summary(), width = inner, face = Font:getFace("cfont", landscape and 19 or 18) }
    table.insert(group, head)
    table.insert(group, VerticalSpan:new{ width = Size.padding.default })
    table.insert(group, TextBoxWidget:new{
        text = string.format("%s  (%d / %d)", ps[self.page].title, self.page, #ps), width = inner,
        face = Font:getFace("cfont", 21), bold = true })
    local btn_h = Screen:scaleBySize(48)
    local used = head:getSize().h + Size.padding.default + Screen:scaleBySize(30) + btn_h + 3 * pad
    local chart_h = math.max(Screen:scaleBySize(200), h - used - Screen:scaleBySize(30))
    table.insert(group, ps[self.page].make(inner, chart_h))
    table.insert(group, VerticalSpan:new{ width = Size.padding.default })
    -- buttons
    local buttons = {}
    local function add(text, cb, bold)
        table.insert(buttons, { text = text, cb = cb, bold = bold })
    end
    add("◀", function() self.page = (self.page - 2) % #ps + 1 self:redraw() end)
    add("▶", function() self.page = self.page % #ps + 1 self:redraw() end)
    if self.keep then add(_("Keep playing"), function() self:close(self.keep) end, true) end
    add(_("Close"), function() self:close(self.after) end)
    local n = #buttons
    local gap = Size.padding.default
    local small = Screen:scaleBySize(70)
    local big = math.floor((inner - (n - 1) * gap - 2 * small) / math.max(1, n - 2))
    local row = HorizontalGroup:new{ align = "center" }
    for i, b in ipairs(buttons) do
        local bw = (i <= 2) and small or big
        table.insert(row, Button:new{ text = b.text, width = bw, height = btn_h, text_font_size = 21,
            text_font_bold = b.bold or false, bordersize = b.bold and Size.border.thick or Size.border.button,
            radius = Size.radius.button, callback = b.cb, show_parent = self })
        if i < n then table.insert(row, HorizontalSpan:new{ width = gap }) end
    end
    table.insert(group, row)
    self[1] = FrameContainer:new{ width = w, height = h, padding = pad, bordersize = 0, background = WHITE, group }
end

function Screen_:redraw()
    self:rebuild()
    UIManager:setDirty(self, "full")
end

function Screen_:close(after)
    if self.closing then return end
    self.closing = true
    UIManager:close(self, "full")
    if after then UIManager:nextTick(after) end
end

function Screen_:onClose()
    self:close(self.after)
    return true
end

function Screen_:onShow() UIManager:setDirty(self, "full") end

function M.show(opts)
    local ok, scr = pcall(function() return Screen_:new{ game = opts.game, after = opts.after, keep = opts.keep } end)
    if not ok then
        logger.warn("Band Kingdoms: couldn't draw the end screen:", scr)
        return false
    end
    UIManager:show(scr, "full")
    return scr
end

return M
