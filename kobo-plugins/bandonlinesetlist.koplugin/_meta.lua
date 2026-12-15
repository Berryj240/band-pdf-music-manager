local _ = require("gettext")
return {
    name = "bandonlinesetlist",
    fullname = _("Band Online Setlist Builder"),
    version = "1.1.3", -- also add a line to CHANGELOG.md when this changes
    band_essential = true, -- on every band Kobo (13 Nov: Band Home has buttons for it)
    band_requires = "bandsync 1.0.0",
    description = _([[Make a setlist for the whole band on this Kobo and save it to the band website, the same as its setlist builder. Every Kobo builds its parts at its next sync. Needs Wi-Fi; Band Offline Setlist Builder works without.]]),
}
