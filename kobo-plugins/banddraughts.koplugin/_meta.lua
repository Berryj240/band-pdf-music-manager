local _ = require("gettext")
return {
    name = "banddraughts",
    fullname = _("Band Draughts"),
    version = "1.0.2", -- also add a line to CHANGELOG.md when this changes
    description = _([[Draughts (English rules) in Band Tools & Games: against the computer (five strengths), two players on one device, or another band member online.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game or tool for Band Tools & Games: its Add or remove list shows these
}
