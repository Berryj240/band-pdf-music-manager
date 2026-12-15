local _ = require("gettext")
return {
    name = "bandchat",
    fullname = _("Band Chat & Games"),
    version = "1.1.1", -- also add a line to CHANGELOG.md when this changes
    band_essential = true, -- on every band Kobo; each game is its own optional plugin
    description = _([[The band's chat (messages to the whole band), and the home of the band's games: each game is its own plugin, added in Band Updater. Needs the internet for chat and online games. A big "Back to music" button takes you straight back to the music.]]),
    band_requires = "bandsync 1.0.0",
}
