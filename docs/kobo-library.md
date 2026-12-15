# The music library on a Kobo

How Band Sync Tool keeps the band's music on a device, and the format of its index. Written from
Band Sync Tool 1.6.4 (`bscore.lua`, `main.lua`); Band Offline Setlist Builder and Band PDF Annotator
read the same files. Keep this file in step when either changes.

## Folders

`<music folder>` is always called **Band Music**: `/mnt/onboard/Band Music` on a Kobo, chosen at the
first sync elsewhere (setting `local_root` in `koreader/settings/bandsync.lua`).

```
<music folder>/
  .library/                                   hidden: everything below is Band Sync Tool's
    library.lua                               the index (below)
    <ensemble id>/<part folder>/<file>.pdf    each piece downloaded once, as named in Dropbox
    _logos/<hash>.png                         title-page logos, by content hash
    preloaded.json                            pieces Set up a Kobo copied from a computer (until used)
  <Ensemble name>/<Setlist>/<Setlist> - <folder> - <Part>.pdf     built setlists (a folder each)
  <Ensemble name>/<Setlist> - <folder> - <Part>.pdf               ... or side by side (setting `flat`)
  My Offline Setlists/<Ensemble>/<Title>/<Title> - <folder> - <Part>.pdf   Band Offline Setlist Builder
  Getting started.pdf                         put there by Set up a Kobo; never touched by a sync
```

- The ensemble's **id**, not its name, names its library folder, since names can change. Ids, part
  folders and built file names go through `Core.safe_name` (no `\ / : * ? " < > |` or control
  characters, no leading or trailing dots).
- A library file keeps the music's Dropbox name (`Piece - NN - Part.pdf`), so a piece opened from
  the library is found by the Annotator from its path alone (`Core.libraryLoc`).
- Renames (Band Sync Tool 1.6.16): a part folder given a new number on the website is followed by moving
  `<ensemble id>/<old>` to `<new>` and its index entries (`renames_done` in `settings/bandsync.lua` = the
  newest rename applied); a file renamed on the website is moved to its new name when its size and content
  hash match one the sync is removing, instead of downloaded again.
- Built setlists carry `/BandPieces` in their PDF info (see CLAUDE.md, Band Sync Tool), which is how
  annotations on a setlist page reach the right piece.

## `library.lua`

A Lua file returning one table, written by `Core.serialize` (keys sorted, so it diffs cleanly) and
read by `Core.load_index` in an empty environment. A missing or unreadable file = `{ v = 1, ensembles = {} }`:
the next sync downloads what it needs again.

```lua
return {
  v = 1,
  logos = {                                   -- every logo the site has (1.5.0)
    { name = "Club crest", size = 12345, hash = "<Dropbox content hash>" },
  },
  site_logo = { name = "Club crest", size = 12345, hash = "<Dropbox content hash>" },
                                              -- the site logo (1.6.10; nil when none is set): one of the
                                              -- logos above, already in _logos/; Band Home shows it via
                                              -- BandSync:siteLogoFile(), never going online
  ensembles = {
    ["<ensemble id>"] = {
      name = "Brass Quintet",                 -- as the website last called it

      files = {                               -- the library: what's downloaded and checked
        ["01/Slaidburn - 01 - Trumpet 1.pdf"] = { size = 81234, hash = "<Dropbox content hash>" },
      },

      built = {                               -- the setlist parts built on this device
        ["<setlist title>\n<part folder>"] = {
          path = "/mnt/onboard/Band Music/Brass Quintet/Spring/Spring - 01 - Trumpet 1.pdf",
          sig = "format:4\n<updated>\n...",   -- what it was built from (below)
          inputs = { "01/Slaidburn - 01 - Trumpet 1.pdf", "18/..." },  -- library files it uses
        },
      },

      parts = {                               -- the website's part rules, last seen (online syncs only)
        { folder = "01", name = "Trumpet 1", include = {} },
        { folder = "19", name = "All Percussion", include = { "18" } },
      },

      catalog = {                             -- what Band Offline Setlist Builder works from with no Wi-Fi
        library = { ["01"] = { { file = "...", size = 0, hash = "..." } } },  -- the sync answer's listing
        setlists = { { title = "Spring", pieces = { "Slaidburn", "@divider:Encores" },
                       include_title = true, include_index = true, logo = "Club crest" } },
        filters = { { name = "Marches", items = { { piece = "Slaidburn" }, { divider = "Encores" } },
                      unknown = {} } },
        filters_changed = "2026-11-12T15:01:24 · 1 · fbfb65cc6186",  -- 1.6.4: refetch only when it differs
        lengths = { ["Slaidburn"] = "3:12" },
        at = "2026-11-12 15:01",              -- when this catalog was made
      },
    },
  },
}
```

- `files` keys are `<part folder>/<file>`; the file sits at `.library/<id>/<folder>/<file>`. A file
  is trusted only when it's in `files` **and** on disk with the website's `hash`.
- `built` keys are the setlist's title and the part folder joined by a newline. A part is rebuilt
  when its `sig` differs, its `path` differs (moved instead, when only the place changed), or the
  file is gone.
- `sig` = `format:<BUILD_FORMAT>`, the setlist's `updated`, title page and index choices, the part
  name, the QR link and logo hash when there's a title page, then one line per entry:
  `<folder>/<file>=<hash>`, `missing:<piece>`, `divider:<name>`, `len:<m:ss>`. Raising
  `Core.BUILD_FORMAT` (now 4) rebuilds every setlist once. `\nlogo-missing` is added when the logo
  couldn't be fetched, so the part is made again at the next sync.
- An ensemble no longer in the sync answer is removed completely: its library folder, its built
  setlists and its index entry.

## `preloaded.json`

Written by Set up a Kobo's Load the music now (JSON, merged every 40 files):

```json
{ "v": 1, "player": "Alice", "loaded": "12 Nov 2026 15:01", "files": { "<ensemble id>": { "01/Slaidburn - 01 - Trumpet 1.pdf": { "size": 81234, "hash": "..." } } } }
```

At the next sync a planned download whose file is already there, with the listed size and the same
hash in this list, goes into `files` instead of being downloaded; used entries are taken out, and the
file is deleted when empty.

## Other files Band Sync Tool keeps

- `koreader/settings/bandsync.lua`: site, Kobo key, player, names, part choices per name, settings
  (`cache_parts`, `flat`, `local_root`, ...). See CLAUDE.md, Band Sync Tool.
- `koreader/settings/bandsync_waits.lua`: how long each kind of website wait usually takes (the
  snake's score).
