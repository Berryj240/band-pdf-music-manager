--[[--
Band Metronome: a game for Band Tools & Games (it lists it with the other games and opens it in its
game screen, bmetgame.lua). Beat boxes on the screen, the tempo set with buttons, and a quick flash of
the frontlight on the first beat of each bar where the device has a light. No Wi-Fi needed.
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandmetronome",
    is_doc_only = false,
    band_game = {
        id = "metronome",
        name = _("Metronome"),
        blurb = _("The beat on the screen or with the light, to set the tempo or count in."),
        order = 1,
        tool = true,      -- (1.0.1) a tool: Band Tools & Games lists tools before games
        module = "bmetgame",
        computer = true,
    },
}

return Plugin
