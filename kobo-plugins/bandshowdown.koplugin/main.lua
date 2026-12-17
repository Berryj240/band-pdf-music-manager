--[[--
Band Mouthpiece Showdown: a game for Band Tools & Games (which lists it with the other games and opens
it in its game screen). This file only says what the game is; the game is bmpsgame.lua, its rules
bmpscore.lua, the cards bmpscards.lua and the cross-section drawings bmpsdraw.lua.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandshowdown",
    is_doc_only = false,
    band_game = {
        id = "showdown",
        name = _("Mouthpiece Showdown"),
        blurb = _("A card game with brass band mouthpieces in five decks: pick a category, the better number wins both cards. Against the computer or another band member."),
        order = 35,
        module = "bmpsgame",
        computer = true,
        online = true,     -- 0.2.0: against a band member through Band Tools & Games' lobby
    },
}

return Plugin
