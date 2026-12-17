--[[--
Band 80s Games (was Band Snake, 0.1.0): a game for Band Tools & Games, which lists it in its menu
and opens it in its game screen. Inside, a games-console layout (b80console.lua: arrows on the
left, the field in the middle, A, B and Start on the right) and an "80s Games" dropdown to pick
the game: Snake (b80snake.lua), Sky Raiders (b80invaders.lua), Blocks (b80blocks.lua). More games: add a module and
a line to b80console.lua's GAMES.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "band80s",
    is_doc_only = false,
    band_game = {
        id = "eighties",
        name = _("80s Games"),
        blurb = _("Snake, Sky Raiders and Blocks, with arrows on the left and A, B and Start on the right."),
        order = 50,
        module = "b80console",
        computer = true,   -- one line in the menu: games for one
    },
}

return Plugin
