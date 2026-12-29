# Band Music Manager

**Created by John Berry.**

Setlists and sheet music for bands, on Kobo e-readers, iPads and other tablets and phones, running on a
free web host and the band's own Dropbox.

- **Website:** band members build setlists; ensemble leads manage their own music.
- **Kobos (KOReader plugins):** each player's Kobo builds its own part of every setlist,
  with no Wi-Fi needed once downloaded, and keeps the player's annotations on the music.
- **iPads and anything else with a web browser (the Web Reader):** an app installed from the band's
  website that does the same job, with no signal needed once the music is downloaded.
- **Printing:** any part of a setlist can be downloaded from the website as a PDF, clean or with
  one player's annotations printed on. The browser fetches the music straight from Dropbox and
  puts the PDF together itself, so the website does little of the work (it builds it instead if
  the browser can't).

New features are tried first by John's own band (the `main` branch). Other bands run the `stable`
branch, which only gets them once they've been tried there.

Free to use for any non-commercial purpose under the [PolyForm Strict licence](LICENSE): you may run
it for your band, but not change it or hand out copies. Found a problem or have an idea? Open an
**issue** on this repository.

## Contents

- [For band librarians](#for-band-librarians)
- [What a band will need](#what-a-band-will-need) and [which accounts are shared](#which-accounts-are-shared-and-which-are-personal)
- [Setting up the website](#setting-up-the-website)
- [Naming and filing the music](#naming-and-filing-the-music)
- [Setting up a device](#setting-up-a-device): [a Kobo](#a-kobo), [an Android device](#an-android-device-with-koreader) or [the Web Reader](#the-web-reader)
- [Who can see and change what](#who-can-see-and-change-what)
- [Handing over to the next librarian](#handing-over-to-the-next-librarian)
- [Trying it without Dropbox](#trying-it-without-dropbox)
- [Credits and licences](#credits-and-licences)

## For band librarians

If you look after your band's music, start here. This section says what Band Music Manager changes
about the job, in a librarian's terms. The setup steps further down can be done by you or by anyone
in the band who is happy making online accounts; after that, the day-to-day work is yours.

### What it replaces

Instead of pads of paper parts that you sort, copy and hand out before every job, the music is kept
as PDFs in the band's own Dropbox: **one folder per part**, like one pad per part. You tick once, on a
**Parts sheet**, which parts each player has. From then on:

- **A setlist is just a list of pieces**, made on the website (or on a device) by anyone in the band.
  Nobody makes up a pad: each player's Kobo, iPad or phone builds **their own part** of it (title page,
  one-page index, the pieces in order) and keeps it to play from with no signal.
- **Changing a setlist** (a piece added, the order swapped) reaches every device at its next sync.
- **Moving a player to another part** (a dep, a seat change, someone covering 2nd baritone) is a tick on
  the Parts sheet; their device offers them the new part at its next sync.
- **Players' markings** (annotations) are saved with the music, follow them from device to device, and
  stay put when you replace a part with a corrected copy.
- **Anyone still on paper**, or a dep without a device: download any part of any setlist from the
  website as one PDF and print it, clean or with a player's markings on.
- **Several ensembles** (a youth band, a training band) each get their own music, setlists and
  **ensemble lead** with their own login, so you don't have to run everything yourself.

### Your regular jobs

- **Adding a piece:** **Manage music → Pieces → Add a piece**, from one PDF of the whole set, one per
  section or one per part; the site helps you put each part's pages in its folder. Or copy files
  straight into Dropbox, named `Piece - NN - Part.pdf` (see [Naming and filing the
  music](#naming-and-filing-the-music)).
- **Replacing a part** (a better scan, a corrected copy): open the piece with **Edit…** and choose
  **Replace…**. Players' markings stay; devices get the new copy at their next sync.
- **Who plays what:** **Manage music → Parts & players**, a grid of parts and players to tick.
- **Tidying up:** **Manage music → Things to fix** lists files that are misnamed, pieces spelled two
  ways, duplicate copies and players missing from the names list, with a button to fix most of them.
- **Setlists:** archive old ones on the **Setlists** page (archived ones stop going to devices but are kept on
  the website, and can be made active again for next year's concert). **Filters** are your packs (Christmas,
  contest, marches): lists of pieces that make choosing a setlist's music quicker.
- **A new player:** the admin adds their name (**Setup → Edit the names list…**), you tick their parts,
  and they set up their device (**Set up a device**, or the Web Reader poster on the practice-room
  wall).

### Good to know before you start

- **It works from PDFs.** Scanning paper parts happens outside it; a phone scanning app or a photocopier
  that scans to PDF is enough. Each player needs a Kobo, a tablet or a phone, or prints their parts.
- **Check the band may keep its music this way.** The site doesn't check licences: make sure the copies
  you put on players' devices are ones the band is allowed to have. Publishers' terms differ, so take
  particular care with **hired music**, which usually has to go back.
- **Players' markings aren't private.** Everyone with the band password can see and change any
  player's annotations (see [Who can see and change what](#who-can-see-and-change-what)).
- **The website runs on free services.** The first page after a quiet spell can take up to a minute
  to open, unless it's kept awake (step 2). Devices already have their music, so this never holds up
  playing.
- **When you hand over**, the music and settings stay in the band's shared accounts. [Handing over to the next
  librarian](#handing-over-to-the-next-librarian) lists what to pass on.

### Words used below

| Word | Means |
|---|---|
| **Admin** | Whoever runs the whole site (often the librarian): names, devices, ensemble leads |
| **Ensemble** | A group with its own music library, such as the full band or a youth band |
| **Ensemble lead** | Whoever looks after one ensemble's music (for the full band, usually the librarian) |
| **Part folder** | One part's music, numbered in score order (`00` Full Score, `01` Soprano Cornet, `02` Solo Cornet…; see [Suggested folder numbers](#suggested-folder-numbers)) |
| **Parts sheet** | The table of which players have which parts (`Ensemble Settings.xlsx`, also edited on the website) |
| **Names list** | Everyone in the band, spelled one way, used for parts, devices and annotations |
| **Sync** | A device asking the website what's new and downloading it |

## What a band will need

- A **library email address** that belongs to the band, not a person (a free Gmail or Outlook
  address is fine). The shared accounts below are made with it.
- A free **Render** account (to run the website). Render is recommended, and the steps below are written for it.
  No GitHub account is needed: Render builds the website straight from this public repository.
- A free **Dropbox** account for the library: it holds the site's settings and the full band's
  music. When the music outgrows its 2 GB, add a second library Dropbox account as extra
  storage (step 7).

## Which accounts are shared and which are personal

Shared accounts are passed from one librarian to the next with their logins. Personal ones
stay with their owner.

| Account | Shared or personal | Why |
|---|---|---|
| Library email address | **Shared** | The shared accounts are registered with it, and password resets go to it |
| Render (the web host) | **Shared** | It holds the site's passwords and keys; whoever runs the site needs it |
| Library Dropbox: the site's Dropbox app and settings | **Shared** | The app and the site's settings travel together |
| The full band's music (library Dropbox, plus any extra library Dropbox accounts) | **Shared** | The music should outlive any one librarian |
| Other ensembles' music | Usually the **lead's own** account; shared if the ensemble should outlive its lead | It uses that account's storage |
| UptimeRobot (keeps the site awake) | **Shared** | Its alerts go to the library email |
| Google account with the band's YouTube channel (optional, step 8) | **Shared** | The setlist playlists live on its channel |
| Ensemble leads (on this site) | **Personal** | Each lead has their own username and password on the site (the admin sends an invite link) |
| Band members | No account needed | They use the band password, or a Kobo set up once |

## Setting up the website

### 1. Make the accounts

1. Make the library email address.
2. With it, make a Render account and a Dropbox account.

Your site is built straight from this repository and keeps itself up to date (step 2), so there's
nothing to copy.

### 2. Make the website on Render

1. In Render, choose **New → Web Service**, then **Public Git Repository**, and paste
   `https://github.com/Berryj240/band-pdf-music-manager`.
2. Fill in:
   - **Name:** this becomes the address, e.g. `my-band` → `https://my-band.onrender.com`.
   - **Region:** the one nearest the band (Frankfurt for the UK).
   - **Branch:** `stable`. **Language:** Python 3.
   - **Build Command:** `pip install -r requirements.txt`
   - **Start Command:** `gunicorn app:app --bind 0.0.0.0:$PORT --workers 1 --threads 16 --timeout 300`
     (always one worker: the site keeps some things in memory. 16 threads = 16 requests handled at
     once, so many Kobos syncing together don't make the web pages wait.)
   - **Instance Type:** Free.
3. Under **Environment Variables**, add:

   | Name | Value |
   |---|---|
   | `ADMIN_PASSWORD` | a long password for the admin (Setup, the names list, devices, lead accounts); swapped for its hash after the first login (below) |
   | `USER_PASSWORD` | a different long password for the band; swapped for its hash too |
   | `FLASK_SECRET_KEY` | choose **Generate** |
   | `TOKEN_KEY` | choose **Generate** (it locks the stored Dropbox connections: never change it) |
   | `BAND_NAME` | optional: shown at the top of every page |
   | `TIME_ZONE` | optional: the band's time zone, e.g. `Europe/London` (the default). Hangman's band-word days and the time Kobo clocks are set to follow it |

4. Choose **Deploy Web Service** and wait for "Live". Open the address: the login page should
   appear. Note the address; Dropbox needs it next.

Every time you change an environment variable, Render redeploys: wait for "Live" again before
carrying on.

#### Keeping it up to date (do this once)

1. In Render, open the service → **Settings** → **Deploy Hook**, and copy the address. Keep it
   secret: anyone with it can make your site redeploy.
2. Under **Environment**, add `DEPLOY_HOOK_URL` with that address, and save.
3. If **Auto-Deploy** is shown under Settings, set it to **Off**.

From then on the site checks for a newer version between 2am and 5am (in `TIME_ZONE`) and updates
itself, which takes it away for a few minutes. **Site admin → Setup → Updates** shows what's waiting
and has an **Update now** button. The nightly check only happens while the site is awake, so set up
UptimeRobot too (below). The free service sleeps when nobody has used it for a while, so the first page
afterwards can take up to a minute. If something fails, the **Logs** tab shows why.

#### Storing the two passwords as hashes (recommended)

Typed into Render as they are, the admin and band passwords can be read by anyone who sees the
service's Environment page (a screenshot, a handover email). A **hash** is a scrambled form the site
can check a password against but that can't be turned back into it, so it's useless to anyone who
copies it. Once the site is live:

1. Log in as the admin and go to **Site admin → Setup → Passwords**. Until this is done, Setup
   (and Home's "Needs attention") says the passwords are in plain text.
2. Under **Make a hash for a password…**, type the band password twice and choose **Make the
   hash**. Copy it (it's shown only once), and in Render → **Environment** set `USER_PASSWORD` to
   it in place of the password. Save, and wait for "Live".
3. Keep that window open (you stay logged in) and log in as a band member in a private window. If
   it doesn't work, put the plain password back in Render: nothing else changes.
4. Do the same for `ADMIN_PASSWORD`, and try the admin login in a new private window.

Everyone still types the passwords themselves; Kobos and Web Readers stay signed in. Five wrong
tries in a row lock logging in for 15 minutes, so don't keep retrying a failed test. With Python
on your own computer, `python -m bmm.hashpw` (in a copy of this repo) makes the same hash.

#### Keeping the site awake (optional, recommended)

A free Render site goes to sleep after 15 minutes without a visit, and the next visit waits about
a minute while it wakes (a Kobo's sync can give up first). A free monitoring service can visit it
every few minutes so it never sleeps:

1. Make a free account at <https://uptimerobot.com> with the library email address (it's
   one of the shared accounts above).
2. Choose **New monitor**. Type **HTTP(s)**. URL: `https://<your site>/health` (a tiny page that
   needs no login and answers `{"ok": true}`). Friendly name: the band's name.
3. Set the interval to anything from 5 to 14 minutes (under 15, so the site never gets a quiet
   15 minutes). Every 13 minutes is plenty.
4. Leave the alert email as the library email: it then also tells you when the site is down.
   Choose **Create monitor**.

**Watch the free hours.** Render gives each account 750 free hours a month, shared by all its
free services, and an awake service uses about 744 in a long month. So **only one site per
Render account can be kept awake**. If the same Render account already keeps another site awake
(for example an older band website), keep only one of them awake, or the hours run out late in
the month and every free service on that account stops until the 1st.

### 3. Register the site's Dropbox app (from the library Dropbox account)

1. Signed in as the library Dropbox account, go to <https://www.dropbox.com/developers/apps>
   and choose **Create app → Scoped access → App folder**. The name is the folder everyone sees
   in their Dropbox's `Apps/` folder, so use the band's name. Choose **Create app**.
2. **Permissions** tab: tick `files.metadata.read`, `files.content.read` and
   `files.content.write`, then **Submit**. Do this before connecting anything.
3. **Settings** tab: under Redirect URIs add `https://<your site>/dropbox/callback`.
   On the same tab, next to **Development users** ("Only you"), choose **Enable additional
   users**. Without this, only the library account can connect, and anyone else (an ensemble
   lead, a second storage account) sees "This app has reached its user limit". Once 50
   accounts have connected, Dropbox asks you to choose **Apply for production** there (a short
   form) within about two weeks.
4. In Render, add `DBX_APP_KEY` and `DBX_APP_SECRET` (from the Settings tab; choose Show for the
   secret) and `PUBLIC_URL` (the site's address, e.g. `https://my-band.onrender.com`).

### 4. Connect the library Dropbox

1. Log in to the site with the admin password and go to **Setup → Connect your Dropbox**. Sign
   in as the library Dropbox account and allow it.
2. Copy the token the site shows into Render as `DBX_REFRESH_TOKEN`, then wait for "Live".
3. Setup now says **Linked**. The site's settings live in `Apps/<app name>/` in the library
   Dropbox.

### 5. Add the names

Setup → **Create Site Settings.xlsx**, then **Edit the names list…** on the same page and type
everyone's name, one per line (or open the workbook in the library Dropbox, `Apps/<app name>/`, and
type them there). It starts with **Band Test Account** for trying things out; take it off when you
no longer need it.

To correct someone's name later, use **Setup → Rename a player…**, not the list: it also renames
them in every ensemble's Parts sheet and moves their annotations, and their Kobos follow at their
next sync. Renaming someone to a name already on the list is refused.

### 6. Add the ensembles (invite their leads)

Every ensemble, the full band included, is looked after by an **ensemble lead**: whoever runs
its music (for the full band, usually the librarian). Leads have their own username and
password on the site.

1. **Leads → Make an invite link for a new lead.** Copy the link into a message to them. It
   works once, for 6 hours (cancel it on the same page if needed).
2. The lead opens it, chooses a username and password, names their ensemble, chooses
   **Connect Dropbox**, signs in to the Dropbox account that will hold the music, and allows it.
   (If you'll look after the full band's music yourself, open the link yourself.)
3. The ensemble's folder appears as `Apps/<app name>/<ensemble name>/` in that account, with a
   blank `Ensemble Settings.xlsx` and a `Music/01` folder. Fill in the workbook (its Read me
   sheet explains each part) and put each part's PDFs in `Music/<folder>/`, named as in
   [Naming and filing the music](#naming-and-filing-the-music) below.
4. Open **Manage music** on the site and choose the ensemble. **Pieces** lists the music it found
   (**Read the Dropbox folder again** after changing files in Dropbox), and **Things to fix** lists
   anything wrong, with buttons to fix most of it.

A new ensemble's workbook starts with the **site names list** (step 5) along the top of its
Parts sheet, ready to tick. Leads can add more ensembles themselves (**Manage music** → the ensemble list → **+ Add an
ensemble…**). The admin can also add one with **Add an ensemble yourself** under **Site admin**
and look after it. Connecting a Dropbox account that already
has a folder with the ensemble's name carries on with that folder: its workbook, music,
setlists and annotations are kept, never overwritten.

**If the connection stops working**, use **Manage music → Storage → Connect with Dropbox again**, signed in to the
same Dropbox account. A different account is refused, so nobody swaps the library by accident. **To move an
ensemble to another person's Dropbox on purpose:** connect once signed in to the new account (it's refused, but the
site's folder is made in its `Apps` folder), copy the ensemble's whole folder into it, wait for Dropbox to
finish, then connect again: the site compares the two and asks before switching.

Forgotten password: **Site admin → Leads → Make a password link** (works once, for 6 hours). A lead can
change their own password from the account menu (their name, top right) → **Change password**. **Remove…** on the Leads
page deletes an account; its ensembles stay, and the admin looks after them. The band and
admin passwords are changed in Render (Environment): make the new password's hash on
**Setup → Passwords** and put that in. Changing the band password doesn't sign devices out.

#### Who can do what

| | Band member | Lead (own ensembles) | Admin |
|---|---|---|---|
| Setlists: make them, download parts (with annotations printed on); Annotate | ✓ | ✓ | ✓ |
| Change or archive a setlist they made, for an hour, in the same browser | ✓ | ✓ | ✓ |
| Make an archived setlist active | ✓ | ✓ | ✓ |
| Replace, archive or delete any setlist; YouTube playlist tick | | ✓ | ✓ |
| Manage music (pieces, videos, parts & players, change a folder number, storage, Things to fix); filters | | ✓ | ✓ |
| Add another ensemble | | ✓ | ✓ |
| Site admin: Setup, the site names list and renaming players, devices, plugins, logos, lead accounts and password links | | | ✓ |

Kobos and Web Readers are always band members. Signing one in accepts any valid password (band, admin or a
lead's), and it still gets only band-member rights.

### 7. More storage for an ensemble

A free Dropbox account holds 2 GB. When an ensemble's music needs more, its lead (or the admin) can add
further Dropbox accounts to it, and the site reads them all as one library.

1. Make another library Dropbox account. It needs its own email address; with Gmail,
   `library+music2@gmail.com` arrives in the same inbox as `library@gmail.com`.
2. Under **Manage music → Storage**, choose **Add more storage**. When Dropbox asks,
   sign in as the **new** account (sign out of the other one first) and allow it.
3. The new account gets the same folder, `Apps/<app name>/<ensemble name>/Music/<part folder>/`.
   Put new pieces in whichever account has room, with all of a piece's parts in the same
   account. The Storage table shows how full each one is.

Storage 1 keeps the workbook, setlists and annotations. Each storage folder has a
`Storage link.json` that names the ensemble and the storage before and after it, so you can
tell which accounts belong together. If the same piece turns up in two storages, it's
listed under **Manage music → Things to fix**.

### 8. YouTube playlists (optional)

The ensemble's lead (or the admin) can give a setlist a YouTube playlist: tick **YouTube playlist and QR code on the
title page** when saving it in the setlist builder (band members don't see the box). The
admin connects the channel on the Setup page. The site
keeps an **unlisted** playlist of the pieces' videos in setlist order (the links come from the
ensemble's Videos sheet), updates it whenever the setlist is saved, and every part's title page
gets a QR code that opens it (on the Kobo too, once it syncs). Setlists made on a Kobo never
get one. The tick box only shows once the ensemble has at least one video link.

Video links and lengths are added on **Manage music → Pieces** (the Video and Length columns
appear once there's one; until then, **Add videos and lengths…** explains them). Any YouTube
video can be used, not just the band's own. **Get the missing lengths from YouTube** fills in
lengths once the channel is connected.

The **Setup** page walks through it step by step. In short: sign in to Google with the
account that owns the band's YouTube channel (the library email's Google account is best),
make a Google Cloud project, turn on the **YouTube Data API v3**, set up the sign-in screen
(External), fill in its **Branding** page (home page = the site's address, privacy policy =
`https://<your site>/privacy`, a public page the site has for this, and the site's address under
Authorised domains: Google won't publish the app without them), choose **Publish app** (or the
sign-in stops working after 7 days), and make a **Web
application** client whose redirect address is the one the Setup page shows
(`https://<your site>/youtube/callback`). Add its Client ID and Client secret on Render as
`YT_CLIENT_ID` and `YT_CLIENT_SECRET`, then choose **Connect YouTube** on the Setup page. The
sign-in is kept in the site's settings folder, locked with `TOKEN_KEY`.

YouTube allows about 10,000 units of work a day: a new 100-piece playlist uses about half;
small changes very little. If it runs out, save the setlist again the next day to finish it.
If the Google account is the band's, it's one of the shared accounts above.

### 9. Logos on title pages (optional)

Under **Site admin → Logos** the admin uploads up to 10 pictures (a band badge, a sponsor's logo).
They're turned into greyscale and kept in the settings folder's `Logos` folder. Whoever makes a
setlist can pick one in the setlist builder (with Title page ticked): it goes on every part's
title page, beside the YouTube QR code when there is one, and Kobos draw it too.

**Make this the site logo** on any one of them shows it in the website's top bar, on the login page,
as the browser tab's icon, on the Getting started guide's cover and on the Kobos' Band Home screen.
The page then offers a small black-and-white version of it as the **Home button on Kobos** (the
button that opens Band Home, a treble clef until then), with a preview; **Go back to the treble
clef** undoes it. Kobos pick up either change at their next sync, and show it once KOReader restarts.

### 10. Which plugins devices get (optional)

**Site admin → Plugins** lists the band's Kobo plugins. For each, choose **Every Kobo gets it**,
**Players choose** (in Band Updater's Add or remove) or **Not offered** (taken off Kobos at their next
sync). Band Sync Tool and Band Updater are always on every Kobo, and the tools and games follow Band
Tools & Games. A game or tool set to Not offered isn't in the Web Reader either. Until you save the page, each plugin keeps its own default (marked on the page).

## Naming and filing the music

**Every music file must be named `Piece - NN - Part.pdf`**, with a space, a dash and a space on
both sides of the number:

- `Slaidburn - 02 - Solo Cornet.pdf`
- `Glorious Victory - Kingston - 01 - Soprano.pdf` (the piece is `Glorious Victory - Kingston`:
  everything before ` - NN - `, so a piece's own name may contain dashes)

The piece name is everything before ` - NN - `. Spell it the same way in every folder: that's
how the site knows the files belong to one piece. A file named any other way
(`Slaidburn.pdf`, `Slaidburn - 02 Solo Cornet.pdf`) **isn't used at all**. **Manage music → Things to fix**
lists it, with a Rename button when the right name is clear. Pieces whose
names are nearly the same but never share a folder are listed there too, in case they're one
piece spelled two ways.

**The folder a file is in decides which part gets it, not the number in its name.** Each row of
the Parts sheet is one folder, `Music/<Folder>/`, and that part's setlists are built from what's
in it:

- **A folder can hold several files for one piece.** All of them go into that part's setlist,
  one after another (in file-name order), listed once in the index. For example, a percussion
  folder might hold `Slaidburn - 19 - Bass Drum.pdf` and `Slaidburn - 19 - Cymbals.pdf`.
- **Also include in builds** (Parts sheet, column D) adds other folders' music to a part. If
  All Percussion (folder 19) includes 18 (Snare Drum), its setlists get every file folder 18
  holds for a piece, then folder 19's own. The same file in both folders is used once.
- Use the part's own folder number as NN, so names stay clear and parts sort in score order.
  The number doesn't decide anything else: a file whose number doesn't match its folder still
  works. **Things to fix** offers to rename such files to their folder's number (or ignore them,
  if it's on purpose).
- **If a part folder is suddenly empty**, or `Ensemble Settings.xlsx` is missing or can't be read, devices keep the
  music they have: a folder renamed or moved by mistake in Dropbox never wipes them. **Things to fix** says what's
  wrong; for a folder that's meant to be empty, choose **It's meant to be empty**. Music deleted on the
  website itself goes from devices as usual.
- **To give a part a different folder number**, tap its number under **Manage music → Parts &
  players** (it can't be typed over there): that opens the **Change folder number** page. It moves the folder in
  every storage, the players' annotations and the Parts sheet, and Kobos follow at their next sync;
  the numbers inside the file names are left as they were.
- Folders that aren't on the Parts sheet, for example a folder of videos, are ignored.
- **Keep folder names made of numbers (`01`, `14`, `120`) for music.** Add a piece
  suggests the next free number when it makes a new part folder, so give anything else in
  Music a name with letters in it (`Videos`, not `14`). A numbered folder can still be left
  out of builds by keeping it off the Parts sheet.
- **A score is just another part:** give it a row on the Parts sheet (e.g. `00 Full Score`)
  and name its files like any part (`Slaidburn - 00 - Full Score.pdf`). Leave its row's
  names empty (and no Allow all) if players shouldn't get it on their Kobos.

### Suggested folder numbers

Any numbers work, but using the same ones every time makes the music easier to find and to pass on.
These keep the parts in **score order**, put the **score at `00`** so it sorts first, and end with
**snare drum, then all percussion**: a split that suits marching, where the snare part is often
played on its own and everyone else on percussion reads one combined part.

**Brass band**

| Folder | Part | | Folder | Part |
|---|---|---|---|---|
| `00` | Full Score | | `10` | 1st Baritone |
| `01` | Soprano Cornet | | `11` | 2nd Baritone |
| `02` | Solo Cornet | | `12` | 1st Trombone |
| `03` | Repiano Cornet | | `13` | 2nd Trombone |
| `04` | 2nd Cornet | | `14` | Bass Trombone |
| `05` | 3rd Cornet | | `15` | Euphonium |
| `06` | Flugelhorn | | `16` | Eb Bass |
| `07` | Solo Horn | | `17` | Bb Bass |
| `08` | 1st Horn | | `18` | Snare Drum |
| `09` | 2nd Horn | | `19` | All Percussion (**Also include** `18`) |

**Marching wind band**

| Folder | Part | | Folder | Part |
|---|---|---|---|---|
| `00` | Full Score | | `14` | 2nd Horn in F |
| `01` | Flute & Piccolo | | `15` | 3rd Horn in F |
| `02` | Oboe | | `16` | 4th Horn in F |
| `03` | Eb Clarinet | | `17` | Bassoon |
| `04` | Solo Clarinet | | `18` | 1st Trumpet / Cornet |
| `05` | 1st Clarinet | | `19` | 2nd Trumpet / Cornet |
| `06` | 2nd Clarinet | | `20` | 3rd Trumpet / Cornet |
| `07` | 3rd Clarinet | | `21` | 1st Trombone |
| `08` | Bass Clarinet | | `22` | 2nd Trombone |
| `09` | 1st Alto Saxophone | | `23` | Bass Trombone |
| `10` | 2nd Alto Saxophone | | `24` | Euphonium |
| `11` | Tenor Saxophone | | `25` | Tuba |
| `12` | Baritone Saxophone | | `26` | Snare Drum |
| `13` | 1st Horn in F | | `27` | All Percussion (**Also include** `26`) |

- **A folder doesn't need every piece.** Plenty of pieces have no bassoon or 4th horn part, and
  that's fine: set up the folders your band uses and put in whatever music you have. When a
  setlist includes a piece a part has no music for, that player's setlist still builds, with a
  page saying "Not in the Bassoon music yet" (or whichever part) in its place, so the order and the index stay right.
  Add the music later and devices pick it up at their next sync. If a piece has fewer parts than
  your folders, **put a copy of a part in more than one folder** so nobody is left without music
  mid-set: with only one horn part, put a copy in all four horn folders, each named with its own
  folder's number (`Slaidburn - 13 - Horn in F.pdf` in `13`, `Slaidburn - 14 - Horn in F.pdf` in
  `14`…).
- **Flute and piccolo share folder `01`**, as a piccolo is usually only played on the march. Put
  whichever a piece has in it (`Slaidburn - 01 - Flute.pdf`, `Slaidburn - 01 - Piccolo.pdf`); when
  a piece has both, both go into the setlist, one after the other.
- **One folder per version a player reads.** Everything else in a folder goes into that part's
  setlists too, so different versions of the same part need their own folders: Euphonium in treble
  clef beside bass clef, Eb and Bb tuba parts, horn parts in Eb. Give them the next free numbers
  (`28`, `29`…) and tick each player for the one they read.
- **Instruments you only sometimes have** (string bass, contrabassoon) can take the next free numbers in
  the same way, rather than moving every part after them.
- **Not enough parts for everyone?** Tick a player for the part they cover (a dep on 2nd Cornet;
  someone who covers two parts can be ticked for both). Nothing needs renumbering.

**Manage music → Pieces** (its lead and the admin) can add a piece from PDFs of its parts (one PDF
of the whole band, one per section or one per part, in any mix), and rename or delete pieces. A rename keeps each piece's setlists, filters,
players' annotations and video together. When adding a piece, pages for a part the ensemble has no
folder for yet (a score, a new percussion part) can be put in a **new part folder** (the site
adds its row to the Parts sheet, with Allow all marked, so everyone may have it until you
change that), **downloaded** to the computer, or **left out**.

**Download…** (on the Pieces page) makes one PDF of every part of a piece, with each player's annotated
copy after its part if you like.

**Edit…** (on the Pieces page) opens one piece: its files part by part, each with **Replace…**
(choose a PDF) and **Delete**, **+ Add a PDF** for a part that has none (or another file beside
one it has), and **Replace or add parts from one PDF…**, which reads a PDF like Add a piece and asks,
for each part that already has music, whether to replace it or add beside it. A replaced file keeps
its name, so players' annotations stay with it; Kobos pick up the new music at their next sync. Each
file can also be put right without scanning it again:

- **Crop…** trims the margins (or adds white margin), page by page or the same for every page; on a sheet
  with two pages side by side, each page can be cropped on its own.
- **Straighten…** levels a scan that leans a little.
- **Pages…** puts two pages side by side, splits a two-page sheet, and moves or deletes pages.
- **Rename…** changes the part's words in the file's name.

Players' annotations move with the music, so they stay where they were drawn.

## Setting up a device

Log in and choose **Set up a device**. It asks what you're setting up: **A Kobo**, **An Android device with
an existing KOReader setup**, or **The Web Reader** (for an iPad, or any other tablet, phone or computer).

### A Kobo

Use Chrome or Edge on a computer, or Chrome on an Android phone. Plug the Kobo in, tap Connect on
it, and choose its drive on the page. The page:

- installs or updates KOReader and the menu that opens it;
- adds the band's plugins (Band Home, Band Sync Tool, Band PDF Annotator, the setlist builders, Band Tools &
  Games, Band Updater) and any optional ones you tick (the metronome, speech timer, games, Band Raw PDF Merger);
- adds the band's KOReader settings for playing music: the gestures, landscape, one whole page at a time,
  the status bar, Wi-Fi on for a sync and off after, sleep after 30 minutes and power off after a week
  asleep, with long-press and double taps switched off. A Kobo that already has its own settings is shown
  a list of what would change; its gestures are kept unless you tick **Replace**;
- puts a **Getting started** guide (the players' manual, with the band's name and website) in the music
  folder; it's also on the website's Home page, and Kobos fetch the new one by themselves at a sync
  whenever it changes;
- signs the Kobo in to this website, so nobody has to type the band password on it, and
  optionally sets who uses it;
- can **load the music now**: this computer downloads the pieces straight from Dropbox and copies
  them onto the Kobo, which is much quicker than the Kobo downloading lots of music itself;
- can add the owner's own Dropbox for their other downloads.

It shows what it will change first and backs up anything it changes. A player who turned the band's
settings down at setup can put them back later from the Kobo: Tools → More tools → Band Updater →
**Restore band taps, gestures, sleep and view settings…**.

**On the Kobo**, KOReader opens on **Band Home**, the band's home screen: the site logo and band name,
the player's name and part, that part's setlists A to Z (then their own setlists and the
Getting started guide), buttons for making setlists and for tools and games, and a row along the bottom
for Wi-Fi, the light, syncing, the battery and the time (its ⋯ menu → **Icons along the bottom** can add the
space free or the Kobo's code; **Storage and the whole library…** there gets every piece or empties the cache). The band logo at the top of KOReader's menu (a treble clef until a logo is
chosen as the Home button on the Logos page) opens it again; **Start on this screen** in its ⋯ menu
turns the start-up screen off. Band plugins update themselves at each sync, to the versions that come with
the site's own version.

### An Android device with KOReader

For an Android phone or tablet that already has KOReader, choose **An Android device with an existing
KOReader setup** and pick its `koreader` folder (it works the same way for a Kindle or a Kobo that already
has KOReader). If the device doesn't show up as a drive, the page offers a zip to copy in by hand.

### The Web Reader

The band's setlists as an app on an iPad (or any other tablet, phone or computer), for players without a
Kobo.

**Setting it up.** Choose Set up a device → **The Web Reader** → **Open the poster to print**, and put it on
the practice-room wall. Players scan its QR code, and the page that opens **only shows how to install the Web
Reader** on that device: it won't sign in or play music in a browser tab. Then they open **Web Reader** from
the Home Screen and type the **band password** once. For someone who shouldn't have the band password,
**Show a QR code** makes a one-time code that lasts 30 minutes: once installed and opened, the app signs
itself in. The code can also be typed, under the password box.

**The music.** It asks who the player is and which of their parts to keep on the device; nothing downloads
before that, and new parts are asked about at the next sync. Every setlist of those parts is then kept on the
device, so it works with no signal. The home screen lists a part's setlists A to Z, like Band Home. Press and
hold a setlist to open another part, edit a copy or take it off the device.

**Playing from it:**

- **Turning pages:** tap the right or left third of the screen, swipe, or use a Bluetooth page-turn pedal.
- **Corners, as on the Kobos:** top left shows the contents, top right opens the setlist you had open before,
  and bottom right starts drawing.
- **Menus:** tap the middle for menus laid out like KOReader's: contents, zoom, half page turns, two pages
  side by side, splitting wide pages in two, screen rotation, and the taps and gestures. They're kept on
  that device only.
- **Small music on a two-page sheet:** turn on **Pinch and spread → Width and split** (under Taps and
  gestures), then spread two fingers to fill the width and pinch to see the whole page again.
- **Touch lock:** a swipe along the top edge locks touch so a stray hand can't turn the page (pedals still
  work). Tap the padlock or swipe again to unlock.

**Annotations** show over the music. Tap the bottom-right corner, or **Draw on the music** in the Tools menu;
**Done** sends them to the band website, or at the next sync if there's no signal.

**Making setlists:**

- **New cloud setlist** (needs a signal) is for the whole band: any of the ensemble's pieces, with a logo on
  the title page if wanted. Every band device gets it at its next sync.
- **New device setlist** is just for that player, made from the music already on the device and kept only
  there. ⋯ → **Download the whole library of my parts** puts every piece of their parts on the device to
  choose from.

**Tools & Games** has the same tools and games as the Kobos, and all but online play work with no signal:

| | Alone | Two or more on one device | Against a band member (online) |
|---|---|---|---|
| **Metronome** (beat boxes; no sound) and **Speech Timer** | ✓ | | |
| **Noughts and crosses**, **Chess**, **Draughts** | ✓ | ✓ | ✓ |
| **Kingdoms** | ✓ | ✓ | ✓ |
| **Mouthpiece Showdown** | ✓ | | ✓ |
| **Hangman** | ✓ | | ✓ (words set for the whole band) |
| **80s Games** (Snake, Sky Raiders, Blocks) | ✓ | | |

Online games work between Web Readers and Kobos.

### Looking after the devices

**Site admin → Devices** lists every Kobo and Web Reader that has signed in. Removing one signs just that
device out; a Web Reader also deletes its music when it next has a signal. Each has a short **code**, the same as the page's Code column, so you can tell which is which: on a Kobo
it's in Band Home's About (or along the bottom of Band Home: ⋯ → Icons along the bottom), on a Web Reader
in ⋯ → About. **Allow…** lets one Kobo replace and archive setlists, for a few weeks or until stopped (a
librarian's Kobo). The page also shows which band plugins each Kobo has, and, after a player or folder is
renamed, which devices haven't synced since (the website still accepts the old name from them for up to
30 days).

### For people outside the band

With no login, `/koreader-setup` on your site installs KOReader, the menu, the sheet-music settings and the
plugins that work on their own (Band Raw PDF Merger and Band PDF Annotator). It's limited to 20 KOReader
downloads a day.

## Who can see and change what

The site is built for a band that trusts its members. Before you put music on it, know where the
lines are:

- **The band password is shared, so everyone with it is equal.** A band member can see every setlist
  and download parts of every ensemble's music, make setlists, and look at, add to or clear **any
  player's annotations**: the website and devices ask "Who are you?" but can't check the answer.
  That's on purpose (deps, and Kobos shared between players), and cleared annotations can be put back.
  Don't use annotations for anything private.
- **Turning off the Download PDF buttons** (Parts & players) only hides the buttons: band members still see the music in
  Annotate and on their devices, so it isn't a way to keep hired music from them.
- **Ensemble leads** have their own username and password and manage only their own ensembles' music,
  parts and settings. **The admin** manages everything, including leads, devices and the names list.
- **Devices** (Kobos and Web Readers) sign in once and get their own key, so the band password isn't
  stored on them. Lose a device? Remove it on **Site admin → Devices** and its key stops working.
- **A website login lasts a day** from when it was made, then the password is asked for again (it
  also helps people remember it). Kobos and Web Readers aren't affected: they stay signed in with their
  own keys. Changing a password doesn't end logins already made; to log everyone out of the website at
  once (a lost laptop, someone who has left), set a new `FLASK_SECRET_KEY` in Render (**Generate**).

### Keeping the site safe

Most of the risk is in the accounts around the site, not the site itself:

- **Turn on two-step sign-in** for the library email, Render and every library Dropbox account.
  Whoever gets into Render or the library Dropbox can read the music and act as the site.
- **Render's Environment page holds the keys.** Store the two passwords as hashes (above), never
  share a screenshot of that page or of the **Logs**, and never paste either into an issue here.
  If one is seen by someone it shouldn't be, change it: new passwords, or **Generate** a new
  `FLASK_SECRET_KEY`. (Never change `TOKEN_KEY`: it would disconnect every Dropbox. If it does change, put the old one back, or
  connect each ensemble again on its Storage page.)
- **Updates come from this repository.** With `DEPLOY_HOOK_URL` set, the site installs the newest
  version of the `stable` branch by itself each night. To choose when to update instead, take
  `DEPLOY_HOOK_URL` out: the site then stays on the version it has until you redeploy it in Render.
- The site itself: five wrong passwords in a row from one address (or 20 in an hour) wait 15 minutes, and 100 across the site make
  every new login wait 10 minutes (anyone already logged in carries on); logins only travel over
  HTTPS; forms sent from other websites are refused, and other websites can't show these pages inside
  their own; uploads are limited to 110 MB, and logos to ordinary picture types.

## Handing over to the next librarian

- Give them the logins for the shared accounts: the library email, Render, UptimeRobot, the
  YouTube channel's Google account (if used) and every
  library Dropbox account (Manage music → Storage lists them for each ensemble).
- Give them the admin and band passwords themselves: Render only holds their hashes, which can't be
  turned back into the passwords. Or let them choose new ones and put in the new hashes (Setup →
  Passwords).
- Check each shared account's recovery email and phone point at things the library controls.
- Sign in to each shared account now and then: free accounts that go unused for a long time can
  be closed.
- If the old librarian should no longer have access, change the passwords of the shared accounts
  (and their two-step sign-in), the admin and band passwords, and **Generate** a new
  `FLASK_SECRET_KEY` so nobody stays logged in to the website.

## Trying it without Dropbox

To try it on a computer without Dropbox, set `BMM_LOCAL_DROPBOX` to an empty folder (plus the
passwords and keys above) and run `flask --app app run` (add `FLASK_DEBUG=1` to see errors in the
browser while trying it). Never set either on the real site.

## Credits and licences

Band Music Manager is created by John Berry, under the [PolyForm Strict licence](LICENSE). It includes work by
others, which keeps its own licence: Stockfish (Band Chess, GPL), Noto Music (the clefs, SIL Open Font
License), wasmoon (the Web Reader's Lua engine, MIT) and KOReader's menu icons (Creative Commons Attribution
3.0 and SIL Open Font License). Their licence files are beside them.
