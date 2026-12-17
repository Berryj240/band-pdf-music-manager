local _ = require("gettext")
return {
    name = "bandspeech",
    fullname = _("Band Speech Timer"),
    version = "1.0.1", -- also add a line to CHANGELOG.md when this changes
    description = _([[Speech Timer in Band Tools & Games: an on-screen stopwatch for the speeches at a gig, with a new cheesy message every few seconds. Nothing is recorded or sent.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game or tool for Band Tools & Games: its Add or remove list shows these
}
