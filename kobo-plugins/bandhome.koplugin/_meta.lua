local _ = require("gettext")
return {
    name = "bandhome",
    fullname = _("Band Home"),
    version = "1.8.1", -- also add a line to CHANGELOG.md when this changes
    description = _([[The band's home screen: shown when KOReader starts, with your part's setlists and big buttons for syncing, making a setlist, Band Tools & Games, who you are and more. Can be turned off, and opened any time from the band logo at the top of the menu.]]),
    band_requires = "bandsync 1.0.0",
    band_essential = true, -- on every band Kobo
}
