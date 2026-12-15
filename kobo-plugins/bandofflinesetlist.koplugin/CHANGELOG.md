# Band Offline Setlist Builder

Band Music Manager · created by John Berry

## 1.4.0
- Opens from a copy of a setlist (`open(preload)`, `setlistAt`); the intro is just "No Wi-Fi needed." (no part line).

## 1.3.3 (beta)
- "Instrument: …" in the intro is now "Part: …", as on Band Home.

## 1.3.2
- Friendlier wording when a name has no parts on this Kobo or in the band yet.

## 1.3.1 (beta)
- `deleteSetlistAt`: removes a setlist made here, given any one of its part files, for Band Home's press-and-hold
  Delete. The Delete button under My offline setlists stays.

## 1.3.0 (beta)
- **Opens in a second or two** (was minutes with a big library): the piece list is made from the instrument chosen on
  Band Home (its folder and any folders it includes), the music listing is grouped once instead of being searched for
  every piece and part, and the check that each file is on disk is left to the moment you make the setlist.
- Opens on the ensemble of Band Home's instrument (no "Which ensemble?" question; the Ensemble line still switches). A
  line at the top says which instrument the list is from. With no Band Home or no instrument, the list is every part
  this Kobo keeps, as before, only faster.
- Making still builds every part this Kobo keeps; a part without a piece gets its "Not in the … music yet" page.
- Needs Band Sync Tool 1.6.21.

## 1.2.2 (beta)
- Now on every band Kobo (essential), as Band Home has a button for it.

## 1.2.1
- The band plugins' lines in Tools now sit together in alphabetical order, whichever are installed.

## 1.2.0 (beta)
- The band's top bar on every screen (with Band Sync Tool 1.5.0): ◀ Back to music, ⋯ for the
  less-used things (Load a setlist, Add a divider, Clear, My offline setlists, About), and Search /
  Filters / Jump to letter as three buttons above the pieces.
- A logo on the title page can be chosen (the site's logos this Kobo has from its last sync).

## 1.1.2 (beta)
- Wording: "annotations" instead of "marks".

## 1.1.1 (beta)
- Deleting one of your offline setlists while the file browser shows its folder no longer leaves the
  file browser in a folder that's gone (going "Up" from there crashed KOReader): it moves up to the
  nearest folder that's still there (with Band Sync Tool 1.2.2 or later).

## 1.1.0
- Uses only the parts this Kobo keeps for the name now: music downloaded for other names is ignored.
- Lists only pieces on this Kobo for at least one of those parts (and filters cut to them); a note
  says how many more need a sync with Wi-Fi.
- Loading a setlist with pieces that aren't on this Kobo lists them; each gets a "Not on this Kobo
  yet" page unless taken out.
- Needs Band Sync Tool 1.1.0.

## 1.0.1
- Only offers the ensembles you have parts in: with just one, it goes straight to it. If you have
  no parts anywhere, it says so (instead of asking you to sync first).

## 1.0.0
- First release: the same as 0.1.0 (beta), now given to every Kobo, not only those trying test versions.

## 0.1.0 (10 Nov 2026, beta)
- First version: make your own setlist on the Kobo with no Wi-Fi, from the music Band Sync Tool
  has already downloaded, in the parts this Kobo keeps. Same screens as Band Online Setlist
  Builder. Saved in Band Music/My Offline Setlists; pieces not on this Kobo get a page saying so.
  Your marks show on it (and sync) as on the band's setlists.
