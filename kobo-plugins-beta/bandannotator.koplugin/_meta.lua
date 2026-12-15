local _ = require("gettext")
return {
    name = "bandannotator",
    fullname = _("Band PDF Annotator"),
    version = "1.2.3", -- also add a line to CHANGELOG.md when this changes
    band_essential = true, -- on every band Kobo
    band_public = true, -- also offered on the public setup page (no login), once released
    description = _([[Draw on your PDFs (pen, line, arrow, eraser, undo) with a finger or a pen, on the device. Annotations are kept with each PDF. On a Kobo signed in to a band website, a player's annotations on the band's music sync with it.]]),
}
