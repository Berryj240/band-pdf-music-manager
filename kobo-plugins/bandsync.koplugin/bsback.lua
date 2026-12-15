--[[--
"◀ Back to music" with the name of the music it goes back to underneath (John, 13 Nov 2026), the
same size as the plain button it replaces (the words are smaller to make room).

Where Back to music goes: the piece open under this screen, or else the last piece read (it's
opened again). The name drops the part, like Band Home's buttons: built setlists and library
pieces are named "<setlist or piece> - <NN> - <part>.pdf". With nothing to go back to, the plain
button is used.

The same file is in each plugin that uses it, under that plugin's prefix (bcback, bsback).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local CenterContainer = require("ui/widget/container/centercontainer")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local _ = require("gettext")

local M = {}

local function isFile(p)
    local lfs = require("libs/libkoreader-lfs")
    return type(p) == "string" and lfs.attributes(p, "mode") == "file"
end

--- The file Back to music goes to, or nil.
function M.target()
    local ok, ReaderUI = pcall(require, "apps/reader/readerui")
    local doc = ok and ReaderUI.instance and ReaderUI.instance.document
    if doc and type(doc.file) == "string" then return doc.file end
    local last = G_reader_settings and G_reader_settings:readSetting("lastfile")
    if isFile(last) then return last end
    return nil
end

--- A file's name for the button: no folders, no ".pdf", no " - NN - <part>" at the end.
function M.name(path)
    if type(path) ~= "string" then return nil end
    local name = path:match("([^/]+)$") or path
    name = name:gsub("%.[Pp][Dd][Ff]$", "")
    local cut, from = nil, 1
    while true do
        local i, j = name:find(" %- %d+ %- ", from)
        if not i then break end
        cut, from = i, j + 1               -- the last one: a title may hold " - 04 - " itself
    end
    if cut and cut > 1 then name = name:sub(1, cut - 1) end
    return name
end

local BackButton = InputContainer:extend{
    width = nil, height = nil, title = "", sub = "", callback = nil, show_parent = nil,
}

function BackButton:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.ges_events = {
        TapBack = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
    }
    local border = Size.border.thick
    local inner_w = self.width - 2 * (border + Size.padding.small)
    local inner_h = self.height - 2 * border
    -- the two lines as big as fit the button's height
    local tsize, ssize = 18, 14
    local title, sub
    while true do
        title = TextWidget:new{ text = self.title, face = Font:getFace("cfont", tsize), bold = true, max_width = inner_w }
        sub = TextWidget:new{ text = self.sub, face = Font:getFace("cfont", ssize), max_width = inner_w }
        if title:getSize().h + sub:getSize().h <= inner_h or tsize <= 11 then break end
        title:free(); sub:free()
        tsize, ssize = tsize - 1, math.max(9, ssize - 1)
    end
    self.frame = FrameContainer:new{
        width = self.width, height = self.height, padding = 0, margin = 0,
        bordersize = border, radius = Size.radius.button, background = Blitbuffer.COLOR_WHITE,
        CenterContainer:new{
            dimen = Geom:new{ w = self.width - 2 * border, h = inner_h },
            VerticalGroup:new{ align = "center", title, sub },
        },
    }
    self[1] = self.frame
end

function BackButton:getSize() return Geom:new{ w = self.width, h = self.height } end

function BackButton:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    self.frame:paintTo(bb, x, y)
end

function BackButton:onTapBack()
    if self.tapped then return true end
    self.tapped = true
    local d = self.dimen
    UIManager:widgetInvert(self.frame, d.x, d.y, d.w, d.h)
    UIManager:setDirty(nil, "fast", d)
    UIManager:scheduleIn(0.15, function()
        self.tapped = false
        if self.callback then self.callback() end
    end)
    return true
end

--- The Back to music button: opts = { text_font_size, height, padding_h, callback, show_parent }
-- (as for the plain Button). With somewhere to go back to, the same size with the name below.
function M.button(opts)
    local plain = Button:new{
        text = "◀  " .. _("Back to music"),
        text_font_size = opts.text_font_size,
        text_font_bold = true,
        bordersize = Size.border.thick,
        radius = Size.radius.button,
        padding_h = opts.padding_h or Size.padding.large,
        height = opts.height,
        callback = opts.callback,
        show_parent = opts.show_parent,
    }
    local ok, name = pcall(function() return M.name(M.target()) end)
    if not ok or not name or name == "" then return plain end
    local size = plain:getSize()
    plain:free()
    return BackButton:new{
        width = size.w, height = size.h,
        title = "◀  " .. _("Back to music"), sub = name,
        callback = opts.callback, show_parent = opts.show_parent,
    }
end

return M
