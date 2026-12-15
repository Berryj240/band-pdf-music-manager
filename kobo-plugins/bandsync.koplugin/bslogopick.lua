--[[--
Choosing a setlist's title-page logo (1.5.0): a box of the site's logos as small pictures with
their names, plus "No logo". Tap one to choose it; tap outside or Cancel to leave it as it was.

  UIManager:show(require("bslogopick"):new{
      title = "Logo on the title page", logos = {{name, size, hash}, …}, chosen = <name> | nil,
      path_of = function(logo) → a PNG on this device or nil (then just the name is shown),
      on_pick = function(name | nil) end,
  })
]]

local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local ImageWidget = require("ui/widget/imagewidget")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Blitbuffer = require("ffi/blitbuffer")
local logger = require("logger")
local Screen = Device.screen
local _ = require("gettext")

-- One tappable cell: a picture (or a word) and a name under it, a thick border when chosen.
local Cell = InputContainer:extend{ w = 0, h = 0, path = nil, label = "", chosen = false, callback = nil }

function Cell:init()
    local pic_h = self.h - Screen:scaleBySize(40)
    local inner = self.w - 2 * Size.padding.default
    local pic
    if self.path then
        local ok, img = pcall(function()
            return ImageWidget:new{ file = self.path, width = inner, height = pic_h, scale_factor = 0,
                                    file_do_cache = false, alpha = true }
        end)
        if ok and img then pic = CenterContainer:new{ dimen = Geom:new{ w = inner, h = pic_h }, img } end
    end
    if not pic then
        pic = CenterContainer:new{ dimen = Geom:new{ w = inner, h = pic_h },
            TextWidget:new{ text = self.word or "—", face = Font:getFace("cfont", 22), max_width = inner } }
    end
    local name = TextWidget:new{ text = self.label, face = Font:getFace("cfont", 18), max_width = inner,
                                 bold = self.chosen }
    self[1] = FrameContainer:new{
        width = self.w, height = self.h,
        padding = Size.padding.small,
        bordersize = self.chosen and Size.border.thick * 2 or Size.border.thin,
        radius = Size.radius.button,
        background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{ pic, CenterContainer:new{ dimen = Geom:new{ w = inner, h = Screen:scaleBySize(34) }, name } },
    }
    self.dimen = Geom:new{ x = 0, y = 0, w = self.w, h = self.h }
    self.ges_events = { Tap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } } }
end

function Cell:onTap()
    if self.callback then self.callback() end
    return true
end

local Pick = InputContainer:extend{
    title = "", logos = {}, chosen = nil, path_of = nil, on_pick = nil,
    modal = true,
}

function Pick:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local w = math.floor(sw * 0.9)
    local gap = Size.padding.large
    local cols = sw > sh and 4 or 3
    local cell_w = math.floor((w - (cols + 1) * gap) / cols)
    local cell_h = math.floor(cell_w * 0.8)
    local cells = {{ label = _("No logo"), word = _("None"), name = nil }}
    for _i, lg in ipairs(self.logos or {}) do
        local path
        if self.path_of then
            local ok, p = pcall(self.path_of, lg)
            if ok then path = p else logger.warn("Setlist builder: logo picture failed:", p) end
        end
        table.insert(cells, { label = lg.name, name = lg.name, path = path })
    end
    local rows = VerticalGroup:new{ align = "left" }
    local row
    for i, c in ipairs(cells) do
        if (i - 1) % cols == 0 then
            row = HorizontalGroup:new{ HorizontalSpan:new{ width = gap } }
            table.insert(rows, row)
            table.insert(rows, VerticalSpan:new{ width = gap })
        end
        local chosen = (c.name == nil and not self.chosen) or (c.name and self.chosen and c.name:lower() == self.chosen:lower())
        table.insert(row, Cell:new{ w = cell_w, h = cell_h, path = c.path, label = c.label, word = c.word,
                                    chosen = chosen and true or false,
                                    callback = function() self:pick(c.name) end })
        table.insert(row, HorizontalSpan:new{ width = gap })
    end
    local cancel = Button:new{ text = _("Cancel"), width = math.floor(w / 3), bordersize = Size.border.thick,
                               radius = Size.radius.button, callback = function() UIManager:close(self) end,
                               show_parent = self }
    local box = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = Size.padding.default,
        VerticalGroup:new{
            CenterContainer:new{ dimen = Geom:new{ w = w, h = Screen:scaleBySize(50) },
                TextWidget:new{ text = self.title, face = Font:getFace("tfont", 22), max_width = w } },
            rows,
            CenterContainer:new{ dimen = Geom:new{ w = w, h = cancel:getSize().h + gap }, cancel },
        },
    }
    self[1] = CenterContainer:new{ dimen = Geom:new{ w = sw, h = sh }, box }
    self.box = box
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
    self.ges_events = { TapOutside = { GestureRange:new{ ges = "tap", range = self.dimen } } }
end

function Pick:pick(name)
    UIManager:close(self)
    if self.on_pick then UIManager:nextTick(function() self.on_pick(name) end) end
end

function Pick:onTapOutside(_arg, ges)
    if self.box.dimen and ges and ges.pos and not ges.pos:intersectWith(self.box.dimen) then
        UIManager:close(self)
    end
    return true
end

function Pick:onShow()
    UIManager:setDirty(self, function() return "ui", self.box.dimen end)
end

function Pick:onCloseWidget()
    UIManager:setDirty(nil, function() return "ui", self.box.dimen end)
end

return Pick
