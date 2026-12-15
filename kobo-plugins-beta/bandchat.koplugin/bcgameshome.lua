--[[--
Band Chat & Games' home screen (1.1.0): a tile for Band chat, one for each game installed, and
"More games" last, which opens Band Updater's games-only Add or remove list.

    ┌────────────────────────────────────────────────────────┐
    │ [𝄞]            Band Chat & Games     [◀ Back to music] ✕│
    ├────────────────────────────────────────────────────────┤
    │  [ Band chat ]   [ Hangman ]   [ Chess ]                │
    │  [ Draughts  ]   [ + More games ]                       │
    │                              ◀  1 / 2  ▶                │
    └────────────────────────────────────────────────────────┘

Home.new{ ui, tiles = { {title, sub, callback, dashed}, … }, on_back, on_close } → widget.
Three tiles across in landscape, two in portrait, two rows; more than fit → pages.
]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local Screen = Device.screen
local _ = require("gettext")

local Home = InputContainer:extend{
    name = "bandchat_home",
    tiles = nil,
    on_back = nil,      -- after Back to music closed it
    ui = nil,
    page = 1,
    covers_fullscreen = true,
}

function Home:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    if Device:hasKeys() then self.key_events.Close = { { Device.input.group.Back } } end
    self.ges_events = {
        TapAny = { GestureRange:new{ ges = "tap", range = self.dimen } },
        SwipeAny = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        HoldAny = { GestureRange:new{ ges = "hold", range = self.dimen } },
        PanAny = { GestureRange:new{ ges = "pan", range = self.dimen } },
    }
    self:rebuild()
end

function Home:topBar()
    local ui = self.ui
    local home = ui and ui.bandhome
    local has_home = type(home) == "table" and type(home.show) == "function"
    return require("bcbar"):new{
        width = self.dimen.w, title = _("Band Chat & Games"),
        on_back = function() self:close(self.on_back) end,
        on_home = has_home and function() self:close(function() pcall(function() home:show() end) end) end or nil,
        home_icon = has_home and type(home.barIcon) == "function" and home:barIcon() or nil,
        on_close = function() self:close(nil) end,
        show_parent = self,
    }
end

--- Where the tiles go: columns, rows, tile size, and the top left of the grid.
function Home:grid(bar_h)
    local w, h = self.dimen.w, self.dimen.h
    local cols = w > h and 3 or 2
    local rows = 2
    local margin = Screen:scaleBySize(16)
    local gap = Screen:scaleBySize(12)
    local nav_h = Screen:scaleBySize(56)
    local tw = math.floor((w - 2 * margin - (cols - 1) * gap) / cols)
    local th = math.floor((h - bar_h - nav_h - 2 * margin - (rows - 1) * gap) / rows)
    return { cols = cols, rows = rows, margin = margin, gap = gap, nav_h = nav_h, tw = tw, th = th,
             x0 = margin, y0 = bar_h + margin, per_page = cols * rows }
end

function Home:pages()
    return math.max(1, math.ceil(#self.tiles / self:grid(self.bar_h or 0).per_page))
end

function Home:tileWidget(t, tw, th)
    local pad = Size.padding.large
    local inner_w = tw - 2 * (pad + Size.border.thick)
    local inner_h = th - 2 * (pad + Size.border.thick)
    local group = VerticalGroup:new{ align = "center" }
    local title = TextWidget:new{ text = t.title, face = Font:getFace("cfont", 22), bold = true, max_width = inner_w }
    if title:isTruncated() then
        title:free()
        title = TextBoxWidget:new{ text = t.title, face = Font:getFace("cfont", 20), bold = true, width = inner_w,
            alignment = "center", height = math.floor(inner_h * 0.6), height_adjust = true,
            height_overflow_show_ellipsis = true }
    end
    table.insert(group, title)
    local left = inner_h - title:getSize().h - Size.padding.small
    if t.sub and t.sub ~= "" and left >= 20 then
        table.insert(group, VerticalSpan:new{ width = Size.padding.small })
        table.insert(group, TextBoxWidget:new{ text = t.sub, face = Font:getFace("cfont", 16), width = inner_w,
            alignment = "center", height = left, height_adjust = true, height_overflow_show_ellipsis = true })
    end
    return FrameContainer:new{
        width = tw, height = th, padding = pad, margin = 0,
        bordersize = Size.border.thick, radius = Size.radius.window,
        background = Blitbuffer.COLOR_WHITE,
        CenterContainer:new{ dimen = Geom:new{ w = inner_w, h = inner_h }, group },
    }
end

function Home:rebuild()
    local bar = self:topBar()
    self.bar_h = bar:getHeight()
    local g = self:grid(self.bar_h)
    local pages = self:pages()
    if self.page > pages then self.page = pages end
    local first = (self.page - 1) * g.per_page
    self.rects = {}
    local body = VerticalGroup:new{ align = "left" }
    table.insert(body, VerticalSpan:new{ width = g.margin })
    for r = 1, g.rows do
        local hg = HorizontalGroup:new{ align = "top" }
        table.insert(hg, HorizontalSpan:new{ width = g.margin })
        for c = 1, g.cols do
            local i = first + (r - 1) * g.cols + c
            local t = self.tiles[i]
            if t then
                table.insert(hg, self:tileWidget(t, g.tw, g.th))
                table.insert(self.rects, { x = g.x0 + (c - 1) * (g.tw + g.gap), y = g.y0 + (r - 1) * (g.th + g.gap),
                    w = g.tw, h = g.th, tile = t })
            else
                -- an empty slot keeps the tile's full size, so a short last page doesn't collapse
                -- (1.1.1: a row of spans had no height, which pulled the page arrows up the screen)
                table.insert(hg, CenterContainer:new{ dimen = Geom:new{ w = g.tw, h = g.th }, VerticalSpan:new{ width = 0 } })
            end
            if c < g.cols then table.insert(hg, HorizontalSpan:new{ width = g.gap }) end
        end
        table.insert(body, hg)
        if r < g.rows then table.insert(body, VerticalSpan:new{ width = g.gap }) end
    end
    -- page row: ◀ 1 / 2 ▶, only with more than one page
    self.nav = nil
    if pages > 1 then
        local y = self.dimen.h - g.nav_h
        self.nav = { y = y, h = g.nav_h }
        local label = (self.page > 1 and "◀" or " ") .. "   " .. self.page .. " / " .. pages .. "   " .. (self.page < pages and "▶" or " ")
        self.nav_widget = CenterContainer:new{
            dimen = Geom:new{ w = self.dimen.w, h = g.nav_h },
            TextWidget:new{ text = label, face = Font:getFace("cfont", 24), bold = true },
        }
    else
        self.nav_widget = nil
    end
    local rows_h = self.dimen.h - (self.nav_widget and g.nav_h or 0)
    -- fill down to the page row, so the arrows always sit at the bottom, where taps are looked for
    -- (measured before the group is made: a VerticalGroup can't take more after getSize)
    local fill = math.max(0, rows_h - self.bar_h - body:getSize().h)
    local col = VerticalGroup:new{ align = "left", bar, body, VerticalSpan:new{ width = fill } }
    self[1] = FrameContainer:new{
        padding = 0, margin = 0, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        width = self.dimen.w, height = self.dimen.h,
        VerticalGroup:new{ align = "left", col, self.nav_widget or VerticalSpan:new{ width = 0 } },
    }
end

function Home:refresh()
    self:rebuild()
    UIManager:setDirty(self, "ui")
end

function Home:onTapAny(_arg, ges)
    if self.closing or not (ges and ges.pos) then return true end
    pcall(function() require("bclight").handle(self.ui, ges) end)
    local p = ges.pos
    if self.nav and p.y >= self.nav.y then
        local pages = self:pages()
        if p.x < self.dimen.w / 2 then
            if self.page > 1 then self.page = self.page - 1; self:refresh() end
        else
            if self.page < pages then self.page = self.page + 1; self:refresh() end
        end
        return true
    end
    for _i, r in ipairs(self.rects or {}) do
        if p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h then
            local cb = r.tile.callback
            if cb and not self.tapped then
                self.tapped = true
                -- a quick dark flash so the tap is seen, then the action
                pcall(function()
                    local f = self[1]
                    UIManager:widgetInvert(f, r.x, r.y, r.w, r.h)
                    UIManager:setDirty(nil, "fast", Geom:new{ x = r.x, y = r.y, w = r.w, h = r.h })
                end)
                UIManager:scheduleIn(0.15, function()
                    self.tapped = false
                    if self.closing then return end
                    -- the action opens something on top (a game closes this screen itself)
                    local ok, err = xpcall(function() cb(self) end, debug.traceback)
                    if not ok then logger.warn("Band Chat & Games: a tile failed:", err) end
                end)
            end
            return true
        end
    end
    return true
end

function Home:onSwipeAny(_arg, ges)
    pcall(function() require("bclight").handle(self.ui, ges) end)
    return true
end
function Home:onHoldAny() return true end
function Home:onPanAny() return true end

function Home:close(after)
    if self.closing then return end
    self.closing = true
    UIManager:close(self, "full")
    if after then UIManager:nextTick(after) end
end

function Home:onClose()
    self:close(self.on_back)
    return true
end

function Home:onShow() UIManager:setDirty(self, "full") end
function Home:onScreenResize()
    if self.closing then return end
    self.dimen.w, self.dimen.h = Screen:getWidth(), Screen:getHeight()
    self:rebuild()
    UIManager:setDirty("all", "full")
end
function Home:onSetRotationMode() return true end

return { new = function(opts) return Home:new(opts) end }
