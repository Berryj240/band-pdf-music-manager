local _ = require("gettext")
return {
    name = "bandmetronome",
    fullname = _("Band Metronome"),
    version = "1.0.0", -- also add a line to CHANGELOG.md when this changes
    description = _([[Metronome in Band Chat & Games: the beat shown by boxes on the screen or by flashes of the light, the tempo set with buttons. No Wi-Fi needed.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
