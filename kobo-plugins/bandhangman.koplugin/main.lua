--[[--
Band Hangman: a game for Band Tools & Games (which lists it in its menu and opens it in its game
screen). This file only says what the game is; the game is bhanggame.lua.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandhangman",
    is_doc_only = false,
    band_game = {
        id = "hangman",
        name = _("Hangman"),
        blurb = _("Guess the band word, one letter at a time; online, words set for the whole band, with leaderboards."),
        order = 10,
        module = "bhanggame",
        computer = true,
        online = true,
        words = true,
    },
}

return Plugin
