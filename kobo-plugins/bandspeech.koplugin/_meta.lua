local _ = require("gettext")
return {
    name = "bandspeech",
    fullname = _("Band Speech Timer"),
    version = "1.0.0", -- also add a line to CHANGELOG.md when this changes
    description = _([[Speech Timer in Band Chat & Games: an on-screen stopwatch for the speeches at a gig, with a new cheesy message every few seconds. Nothing is recorded or sent.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
