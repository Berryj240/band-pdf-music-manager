"""What Kobos (Band Sync Tool and, later, the other Band plugins) talk to.

Signing in: a Kobo sends the band (user) password once and gets a long random key of its own.
The site keeps only a hash of each key, in the settings folder:

  /kobos.json   {"v": 1, "kobos": [{id, name, key_hash, created, last_seen, player, kind?}],
                 "removed": [key_hash, ...]}    keys the admin took off the list (or that signed out)

A key on neither list is answered "unknown_device", not "signed_out" (29 Dec): a Web Reader deletes its music only
when it was removed on purpose, never because this file was lost. With no file at all the answer is "try again later".

kind "web" = a Web Reader (the browser app at /reader, for iPads and anything else with a browser);
no kind = a Kobo (or any KOReader device with Band Sync Tool). A Web Reader signs in with a one-time
setup code made on Set up a device (make_code / redeem_code), not the band password, and then uses
the same routes and key as a Kobo. The admin's list (Site admin → Devices) shows both.

Every other Kobo request carries the key in the X-Kobo-Key header. A key belongs to the Kobo,
not a person: the player can switch "Who are you?" whenever they like, and any name on the
site names list works. The admin can remove a Kobo; its key then stops working and the Kobo
is told it has been signed out.

The sync answer (sync_for) gives, for every ensemble, the parts this player may have, the
setlist plans cut down to those parts, and the current music list for those parts. When an
ensemble's Dropbox can't be read it's marked offline: the Kobo then keeps everything it has.
"""

import hashlib
import json
import re
import secrets as pysecrets
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from . import build, keepsafe, logos, renames, site, workbook
from .ensemble import EnsembleView, site_names
from .storage import NotFound, StoreError

KOBOS_FILE = "/kobos.json"
LINK_THREADS = 8          # Dropbox link requests side by side, per Kobo request
BUSY_SECONDS = 15 * 60     # how long a change in progress (ens["busy"]) keeps Kobos off an ensemble
REMOVED_KEPT = 1000
SEEN_EVERY = 12 * 3600      # "last seen" is written at most twice a day per Kobo
_lock = threading.Lock()


class KoboError(Exception):
    def __init__(self, message, status=400, code="error", extra=None):
        super().__init__(message)
        self.status = status
        self.code = code
        self.extra = extra or {}


def _hash(key):
    return hashlib.sha256(key.encode()).hexdigest()


def _now():
    return time.strftime("%Y-%m-%d %H:%M")


def _read_list(fresh=False):
    """(devices, removed key hashes). NotFound when there's no file; StoreError when it can't be read."""
    store = site.settings_store()
    if store is None:
        return [], []
    try:
        data = json.loads(store.read(KOBOS_FILE, cache=not fresh))
        return ([k for k in data.get("kobos", []) if isinstance(k, dict) and k.get("id")],
                [h for h in data.get("removed", []) if isinstance(h, str)])
    except (ValueError, AttributeError):
        raise StoreError("The site's list of devices (kobos.json) can't be read. Its Version history on dropbox.com "
                         "has earlier copies.")


def load():
    try:
        return _read_list()[0]
    except NotFound:
        return []


def _change(fn, create=False):
    """Change the list: fn(devices) -> the devices to keep. Read afresh first, so a change made a moment ago is
    never written over with an old copy. With no file, only a device signing in (create) starts one. Devices left
    out go on the removed list."""
    with _lock:
        try:
            kobos, removed = _read_list(fresh=True)
        except NotFound:
            if not create:
                return
            kobos, removed = [], []
        before = {k.get("key_hash") for k in kobos}
        kobos = fn(kobos)
        now = {k.get("key_hash") for k in kobos}
        removed = (removed + sorted(h for h in before - now if h))[-REMOVED_KEPT:]
        site.settings_store().write(KOBOS_FILE, json.dumps({"v": 1, "kobos": kobos, "removed": removed}, indent=1))


def register(name, kind=None):
    """A new Kobo (or Web Reader, kind "web"): returns (record, key). The caller has already checked the
    password or setup code."""
    key = pysecrets.token_urlsafe(32)
    rec = {"id": pysecrets.token_hex(6),
           "name": (str(name or "").strip() or ("Web Reader" if kind == "web" else "Kobo"))[:60],
           "key_hash": _hash(key), "created": _now(), "last_seen": _now(), "player": "",
           "renames_done": renames.last_id()}     # a new Kobo has nothing from before to rename
    if kind == "web":
        rec["kind"] = "web"
    _change(lambda kobos: kobos + [rec], create=True)
    return rec, key


def check(key):
    """The Kobo record for a key, or KoboError (signed out)."""
    if not key:
        raise KoboError("This Kobo isn't signed in to the band website.", 401, "signed_out")
    h = _hash(key)
    try:
        kobos, removed = _read_list()
    except (NotFound, StoreError):
        raise KoboError("The band website can't read its list of devices just now, so nothing on this device was "
                        "changed. Try again later; if it goes on, tell whoever runs the website.", 503, "not_ready")
    for k in kobos:
        if pysecrets.compare_digest(k.get("key_hash", ""), h):
            return k
    if h in removed:
        raise KoboError("This Kobo has been signed out of the band website. Enter the band password to "
                        "set it up again.", 401, "signed_out")
    raise KoboError("The band website doesn't recognise this device any more. Nothing on it was changed: enter "
                    "the band password to sign it in again.", 401, "unknown_device")


def seen(kobo, player=""):
    """Note that a Kobo was used (and by whom), without rewriting the file on every request."""
    stamp = time.time()
    last = kobo.get("_seen_at") or 0
    changed_player = player and player != kobo.get("player")
    if not changed_player and stamp - last < SEEN_EVERY and kobo.get("last_seen", "")[:10] == _now()[:10]:
        return
    def change(kobos):
        for k in kobos:
            if k["id"] == kobo["id"]:
                k["last_seen"] = _now()
                if player:
                    k["player"] = player
                k["_seen_at"] = stamp
        return kobos
    _change(change)


HAVE_ITEM = re.compile(r"^(band[A-Za-z0-9_\-]*\.koplugin):(\d+[.\d]*)$")


def parse_have(text):
    """Band Updater 1.3.0+'s `have` ("bandsync.koplugin:1.6.10,band80s.koplugin:0.3.1") → {folder: version}."""
    out = {}
    for item in (text or "").split(",")[:60]:
        m = HAVE_ITEM.match(item.strip())
        if m:
            out[m.group(1)] = m.group(2)
    return out


def note_plugins(kobo, have, channel=None):
    """Keep which band plugins a Kobo has, for the Devices page. Written only when something changed,
    so a Kobo checking for updates doesn't rewrite the file every time. (`channel` is ignored: there
    are no test versions since 17 Dec; an old record's "channel" is dropped.)"""
    if kobo.get("plugins") == have and "channel" not in kobo:
        return
    def change(kobos):
        for k in kobos:
            if k["id"] == kobo["id"]:
                k["plugins"] = have
                k.pop("channel", None)
                k["plugins_at"] = _now()
        return kobos
    _change(change)


def remove(kobo_id):
    _change(lambda kobos: [k for k in kobos if k["id"] != kobo_id])


# A "trusted builder": one entry on the Kobos list that the admin lets replace and archive setlists
# for a while (e.g. another setlist system sending its setlists here while a band moves over). Real
# Kobos never ask to; one that did without the permission is refused. It ends by itself.
# ---------------------------------------------------------------------------
# Web Reader setup codes (8 Dec): made on Set up a device by someone logged in, typed once into the Web
# Reader on the device. On an iPad the app added to the Home Screen keeps its storage apart from Safari,
# so the key has to be made inside the installed app: a short code carries the sign-in across.
# Kept (hashed) in the settings folder, so a website restart or sleep doesn't lose one.
# ---------------------------------------------------------------------------

CODES_FILE = "/Web Reader codes.json"
CODE_MINUTES = 30
CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"      # no 0, O, 1 or I: nothing to mix up
CODE_LENGTH = 8


def _code_hash(code):
    return _hash("bmm-web-code\n" + normal_code(code))


def normal_code(code):
    """What was typed, as the code is stored: capitals, no spaces or dashes (codes have no 0, O, 1 or I)."""
    return re.sub(r"[^A-Za-z0-9]", "", str(code or "")).upper()


def _load_codes(store):
    try:
        data = json.loads(store.read(CODES_FILE))
    except (NotFound, ValueError):
        return []
    now = time.time()
    return [c for c in data.get("codes", []) if isinstance(c, dict) and c.get("expires", 0) > now]


def make_code(player="", name=""):
    """A new setup code for one Web Reader: (code as shown, minutes it lasts)."""
    store = site.settings_store()
    if store is None:
        raise KoboError("The band website isn't set up yet.", 503, "not_ready")
    player = player_name(player) if player else ""
    code = "".join(pysecrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
    with _lock:
        codes = _load_codes(store)
        codes.append({"hash": _code_hash(code), "expires": int(time.time() + CODE_MINUTES * 60),
                      "player": player, "name": str(name or "").strip()[:60]})
        store.write(CODES_FILE, json.dumps({"v": 1, "codes": codes[-50:]}, indent=1))
    return code[:4] + "-" + code[4:], CODE_MINUTES


def redeem_code(code, device=""):
    """A Web Reader typing its code: (record, key, player), or KoboError. Each code works once."""
    store = site.settings_store()
    if store is None:
        raise KoboError("The band website isn't set up yet.", 503, "not_ready")
    h = _code_hash(code)
    with _lock:
        codes = _load_codes(store)
        hit = next((c for c in codes if pysecrets.compare_digest(c.get("hash", ""), h)), None)
        if hit is None:
            raise KoboError("That code isn't right, or it has run out. Make a new one on the band website: "
                            "Set up a device → The Web Reader.", 403, "bad_code")
        codes.remove(hit)
        store.write(CODES_FILE, json.dumps({"v": 1, "codes": codes}, indent=1))
    rec, key = register(hit.get("name") or device or "", kind="web")
    player = hit.get("player") or ""
    if player:
        seen(rec, player)
    return rec, key, player


TRUST_DAYS = (7, 14, 21, 28)
TRUST_ALWAYS = -1          # set_trust(…, TRUST_ALWAYS): until the admin stops it (John, 13 Nov: librarians' Kobos)


def code(kobo_id):
    """The short code a Kobo shows on Band Home (1.0.4): the last four characters of its id, in capitals."""
    return str(kobo_id or "")[-4:].upper()


def trusted(rec):
    """Whether this Kobo may replace and archive setlists just now."""
    if not isinstance(rec, dict):
        return False
    if rec.get("trusted_always") is True:
        return True
    until = rec.get("trusted_until")
    return isinstance(until, (int, float)) and until > time.time()


def set_trust(kobo_id, days):
    """Let a Kobo replace and archive setlists for `days` days from now, until stopped (TRUST_ALWAYS), or stop (0)."""
    def change(kobos):
        for k in kobos:
            if k["id"] == kobo_id:
                if k.get("kind") == "web" and days:
                    raise KoboError("A Web Reader only reads music: it can't be allowed to replace setlists.", 400)
                k.pop("trusted_until", None)
                k.pop("trusted_always", None)
                if days == TRUST_ALWAYS:
                    k["trusted_always"] = True
                elif days:
                    k["trusted_until"] = int(time.time() + int(days) * 86400)
        return kobos
    _change(change)


def player_name(name):
    """The name as spelled on the site names list, or KoboError. A name renamed lately is still accepted
    (renames.player_alias) for a Kobo that hasn't caught up yet."""
    names = {n.lower(): n for n in site_names()}
    if not names:                 # Site Settings.xlsx moved or deleted: not "you're not in the band"
        raise KoboError("The band website can't find its names list just now, so nothing was changed. Tell whoever "
                        "runs the website.", 503, "not_ready")
    n = names.get(str(name or "").strip().lower())
    if not n:
        alias = renames.player_alias(name)
        n = names.get(alias.lower()) if alias else None
    if not n:
        raise KoboError("That name isn't on the band's names list.", 403, "unknown_player")
    return n


# ---------------------------------------------------------------------------
# What a Kobo gets
# ---------------------------------------------------------------------------

def hello(rec=None, done=None):
    # now: the website's clock (seconds), so a Kobo can date its phone links right even when
    # its own clock is out (Kobos have no network time).
    # renames (15 Nov): what this Kobo hasn't applied yet (renames.py); renames_last = the newest id.
    return {"band_name": site.config.band_name, "names": site_names(), "now": int(time.time()),
            "renames": renames.since(_renames_from(rec, done)), "renames_last": renames.last_id()}


def _renames_from(rec, done):
    """The newest rename a Kobo has applied: what it says, or what the website already knows."""
    try:
        said = int(done) if done not in (None, "") else 0
    except (TypeError, ValueError):
        said = 0
    return max(said, int((rec or {}).get("renames_done") or 0))


def note_renames(rec, done):
    """Keep which renames a Kobo has applied (Band Sync Tool sends renames_done), written only when it goes up."""
    try:
        done = int(done)
    except (TypeError, ValueError):
        return
    if not rec or done <= int(rec.get("renames_done") or 0):
        return
    last = renames.last_id()

    def change(kobos):
        for k in kobos:
            if k["id"] == rec["id"]:
                k["renames_done"] = max(int(k.get("renames_done") or 0), min(done, last))
        return kobos
    _change(change)


def _need_settings(view):
    """An ensemble whose workbook is missing or can't be read is out of reach, not without parts: devices would
    delete its music."""
    if view.settings()["missing"]:
        raise StoreError(view.settings()["why"])


def _allowed_parts(view, player):
    _need_settings(view)
    return [{"folder": p["folder"], "name": p["name"]} for p in view.settings()["parts"]
            if p.get("all") or player.lower() in {n.lower() for n in p["players"]}]


def _changing(view):
    """Is the website part way through changing this ensemble's files? A new folder number counts for BUSY_SECONDS (an
    emptied folder is then held by keepsafe); a piece's rename until it's finished (library.unfinished_rename)."""
    busy = view.ens.get("busy")
    return bool(view.ens.get("renaming")) or (
        isinstance(busy, dict) and time.time() - (busy.get("since") or 0) < BUSY_SECONDS)


def _ensemble_for(view, player, only=None, skip=None):
    """One ensemble's part of the sync answer. `skip` = part folders this name has turned down on
    the asking Kobo: they stay in `parts` (so the Kobo knows they exist) but their music isn't
    listed and setlists don't carry them, which makes the answer much smaller for a player
    allowed many parts who keeps one or two (it was ~1.5 MB for the main band)."""
    out = {"id": view.id, "name": view.name, "online": True, "listed_at": _now()}
    skip = set(skip or ())
    if _changing(view):
        # a part folder is being renumbered or a piece renamed just now: Kobos leave this ensemble as it is this time
        out.update(online=False, reason="The band website is changing this ensemble's music just now.",
                   parts=None, library=None, setlists=None)
        return out
    try:
        parts = _allowed_parts(view, player)
        # The parts' own folders, and the folders they include ("Also include in builds").
        rules = {p["folder"]: p.get("include") or [] for p in view.settings()["parts"]}
        for p in parts:
            p["include"] = list(rules.get(p["folder"], []))
        kept = [p for p in parts if p["folder"] not in skip]
        folders = {p["folder"] for p in kept}
        folders |= {f for p in kept for f in p["include"]}
        gone = sorted(folders & keepsafe.held(view))
        if gone:
            raise StoreError(f"The music in part folder {', '.join(gone)} has gone from the band's Dropbox. This device keeps "
                             "what it has until the ensemble's lead has looked (Manage music → Things to fix).")
        lib = view.library()["folders"]
        library = {}
        for f in folders:
            library[f] = [{"file": e.name, "size": e.size, "hash": e.hash}
                          for e in (lib.get(f) or {}).get("files", [])]
        mine = {p["folder"] for p in kept}
        videos = view.settings()["videos"]
        setlists = []
        logo_list = logos.list_logos()
        for p in view.plans(status="active"):
            if only is not None and p["title"].lower() != only.lower():
                continue
            try:
                plan = view.load_plan(p["title"], cache=True)
            except (NotFound, ValueError):
                continue
            lengths = {}
            for t in plan.get("pieces", []):
                v = videos.get(workbook.piece_key(t))
                if v and v.get("length"):
                    lengths[t] = workbook.fmt_length(v["length"])
            setlists.append({
                "title": plan.get("title", p["title"]), "updated": plan.get("updated", ""),
                "include_title": bool(plan.get("include_title")), "include_index": bool(plan.get("include_index")),
                "pieces": plan.get("pieces", []), "lengths": lengths,
                "playlist": build.playlist_link(plan),
                "logo": _logo_info(plan, logo_list),
                "parts": {f: {"name": part.get("name", ""),
                              "files": [{k: x[k] for k in ("piece", "file", "folder", "missing", "divider") if k in x}
                                        for x in part.get("files", [])]}
                          for f, part in (plan.get("parts") or {}).items() if f in mine}})
        out.update(parts=parts, library=library, setlists=setlists)
        try:
            # Kobos ask for the filters (GET /api/kobo/filters) only when this has changed.
            out["filters_changed"] = view.filters_changed()
        except Exception:
            out["filters_changed"] = None
    except StoreError as e:
        # Dropbox can't be read just now: the Kobo keeps everything it has for this ensemble.
        out.update(online=False, reason=str(e), parts=None, library=None, setlists=None)
    return out


def _logo_info(plan, logo_list):
    """A setlist's title-page logo for Kobos: {name, size, hash} (fetched from /api/kobo/logo by
    name, kept by hash), or None. Only with a title page; a logo that's been deleted = None."""
    name = plan.get("logo")
    if not name or not plan.get("include_title"):
        return None
    for lg in logo_list:
        if lg["name"].lower() == str(name).lower():
            return {"name": lg["name"], "size": lg["size"], "hash": lg["hash"]}
    return None


def sync_for(player, skip=None, rec=None, done=None):
    """The sync answer. skip = {ensemble id: [part folders this name turned down on the Kobo]}
    (Band Sync Tool 1.2.3+); older Kobos send none and get every allowed part's music listed."""
    player = player_name(player)
    skip = skip if isinstance(skip, dict) else {}
    try:
        every = site.load_ensembles(strict=True)
    except StoreError:
        raise KoboError("The band website has no ensembles yet, or can't find its list of them. Nothing on this device was "
                        "changed.", 503, "not_ready")
    # Each ensemble's Dropbox is read side by side (each is a few calls of ~0.25 s).
    conns = [ens for ens in every if ens.get("connected")]
    with ThreadPoolExecutor(max_workers=max(1, min(4, len(conns)))) as pool:
        ensembles = list(pool.map(lambda ens: _ensemble_for(
            EnsembleView(ens), player, skip=[str(f) for f in (skip.get(ens["id"]) or []) if isinstance(f, (str, int))]
            if isinstance(skip.get(ens["id"]), list) else None), conns))
    return {"v": 1, "band_name": site.config.band_name, "player": player, "time": _now(),
            "names": site_names(), "ensembles": ensembles, "logos": _logo_list(),
            "site_logo": _site_logo(), "home_button": _home_button(),
            "renames": renames.since(_renames_from(rec, done)), "renames_last": renames.last_id()}


def _site_logo():
    """The site logo {name, size, hash} (one of `logos`), or None: Band Home shows it beside the band's
    name. Older Kobos ignore it."""
    try:
        lg = logos.site_logo()
        return {"name": lg["name"], "size": lg.get("size"), "hash": lg.get("hash")} if lg else None
    except Exception:          # unreadable just now: the Kobo keeps what it had
        return None


def _home_button():
    """{size, hash} of the small picture Kobos use for their Home button
    (GET /api/kobo/home-button), or None = the treble clef. Older Kobos ignore it."""
    try:
        hb = logos.home_button()
        return {"size": hb["size"], "hash": hb["hash"]} if hb else None
    except Exception:
        return None


def _logo_list():
    """The site's title-page logos [{name, size, hash}] (Kobos fetch each once, by name, and keep
    it by hash, so the setlist builders can offer them); [] when they can't be read just now."""
    try:
        return logos.list_logos()
    except Exception:          # the settings folder unreadable: the logos can wait for the next sync
        return []


def music_for(player, ens_id):
    """(view, find) for a Kobo asking for music: find(folder, file) -> the library Entry, or None
    when it isn't there or isn't from a part this player may have (or one their parts include)."""
    player = player_name(player)
    ens = site.get_ensemble(ens_id)
    if not ens or not ens.get("connected"):
        raise KoboError("That ensemble isn't on the band website any more.", 404, "no_ensemble")
    view = EnsembleView(ens)
    rules = {p["folder"]: p.get("include") or [] for p in view.settings()["parts"]}
    allowed = set()
    for p in _allowed_parts(view, player):
        allowed.add(p["folder"])
        allowed |= set(rules.get(p["folder"], []))   # included folders' music, for building
    lib = view.library()["folders"]

    def find(folder, name):
        if folder not in allowed:
            return None
        for e in (lib.get(folder) or {}).get("files", []):
            if e.name == name:
                return e
        return None
    return view, find


def links(player, ens_id, files):
    """Short-lived download links for up to LINK_MAX files, only from parts this player may have."""
    view, find = music_for(player, ens_id)

    def one(item):
        folder, name = str(item.get("folder", "")), str(item.get("file", ""))
        entry = find(folder, name)
        if entry is None:
            return {"folder": folder, "file": name, "error": "not available"}
        try:
            return {"folder": folder, "file": name, "url": view.music.temporary_link(entry.path),
                    "size": entry.size, "hash": entry.hash}
        except StoreError as e:
            return {"folder": folder, "file": name, "error": str(e)}

    # Dropbox makes each link separately; asking for them side by side makes a batch of 25 take
    # a second or two instead of several, so many Kobos syncing at once don't queue for long.
    items = [i for i in (files or [])[:LINK_MAX] if isinstance(i, dict)]
    with ThreadPoolExecutor(max_workers=LINK_THREADS) as pool:
        return list(pool.map(one, items))


# ---------------------------------------------------------------------------
# Players' annotations (Band PDF Annotator): each ensemble keeps them in its own folder
# (bmm/annotations.py, /Annotations/<player>/<Folder>/<file>.json), the same records the website's annotations
# editor uses, so annotations drawn on a Kobo show on the website and the other way round.
# ---------------------------------------------------------------------------

PULL_LIMIT = 40
PUSH_LIMIT = 25
LINK_MAX = 70           # links per request (Band Sync Tool 1.2.3 asks for up to 70 at once; older ones 25)
CURSOR_OVERLAP = 2      # seconds: the last moments are sent again next time (same-second saves)


def _annotations_for(view):
    from .annotations import Annotations
    return Annotations(view, site_names())


def _record_for_kobo(record, ens_id, num, filename):
    return {"ensemble": ens_id, "num": num, "file": record.get("file") or filename,
            "pages": record.get("pages", {}), "removed": record.get("removed", {}),
            "size": record.get("size"), "hash": record.get("hash"), "updated": record.get("updated")}


def _read_cursor(cursor):
    try:
        data = json.loads(cursor) if cursor else {}
    except (TypeError, ValueError):
        return {}, True
    if not isinstance(data, dict) or data.get("v") != 1 or not isinstance(data.get("e"), dict):
        return {}, bool(cursor)
    out = {}
    for k, v in data["e"].items():
        if isinstance(v, list) and len(v) == 2 and all(isinstance(x, str) for x in v):
            out[str(k)] = (v[0], v[1])
    return out, False


def _back(stamp, seconds):
    import datetime
    try:
        t = datetime.datetime.fromisoformat(stamp.replace("Z", ""))
    except ValueError:
        return ""
    return (t - datetime.timedelta(seconds=seconds)).isoformat()


def _recent(stamp, seconds=10):
    import datetime
    try:
        t = datetime.datetime.fromisoformat(stamp.replace("Z", "")).replace(tzinfo=None)
    except ValueError:
        return True
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    return (now - t).total_seconds() < seconds


def annotations_pull(player, cursor=""):
    """A page of this player's annotations records changed since `cursor`, across every ensemble.
    Returns {records, cursor, has_more, reset}. The cursor is the website's own (the Kobo keeps
    it and sends it back): per ensemble, the last (modified time, path) sent. An ensemble whose
    Dropbox can't be read keeps its place and is tried again next time."""
    from .ensemble import safe_name
    player = player_name(player)
    since, reset = _read_cursor(cursor)
    records, has_more = [], False
    for ens in sorted(site.load_ensembles(), key=lambda e: e["id"]):
        if not ens.get("connected"):
            continue
        view = EnsembleView(ens)
        base = f"/Annotations/{safe_name(player)}/"
        try:
            entries = view.store.list_files(base)
        except StoreError:
            continue
        mine = []
        for e in entries:
            rest = e.path[len(base):] if e.path.lower().startswith(base.lower()) else None
            if not rest or rest.count("/") != 1 or not rest.endswith(".json") or rest.endswith(".cleared.json"):
                continue
            mine.append(((e.modified or ""), e.path, rest))
        mine.sort()
        after = since.get(ens["id"], ("", ""))
        todo = [m for m in mine if (m[0], m[1]) > after]
        room = PULL_LIMIT - len(records)
        if len(todo) > room:
            todo, has_more = todo[:room], True
        for modified, path, rest in todo:
            num, name = rest.split("/")
            try:
                record = json.loads(view.store.read(path))
            except (NotFound, ValueError, StoreError):
                continue
            records.append(_record_for_kobo(record, ens["id"], num, name[:-5] + ".pdf"))
        if todo:
            last = todo[-1]
            # Times are to the second. If the last one sent was saved just now, a record saved
            # again in that same second would be missed, so then step back a moment (those few
            # records come again next time, once).
            since[ens["id"]] = (last[0], last[1])
            if not has_more and _recent(last[0]):
                since[ens["id"]] = (_back(last[0], CURSOR_OVERLAP), "")
        if has_more:
            break
    new_cursor = json.dumps({"v": 1, "e": {k: list(v) for k, v in since.items()}}, separators=(",", ":"))
    return {"records": records, "cursor": new_cursor, "has_more": has_more, "reset": reset,
            "now": int(time.time())}


def _same_contents(view, num, filename, hash_):
    """A Kobo may send annotations for a file that has since been renamed (a piece renamed, a file renumbered)
    before it has synced. A renamed file keeps its contents, so: when `filename` isn't in the part folder but
    exactly one file there has the same contents (Dropbox content hash), the annotations go to that file.
    A different piece later given the old name has different contents, so it's never mixed up."""
    try:
        files = (view.library()["folders"].get(num) or {}).get("files") or []
    except StoreError:
        return filename
    if not hash_ or any(e.name.lower() == filename.lower() for e in files):
        return filename
    same = [e for e in files if getattr(e, "hash", None) == hash_]
    return same[0].name if len(same) == 1 else filename


def annotations_push(player, items):
    """Apply a Kobo's unsent changes: [{ensemble, num, file, add, remove, size, hash, ack}].
    Only for parts this player may have (or the folders those parts include). Safe to repeat.
    Returns one result per item: {ensemble, num, file, ok, record | message}."""
    from .annotations import AnnotationsError
    player = player_name(player)
    if not isinstance(items, list) or len(items) > PUSH_LIMIT:
        raise KoboError("Too many changes in one go.", 400, "too_many")
    views, results = {}, []
    for item in items:
        if not isinstance(item, dict):
            continue
        ens_id, num, filename = str(item.get("ensemble", "")), str(item.get("num", "")), str(item.get("file", ""))
        answer = {"ensemble": ens_id, "num": num, "file": filename}
        try:
            if ens_id not in views:
                ens = site.get_ensemble(ens_id)
                if not ens or not ens.get("connected"):
                    raise AnnotationsError("That ensemble isn't on the band website any more.")
                view = EnsembleView(ens)
                if _changing(view):          # the device keeps its changes and sends them next time
                    raise StoreError("The band website is changing this ensemble's music just now.")
                rules = {p["folder"]: p.get("include") or [] for p in view.settings()["parts"]}
                allowed = set()
                for p in _allowed_parts(view, player):
                    allowed.add(p["folder"])
                    allowed |= set(rules.get(p["folder"], []))
                views[ens_id] = (view, _annotations_for(view), allowed, keepsafe.held(view))
            view, annotations, allowed, gone = views[ens_id]
            if num not in allowed and renames.folder_alias(ens_id, num) in allowed:
                num = renames.folder_alias(ens_id, num)       # a part folder renumbered lately
            if num not in allowed:
                raise AnnotationsError("That part isn't set up for you.")
            if num in gone:                   # its music may come back: the device keeps the change and tries again
                raise StoreError(f"Part folder {num} is empty just now.")
            filename = _same_contents(view, num, filename, item.get("hash") or item.get("music_hash"))
            record = annotations.save(player, num, filename, item.get("add") or {}, item.get("remove") or [],
                                item.get("size"), item.get("hash"))
            if item.get("ack") and item.get("size") is not None and item.get("hash"):
                record = annotations.set_fingerprint(player, num, filename, item["size"], item["hash"])
            # the answer keeps the name the Kobo sent, so it can match it to its own unsent changes
            results.append(dict(answer, ok=True, record=_record_for_kobo(record, ens_id, num, answer["file"])))
        except AnnotationsError as e:
            results.append(dict(answer, ok=False, message=str(e)))
        except StoreError as e:
            results.append(dict(answer, ok=False, message=str(e), retry=True))
    return results


# ---------------------------------------------------------------------------
# Annotating one piece on a phone (Band PDF Annotator's QR code), no login.
# The Kobo signs the link itself, offline: HMAC-SHA256 with the SHA-256 of its own key (which
# the website keeps as the key's hash), over the piece, the name and when it was made. So the
# key never appears in the link, a link works only for that piece and name, for PHONE_HOURS,
# and stops working when the Kobo is signed out. Query: k (Kobo id), e (ensemble id), n (part
# folder), f (file), p (player), t (made, seconds), s (signature, 32 hex).
# ---------------------------------------------------------------------------

PHONE_HOURS = 12
PHONE_FIELDS = ("k", "e", "n", "f", "p", "t")


def phone_message(fields):
    return "bmm-phone-1\n" + "\n".join(str(fields.get(k, "")) for k in PHONE_FIELDS)


def phone_signature(key_hash, fields):
    import hmac as pyhmac
    return pyhmac.new(bytes.fromhex(key_hash), phone_message(fields).encode("utf-8"),
                      hashlib.sha256).hexdigest()[:32]


def phone_check(args):
    """The piece a phone link opens: {view, player, num, file, kobo, made, expires}, or KoboError
    with a message for the person holding the phone."""
    fields = {k: str(args.get(k, "")) for k in PHONE_FIELDS}
    sig = str(args.get("s", ""))
    if not all(fields.values()) or len(sig) != 32:
        raise KoboError("This link isn't complete. Make a new QR code on the Kobo.", 400, "bad_link")
    rec = next((k for k in load() if k.get("id") == fields["k"]), None)
    if rec is None:
        raise KoboError("The Kobo that made this link has been signed out of the band website, so the link "
                        "no longer works.", 403, "signed_out")
    if not pysecrets.compare_digest(phone_signature(rec["key_hash"], fields), sig):
        raise KoboError("This link isn't valid. Make a new QR code on the Kobo.", 403, "bad_link")
    try:
        made = int(fields["t"])
    except ValueError:
        raise KoboError("This link isn't valid. Make a new QR code on the Kobo.", 403, "bad_link")
    now = int(time.time())
    if made > now + 600 or now - made > PHONE_HOURS * 3600:
        raise KoboError("This link has run out (they last %d hours). Make a new QR code on the Kobo: "
                        "Band PDF Annotator → Annotate on your phone." % PHONE_HOURS, 403, "expired")
    player = player_name(fields["p"])
    ens = site.get_ensemble(fields["e"])
    if not ens or not ens.get("connected"):
        raise KoboError("That ensemble isn't on the band website any more.", 404, "no_ensemble")
    view = EnsembleView(ens)
    rules = {p["folder"]: p.get("include") or [] for p in view.settings()["parts"]}
    allowed = set()
    for p in _allowed_parts(view, player):
        allowed.add(p["folder"])
        allowed |= set(rules.get(p["folder"], []))
    if fields["n"] not in allowed:
        raise KoboError("%s no longer has that part." % player, 403, "not_allowed")
    return {"view": view, "player": player, "num": fields["n"], "file": fields["f"], "kobo": rec,
            "made": made, "expires": made + PHONE_HOURS * 3600}


# ---------------------------------------------------------------------------
# Band Online Setlist Builder: what a Kobo needs to make a setlist, and saving one (the same
# setlist plans as the website's builder; every Kobo builds its parts at its next sync).
# ---------------------------------------------------------------------------

def _view_for(ens_id):
    ens = site.get_ensemble(ens_id)
    if not ens or not ens.get("connected"):
        raise KoboError("That ensemble isn't on the band website any more.", 404, "no_ensemble")
    return EnsembleView(ens)


def builder_for(ens_id="", player=""):
    """No ensemble: {ensembles: [{id, name}]}: with `player`, only the ensembles that player has
    parts in (as Band Offline Setlist Builder; John, 10 Nov), else every connected one (older
    plugins). With one: {ensemble, pieces [titles, A-Z], lengths {title: "m:ss"}, filters,
    setlists [{title, pieces, include_title, include_index, status, updated}]}."""
    if not ens_id:
        conns = [e for e in site.load_ensembles() if e.get("connected")]
        if player:
            who = player_name(player)

            def has_parts(ens):
                try:
                    return bool(_allowed_parts(EnsembleView(ens), who))
                except (StoreError, NotFound, ValueError):
                    return False          # unreadable just now: left out
            with ThreadPoolExecutor(max_workers=max(1, min(4, len(conns)))) as pool:
                keep = list(pool.map(has_parts, conns))
            conns = [e for e, k in zip(conns, keep) if k]
        return {"ensembles": [{"id": e["id"], "name": e.get("label") or e["id"]} for e in conns]}
    view = _view_for(ens_id)
    videos = view.settings()["videos"]
    pieces, lengths = [], {}
    for k, t in view.pieces_sorted():
        pieces.append(t)
        v = videos.get(k)
        if v and v.get("length"):
            lengths[t] = workbook.fmt_length(v["length"])
    setlists = []
    for p in view.plans():
        try:
            plan = view.load_plan(p["title"], cache=True, parts=False)
        except (NotFound, ValueError):
            continue
        setlists.append({"title": plan.get("title", p["title"]), "pieces": plan.get("pieces") or [],
                         "include_title": bool(plan.get("include_title")),
                         "include_index": bool(plan.get("include_index")),
                         "logo": plan.get("logo") or None,
                         "status": plan.get("status") or "active", "updated": plan.get("updated", "")})
    return {"ensemble": {"id": view.id, "name": view.name}, "pieces": pieces, "lengths": lengths,
            "filters": view.filters(), "setlists": setlists, "logos": _logo_list()}


def free_title(view, title):
    """title if no setlist has it, else "title V2", "V3"... (an existing "… V2" goes on to V3)."""
    taken = {p["title"].lower() for p in view.plans()}
    if title.lower() not in taken:
        return title
    m = re.match(r"^(.*?)\s+V(\d+)$", title, re.I)
    base, n = (m.group(1), int(m.group(2)) + 1) if m else (title, 2)
    while f"{base} V{n}".lower() in taken:
        n += 1
    return f"{base} V{n}"


def save_setlist(player, d, rec=None):
    """Save a NEW setlist plan from a Kobo: {ensemble, title, pieces [titles | "@divider:..."],
    include_title, include_index}. Kobos never replace (or delete) a setlist on the website: a
    title already in use is refused (409 "exists", with "suggest": a free "… V2" title).
    A trusted builder (trusted(rec), set on the Kobos page) may also send replace: true (save
    over a setlist with that title) and status: "active" | "archived"."""
    from . import setlist as Setlist
    is_trusted = trusted(rec)
    if (d.get("replace") or d.get("status")) and not is_trusted:
        raise KoboError("This Kobo isn't allowed to replace setlists or change whether they're archived.",
                        403, "not_allowed")
    replace = is_trusted and d.get("replace") is True
    status = d.get("status") if is_trusted and d.get("status") in ("active", "archived") else None
    player = player_name(player)
    view = _view_for(str(d.get("ensemble") or ""))
    title = " ".join(str(d.get("title") or "").split())
    if not title:
        raise KoboError("Give the setlist a title.", 400, "no_title")
    if len(title) > 120:
        raise KoboError("That title is too long.", 400, "bad_title")
    pieces = []
    for p in d.get("pieces") or []:
        if not isinstance(p, str) or not p.strip():
            continue
        p = Setlist.make_divider(Setlist.divider_name(p)) if Setlist.is_divider(p) else " ".join(p.split())
        if p:
            pieces.append(p)
    if not any(not Setlist.is_divider(p) for p in pieces):
        raise KoboError("Add at least one piece.", 400, "empty")
    from .ensemble import safe_name
    same = [p for p in view.plans() if safe_name(p["title"]).lower() == safe_name(title).lower()]
    if same and replace:
        title = same[0]["title"]      # the same file: keep its title as the website has it
    elif same:
        suggest = free_title(view, title)
        raise KoboError(f"There's already a setlist called “{title}” on the band website, and it can't be "
                        f"replaced from a Kobo. Save this one under a new name, such as “{suggest}”.",
                        409, "exists", {"suggest": suggest})
    # A title-page logo (Band Online Setlist Builder 1.1.0): only with a title page, only one the site has.
    logo = None
    if d.get("include_title") and isinstance(d.get("logo"), str) and d.get("logo").strip():
        lg = logos.get(d["logo"].strip())
        logo = lg["name"] if lg else None
    made_by = {"role": "kobo", "player": player}
    if is_trusted:
        made_by["kobo"] = rec.get("id")
    view.save_plan(title, pieces, bool(d.get("include_title")), bool(d.get("include_index")),
                   made_by=made_by, logo=logo)
    if status:
        view.set_status(title, status)
    saved = view.load_plan(title, parts=False)
    from .ensemble import safe_name as _safe
    # What the Kobo needs to put this one setlist on itself straight away (Band Sync Tool
    # buildSetlist): a sync answer holding only this ensemble and this setlist, for this player.
    ens_answer = _ensemble_for(view, player, only=_safe(saved.get("title", title)))
    return {"title": saved.get("title", title), "plan_status": saved.get("status") or "active",
            "has_parts": bool(ens_answer.get("parts")),
            "sync": {"v": 1, "player": player, "time": _now(), "ensembles": [ens_answer]}}


def archive_setlist(d, rec):
    """A trusted builder archives a setlist by title ({ensemble, title}): off the Kobos at their next
    sync, kept on the website. {found: False} when there's no setlist with that title."""
    if not trusted(rec):
        raise KoboError("This Kobo isn't allowed to archive setlists.", 403, "not_allowed")
    from .ensemble import safe_name
    view = _view_for(str(d.get("ensemble") or ""))
    title = " ".join(str(d.get("title") or "").split())
    same = [p for p in view.plans() if title and safe_name(p["title"]).lower() == safe_name(title).lower()]
    if not same:
        return {"found": False}
    view.set_status(same[0]["title"], "archived")
    return {"found": True, "title": same[0]["title"]}


def filters_for(ens_id):
    """An ensemble's filters (bmm/setlist.py) for a Kobo setlist builder:
    [{name, items: [{piece} | {divider}], unknown}]."""
    ens = site.get_ensemble(ens_id)
    if not ens or not ens.get("connected"):
        raise KoboError("That ensemble isn't on the band website any more.", 404, "no_ensemble")
    return EnsembleView(ens).filters()
