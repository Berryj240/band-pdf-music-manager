local _ = require("gettext")
return {
    name = "bandupdater",
    fullname = _("Band Updater"),
    version = "1.4.0", -- also add a line to CHANGELOG.md when this changes
    band_essential = true, -- on every band Kobo; can't be removed
    description = _([[Keeps the band plugins up to date from the band website. Checks each time you sync your music; updates are checked before they're used, and a version that doesn't start is put back automatically. Also adds the plugins the band wants on every Kobo, lets you add or remove the others, and try beta test versions.]]),
}
