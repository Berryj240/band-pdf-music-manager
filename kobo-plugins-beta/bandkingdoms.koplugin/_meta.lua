local _ = require("gettext")
return {
    name = "bandkingdoms",
    fullname = _("Band Kingdoms"),
    version = "1.0.0", -- also add a line to CHANGELOG.md when this changes
    description = _([[A small turn-based empire game in Band Chat & Games: found cities, explore land and sea, research, and build the greatest kingdom (Catterick, against Tidworth and Winchester played by the computer or by friends sharing the device).]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
