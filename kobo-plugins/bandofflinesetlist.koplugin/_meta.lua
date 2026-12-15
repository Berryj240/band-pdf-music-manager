local _ = require("gettext")
return {
    name = "bandofflinesetlist",
    fullname = _("Band Offline Setlist Builder"),
    version = "1.4.0", -- also add a line to CHANGELOG.md when this changes
    band_essential = true, -- on every band Kobo (13 Nov: Band Home has buttons for it)
    band_requires = "bandsync 1.6.21",
    description = _([[Make your own setlist with no Wi-Fi, from the band's music already on this Kobo, in your parts. It's kept on this Kobo only (the band website isn't changed), and your annotations show on it as on the band's setlists.]]),
}
