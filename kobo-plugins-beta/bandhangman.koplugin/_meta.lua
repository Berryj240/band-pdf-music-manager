local _ = require("gettext")
return {
    name = "bandhangman",
    fullname = _("Band Hangman"),
    version = "1.0.1", -- also add a line to CHANGELOG.md when this changes
    description = _([[Hangman in Band Chat & Games: band-themed words against the computer, or band words online: anyone sets a word for the whole band, everyone plays their own go, with leaderboards.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
