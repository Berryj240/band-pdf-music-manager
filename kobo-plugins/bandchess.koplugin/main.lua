--[[--
Band Chess: a game for Band Tools & Games (which lists it in its menu and opens it in its game
screen). This file only says what the game is; the game is bchessgame.lua.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandchess",
    is_doc_only = false,
    band_game = {
        id = "chess",
        name = _("Chess"),
        blurb = _("Against the computer (six strengths), two players on this device, or another band member."),
        order = 20,
        module = "bchessgame",
        computer = true,
        two = true,
        online = true,
        first = _("White"), second = _("Black"),
        draws = true,
    },
}

return Plugin
