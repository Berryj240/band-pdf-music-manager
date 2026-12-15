--[[--
Band Home's picker bar (1.3.0): the same look as the builders' and games' top bar (Band Sync Tool's bsbar.lua),
for the lists Band Home opens: the clef (Home) at the left, the title in the middle, a tick and a cross at the right.
No Back to music. Handed to KOReader's Menu as custom_title_bar.

  local bar = require("bhbar"):new{ width = w, title = "…", on_home = fn|nil, home_icon = name|nil,
                                    on_ok = fn|nil, on_close = fn }
]]

local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local LeftContainer = require("ui/widget/container/leftcontainer")
local LineWidget = require("ui/widget/linewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Screen = Device.screen
local _ = require("gettext")

local Bar = WidgetContainer:extend{
    width = nil,
    title = "",
    on_home = nil,      -- (1.6.14) the clef button at the left; none = no button
    home_icon = nil,    -- KOReader icon name (Band Home's clef, or its stand-in)
    on_ok = nil,        -- the tick
    on_close = nil,
    row = nil,          -- { {text=, callback=}, … }: one row of equal buttons under the bar
    show_parent = nil,
}

function Bar:init()
    self.width = self.width or Screen:getWidth()
    self:build()
end

function Bar:barHeight()
    return Screen:scaleBySize(60)
end

function Bar:build()
    local w = self.width
    local bar_h = self:barHeight()
    local pad = Size.padding.large
    local parent = self.show_parent or self
    local btn_h = bar_h - 2 * Size.padding.default
    local right = HorizontalGroup:new{}
    self.home_button = nil
    local left = HorizontalGroup:new{ HorizontalSpan:new{ width = pad } }
    if self.on_home then
        self.home_button = Button:new{
            icon = self.home_icon or "appbar.pokeball",
            icon_width = Screen:scaleBySize(36),
            icon_height = Screen:scaleBySize(36),
            width = Screen:scaleBySize(70),
            height = btn_h,
            bordersize = Size.border.button,
            radius = Size.radius.button,
            callback = function() self.on_home() end,
            show_parent = parent,
        }
        table.insert(left, self.home_button)
    end
    self.ok_button = nil
    if self.on_ok then
        self.ok_button = Button:new{
            icon = "check",
            icon_width = Screen:scaleBySize(34),
            icon_height = Screen:scaleBySize(34),
            bordersize = 0,
            padding = Size.padding.default,
            callback = function() self.on_ok() end,
            show_parent = parent,
        }
        table.insert(right, self.ok_button)
        table.insert(right, HorizontalSpan:new{ width = pad })
    end
    self.close_button = nil
    if self.on_close then
        self.close_button = Button:new{
            icon = "close",
            icon_width = Screen:scaleBySize(34),
            icon_height = Screen:scaleBySize(34),
            bordersize = 0,
            padding = Size.padding.default,
            callback = function() self.on_close() end,
            show_parent = parent,
        }
        table.insert(right, self.close_button)
    end
    table.insert(right, HorizontalSpan:new{ width = pad })

    local left_w = left:getSize().w + pad
    local right_w = right:getSize().w
    local between = math.max(Screen:scaleBySize(80), w - left_w - right_w - 2 * pad)
    self.title_widget = TextWidget:new{
        text = self.title or "",
        face = Font:getFace("tfont", 22),
        max_width = between,
    }
    local dimen = Geom:new{ w = w, h = bar_h }
    local side = math.max(left_w, right_w)
    local middle
    if self.title_widget:getSize().w <= w - 2 * side - 2 * pad then
        middle = CenterContainer:new{ dimen = dimen:copy(), self.title_widget }
    else
        middle = LeftContainer:new{ dimen = dimen:copy(), HorizontalGroup:new{
            HorizontalSpan:new{ width = left_w + pad },
            CenterContainer:new{ dimen = Geom:new{ w = between, h = bar_h }, self.title_widget },
        } }
    end
    local top = OverlapGroup:new{
        dimen = dimen,
        LeftContainer:new{ dimen = dimen:copy(), left },
        middle,
        RightContainer:new{ dimen = dimen:copy(), right },
    }
    local group = VerticalGroup:new{ align = "left", top }
    self.row_buttons = nil
    if type(self.row) == "table" and #self.row > 0 then
        local n = #self.row
        local gap = pad
        local bw = math.floor((w - (n + 1) * gap) / n)
        local hg = HorizontalGroup:new{ HorizontalSpan:new{ width = gap } }
        self.row_buttons = {}
        for _i, r in ipairs(self.row) do
            local b = Button:new{
                text = r.text,
                text_font_size = 20,
                width = bw,
                max_width = bw,
                height = btn_h,
                bordersize = Size.border.thick,
                radius = Size.radius.button,
                callback = r.callback,
                show_parent = parent,
            }
            table.insert(self.row_buttons, b)
            table.insert(hg, b)
            table.insert(hg, HorizontalSpan:new{ width = gap })
        end
        table.insert(group, VerticalSpan:new{ width = Size.padding.small })
        table.insert(group, hg)
        table.insert(group, VerticalSpan:new{ width = Size.padding.default })
    end
    table.insert(group, LineWidget:new{ dimen = Geom:new{ w = w, h = Size.line.thick } })
    self[1] = group
    self.dimen = Geom:new{ x = 0, y = 0, w = w, h = group:getSize().h }
end

function Bar:getHeight()
    return self[1]:getSize().h
end

function Bar:getSize()
    return self[1]:getSize()
end

function Bar:setTitle(title, no_refresh)
    if title == nil or title == self.title then return end
    self.title = title
    self:build()
end

function Bar:setSubTitle() end

--- New labels for the row of buttons (same callbacks, same size).
function Bar:setRow(labels)
    if not self.row then return end
    for i, t in ipairs(labels or {}) do
        if self.row[i] then self.row[i].text = t end
    end
    self:build()
end

-- Key presses (devices with keys): the bar's buttons as one row, then the row of buttons.
function Bar:generateVerticalLayout()
    local layout = {}
    local first = {}
    if self.home_button then table.insert(first, self.home_button) end
    if self.ok_button then table.insert(first, self.ok_button) end
    if self.close_button then table.insert(first, self.close_button) end
    table.insert(layout, first)
    if self.row_buttons then table.insert(layout, self.row_buttons) end
    return layout
end

function Bar:generateHorizontalLayout()
    local row = {}
    if self.home_button then table.insert(row, self.home_button) end
    if self.ok_button then table.insert(row, self.ok_button) end
    if self.close_button then table.insert(row, self.close_button) end
    for _i, b in ipairs(self.row_buttons or {}) do table.insert(row, b) end
    return row
end

return Bar
