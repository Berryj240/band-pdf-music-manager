local _ = require("gettext")
return {
    name = "band80s",
    fullname = _("Band 80s Games"),
    version = "1.0.0", -- also add a line to CHANGELOG.md when this changes
    description = _([[80s Games in Band Chat & Games: Snake, Sky Raiders and Blocks (falling blocks) on a games-console screen, arrows on the left, A, B and Start on the right.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
