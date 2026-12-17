--[[--
Band Kingdoms: a small turn-based empire game for Band Tools & Games (Tools → Band Tools & Games →
Kingdoms), which opens it in its game screen (bcframe.lua: Back to music, ⋯ menu).
Ported from JBs Kingdoms 0.3.0 (13 Nov 2026); this file only says what the game is.

Files: bkingrules (data), bkingmap (seeded hex map), bkingcore (every rule; no screen code),
bkingai (the computer sides), bkingview (the map on screen), bkinggame (the game screen),
bkingcity (city and research dialogs). Saved in koreader/settings/bandkingdoms.lua (Band Chat &
Games hands every game its own settings file); nothing else is touched.

Up to three kingdoms: Catterick (side 1, always a person), Tidworth and Winchester (each a person,
the computer or nobody); people share the device and take their go in turn. Online: two band members, a kingdom each (bkingonline.lua).
]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local _ = require("gettext")

local Plugin = WidgetContainer:extend{
    name = "bandkingdoms",
    is_doc_only = false,
    band_game = {
        id = "kingdoms",
        name = _("Kingdoms"),
        blurb = _("Found cities, explore land and sea, research and build the greatest kingdom: Catterick against Tidworth and Winchester, each played by the computer or by friends sharing this device."),
        order = 60,
        module = "bkinggame",
        online = true,     -- two band members, one kingdom each (bkingonline.lua)
        computer = true,   -- one line in the menu: who plays each side is chosen in ⋯ → New game
    },
}

return Plugin
