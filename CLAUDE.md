# Band Music Manager: notes for working on it

Read this first. Keep it current and short: describe how things work now, not the story.

**Who:** John Berry's project and repository. Every plugin's About screen, the website's footer and the README say
"Band Music Manager · created by John Berry". **Licence:** PolyForm Strict 1.0.0 (`LICENSE`) plus John's permission
for a band's own site to give the plugins and Web Reader to its members' devices; Stockfish (GPL), Noto Music (OFL)
and wasmoon (MIT) keep theirs.

**Full history of decisions** (every feature, why, what was tested): `CLAUDE.md` in John's private archive repo
`Berryj240/band-music-manager`, up to the day this repo started (Dec 2026). Look there before redoing a decision.

## What it is

Sheet music, setlists and annotations for a band (brass bands first), for e-readers and tablets:
- **Website** (Flask, `app.py` + `bmm/`), one per band, on a free host (Render), configured only by environment
  variables. Music and settings live in the band's own Dropbox (one Dropbox app for the site; each ensemble a folder
  in its lead's Dropbox; the website hands devices temporary links, devices never hold a Dropbox login).
- **KOReader plugins** for Kobos, Kindles and Android (`kobo-plugins/`; no separate test versions):
  Band Sync Tool (downloads music, builds each setlist part on the device), Band Home (the band's home screen), Band
  PDF Annotator, Online/Offline Setlist Builders, Band Updater, Band Tools & Games (folder `bandchat`) with its tools
  (Metronome, Speech Timer) and games, Band Raw PDF Merger. No band chat (removed 17 Dec: unused, and a needless
  "impersonation" flag for every reviewer).
- **Web Reader** (`static/reader/`, `/reader/`): an installed web app for iPads and anything with a browser, doing the
  plugins' main job; it runs the games' own Lua rule files in the browser (wasmoon).
- **Set up a device** pages (`/kobo-setup`, public `/koreader-setup`): KOReader, the menu, plugins and settings onto a
  Kobo from Chrome/Edge.

## Branches and updates

- `main` = John's own band's site; its players try new things first. `stable` = what other bands run. `stable` only
  moves when John says ("release to stable"), by merging `main` into it.
- **No site redeploys on a push.** Every site has Render's Auto-Deploy off and its deploy hook in `DEPLOY_HOOK_URL`
  (`bmm/selfupdate.py`): it updates itself between 02:00 and 05:00 when GitHub shows a newer commit on its branch, or
  when the admin presses **Update now** on Site admin → Setup, which also lists what's waiting.
- **The first line of every commit message is what band admins read** in that list: plain English, what changed for
  them ("Web Reader 1.18.0: bigger page-turn zones"). Notes-only commits carry `[skip render]` and aren't listed.
- **No test versions of plugins** (17 Dec, John): devices get the plugins on their site's branch, so John's band
  (`main`) are the testers and `stable` is the tested version. Older Band Updaters still ask for "beta"; the website
  answers them the same as everyone. If Render ever stops saying the branch, John's site sets `UPDATE_BRANCH=main`.
- **When a plugin change looks risky** (sync, building parts, updating, anything that could leave a Kobo without its
  music), recommend to John trying it first on his test Kobo from a side branch (he copies the plugin on by USB)
  before it goes on `main`. A recommendation, not a rule: he decides.
- **Only push when John says.** A reminder for John, not a rule: merge into `main` or `stable` outside working hours.

## Website essentials

- Logins: band member (`USER_PASSWORD`), admin (`ADMIN_PASSWORD`), both may be werkzeug hashes (Setup → Passwords
  makes them); ensemble leads have their own accounts (`bmm/accounts.py`). The login page locks out repeated wrong
  passwords (`bmm/lockout.py`); the device sign-in and setup codes use the same lockout.
- Devices (Kobos and Web Readers) sign in once with a password or a setup code and get their own key
  (`X-Kobo-Key`, only its hash stored); Site admin → Devices lists and removes them.
- **Missing never means empty** (29 Dec): devices delete what the website no longer lists, so anything that can't be
  found or read is answered "can't be reached" (`online: false`, or 503 `not_ready`), never as an empty list. Part folders
  that had music are remembered (`bmm/keepsafe.py`, `/Music seen.json`); code that deletes music on purpose calls
  `keepsafe.release`. A Web Reader wipes itself only on `signed_out` (its key is on `kobos.json`'s `removed` list);
  an unknown key gets `unknown_device`.
- **Read a shared JSON file afresh before saving it back** (`load(fresh=True)`, `kobo._change`), inside its lock.
- Each ensemble's `Ensemble Settings.xlsx` (Parts sheet: folder, part name, Allow all, Also include, a column per
  player) and the site's `Site Settings.xlsx` (the names list) are the source of truth; the website edits them too.
- **Music files are `Piece - NN - Part.pdf`** in `Music/<NN>/` (strict: anything else is listed under Things to fix and
  isn't a piece). Folders are text everywhere (`00` works). Setlist plans store only pieces and options; each part's
  files are worked out every time from the music as it is.
- Website and device builders lay a part out the same way: title page, one-page index, pieces, dividers, "Not in the
  <part> music yet" pages. Part downloads are put together in the browser from Dropbox, with the website as fallback.
- Look: one stylesheet `static/style.css`, Atkinson Hyperlegible, plain and calm, one deep green for actions, no
  one-off styles. Text wraps, never cut off; check pages at 1280 and 390 px.
- Every pdf.js `getDocument` gets `isEvalSupported: false` (pdf.js 3.11 runs code from a crafted PDF without it,
  CVE-2024-4367). Moving to pdf.js 4+ needs module scripts and a check on the band's oldest iPads.
- Every `Image.open` on uploaded data gets a `formats=` list (Pillow can hand EPS to Ghostscript).
- Secrets never go in the repo or in chat; they live in the host's environment variables.

## Plugin conventions

- Folder `band<name>.koplugin`, its own module prefix (they share one KOReader namespace), menu key `band_<name>`,
  settings `koreader/settings/band<name>.lua`. `_meta.lua` flags: `band_public`, `band_hidden`, `band_essential`,
  `band_requires`, `band_kind = "game"`.
- Change the plugin in `kobo-plugins/` and bump its version with every change (1.0.1 fix, 1.1.0 feature): devices only
  install a higher version, so undoing a change also needs a higher number. Each band chooses on Site admin → Plugins
  which plugins every device gets.
- Devices and KOReader versions vary (Kobo, Kindle, Android; 2026.03, 2026.07, nightlies): check a module/function
  exists before using it and fall back; say which versions something was tested on. Kobos are used in landscape:
  design and test there first.
- Screens: a tick is the positive action and a cross the way out, never a row of a list. Full-screen screens open
  with a "full" refresh. **Never `bb:paintCircle`** (misplaced on a Libra); **never `break` out of `lfs.dir`** (use
  `listDir`: open folders crashed a Kobo). Trapper can't be called inside an `http.request` sink.
- Wording about parts: "your parts" / "set up for", never "may have" / "allowed".
- **Game rules are shared with the Web Reader**: a game's `*core.lua` (and the files `bmm/webgames.py` lists) must stay
  plain Lua that runs in LuaJIT and Lua 5.4 (no KOReader modules, no `ffi`/`setfenv`; keep numbers that become text
  or keys whole). Online game states are shared between Kobos and Web Readers.
- The Web Reader's `VERSION` at the top of `static/reader/reader.js` goes up with every Web Reader change; change
  `SHELL` in `static/reader/sw.js` when its list of files changes.
- `docs/kobo-library.md` describes the device's music library and index: keep it in step. The Getting started guide
  (`bmm/guide_pdf.py`) must match the gestures file and the plugins' menu names; Kobos fetch it again when it changes.

## Testing (in Claude's own workspace)

- **Website:** `BMM_LOCAL_DROPBOX=<folder>` + `ADMIN_PASSWORD`, `USER_PASSWORD`, `FLASK_SECRET_KEY`, `TOKEN_KEY` →
  Flask test client, or gunicorn on 127.0.0.1 for Playwright/KOReader (`/local-file`, `/local-upload` stand in for
  Dropbox links). Build fixtures with the site's own code. Playwright: block Google Fonts; put CDN routes on the
  context so pdf.js workers are covered.
- **KOReader:** the AppImage from GitHub releases (`koreader-v2026.03-x86_64.AppImage --appimage-extract`), run
  `squashfs-root/AppRun` with `KO_HOME=<test home>`, `EMULATE_READER_W=1448 EMULATE_READER_H=1072` under `xvfb-run -a`.
  Test plugins go in `<home>/plugins` and that path in `settings.reader.lua`'s `extra_plugin_paths`. Sign in with
  `POST /api/kobo/register`; a small driver plugin schedules taps, logs and screenshots. Run under `ulimit -n 64` to
  catch leaked handles. Its `luajit` runs plain Lua tests (`LD_LIBRARY_PATH=libs`).
- Lua trap: `x and t[k] or nil` turns a stored `false` into `nil`.
- Say plainly what was tested where, and what hasn't been tried on a real device yet.

## Recent changes

Add a line here for each change (newest first), and keep the list short: move old lines out once they no longer help.

- **29 Dec 2026:** **Two people editing one setlist**: the builder's page carries the setlist as it was when opened
  (`setlist.contents` / `mark`); a save that finds it changed isn't made, says what changed, and offers **Save mine anyway**
  (John), Look at theirs, or another title (`app._setlist_clash`). Archiving and playlist updates don't count. Trusted
  Kobos aren't checked. Tested in Chrome at phone size. **pypdf 6.17 → 7.4.2** (published weaknesses): it only changes a page
  already in a PdfWriter, so annotations go on after `add_page`. 97 pages (parts, pieces, annotations, turned and cropped
  pages, the guide) drawn by both versions: no difference.
- **29 Dec 2026:** **An interrupted piece rename can be finished**: the plan is kept in the ensemble's record (`ens["renaming"]`)
  until every step is done (`library.finish_rename`, each step safe to repeat); Things to fix offers to finish it, and devices
  leave the ensemble as it is meanwhile (`kobo._changing`). **Editing the names list** asks "same person?" when a name goes
  and a similar one comes, and hands over to Rename a player. **A changed `TOKEN_KEY`** no longer gives error 500
  (`site.LockedStore`): Home says what's wrong and Storage opens to connect again. Tested: a rename stopped at every step three
  ways, Chrome at phone size, stand-in Dropboxes. Not yet with real Dropbox.
- **29 Dec 2026:** small fixes from the review: 20 wrong passwords in an hour lock an address even with right ones in between
  (`lockout.LONG_TRIES`); `?next=` only goes to this site (`own_page`); the downloads setting is worded as what it is,
  showing or hiding the buttons (John: Annotate must still show the music); a length typed 0:45 in Excel is 45 s
  (`parse_length` looks at the cell's format). John checked the lockout on the live site from mobile data, Tor and home
  Wi-Fi: visitors are kept apart. Tested with the test client and real .xlsx files.
- **29 Dec 2026:** **Replacing a part can't lose the music**: `library._swap` moves the old file aside (`.replaced`), puts the
  new one in, then deletes the old; anything refused is put back, and a replacement cut off half way is offered under
  Things to fix (`library.interrupted`). **Renaming a player keeps their annotations** when the name ends in a dot, has a
  `/` or `:`, or only its capitals change (`players._move_annotations` uses `safe_name` and compares as Dropbox does,
  ignoring capitals); a new name that would share another player's folder is refused. Tested with the test client and a
  stand-in Dropbox, moves failing at each step. Not yet with real Dropbox.
- **29 Dec 2026:** a part added from Things to fix went to everyone: the workbook's ready-made x under Allow all wasn't
  cleared (`workbook.add_parts_row`). Now nobody has it until it's ticked, as the page says. Tested with the test client.
- **29 Dec 2026:** **Devices keep their music when something goes missing** (from a code review; John). Workbook missing or
  unreadable, a part folder (or all of Music) suddenly empty, `ensembles.json` / `kobos.json` / Site Settings missing:
  nothing is deleted; Things to fix asks about emptied folders (a player who keeps such a part gets nothing new for that
  ensemble meanwhile). Reconnecting to another Dropbox account is refused unless it holds a copy of the folder, then
  asked (`site.check_account`, `ensemble_move`). `storage.Cached` no longer keeps a copy read while the file
  changed (a device just signed in could be lost). pdf.js eval off. Web Reader 1.20.1: "Sign in again" instead of
  wiping. No plugin changed. Tested: test client with stand-in Dropboxes, the Kobo's own `bscore.lua` planner, the Web
  Reader in Chrome. **Not yet with real Dropbox, a real Kobo or an iPad.**
- **23 Dec 2026:** `stable` moved up to `main` (Web Reader 1.20.0, Kingdoms 1.0.2). README tidied: contents list, sections
  for a Kobo, Android and the Web Reader, Devices wording, credits; `.gitignore` cut to what's needed.
- **22 Dec 2026:** **Web Reader 1.20.0: Kingdoms, 80s Games and Speech Timer**, so it has every Kobo game and tool. No plugin
  changed: the rules are the plugins' own Lua files (`webgames.GAMES`), the glue is in `wrglue.lua` (`st_text`, `b8_*`,
  `k_*`), the screens in new files loaded after `games.js` that join with `WRGames.add` and use `WRGames.kit`
  (`onLeave(fn)` = what to stop when the screen goes). `tools.js`: Speech Timer (`wr.g_speech` {start}, a tool) and 80s
  Games (`wr.g_80s`). `kingdoms.js`: the world stays in the Lua engine and crosses packed (`bkingpack`) only to be saved
  (`wr.g_kingdoms`) or sent; online is `bkingonline.lua`'s protocol, one whole go a move; an unsent go is kept only while
  the app stays open. A game with one way to play opens straight away. `sw.js` is `wr-shell-v6`. First built by mistake in
  the archive repo as "1.18.0" (22 Dec), with a second metronome that was left out here. Tested with Playwright (iPad and
  phone, both ways): every game, a 40-turn Kingdoms game against the computer and one online against a stand-in Kobo
  running the plugin's files in LuaJIT, all with no signal, the 1.19.0 Metronome still 598–601 ms at 100 bpm. **Not yet on
  a real iPad or Android, nor online against a real Kobo.**
- **19 Dec 2026:** Kingdoms 1.0.2: the three kingdoms are Northvale (the player's), Eastmere and Westford.
- **18 Dec 2026:** the nightly self-update **worked on Render** (John's site went to `ce2a859` by itself overnight).
  `stable` moved up the same morning.
- **17 Dec 2026:** **Web Reader 1.19.0: the Metronome**, and its Home tile is **Tools & Games** (as the Kobos). `games.js`
  `Metronome` runs the Kobo's `bmetcore.lua` (`webgames.GAMES` lists it first with `tool: True`; a tool opens straight
  from the home screen, no modes menu): beat boxes, –5 –1 +1 +5, tap the number to type it, Beats in a bar, saved as
  `wr.g_metronome`; Wake Lock while running; stops on leaving the screen or the app going to the background. No light
  mode or sound. Tested with Playwright (iPad both ways, phone): beats 598–602 ms apart at 100 bpm, a tempo change while
  running, 3 beats, typed 400 → 250, back stops it, reopened with its settings. Not yet on a real iPad.
- **17 Dec 2026:** **the band chat removed; Band Chat & Games is now Band Tools & Games** (John). Website: `bmm/chat.py`
  gone (its day helpers moved into `games.py`), `/api/kobo/chat` answers 410 "removed", old chat files left in
  Dropbox on purpose; `webgames.offered()` says `on` (and `chat`, for Web Readers before 1.18.0). Kobo: Tools & Games
  1.2.0 (folder, plugin name, menu key and settings keep `bandchat`; `band_game.tool = true` lists tools first),
  Metronome 1.0.1 and Speech Timer 1.0.1 are tools, every game's wording 1.0.x bumped, Band Home 1.8.1's tile,
  Band Updater 1.5.1's "Add or remove tools & games". Its Tools line keeps its place first in the band block.
  Web Reader 1.18.0: no chat, the Home tile is **Games** (it has no tools). Tested: test client (lobby, band words,
  410, guide), KOReader 2026.03 (menu, the home screen, Metronome and a game opened, back to Tools & Games, Band
  Home), Playwright (the Web Reader's Games tile and screen).
- **17 Dec 2026:** **no more test versions** (John): `kobo-plugins-beta/` deleted (it was identical to `kobo-plugins/`),
  `plugins.py` builds one manifest (`channel` accepted and ignored; entries say "stable" so old Updaters show no
  "(beta)"), `betas_on`, `band_beta_only`, `BETA_PLUGINS` and the Devices page's "beta" tag gone. **Band Updater
  1.5.0**: Beta switch removed; a Kobo that had it on forgets it once (`update_channel` deleted, `back_to_released`).
- **17 Dec 2026:** Update now greys out ("Updating…") for 5 minutes after it's pressed or the nightly check deploys
  (`selfupdate.updating`, `UPDATING_SECONDS`); a second press meanwhile doesn't call the hook. The new version's restart
  clears it; a failed deploy frees the button after 5 minutes; meanwhile the list says "on its way" and never "up to date" ("Getting the newest version"). Tested with the test client.
- **17 Dec 2026:** updates read GitHub's public commits feed (`selfupdate.feed`, `…/commits/<branch>.atom`, newest 20)
  before the API (John's site on Render couldn't see what was waiting: the API's 60 questions an hour per address are
  shared by Render's free sites); Setup says why when neither answers (`why`), "More than N" when the running commit
  isn't in the feed. Tested against the real feed and with GitHub failing (18 checks); works on Render (18 Dec).
- **16 Dec 2026:** security tidy after an outside review: website logins last 24 hours from login
  (`LOGIN_SECONDS`, `session["at"]`; older sessions without a time log in again); POSTs whose Origin/Referer is another
  site are refused (`same_site_only`; devices send neither); `nosniff`, `X-Frame-Options: SAMEORIGIN`,
  `Referrer-Policy`, HSTS off local mode; `MAX_CONTENT_LENGTH` 110 MB; Read the Dropbox folder again is lead/admin
  only; `FLASK_DEBUG=1` instead of `debug=True`; site-wide lockout 50 → 100. README: "Who can see and change what"
  (the shared-password trust model, logging everyone out with `FLASK_SECRET_KEY`, keeping the accounts safe).
  Not done on purpose: a CSP (CDN scripts and inline scripts), forced password hashes (a new site needs one plain
  login), per-player logins for annotations (the trust model), pinning Pillow (it would stop getting fixes).
- **Dec 2026:** this repository started as a fresh copy of the private one, public, with the Update now button.
