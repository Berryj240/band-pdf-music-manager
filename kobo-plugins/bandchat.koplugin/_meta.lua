local _ = require("gettext")
return {
    name = "bandchat",
    fullname = _("Band Tools & Games"),
    version = "1.2.0", -- also add a line to CHANGELOG.md when this changes
    band_essential = true, -- on every band Kobo; each game is its own optional plugin
    description = _([[The home of the band's tools (Metronome, Speech Timer) and games: each is its own plugin, added in Band Updater. Games against another band member need the internet; everything else works without it.]]),
    band_requires = "bandsync 1.0.0",
}
