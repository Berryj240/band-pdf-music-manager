--[[--
The top bar of Band Sync Tool's "tick the parts to keep" screen (1.6.19): the same look as the builders' bar
(bsbar.lua) and Band Home's picker bar (bhbar.lua), with just the title in the middle and, at the right, a tick
(go ahead with what's ticked) and a cross (leave it as it was).

The rule on the band's screens: a tick is the positive action, a cross is the way out, and neither is ever a row of
the list below. Handed to KOReader's Menu as custom_title_bar, which asks it for getHeight, setTitle, setSubTitle
and generateVerticalLayout (key presses).

  local bar = require("bspickbar"):new{ width = w, title = "…", on_ok = fn, on_close = fn }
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
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Screen = Device.screen

local Bar = WidgetContainer:extend{
    width = nil,
    title = "",
    on_ok = nil,        -- the tick
    on_close = nil,     -- the cross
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
    local right = HorizontalGroup:new{}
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

    local left_w = pad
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
        -- too long to centre between the buttons: start at the left edge and take the room up to them
        middle = LeftContainer:new{ dimen = dimen:copy(), HorizontalGroup:new{
            HorizontalSpan:new{ width = left_w + pad },
            CenterContainer:new{ dimen = Geom:new{ w = between, h = bar_h }, self.title_widget },
        } }
    end
    local top = OverlapGroup:new{
        dimen = dimen,
        middle,
        RightContainer:new{ dimen = dimen:copy(), right },
    }
    local group = VerticalGroup:new{ align = "left", top }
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

-- Key presses (devices with keys): the tick and the cross as one row.
function Bar:generateVerticalLayout()
    local row = {}
    if self.ok_button then table.insert(row, self.ok_button) end
    if self.close_button then table.insert(row, self.close_button) end
    return { row }
end

function Bar:generateHorizontalLayout()
    return (self:generateVerticalLayout())[1]
end

return Bar
