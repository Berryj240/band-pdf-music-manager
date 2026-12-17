local _ = require("gettext")
return {
    name = "bandchess",
    fullname = _("Band Chess"),
    version = "1.0.2", -- also add a line to CHANGELOG.md when this changes
    description = _([[Chess in Band Tools & Games: against the computer (six strengths; the top two use the Stockfish engine on Kobos), two players on one device, or another band member online.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game or tool for Band Tools & Games: its Add or remove list shows these
}
