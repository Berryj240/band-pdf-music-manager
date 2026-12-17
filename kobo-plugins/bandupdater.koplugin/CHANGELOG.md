# Band Updater

Band Music Manager · created by John Berry

## 1.5.1 (17 Dec 2026)
- The games-only list is "Add or remove tools & games" (Band Tools & Games, was Band Chat & Games).

## 1.5.0 (17 Dec 2026)
- **No more test versions.** Every Kobo gets the plugins on the branch the band's website runs (John's band gets
  each new version first, then other bands). The "Beta test versions" switch is gone from the menu and About; a
  Kobo that had it on forgets it once and puts the website's versions back.

## 1.4.0 (beta, 21 Nov 2026)
- **Games-only Add or remove**: `showManage{games = true}` (used by Band Chat & Games' More games) lists only the
  games, titled "Add or remove games". A game is a plugin the website marks `kind = "game"` (`band_kind = "game"` in
  its `_meta.lua`), or, for an older list with no kind, one that needs Band Chat & Games. The full list is unchanged.

## 1.3.1
- Restore band settings: on a Kobo Libra 2 or Libra H2O, standby is put back as "off" rather than 4 seconds (it can freeze a Libra).

## 1.3.0
- When it checks for updates it tells the band website which band plugins are on this Kobo, so the website's
  Kobos page can show them. Which plugins every Kobo gets, which players choose and which aren't offered is now
  the band's choice on the website (Site admin → Plugins); this updater already follows whatever the website says.

## 1.2.0
- New: **Restore band taps, gestures, sleep and view settings…** (Tools → More tools → Band Updater), for a player who
  turned the band's settings down when the Kobo was set up. It lists what's different on this device, puts it back
  (the band's gestures, the touch settings, sleep and standby, Wi-Fi, refreshes, landscape, one page at a time, whole
  page, sleep covers, file names only, the status bar) and restarts KOReader. The settings come from the band website
  (the same ones Set up a Kobo writes). The old gestures file is kept as `gestures.lua.before-restore`.

## 1.1.1
- Full-screen screens open with a flashing refresh of the whole screen, so no music is left showing behind them on e-ink (Add or remove band plugins).

## 1.1.0 (beta)
- Checking for plugin updates (and getting the list of band plugins) shows Band Sync Tool's "still
  working" line (or snake) while it waits on the band website, and a tap stops it.

## 1.0.1 (beta)
- Wording: "annotations" instead of "marks".

## 1.0.0
- First release: the same as 0.1.1 (beta), now given to every Kobo, not only those trying test versions.

## 0.1.1 (10 Nov 2026, beta)
- A slow band website ("wantread") is reported as "took too long to answer".

## 0.1.0 (9 Nov 2026, beta)
- First version, from JBs Updater 1.4.0. Checks at every Band Sync Tool sync (after marks, before
  music) or from Tools → More tools → Band Updater. Website address and key from Band Sync Tool
  (X-Kobo-Key); the beta channel is kept in this plugin's own settings.
