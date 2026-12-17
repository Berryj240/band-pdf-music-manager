--[[--
Band Draughts: a game for Band Tools & Games (which lists it in its menu and opens it in its game
screen). This file only says what the game is; the game is bdrgame.lua.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "banddraughts",
    is_doc_only = false,
    band_game = {
        id = "draughts",
        name = _("Draughts"),
        blurb = _("English rules. Against the computer (five strengths), two players on this device, or another band member."),
        order = 30,
        module = "bdrgame",
        computer = true,
        two = true,
        online = true,
        first = _("Black"), second = _("White"),
        draws = true,
    },
}

return Plugin
