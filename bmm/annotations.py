"""Players' annotations on an ensemble's music, kept in the ensemble's own folder:

  /Annotations/<player>/<Folder>/<file name without .pdf>.json          the annotations
  /Annotations/<player>/<Folder>/<file name without .pdf>.cleared.json  the last "clear all" (to restore)

<player> is the name as spelled on the site names list; <Folder> is the part's folder.
A record is the same format JBs PDF Annotator uses (so annotations from the older system can be copied in):

  {format: 2, player, ensemble, num: <Folder>, file, size, hash, updated,
   pages: {"1": [ops]}, removed: {op id: time}}

ops: {t: "path", id, w, pts: [[x, y]...]} · {t: "line", id, w, a, b, arrow} ·
     {t: "text", id, x, y, size, text}; coordinates are PDF points on the page as shown.
Saves add ops and remove ops by id (a removed id is remembered, so a device that still has it
drops it rather than sending it back). size/hash = the music the annotations were made on.
"""

import json
import threading
import time

from .ensemble import safe_name
from .storage import NotFound

ANNOTATIONS = "/Annotations"
OP_TYPES = {"path", "line", "text"}


class AnnotationsError(Exception):
    def __init__(self, message, status=400):
        super().__init__(message)
        self.status = status


def now_iso():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _num(v, lo=-10000.0, hi=10000.0):
    v = float(v)
    if v != v or v < lo or v > hi:
        raise ValueError("bad number")
    return round(v, 2)


def clean_op(op):
    """A tidy copy of one op from a browser or Kobo, or None if it isn't valid."""
    if not isinstance(op, dict) or op.get("t") not in OP_TYPES:
        return None
    try:
        oid = str(op.get("id") or "")[:64]
        if not oid:
            return None
        out = {"t": op["t"], "id": oid}
        if op["t"] == "path":
            pts = [[_num(p[0]), _num(p[1])] for p in op.get("pts", [])][:5000]
            if not pts:
                return None
            out.update(w=_num(op.get("w", 3), 0.1, 200), pts=pts)
        elif op["t"] == "line":
            out.update(w=_num(op.get("w", 3), 0.1, 200), a=[_num(op["a"][0]), _num(op["a"][1])],
                       b=[_num(op["b"][0]), _num(op["b"][1])], arrow=bool(op.get("arrow")))
        else:
            text = str(op.get("text", ""))[:2000]
            if not text.strip():
                return None
            out.update(x=_num(op["x"]), y=_num(op["y"]), size=_num(op.get("size", 18), 4, 300), text=text)
        return out
    except (KeyError, TypeError, ValueError, IndexError):
        return None


def op_count(record):
    return sum(len(ops) for ops in (record or {}).get("pages", {}).values())


def apply_change(record, add_pages, remove_ids, size=None, digest=None):
    """One save, applied to a record in place. Returns how many ops were added."""
    pages = record.setdefault("pages", {})
    removed = record.setdefault("removed", {})
    had_annotations = op_count(record) > 0
    stamp = now_iso()
    for oid in remove_ids or []:
        oid = str(oid)[:64]
        if not oid:
            continue
        removed[oid] = stamp
        for key in list(pages):
            pages[key] = [o for o in pages[key] if o.get("id") != oid]
            if not pages[key]:
                del pages[key]
    existing = {o.get("id") for ops in pages.values() for o in ops}
    added = 0
    for key, ops in (add_pages or {}).items():
        if not str(key).isdigit() or not isinstance(ops, list):
            continue
        key = str(int(key))
        for op in ops:
            op = clean_op(op)
            if not op or op["id"] in existing or op["id"] in removed:
                continue
            pages.setdefault(key, []).append(op)
            existing.add(op["id"])
            added += 1
    # The music the annotations were made on: set when annotating starts, or when a player says
    # they've checked their annotations against changed music; never silently overwritten.
    if size is not None and digest and (not record.get("hash") or not had_annotations):
        record["size"], record["hash"] = int(size), str(digest)[:80]
    record["updated"] = stamp
    return added


# One save at a time per file (the website runs several threads in one process).
_locks = [threading.Lock() for _ in range(64)]


def _lock_for(path):
    return _locks[hash(path.lower()) % len(_locks)]


class Annotations:
    """Annotations for one ensemble. `view` is an EnsembleView (it knows the store, parts and music)."""

    def __init__(self, view, names):
        self.view = view
        self.store = view.store
        self.names = {n.lower(): n for n in names}

    # -- checking what was asked for -----------------------------------------
    def player(self, name):
        n = self.names.get(str(name or "").strip().lower())
        if not n:
            raise AnnotationsError("Choose a name from the list.")
        return n

    def parts(self):
        """Parts on the Parts sheet that have a music folder: [{num, name}]."""
        lib = self.view.library()["folders"]
        return [{"num": p["folder"], "name": p["name"]} for p in self.view.settings()["parts"]
                if p["folder"] in lib]

    def folder(self, num):
        lib = self.view.library()["folders"]
        if num not in lib or num not in {p["folder"] for p in self.view.settings()["parts"]}:
            raise AnnotationsError("Unknown part.")
        return lib[num]

    def files(self, num):
        """The part's music files, sorted by name."""
        return list(self.folder(num)["files"])

    def entry(self, num, filename):
        for e in self.folder(num)["files"]:
            if e.name == filename:
                return e
        raise AnnotationsError("That piece isn't in this part's music.", 404)

    def _path(self, player, num, filename, suffix=".json"):
        return f"{ANNOTATIONS}/{safe_name(player)}/{num}/{filename[:-4]}{suffix}"

    def _empty(self, player, num, filename):
        return {"format": 2, "player": player, "ensemble": self.view.id, "num": num, "file": filename,
                "size": None, "hash": None, "updated": None, "pages": {}, "removed": {}}

    def _read(self, path):
        try:
            return json.loads(self.store.read(path))
        except NotFound:
            return None

    def _write(self, path, record):
        self.store.write(path, json.dumps(record, ensure_ascii=False, separators=(",", ":")))

    def target(self, player, num, filename):
        player = self.player(player)
        self.entry(num, filename)
        return player

    # -- reading -------------------------------------------------------------
    def get(self, player, num, filename):
        player = self.target(player, num, filename)
        record = self._read(self._path(player, num, filename)) or self._empty(player, num, filename)
        can_restore = self._read(self._path(player, num, filename, ".cleared.json")) is not None
        return record, can_restore

    def annotated_files(self, player, num):
        """File names in this part that the player has annotations on."""
        player = self.player(player)
        self.folder(num)
        base = f"{ANNOTATIONS}/{safe_name(player)}/{num}/"
        out = []
        for e in self.store.list_files(base):
            if not e.name.endswith(".json") or e.name.endswith(".cleared.json") or "/" in e.path[len(base):]:
                continue
            try:
                record = json.loads(self.store.read(e.path, cache=True))
            except (NotFound, ValueError):
                continue
            if op_count(record):
                out.append(e.name[:-5] + ".pdf")
        return sorted(out)

    def music(self, num, filename):
        e = self.entry(num, filename)
        return {"size": e.size, "hash": e.hash}

    # -- changing ------------------------------------------------------------
    def _update(self, path, change, fresh):
        with _lock_for(path):
            record = self._read(path) or fresh()
            result = change(record)
            self._write(path, record)
            return record, result

    def save(self, player, num, filename, add_pages, remove_ids, size=None, digest=None):
        player = self.target(player, num, filename)
        return self._update(self._path(player, num, filename),
                            lambda r: apply_change(r, add_pages, remove_ids, size, digest),
                            lambda: self._empty(player, num, filename))[0]

    def set_fingerprint(self, player, num, filename, size, digest):
        player = self.target(player, num, filename)

        def change(record):
            record["size"], record["hash"] = int(size), str(digest)[:80]
            record["updated"] = now_iso()
        return self._update(self._path(player, num, filename), change,
                            lambda: self._empty(player, num, filename))[0]

    def clear(self, player, num, filename):
        """Remove all the player's annotations on a piece, keeping one copy to restore."""
        player = self.target(player, num, filename)
        path = self._path(player, num, filename)
        data = self._read(path)
        if not data or not op_count(data):
            return data or self._empty(player, num, filename)
        self._write(self._path(player, num, filename, ".cleared.json"), data)
        ids = [o.get("id") for ops in data.get("pages", {}).values() for o in ops]
        return self._update(path, lambda r: apply_change(r, None, ids),
                            lambda: self._empty(player, num, filename))[0]

    def restore(self, player, num, filename):
        """Bring back the last cleared annotations (keeping anything drawn since)."""
        player = self.target(player, num, filename)
        backup_path = self._path(player, num, filename, ".cleared.json")
        backup = self._read(backup_path)
        if backup is None:
            raise AnnotationsError("Nothing to restore.", 404)

        def change(record):
            for ops in backup.get("pages", {}).values():
                for op in ops:
                    record.setdefault("removed", {}).pop(op.get("id"), None)
            apply_change(record, backup.get("pages", {}), None)
        record = self._update(self._path(player, num, filename), change,
                              lambda: self._empty(player, num, filename))[0]
        self.store.delete(backup_path)
        return record
