local _ = require("gettext")
return {
    name = "bandsync",
    fullname = _("Band Sync Tool"),
    version = "1.8.2", -- also add a line to CHANGELOG.md when this changes
    description = _([[Keeps the band's setlists on this Kobo: signs in once with the band password, downloads the pieces your parts need and builds each setlist here, so they work without Wi-Fi.]]),
    band_essential = true,
}
