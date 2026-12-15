# Band Raw PDF Merger – version history

Part of Band Music Manager · created by John Berry.

The version number lives in `_meta.lua` (`version = "…"`) and shows under
Tools → Band Raw PDF Merger → Settings → About.
When the plugin changes: bump the number there and add an entry at the top here.
1.0.0 → 1.0.1 for a small fix, → 1.1.0 for new features, → 2.0.0 for big changes.

## 1.0.5 (15 Dec 2026)
- A PDF whose cross-reference table points to the wrong places ("object N isn't where the table says")
  is now read by scanning the file instead, as KOReader itself does, so it can be merged.

## 1.0.4
- Full-screen screens open with a flashing refresh of the whole screen, so no music is left showing behind them on e-ink.

## 1.0.3
- The band plugins' lines in Tools now sit together in alphabetical order, whichever are installed.

## 1.0.2 (beta)
- Wording: "annotations" instead of "marks"; a PDF's own annotations from Band PDF Annotator 1.1.0
  (`bandannotator_annotations`) are checked before a remake.

## 1.0.1 – 8 Nov 2026
- On a device with Band Sync Tool, a note the first time Make a setlist opens (and in
  About): for band music, Band Offline Setlist Builder works better, as its marks sync
  with the band; this merger is best for PDFs sourced privately. Not shown elsewhere.

## 1.0.0 – 8 Nov 2026
- First Band Music Manager version, from JBs Raw PDF Merger 1.1.1 (same features):
  Source and Output folders, subfolders as filters, title and index pages, bookmarks,
  saved setlists, and a piece list in each merged PDF so a PDF Annotator keeps marks
  per piece.
- Its own names (folder `bandrawmerger`, modules `brm*`, settings `bandrawmerger.lua`),
  so it can sit beside JBs Raw PDF Merger on one device; they don't share settings.
