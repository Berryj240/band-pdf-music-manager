--[[--
Band PDF Annotator: the "Annotate on your phone" screen (from JBs PDF Annotator's).

A QR code the player scans with their phone's camera. It opens this one piece in the
band website's Annotate page for this player, without logging in, for a few hours. The
link is signed by this Kobo (Editor:phoneLink), so showing it needs no Wi-Fi. The annotations
come back to the Kobo with the next sync ("Get my annotations now").
]]

local Blitbuffer = require("ffi/blitbuffer")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local QRWidget = require("ui/widget/qrwidget")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local _ = require("gettext")
local Screen = Device.screen

local PhoneQR = InputContainer:extend{
    modal = true,
    link = nil,      -- the address in the QR code
    title = nil,
    details = nil,   -- piece / player / part
    help = nil,
    on_sync = nil,   -- "Get my annotations now"
    on_close = nil,  -- closed any other way
}

function PhoneQR:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    -- Kobos are mostly used in landscape: there the code sits beside the text,
    -- in portrait above it, so the whole screen always fits.
    local landscape = sw > sh
    local pad = Size.padding.large + Size.border.window
    local quiet = Size.padding.large * 2    -- white space round the code: cameras need a clear border
    local gap = Size.padding.large * 2
    local width, qr_size, text_w
    if landscape then
        width = math.floor(sw * 0.92)
        qr_size = math.floor(math.min(sh * 0.62, (width - 2 * pad) * 0.42))
        text_w = width - 2 * pad - qr_size - 2 * quiet - gap
    else
        width = math.floor(sw * 0.92)
        qr_size = math.floor(math.min((width - 2 * pad) * 0.8, sh * 0.4))
        text_w = width - 2 * pad
    end
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end
    if Device:isTouchDevice() then
        self.ges_events.TapOutside = { GestureRange:new{ ges = "tap", range = Geom:new{ x = 0, y = 0, w = sw, h = sh } } }
    end
    -- 1.4.0: the help text can be longer now (unsent annotations in the code), so if the box
    -- doesn't fit the screen, make the code a little smaller (in landscape that also
    -- widens the text) and lay it out again.
    local room = sh - 2 * Size.margin.default
    for _try = 1, 4 do
        self:build(landscape, width, pad, quiet, gap, qr_size, text_w)
        local over = self.frame:getSize().h - room
        if over <= 0 then break end
        local smaller = landscape and math.floor(qr_size * 0.85) or (qr_size - over)
        smaller = math.max(smaller, math.floor(math.min(sw, sh) * 0.3))
        if smaller >= qr_size then break end
        if landscape then text_w = text_w + (qr_size - smaller) end
        qr_size = smaller
    end
    self[1] = CenterContainer:new{ dimen = Screen:getSize(), self.frame }
end

function PhoneQR:build(landscape, width, pad, quiet, gap, qr_size, text_w)
    local function text(t, face, bold)
        return TextBoxWidget:new{ text = t or "", face = Font:getFace(face), width = text_w, alignment = "center", bold = bold }
    end
    local buttons = ButtonTable:new{
        width = text_w,
        show_parent = self,
        buttons = {{
            {
                text = _("Get my annotations now"),
                callback = function()
                    self.synced = true
                    UIManager:close(self)
                    if self.on_sync then UIManager:nextTick(self.on_sync) end
                end,
            },
            { text = _("Close"), callback = function() UIManager:close(self) end },
        }},
    }
    local function span() return VerticalSpan:new{ width = Size.span.vertical_large } end
    self.qr = QRWidget:new{ text = self.link, width = qr_size, height = qr_size }
    local code = CenterContainer:new{ dimen = Geom:new{ w = qr_size + 2 * quiet, h = qr_size + 2 * quiet }, self.qr }
    local content
    if landscape then
        content = HorizontalGroup:new{
            align = "center",
            code,
            HorizontalSpan:new{ width = gap },
            VerticalGroup:new{
                align = "center",
                text(self.title, "tfont", true), span(),
                text(self.details, "cfont", true), span(),
                text(self.help, "smallinfofont"), span(),
                buttons,
            },
        }
    else
        content = VerticalGroup:new{
            align = "center",
            text(self.title, "tfont", true),
            CenterContainer:new{ dimen = Geom:new{ w = text_w, h = qr_size + 2 * quiet }, self.qr },
            text(self.details, "cfont", true), span(),
            text(self.help, "smallinfofont"), span(),
            buttons,
        }
    end
    self.frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = Size.padding.large,
        content,
    }
end

function PhoneQR:onShow()
    UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
    return true
end

function PhoneQR:onCloseWidget()
    UIManager:setDirty(nil, function() return "ui", self.frame.dimen end)
    if not self.synced and self.on_close then UIManager:nextTick(self.on_close) end
end

function PhoneQR:onTapOutside(_, ges)
    -- Taps on the buttons are handled by them first; a tap anywhere else outside closes.
    if self.frame.dimen and ges and ges.pos and ges.pos:notIntersectWith(self.frame.dimen) then
        UIManager:close(self)
    end
    return true
end

function PhoneQR:onClose()
    UIManager:close(self)
    return true
end

return PhoneQR
