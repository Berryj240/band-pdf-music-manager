# Band PDF Annotator

## 1.2.3 (beta)
- Annotations follow music the website renamed (a piece renamed or renumbered): Band Sync Tool 1.6.16 moves the file
  instead of downloading it again, and the annotations on it move with it.
- A player renamed or a part folder given a new number on the website: the annotations here follow (with Band
  Sync Tool 1.6.16), so nothing is sent under the old name or number.

## 1.2.2
- The band plugins' lines in Tools now sit together in alphabetical order, whichever are installed.

## 1.2.1
- Fix: on KOReader 2026.07, "Open previous document" with no previous document yet crashed KOReader
  (the public setup page's top-right corner tap). Now it says there's nothing to go back to yet.

## 1.2.0
- Syncing annotations shows Band Sync Tool's "still working" line (or snake) while it waits on the
  band website, and a tap stops it. Needs Band Sync Tool 1.2.2 or later; otherwise as before.

## 1.1.1 (11 Nov 2026)
- Sets the status bar the public setup page asked for (time, battery, progress, light, Wi-Fi), as
  Band Sync Tool does on band Kobos.

## 1.1.0 (beta)
- "Marks" are now "annotations" everywhere: the menus (Sync my annotations now, Annotate on your phone),
  messages, the website addresses it syncs with and the PDF setting for a PDF's own annotations
  (`bandannotator_annotations`). Needs the band website from 11 Nov 2026.

## 1.0.0
- First release: the same as 0.2.3 (beta), now given to every Kobo, not only those trying test versions.

## 0.2.3 (10 Nov 2026, beta)
- A slow band website ("wantread") is reported as "took too long to answer".

## 0.2.2 (9 Nov 2026, beta)
- Divider pages in setlists can't be marked (like title and index pages).

## 0.2.1 (9 Nov 2026, beta)
- Fix: marks saved on the website without a music fingerprint (e.g. from a phone) could leave a
  record on the Kobo that wouldn't load (KOReader turns JSON nulls into something it can't save).

## 0.2.0 (9 Nov 2026, beta)
- **Mark on your phone (QR code):** opens the piece on this page in the band website's marks editor
  on a phone, for your name, no login, for 12 hours. The link is signed by this Kobo, so showing
  the code needs no Wi-Fi. Reminders: send unsent marks first (offered before the code), bring the
  phone's marks back (Get my marks now; a note when the code is closed; asked again before drawing
  on that piece if there's been no sync since).

## 0.1.0 (9 Nov 2026, beta)
- First version, from JBs PDF Annotator 1.6.1 for Band Music Manager.
- Band music: setlists built by Band Sync Tool (their `/BandPieces` piece list) and pieces
  opened on their own from its library. Marks belong to the player chosen in Band Sync Tool
  ("Who are you?") and to the exact music file, so they show in every setlist with that piece.
- Syncs with the band website (`/api/kobo/marks-pull`, `/api/kobo/marks-push`, this Kobo's own
  key): the same marks the website's marks editor shows. Also at every Band Sync Tool sync.
- Any other PDF: marks kept on this device by file name (pieces of a Band Raw PDF Merger setlist
  by their own names); never synced.
