# Band Sync Tool

Band Music Manager · created by John Berry

## 1.8.2
- Pinch and spread / long press zoom: a two-page sheet cropped tightly top and bottom (near-square halves) is now split;
  every sheet is checked again once.

## 1.8.1
- Pinch and spread / long press zoom: title, index, divider and "not in the music yet" pages are never split in two,
  only pages of real music (read from the setlist's own page list); other PDFs as before.

## 1.8.0
- Long press a page button to zoom (when touch is locked): Settings and Band Home's ⋯; hold back = whole page, hold
  forward = page width (two-page sheets split); a short press turns the page on release while touch is locked.

## 1.7.1
- Building a setlist no longer stops at a PDF whose cross-reference table points to the wrong places ("object N isn't
  where the table says"): the file is scanned for its objects once, as MuPDF does.
- Pinch and spread: two-page sheets weren't found at all on KOReader 2026.07 and newer (its page-drawing call gained a
  `saturation` argument, so the check failed and counted every sheet as one page). Also found more often (a larger check, a page number or speck in the gap allowed);
  1.7.0's saved answers are asked again; a failed check says why on screen (once a run).

## 1.7.0
- Pinch and spread to zoom (Settings, also at the top of Band Home's ⋯ menu; off unless turned on): spread = the
  page fills the width, a two-page sheet one page at a time; pinch = the whole page again. Per file. `bszoom.lua`.

## 1.6.25
- A piece played twice in a row (the same file again) gets its own index row and bookmark each time; before, the
  second time was folded into the first row. `BUILD_FORMAT = 5`, so every setlist is made again once.

## 1.6.24
- Setlist builders can start filled in from a copy of a setlist (`preload`), with a free "(my copy)" title.

## 1.6.23
- Friendlier wording about a player's parts ("your parts", "more parts to choose from"), nothing about what they "may have".

## 1.6.22 (beta)
- `deleteBuiltSetlist` / `builtSetlistOf`: remove every built part of a band setlist from this Kobo (files, KOReader's
  settings and history, index entries, empty folders), for Band Home's press-and-hold Delete.

## 1.6.21 (beta)
- The shared setlist builder screens let a source say which ensemble to open on and give the top line as a function
  (for Band Offline Setlist Builder 1.3.0). A setlist begun in a different ensemble is cleared, with a note.

## 1.6.20 (beta)
- A music sync no longer sends anything for Speech Timer (it's a plain stopwatch now, with nothing to send).

## 1.6.19 (beta)
- The screen that asks which parts of an ensemble this Kobo should keep has a tick and a cross at the top right,
  instead of "Keep the ticked parts on this Kobo →" as a last row that looked like another part. The tick asks
  "Keep these parts?" (its other button is now Back); the cross leaves without changing anything. Older KOReaders
  that can't take the new top bar keep the old last row.

## 1.6.18 (beta)
- A music sync also sends Speech Timer's timings (Band Speech Timer) and brings back its leaderboard.

## 1.6.17 (beta)
- The Getting started guide in the music folder is kept up to date: when the website's guide changes (new wording,
  the band's name, address or logo), a sync fetches the new one. A guide that was deleted isn't put back.

## 1.6.16 (beta)
- Music the website renamed (a piece renamed or renumbered) is moved on the Kobo instead of downloaded again, with
  KOReader's own settings for it; Band PDF Annotator 1.2.3 moves its annotations too.
- A player renamed or a part folder given a new number on the website is followed at the start of the next sync, before
  anything else: who this Kobo is set to, each name's kept parts (nobody is asked about their parts again), the music
  already downloaded (moved, not downloaded again) and, with Band Home 1.3.3 and Band PDF Annotator 1.2.3, the chosen
  instrument and annotations. A renumbered part's setlists are made again on the Kobo (their file names hold the number).

## 1.6.15 (beta)
- TRIAL: fetches the band's small Home button picture from the website at a sync (into KOReader's icons folder as bandhome.logo.png) and removes it when the website is back to the treble clef.

## 1.6.14 (beta)
- The setlist builders' top bar has a treble clef button at the left (closes the builder and opens Band Home; only when Band Home is installed), and Back to music now sits beside ⋯ at the right.

## 1.6.13 (beta)
- A sync waiting for Wi-Fi that was cancelled (No to the Wi-Fi question) can't start by itself later: a request that has
  waited more than 3 minutes is ignored.

## 1.6.12 (beta)
- The music folder is chosen with KOReader's folder browser instead of typing a path (John, 14 Nov): the first sync
  on a phone or tablet and Settings → Music folder offer the suggested folder with "Use this folder", or "Choose a
  different folder…" (tap to open folders, press and hold to choose, make a new one). A typed box stays only as a
  fallback for a KOReader with no folder browser.

## 1.6.11
- Turns standby off on a Kobo Libra 2 or Libra H2O once (the Libra Colour keeps it), if it's still the band's 4 seconds:
  on John's Libra 2 the kernel refused standby and the Kobo froze until it was restarted, twice in one day.

## 1.6.10
- Keeps which of the website's logos is the site logo (for Band Home's top bar); BandSync:siteLogoFile().

## 1.6.9 (beta)
- The setlist builders' "Back to music" button shows the name of the music it goes back to underneath
  (the piece open under the builder, or else the last one read), at the same size as before.

## 1.6.8 (beta)
- Tells other band plugins when a sync has finished, so Band Home can come back afterwards.

## 1.6.7 (beta)
- Stuck Wi-Fi: when KOReader's Wi-Fi looks connected but isn't (Network info greyed out), or
  nothing has connected after a minute, or the internet can't be reached, Wi-Fi is turned off and
  on again once ("Wi-Fi seems stuck…") before giving up. Before, only restarting KOReader helped.

## 1.6.6
- Full-screen screens open with a flashing refresh of the whole screen, so no music is left showing behind them on e-ink (the setlist builders, Who are you, Choose parts); closing the last builder screen flashes too.

## 1.6.5

- The waiting snake moves twice as fast (redrawn twice a second).

## 1.6.4

- Syncs fetch an ensemble's filters only when the website says they've changed since last time
  (quicker "what's new").

## 1.6.3
- The band plugins' lines in Tools now sit together in alphabetical order, whichever are installed.

## 1.6.2
- Fix: on KOReader 2026.07, tapping the top-right corner ("Open previous document") with no previous
  document yet (a new Kobo with only the Getting started guide opened) crashed KOReader. Now it says
  there's nothing to go back to yet.

## 1.6.1
- Applies the Kobo setup page's "file names only, everywhere" for the file browser (KOReader keeps that
  view in the cover browser's own database, which the page can't write).

## 1.6.0
- Settings → A folder for each setlist (on by default, as before): off puts all of an ensemble's setlists
  side by side in the ensemble's folder, as JBs Cloud Storage's "all in one folder". Each ensemble keeps its
  own folder either way. Switching moves the setlists already here straight away (with KOReader's page,
  history and annotations for them); nothing is built or downloaded again.
- Asked once at the first sync, like JBs Cloud Storage: more than 3 parts → which way; 3 or fewer → one
  folder. A Kobo that already has setlists keeps a folder for each.

## 1.5.1
- Index page: always one page (more columns and smaller text when it's long, as the website's printed parts
  now are), and its rows no longer jump to a piece when tapped. Every setlist is rebuilt once (BUILD_FORMAT 4),
  without downloading anything.
- Opens the Getting started guide the first time KOReader starts after Set up a Kobo put it on
  ("band_open_first", once), instead of KOReader's own quick start guide.

## 1.5.0 (beta)
- The setlist builders' screens get the band's top bar (bsbar): ◀ Back to music, the screen's title,
  ⋯ for the less-used things and ✕; Add pieces has Search, Filters and Jump to letter as three buttons.
  On a KOReader that can't take the bar, the old title bar and rows are kept.
- Title-page logos: each sync fetches the site's logos (ten at most), so the builders can offer them
  (bslogopick: small pictures); the builders' setlists can carry a logo.

## 1.4.0 (beta)
- Music folder: on a device that isn't a Kobo, the first sync asks where the music should go, with a
  suggestion filled in (a "Band Music" folder in KOReader's home folder if one is set, else at the top of
  the storage KOReader is on), and checks the folder can be used. A Kobo's stays /mnt/onboard/Band Music.
- Settings → Music folder asks whether to move the music there (nothing downloaded again; setlists,
  history and the home folder follow) or leave the old folder and download again into the new one.

## 1.3.1 (beta)
- Works with the Kobo setup page's settings for playing music: the band's status bar ("band_footer")
  is merged into KOReader's own status bar settings when KOReader starts; Wi-Fi a sync turned on
  is turned off again afterwards when "Action when done with Wi-Fi" is "Turn off".
- KOReader's history is told about files a sync, Empty cache or the offline builder removed, so
  "Open previous document" skips them.

## 1.3.0 (beta)
- Setlists can have a logo on their title page (chosen in the website's setlist builder): it's
  fetched once from the website and drawn beside the YouTube QR code, or centred on its own.
- "Marks" are called "annotations" everywhere (works with Band PDF Annotator 1.1.0 and the website's
  new annotation addresses).

## 1.2.5 (beta)
- Turning "Download the whole library of my parts" on or off shows its note until you press OK,
  instead of closing by itself before it could be read.

## 1.2.4 (beta)
- While waiting for the band website, a little self-playing snake game (like an old phone's) shows
  instead of the moving dots, with a score going up to 100 at about the time the wait should end.
  The Kobo learns how long each kind of wait usually takes, so the score gets more accurate. A tap
  still stops the wait. Where the snake can't be drawn, the moving dots are used as before.

## 1.2.3 (beta)
- Zip batches are gone again: Dropbox took over 90 seconds to prepare each batch, while fetching
  pieces one at a time runs at under a second each. First syncs are now one at a time only.
- "Asking what's new" is much quicker for players allowed many parts: the Kobo tells the website
  which parts this name has turned down here, and their music is left out of the answer (it was
  about 1.5 MB for the main band).
- Download links are asked for in as few requests as makes sense: up to 70 in one, otherwise 50
  at a time.
- The summary says how long the downloads took ("Downloaded 150 pieces in 2 min 10 s.").

## 1.2.2 (beta)
- The device no longer goes to sleep by itself while a sync runs (a sleeping Kobo drops its Wi-Fi
  and the sync stopped part way). The power button still puts it to sleep.
- While waiting for the band website or Dropbox (asking what's new, filters, download links, getting
  batches ready, each zip download), a line moves on the screen once a second with the seconds so
  far, and zip downloads show how many MB have arrived, so it's clear the device hasn't frozen.
  A tap stops the wait.
- Fix: if the file browser was showing a folder that the sync removed (a setlist taken off the
  website, or a name swap), going "Up" crashed KOReader. The file browser now moves up to the nearest
  folder that's still there. The same after Empty cache.

## 1.2.1 (beta)
- Fix: Empty cache crashed ("Too many open files") when removing hundreds of pieces. Folders are now
  closed as soon as they've been read, and each one is checked once after the pieces are gone.

## 1.2.0 (beta)
- Big downloads (a first sync: 10 or more pieces for an ensemble) come in zip batches straight
  from Dropbox, about 30 MB or 60 pieces each, instead of one link, connection and screen update
  per piece. Each batch is checked piece by piece (size and check sum) as it's unpacked. A batch
  that can't be zipped or keeps failing is fetched one piece at a time as before, so nothing is lost
  on an older website or before the ensemble's Dropbox has been connected again.
- The screen updates at most every 2 seconds while downloading (each e-ink update is slow).
- The sync summary says how long the batches and the one-at-a-time pieces took; KOReader's log has
  the full timing (preparing, downloading, unpacking, screen updates).

## 1.1.0
- Never adds parts by itself: parts offered for the first time (an ensemble's first sync, a newly
  given part, a different name) are listed to tick, then confirmed ("Keep the ticked parts on this
  Kobo"). A part offered on its own starts ticked; "none" is remembered and not asked again.
- Each name used on this Kobo keeps its own parts (on this Kobo only). Switching names starts with
  the parts this Kobo kept for the name before ticked. Setlists of parts the new name doesn't keep
  are removed; their music stays in the hidden library (Empty cache clears it).
- A folder missing from the website's answer no longer has its downloaded pieces removed.
- Loading a setlist in the setlist builders can list the pieces that aren't on this Kobo.

## 1.0.1
- Band Offline Setlist Builder only offers the ensembles you have parts in: with just one, it goes
  straight to it instead of asking which ensemble.
- Band Online Setlist Builder can put a setlist it has just saved on this Kobo straight away
  (`buildSetlist`): only that setlist and its pieces, from the website's answer to the save.

## 1.0.0
- First release: the same as 0.9.0 (beta), now given to every Kobo, not only those trying test versions.

## 0.9.0 (beta)
- A setlist with a YouTube playlist (ticked by an admin on the band website) gets the playlist's
  QR code on its title page, under the title; tapping it opens the playlist too. Setlists whose
  playlist changes are built again.

## 0.8.0 (beta)
- A setlist deleted on the website now takes its folder with it: KOReader's own .sdr folder (the
  reading position, kept beside a PDF once it's opened) went unnoticed, so the folder stayed.
  Folders left behind like that by earlier versions are tidied at the next sync.
- Keeps what each sync learns about each ensemble (its music for your parts, setlists, filters),
  and has the shared screens (bssetlist.lua, bssetcore.lua) for Band Online Setlist Builder and
  Band Offline Setlist Builder.
- Part PDFs can say what a missing piece's page shows, and who made them (for the offline builder).

## 0.7.1 (beta)
- When the band website is slow to answer (often: waking up), the request is tried once more
  after a short pause with longer to answer; the "wantread" error now shows as "took too long to
  answer. It may be waking up".

## 0.7.0 (beta)
- A piece can have several files in a part (the website now lists every file a part folder holds
  for it, included folders first, the same file once): they follow one another in the setlist,
  the index shows the piece once, and each file's bookmark names its part (e.g. "Slaidburn ·
  Snare Drum"). Every setlist is built again once.

## 0.6.1 (beta)
- Settings: "Cache parts locally" is now "Download the whole library of my parts", and turning it on
  explains that it can take a while and a few syncs, and that partial downloads are kept.

## 0.6.0 (beta)
- Section dividers from the website's setlists: a page with the divider's name, a bookmark,
  and a bold, unnumbered row in the index.

## 0.5.0 (beta)
- Uses music loaded onto the Kobo from a computer by the website's Set up a Kobo page
  (`.library/preloaded.json`): files with the size and fingerprint the website lists aren't
  downloaded again; the summary says how many were used.

## 0.4.1 (beta)
- When the band website is busy (many Kobos syncing at once), a batch of download links is asked
  for a second time after a short pause before that ensemble is left for the next sync.

## 0.4.0 (beta)
- With Band Updater installed, Sync music now checks for plugin updates after the marks; after an
  update KOReader restarts by itself and shows the summary (Android: close and reopen). If a new
  Band Updater doesn't start, its previous version is put back.

## 0.3.0 (beta)
- With Band PDF Annotator installed, Sync music now syncs your marks first, and its summary says
  how that went.
- Pieces opened on their own from the music library share their marks with the setlists they're
  in (Band PDF Annotator asks Band Sync Tool which piece a library file is).
- Fix: a setlist's piece list now names the folder each piece's music came from (e.g. 18 for a
  snare piece in All Percussion), so marks follow the music file.

## 0.2.0 (beta)
- Follows "Also include in builds" on the ensemble's Parts sheet: e.g. All Percussion's setlists
  use the Snare folder's music too, downloaded once. The rules are kept on the Kobo (for building
  offline later).
- Archived setlists are no longer sent to Kobos, so they're removed at the next sync.

## 0.1.0 (beta)
- First version. Tools → Band Sync Tool: Sync music now, Who are you, Choose parts, Settings.
- Signs in once with the band password; the Kobo then has a key of its own (the password isn't kept).
- Downloads the pieces your parts need into a hidden library (`Band Music/.library`) and builds
  each setlist part on the Kobo: title page, index page, pieces, and a page for any piece your
  part doesn't have. Only changed pieces are downloaded again, and only setlists using them rebuilt.
- Settings: Cache parts locally (every piece of your parts), Empty cache, Music folder, Sign out.
- When an ensemble's music can't be reached, nothing of it is changed or deleted.
