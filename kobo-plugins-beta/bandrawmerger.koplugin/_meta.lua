local _ = require("gettext")
return {
    name = "bandrawmerger",
    fullname = _("Band Raw PDF Merger"),
    version = "1.0.5", -- also add a line to CHANGELOG.md when this changes
    band_public = true, -- also offered on the public setup page (no login)
    description = _([[Pick PDFs from a folder on this device, put them in order and merge them into one setlist PDF, with bookmarks and an optional title page and index page. Subfolders act as filters. Works with no Wi-Fi and on its own. Band Music Manager · created by John Berry.]]),
}
