# Band Chat & Games

Band Music Manager · created by John Berry

## 1.2.0 (17 Dec 2026)
- **Band Tools & Games** (was Band Chat & Games): the band chat is gone (nobody used it); tools (Metronome,
  Speech Timer) are listed first, then the games; "More tools & games". The folder and settings keep their old
  name, so nothing is lost.

## 1.1.1 (released 8 Dec 2026)
- Games home: on a last page with fewer tiles, the ◀ ▶ arrows moved up the screen and stopped working (empty tile slots had no height). They now stay at the bottom, where taps are looked for.

## 1.1.0 (beta, 21 Nov 2026)
- **Games home**: tapping Band Chat & Games (Band Home's tile, a game's Other games) opens a screen of tiles: Band chat first, each game that's installed, and **More games** last. A game with several ways to play asks which. Two rows of three tiles in landscape (two across in portrait), pages with ◀ ▶ beyond that (`bcgameshome.lua`). A KOReader that can't draw it gets the old list.
- **More games** opens Band Updater's games-only list (Band Updater 1.4.0; an older one shows every plugin). The Tools menu's Add more games… does the same.

## 1.0.7 (beta)
- Games and chat use the same top bar as the setlist builders (new bcbar.lua): treble clef button at the left opens Band Home, Back to music beside ⋯ at the right.

## 1.0.6 (beta)
- The games' and chat's "Back to music" button shows the name of the music it goes back to
  underneath (the piece open under the game, or else the last one read), at the same size as before.

## 1.0.5 (beta)
- The light gestures work in chat and the games too, wherever the game itself doesn't use the
  touch: swipe up or down the left edge for brightness, the right edge for warmth, tap the
  bottom-left corner for the light on or off.

## 1.0.4 (beta)
- "Add more games…" at the end of the games list (the one Band Home and a game's "Other games"
  open) as well as in Tools → Band Chat & Games (was "More games…"); it goes straight to Band
  Updater's Add or remove band plugins.
- The games list has one line per game (a game with several ways to play asks which next), so it
  fits on the screen without scrolling.

## 1.0.3 (beta)
- A game opened from the file browser and the same game opened over a piece of music now share
  one saved game and one set of scores (they were kept apart before). The newest of the two is kept.

## 1.0.2
- Full-screen screens open with a flashing refresh of the whole screen, so no music is left showing behind them on e-ink (chat and every game).

## 1.0.1
- The band plugins' lines in Tools now sit together in alphabetical order, whichever are installed.

## 1.0.0
- First release: the same as 0.1.0 (beta), now given to every Kobo, not only those trying test versions.

## 0.1.0 (beta)
- Ported from JBs Games 1.4.0: Band chat (the whole band), the game screen with Back to music,
  and the online lobby, now for any game plugin. Each game is its own plugin (Band Noughts and
  Crosses, Band Hangman, Band Chess, Band Draughts), listed under Tools → Band Chat & Games; More games… opens Band
  Updater's Add or remove.
- The name and the band website come from Band Sync Tool (its Who are you? and sign-in).
