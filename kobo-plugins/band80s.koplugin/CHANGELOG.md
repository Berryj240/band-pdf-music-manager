# Band 80s Games

Band Music Manager · created by John Berry


## 1.0.1 (17 Dec 2026)
- Says Band Tools & Games (was Band Chat & Games).

## 1.0.0 (15 Dec 2026)
- First full version: "Beta" taken off its description.

## 0.4.1 (beta, 21 Nov 2026)
- Tagged `band_kind = "game"` in `_meta.lua`, so Band Updater's games-only list can find it. No change to how it plays.

## 0.4.0 (beta)

- Black and white only, so nothing disappears on e-ink (the quick refresh used while playing can't show greys):
  Blocks tells its shapes apart by patterns (solid, frame, frame with a dot, stripes across, stripes down, white
  middle, chequered) and shows where the piece will land with a dotted outline; Sky Raiders' explosions, ground,
  shields and spare cannons are black; Snake's food is a black ring.
- Only the squares that changed are refreshed each move (quicker, fewer trails), with a clean refresh when rows
  clear, a wave starts or a cannon is lost.

## 0.3.2 (beta)
- Space Invaders is now called **Sky Raiders** ("Space Invaders" is a trademark). Same game; its best scores are kept.

## 0.3.1 (beta)
- A big **battery gauge** in the spare space (above the arrows; beside the 80s Games button in portrait): the
  charge left as a bar and a percentage, "charging", "low" at 20% and "very low: charge soon" at 10%, and a
  Sage power cover's charge too. It's read when the screen opens, on start and pause, and once a minute while
  a game runs; it has no clock of its own, so a paused game doesn't keep waking the Kobo.
- Captions under A and B shrink to fit instead of being cut short ("Turn right").

## 0.3.0 (beta)
- **Blocks**, a falling-block game: ◀ ▶ move, ▼ down a row, ▲ drops it to the bottom, A (alto clef)
  turns it right, B (bass clef) left, START pauses. A light outline shows where the piece will land,
  the next piece waits beside the well, and every 10 rows the level goes up. Slow, Normal or Fast,
  a starting level, best score per speed.

## 0.2.1 (beta)
- START is above A and B, and the buttons show clefs instead of letters: an **alto clef** on A and a
  **bass clef** on B (from the Noto Music font).

## 0.2.0 (beta)
- Band Snake is now **Band 80s Games**: a games-console screen with the arrows on the left, the
  field in the middle and **A**, **B** and **START** on the right (in portrait: the field on top,
  arrows and buttons below it), and an **80s Games** dropdown on the screen to choose the game.
- **Space Invaders**: move the cannon with ◀ ▶, fire with A or B, START pauses. Four shields, a
  mystery ship, three cannons, waves that start a little lower each time; Slow, Normal or Fast,
  best score per speed.
- Snake: as before, with START, A or B to pause and go on. Band Snake's saved game and best
  scores are carried over; Band Updater removes the old Band Snake.

## 0.1.0 (beta, as Band Snake)
- First version: a square field with big arrow buttons beside it (below it in portrait), pause in
  the middle of the arrows, three speeds, walls or wrap around, best scores. Swipes on the field
  steer too. It only moves while it's on screen and running; pausing, the ⋯ menu, Back to music
  and the Kobo going to sleep all stop it.
