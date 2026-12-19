# Band Kingdoms

Band Music Manager · created by John Berry

The version number lives in `_meta.lua`. Ported from JBs Kingdoms 0.3.0 (its history is in the old project).


## 1.0.2 (19 Dec 2026)
- New names for the three kingdoms: Northvale (yours), Eastmere and Westford.

## 1.0.1 (17 Dec 2026)
- Says Band Tools & Games (was Band Chat & Games).

## 1.0.0 (15 Dec 2026)
- First full version: "(beta)" taken off its name and welcome message. Two players online tried between real devices by John.

## 0.12.0 (beta)
- The order of play (whose go is next, the computer's goes, the start of each go) and the online packing are now
  plain Lua files, `bkingturn.lua` and `bkingpack.lua`, used by both game screens and shareable with the Web Reader.
  Nothing changes on screen.

## 0.11.0 (beta, 22 Nov 2026)
- **Online play** (`bkingonline.lua`): Kingdoms → Play a band member instead → ✚ New challenge. Two kingdoms, Northvale (whoever goes first) and Eastmere, through Band Chat & Games' lobby, like Chess. A whole go is one move: **End turn** sends the world as it then is (cities grow and build after the second go), and the other Kobo shows it. While it's the other player's go you see your own map, the scores and ⋯ → Whole map, but can't act. No turn limit extension online (no Keep playing); the end screen and charts show for both. ⋯ also has Resign and the lobby. Nothing is kept on the Kobo mid-go: close the game and the go starts again from the last one sent. The whole world (fog of war included) travels to the website, so it's an honour game.
- Website: a game's state may now be up to 60,000 characters (was 4,000), for Kingdoms.

## 0.10.0 (beta, 21 Nov 2026)
- **A proper end of game** (`bkingover.lua`): who won, a table of every kingdom's points, cities and techs, and five black-and-white charts to page through (score, cities and units turn by turn as lines; units made / cities founded / cities captured and battles won / lost / cities lost as bars). Each kingdom keeps its map shape (● solid line, ■ dashed, ◆ dotted). Games started before this fill the graphs in from the next turn on.
- **Keep playing** when the turns run out: no turn limit ("Turn 41"), and **⋯ → Finish the game…** ends it on points whenever they choose. **⋯ → Final results** reopens the screen after the end.

## 0.9.1 (beta, 21 Nov 2026)
- **Move… button**: a chosen unit only moves or attacks after Move… and then a tap on a hex (Cancel move, or a tap outside its reach, ends it). A plain tap just chooses a unit or looks at the hex. Stays on while the same unit still has moves.
- The Move… and Go to… messages say to tap the message away first, then the hex.

## 0.9.0 (beta, 21 Nov 2026)
- Tagged `band_kind = "game"` in `_meta.lua`, so Band Updater's games-only list can find it. No change to how it plays.

## 0.8.0 (beta, 21 Nov 2026)
- **Build queue**: in a city, **Add to queue…** lines up to 6 things to build after the current one (tap as many
  as you like, then Done); **Clear queue** empties it. When the current thing is finished (a building, or the next
  unit made) the city moves on to the next by itself and says so in the news; with an empty queue it behaves as
  before. The city text shows "Then: …".
- **Faster pace**: techs cost 30% less (the first takes 4 science, the fourth 23) and cities grow sooner (size 1
  needs 7 food, not 10; each size up needs 3 more, not 5).

## 0.7.0 (beta, 20 Nov 2026)
- **Go to…** for any unit (not one aboard a boat): tap Go to…, then the hex. It walks (or sails) there over
  ground you've explored, carrying on at each of your turns, and says when it has arrived. Shown as a black
  shape; **Stop going**, or tap a hex to take over. Gives up after 3 turns with no way forward. Wake and a
  manual move also end it.
- **⋯ → Cities…** lists your cities (size, what each builds); tap one to centre on it and open it.
- **Game lengths** are Short (40), Normal (70, the default) and Long (100 turns); the New game button
  names the length.

## 0.6.0 (beta, 20 Nov 2026)
- **Auto work** for Settlers (their buttons, beside Found city and the work buttons): they pick the most useful
  farm, mine or road round your cities (tiles your cities work come first, then nearer and quicker jobs),
  walk there over land you've seen, do it, and go on to the next, until nothing worth doing is left. They
  show as a black shape and stop asking for orders; tap them for **Stop auto work**, or tap a hex to take
  over. With ⋯ → Wake units near rivals on, they stop when a rival comes near.

## 0.5.0 (beta, 20 Nov 2026)
- **Explore** (in a land unit's or boat's buttons; not Settlers, not a boat with passengers): the unit heads for
  the nearest edge of the unknown, as far as its moves take it, and carries on at the start of each of your
  turns until there's nothing left it can reach. It uses only what you've already seen, so it never peeks at
  the hidden map. Shows as a black shape and stops asking for orders; tap it for **Stop exploring**, or tap
  a hex to take over. It also stops if it gets stuck for three turns.
- **⋯ → Wake units near rivals: On/Off** (on by default): sentried boats leave sentry, and explorers stop,
  when a rival unit you can see is within 3 hexes. Off = they carry on whatever is near. Fortified land units
  never wake. The news at the start of your go says who woke and why.

## 0.4.1 (beta, 20 Nov 2026)
- Boats can go on **Sentry** (in the unit's buttons, where land units have Fortify): a boat on sentry
  stops asking for orders each turn, and stays on sentry until you tap it and sail it somewhere. It
  shows as a black shape, like a fortified unit. (Skip turn only lasts one turn.)

## 0.4.0 (beta, 13 Nov 2026)
- Now a game in Band Chat & Games (Tools → Band Chat & Games → Kingdoms (beta)), in its screen with
  the big "Back to music" button.
- The three kingdoms are **Northvale** (yours, discs), **Eastmere** (squares) and **Westford**
  (diamonds). People sharing the device can still type their own names in ⋯ → New game.
- Your own city with units in it: the first tap chooses a unit, each tap after goes on to the next,
  and the tap after the last opens the city. Before, a city with two or more units in it couldn't be
  opened until they'd left. A unit standing in your city also gets a "City: <name>…" button, and a
  city with two or more units in it shows how many (top left), as other hexes already did.
- ⋯ → Scores marks your kingdom "(you)" when you're the only person playing.
