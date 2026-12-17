--[[--
Band Noughts and Crosses: a game for Band Tools & Games (which lists it in its menu and opens it
in its game screen). This file only says what the game is; the game is btttgame.lua.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandttt",
    is_doc_only = false,
    band_game = {
        id = "ttt",
        name = _("Noughts and crosses"),
        blurb = _("Three in a row, against the computer, two players on this device, or another band member."),
        order = 40,
        module = "btttgame",
        computer = true,
        two = true,
        online = true,
    },
}

return Plugin
