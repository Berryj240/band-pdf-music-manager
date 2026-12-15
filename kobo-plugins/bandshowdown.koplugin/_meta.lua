local _ = require("gettext")
return {
    name = "bandshowdown",
    fullname = _("Band Mouthpiece Showdown"),
    version = "1.0.1", -- also add a line to CHANGELOG.md when this changes
    description = _([[Mouthpiece Showdown in Band Chat & Games: a card game against the computer or another band member (online) with brass band mouthpieces from Denis Wick, Mercer & Barker, Vincent Bach, Alliance, Warburton and Randefalk, in five decks. Pick a category; the better number wins both cards. No Wi-Fi needed against the computer.]]),
    band_requires = "bandchat 1.0.0",
    band_kind = "game", -- a game for Band Chat & Games: the games-only Add or remove list shows these
}
