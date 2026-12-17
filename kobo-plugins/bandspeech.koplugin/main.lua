--[[--
Band Speech Timer: a game for Band Tools & Games (it lists it in its menu and opens it in its game
screen, btmgame.lua). A plain on-screen stopwatch with cheesy messages: nothing is recorded or sent.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandspeech",
    is_doc_only = false,
    band_game = {
        id = "speech",
        name = _("Speech Timer"),
        blurb = _("A stopwatch for the speeches, with something to read while you wait."),
        order = 2,
        tool = true,      -- (1.0.1) a tool: Band Tools & Games lists tools before games
        module = "btmgame",
        computer = true,
    },
}

return Plugin
