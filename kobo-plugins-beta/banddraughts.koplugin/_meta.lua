local _ = require("gettext")
return {
    name = "banddraughts",
    fullname = _("Band Draughts"),
    version = "1.0.1", -- also add a line to CHANGELOG.md when this changes
    description = _([[Draughts (English rules) in Band Chat & Games: against the computer (five strengths), two players on one device, or another band member online.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
