"""An ensemble's own Dropbox app folder:

  /Storage link.json              which ensemble and storage this is (written by the site)
  /Ensemble Settings.xlsx         name, downloads on/off, parts + who may have them, videos
  /Music/<Folder>/<piece>.pdf     source music, one folder per part (Folder as on the Parts sheet)
  /Plans/<setlist>.json           setlist plans (Kobos and the website build from these)
  /Annotations/<player>/<Folder>/<file>.json
                                  players' annotations, one record per source file, the same record
                                  format as JBs PDF Annotator's (so the older system's annotations can be copied in)

With more storage (site.add_storage), extra Dropbox accounts hold only /Music/... (same part
folders) and /Storage link.json; the website reads every storage's Music as one library.

A piece is known by its file name up to " - NN - " ("Slaidburn - 05 - Solo Cornet.pdf" is
"Slaidburn"), matched case- and space-insensitively across parts. A file not named that way
isn't a piece (listed under Things to fix).
"""

import hashlib
import json
import re
import threading
import time
from concurrent.futures import ThreadPoolExecutor

from . import setlist as Setlist
from . import site, workbook
from .storage import NotFound, StoreError

MUSIC = "/Music"
PLANS = "/Plans"

# Setlist files already read, kept while the file in Dropbox is unchanged (same modified time
# in the listing): {(ensemble id, path lower): (modified, text, when last checked)}. Every Kobo sync lists the
# setlists, so without this each sync read every setlist again, archived ones too, one after
# another (~0.25 s each from the host). Lost when the website restarts; then they're read
# again, PLAN_READERS at a time.
_plan_texts = {}
_plan_lock = threading.Lock()
PLAN_READERS = 8
ANNOTATIONS = "/Annotations"


def piece_title(filename):
    """The piece a music file belongs to. Files are named "<Piece> - NN - <Part>.pdf", so the
    piece is everything before " - NN - " (a piece's own name may contain " - ", as in
    "Glorious Victory - Kingston"). None for a file without " - NN - " (not a piece; listed
    under Things to fix)."""
    return Setlist.split_music_name(filename)[0]


def site_names():
    store = site.settings_store()
    if store is None:
        return []
    try:
        return workbook.read_site_names(store.read(workbook.SITE_FILE, cache=True))
    except NotFound:
        return []


class EnsembleView:
    """Everything the website shows about one ensemble, read on demand (cached ~60 s)."""

    def __init__(self, ens):
        self.ens = ens
        self.id = ens["id"]
        self.store = site.ensemble_store(ens)          # storage 1: workbook, setlists, annotations, music
        self.music = site.music_store(ens) if self.store is not None else None  # the music in every storage
        self._settings = None
        self._library = None

    @property
    def connected(self):
        return self.store is not None

    # -- workbook ----------------------------------------------------------
    def settings(self):
        if self._settings is None:
            try:
                data = self.store.read(workbook.ENSEMBLE_FILE, cache=True)
            except NotFound:
                self._settings = self._no_settings(
                    "Ensemble Settings.xlsx isn't in the ensemble's Dropbox folder. If it was moved or renamed, put it "
                    "back (Deleted files on dropbox.com has it if it was deleted).")
                return self._settings
            try:
                self._settings = workbook.read_ensemble(data)
                self._settings["missing"] = False
            except Exception as e:       # not a workbook: half uploaded, password-protected, another format
                self._settings = self._no_settings(
                    f"Ensemble Settings.xlsx can't be read ({type(e).__name__}). Save it again from Excel as an ordinary .xlsx "
                    "with no password, or go back to an earlier copy with Version history on dropbox.com.")
        return self._settings

    @staticmethod
    def _no_settings(problem):
        """No usable workbook: never "no parts" as far as devices are concerned (kobo._need_settings)."""
        return {"name": "", "allow_downloads": False, "lead": "", "parts": [], "players": [], "videos": {},
                "missing": True, "why": problem,
                "problems": [problem + " Until then devices keep the music they have and get nothing new."]}

    @property
    def name(self):
        try:
            name = self.settings().get("name") if self.connected else ""
        except StoreError:           # Dropbox not answering: the name the site knows
            name = ""
        return name or self.ens.get("label") or self.id

    def may_have(self, name, folder):
        """May this person (a name on the site list) have this part?"""
        for p in self.settings()["parts"]:
            if p["folder"] == folder:
                return p.get("all") or name.lower() in {n.lower() for n in p["players"]}
        return False

    def name_check(self):
        """Ensemble names vs the site names list: (matched, not_on_site_list)."""
        site_lower = {n.lower(): n for n in site_names()}
        ok, bad = [], []
        for n in self.settings()["players"]:
            (ok if n.lower() in site_lower else bad).append(n)
        return ok, bad

    # -- music ---------------------------------------------------------------
    def library(self):
        """{'folders': {folder_key: {'name': actual folder name, 'files': [every Entry, by name],
                                      'pieces': {piece_key: [its Entries, by name]}}},
            'pieces': {piece_key: title}, 'misnamed': [Entries not named "Piece - NN - Part.pdf"],
            'other': {folder_key: {'name', 'like_parts': n}}} from /Music.
        Only folders on the Parts sheet hold pieces. Any other folder (e.g. the quintet's videos)
        is left alone: in 'other', with how many of its PDFs are named like music (a folder
        whose files look like parts is reported as missing from the Parts sheet)."""
        if self._library is None:
            folders, pieces, misnamed, other = {}, {}, [], {}
            s = self.settings()
            on_sheet = None if s["missing"] else {p["folder"] for p in s["parts"]}
            for e in self.music.list_files(MUSIC):
                rel = e.path[len(MUSIC) + 1:] if e.path.lower().startswith(MUSIC.lower() + "/") else None
                if not rel or "/" not in rel:
                    continue
                folder, filename = rel.split("/", 1)
                if "/" in filename or not filename.lower().endswith(".pdf"):
                    continue
                key = workbook.norm_folder(folder)
                title = piece_title(filename)
                if on_sheet is not None and key not in on_sheet:
                    o = other.setdefault(key, {"name": folder, "like_parts": 0})
                    o["like_parts"] += bool(title)
                    continue
                if not title:
                    misnamed.append(e)
                    continue
                pk = workbook.piece_key(title)
                slot = folders.setdefault(key, {"name": folder, "files": [], "pieces": {}})
                slot["files"].append(e)
                slot["pieces"].setdefault(pk, []).append(e)
                pieces.setdefault(pk, title)
            for slot in folders.values():
                slot["files"].sort(key=lambda e: e.name.lower())
                for lst in slot["pieces"].values():
                    lst.sort(key=lambda e: e.name.lower())
            self._library = {"folders": folders, "pieces": pieces, "misnamed": misnamed, "other": other}
        return self._library

    def pieces_sorted(self):
        lib = self.library()
        return sorted(lib["pieces"].items(), key=lambda kv: kv[1].lower())

    def sources(self, part):
        """Folders a part's setlists are built from, in order: its included folders ("Also
        include in builds") first, then its own."""
        return list(part.get("include") or []) + [part["folder"]]

    def piece_entries(self, part, key):
        """[(folder, Entry)] a part's setlists use for a piece: every file each source folder
        holds for it (included folders first, then the part's own; by name within a folder),
        the same file (same content) only once. [] = the part hasn't got it."""
        lib = self.library()["folders"]
        out, seen = [], set()
        for f in self.sources(part):
            for e in (lib.get(f) or {}).get("pieces", {}).get(key, []):
                same = e.hash or e.path.lower()
                if same in seen:
                    continue
                seen.add(same)
                out.append((f, e))
        return out

    def part_coverage(self):
        """Per part on the Parts sheet: how many of the library's pieces it has (with included folders)."""
        lib = self.library()
        listed = {p["folder"] for p in self.settings()["parts"]}
        total = len({k for f, v in lib["folders"].items() if f in listed for k in v["pieces"]})
        out = []
        for p in self.settings()["parts"]:
            keys = set()
            for f in self.sources(p):
                keys |= set((lib["folders"].get(f) or {}).get("pieces", {}))
            have = len(keys)
            out.append({**p, "have": have, "total": total,
                        "folder_missing": p["folder"] not in lib["folders"]})
        return out

    def duplicates(self):
        """Pieces found in more than one storage: [(path, [storage numbers])]."""
        self.library()
        return sorted((p, ns) for p, ns in self.music.duplicates.items())

    def storage_list(self):
        """Each storage: number, account, (used, allowed) bytes or None, and pieces held."""
        counts = {}
        for f in self.library()["folders"].values():
            for e in f["files"]:
                counts[e.storage] = counts.get(e.storage, 0) + 1
        extra = {x["n"]: x for x in self.ens.get("extra") or []}
        out = []
        for n, store in self.music.stores:
            try:
                used, allowed = space_of(store)
            except Exception:
                used = allowed = None
            out.append({"n": n, "account": self.ens.get("account", "") if n == 1 else extra[n].get("account", ""),
                        "used": used, "allowed": allowed, "files": counts.get(n, 0)})
        return out

    def stray_folders(self):
        """Folders in /Music that aren't on the Parts sheet but hold PDFs named like music
        ("Piece - NN - Part.pdf"). Other folders, such as a videos folder, are ignored."""
        return sorted(v["name"] for v in self.library()["other"].values() if v["like_parts"])

    # -- filters ("packs") ---------------------------------------------------
    def filters(self):
        """The ensemble's filters (/Filters/*.txt, see bmm/setlist.py), by name:
        [{name, items: [{piece: title} | {divider: name}], unknown: [lines not in the music]}].
        A piece's title is the library's own spelling. Unreadable or no folder = []."""
        try:
            entries = self.store.list_files(Setlist.FILTERS)
        except (NotFound, Exception):
            return []
        titles = self.library()["pieces"]
        out = []
        for e in sorted(entries, key=lambda e: e.name.lower()):
            if not e.name.lower().endswith(".txt") or e.path.count("/") != Setlist.FILTERS.count("/") + 1:
                continue
            try:
                raw = self.store.read(e.path, cache=True)
            except Exception:
                continue
            text = raw.decode("utf-8-sig", "replace") if isinstance(raw, bytes) else str(raw)
            items, unknown = [], []
            for kind, value, line in Setlist.parse_filter(text):
                if kind == "divider":
                    items.append({"divider": value})
                elif workbook.piece_key(value) in titles:
                    items.append({"piece": titles[workbook.piece_key(value)]})
                else:
                    unknown.append(line)
            out.append({"name": e.name[:-4], "path": e.path, "items": items, "unknown": unknown})
        return out

    def filters_changed(self):
        """When the filters last changed, for Kobos: "<latest change, UTC> · <how many> · <fingerprint>".
        One folder listing (no files read), so a sync answer can carry it and a Kobo asks for the
        filters only when it differs from the one it has. The fingerprint covers each file's name,
        size and content (so a deleted or renamed filter counts too) and the library's piece titles
        (a filter line matches a piece, or not, by them)."""
        try:
            entries = [e for e in self.store.list_files(Setlist.FILTERS)
                       if e.name.lower().endswith(".txt") and e.path.count("/") == Setlist.FILTERS.count("/") + 1]
        except NotFound:
            entries = []
        rows = sorted(f"{e.name.lower()}|{e.size}|{e.hash or e.modified}" for e in entries)
        titles = sorted(self.library()["pieces"].values())
        digest = hashlib.sha256(json.dumps([rows, titles]).encode("utf-8")).hexdigest()[:12]
        latest = max((str(e.modified or "") for e in entries), default="")
        return f"{latest[:19] or 'none'} · {len(entries)} · {digest}"

    def get_filter(self, name):
        """One filter by name (capitals ignored), or None."""
        return next((f for f in self.filters() if f["name"].lower() == str(name).strip().lower()), None)

    def save_filter(self, name, entries, keep_lines=(), old_name=None):
        """Write /Filters/<name>.txt from setlist-style entries (titles, "@divider:<name>"), plus
        any lines kept as they were (e.g. ones not in the music). With old_name (editing under a
        new name) the old file is removed: a rename. Returns the name saved."""
        name = safe_name(" ".join(str(name).split()))
        text = Setlist.filter_text(entries, keep_lines)
        self.store.write(f"{Setlist.FILTERS}/{name}.txt", text.encode("utf-8"))
        if old_name and old_name.strip().lower() != name.lower():
            old = self.get_filter(old_name)
            if old:
                self.store.delete(old["path"])
        return name

    def delete_filter(self, name):
        f = self.get_filter(name)
        if f is None:
            raise NotFound(name)
        self.store.delete(f["path"])

    # -- plans ---------------------------------------------------------------
    def plans(self, status=None):
        """Setlists, newest dated first. status = "active" / "archived" / None (all)."""
        out = []
        entries = [e for e in self.store.list_files(PLANS) if e.name.lower().endswith(".json")]
        texts = self._plan_texts(entries)
        for e in entries:
            try:
                data = json.loads(texts.get(e.path.lower()) or "")
                data = data if isinstance(data, dict) else {}
            except (ValueError, TypeError):
                data = {}
            st = data.get("status") or "active"
            if status and st != status:
                continue
            out.append({"file": e.name, "title": e.name[:-5], "modified": e.modified, "status": st,
                        "created": data.get("created", ""), "made_by": data.get("made_by")})
        # Names starting with a date (20261028 - …) first, newest first; then the rest A-Z.
        dated = [p for p in out if re.match(r"^\d{8}", p["title"])]
        other = [p for p in out if p not in dated]
        dated.sort(key=lambda p: p["title"].lower(), reverse=True)
        other.sort(key=lambda p: p["title"].lower())
        return dated + other

    def _plan_texts(self, entries):
        """{path lower: text} for these listed setlist files: from _plan_texts when unchanged,
        the rest read from Dropbox side by side."""
        out, todo = {}, []
        with _plan_lock:
            for e in entries:
                hit = _plan_texts.get((self.id, e.path.lower()))
                if hit and hit[0] == e.modified:
                    out[e.path.lower()] = hit[1]
                    _plan_texts[(self.id, e.path.lower())] = (hit[0], hit[1], time.time())
                else:
                    todo.append(e)

        def one(e):
            try:
                data = self.store.read(e.path, cache=True)
                return e, data.decode("utf-8") if isinstance(data, bytes) else data
            except NotFound:
                return e, None
        if todo:
            with ThreadPoolExecutor(max_workers=min(PLAN_READERS, len(todo))) as pool:
                for e, text in pool.map(one, todo):
                    if text is None:
                        continue
                    out[e.path.lower()] = text
                    with _plan_lock:
                        _plan_texts[(self.id, e.path.lower())] = (e.modified, text, time.time())
        return out

    def load_plan(self, title, cache=False, parts=True):
        """A setlist plan. Its parts' files are worked out now from the music as it is (plan_parts),
        never read from the file: a setlist follows the library (new files, Also include rules,
        renamed or fixed files) without being saved again. parts=False skips that (pieces only).
        cache=True may use the copy plans() just read (up to a minute old, as the store's cache)."""
        path = f"{PLANS}/{safe_name(title)}.json"
        text = None
        if cache:
            with _plan_lock:
                hit = _plan_texts.get((self.id, path.lower()))
            text = hit[1] if hit and time.time() - hit[2] < 60 else None   # checked against a listing lately
        plan = json.loads(text if text is not None else self.store.read(path, cache=cache))
        plan.pop("parts", None)          # older plans stored them: ignored
        if parts:
            plan["parts"] = self.plan_parts(plan.get("pieces") or [])
        return plan

    def plan_parts(self, piece_titles):
        """For every part on the Parts sheet, the files of each piece in the setlist's order: one
        entry per file (a piece's files one after another, piece_entries' rule), one "missing"
        entry for a piece the part hasn't got, and dividers as they are.
        -> {folder: {name, include?, files [{piece, file, path, size, hash, folder?} | {piece,
        missing} | {piece: "@divider:…", divider}]}}"""
        parts = {}
        for p in self.settings()["parts"]:
            files = []
            for t in piece_titles:
                if Setlist.is_divider(t):
                    files.append({"piece": t, "divider": Setlist.divider_name(t)})
                    continue
                found = self.piece_entries(p, workbook.piece_key(t))
                for src, e in found:
                    item = {"piece": t, "file": e.name, "path": e.path, "size": e.size, "hash": e.hash}
                    if src != p["folder"]:
                        item["folder"] = src   # from an included folder ("Also include in builds")
                    files.append(item)
                if not found:
                    files.append({"piece": t, "missing": True})
            parts[p["folder"]] = {"name": p["name"], "files": files}
            if p.get("include"):
                parts[p["folder"]]["include"] = list(p["include"])
        return parts

    def _write_plan(self, plan):
        stored = {k: v for k, v in plan.items() if k != "parts"}
        path = f"{PLANS}/{safe_name(plan['title'])}.json"
        with _plan_lock:
            _plan_texts.pop((self.id, path.lower()), None)
        self.store.write(path, json.dumps(stored, indent=1))

    def save_plan(self, title, piece_titles, include_title, include_index, youtube=None, playlist=None,
                  made_by=None, logo=None):
        """Write the plan: the setlist's pieces (and dividers) in order, and its options. Which file
        each part uses is worked out whenever it's read (load_plan), not stored.
        youtube (admin's tick box: a YouTube playlist, QR code on the title page) and playlist
        ({id, url}): None = keep what the setlist had (re-saves by renames, band members...).
        made_by ({role, lead, browser}: who made it, for "a band member may change their own setlist
        for an hour"): None = keep the stored one.
        logo: the name of a title-page logo (bmm/logos.py), "" = none, None = keep the stored one."""
        now = time.strftime("%Y-%m-%dT%H:%M:%S")
        try:
            old = self.load_plan(title, parts=False)
            created, status = old.get("created", now), old.get("status") or "active"
        except NotFound:
            old, created, status = {}, now, "active"
        plan = {"v": 2, "title": title, "ensemble": {"id": self.id, "name": self.name},
                "created": created, "updated": now, "include_title": bool(include_title),
                "include_index": bool(include_index), "status": status, "pieces": list(piece_titles)}
        yt = bool(old.get("youtube")) if youtube is None else bool(youtube)
        if yt:
            plan["youtube"] = True
        by = old.get("made_by") if made_by is None else made_by
        if isinstance(by, dict):
            plan["made_by"] = by
        pl = old.get("playlist") if playlist is None else playlist
        if isinstance(pl, dict) and pl.get("url"):
            plan["playlist"] = {"id": pl.get("id"), "url": pl["url"]}   # kept when ticked off: same link if ticked again
        lg = old.get("logo") if logo is None else logo
        if lg:
            plan["logo"] = str(lg)
        self._write_plan(plan)
        plan["parts"] = self.plan_parts(plan["pieces"])
        return plan

    def set_status(self, title, status):
        """Active (on Kobos) or archived (kept on the site only). Doesn't change "updated", so
        Kobos don't rebuild anything just for this."""
        plan = self.load_plan(title, parts=False)
        plan["status"] = "archived" if status == "archived" else "active"
        self._write_plan(plan)
        return plan

    def delete_plan(self, title):
        path = f"{PLANS}/{safe_name(title)}.json"
        with _plan_lock:
            _plan_texts.pop((self.id, path.lower()), None)
        self.store.delete(path)


def forget_plans(ens_id):
    """The ensemble's folder is a different one now: none of its setlists read before count."""
    with _plan_lock:
        for k in [k for k in _plan_texts if k[0] == ens_id]:
            _plan_texts.pop(k, None)


_space = {}


def space_of(store, seconds=300):
    """(used, allowed) for a storage's whole Dropbox account, remembered for a few minutes."""
    now = time.time()
    hit = _space.get(id(store))
    if hit and now - hit[0] < seconds:
        return hit[1]
    value = store.space()
    _space[id(store)] = (now, value)
    return value


def safe_name(title):
    s = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "_", str(title)).strip().strip(".")
    return s or "_"
