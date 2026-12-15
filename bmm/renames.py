"""The rename log (15 Nov 2026): player names and part folder numbers that were changed on the website,
so Kobos can follow them.

  /Renames.json in the admin's settings folder:
  {"v": 1, "renames": [{id, kind: "player" | "folder", ensemble (folders only), from, to, at (epoch), by}]}

Entries are kept for good (they're tiny), so a Kobo that has been away a long time still applies them in
order at its next sync. Each Kobo says which it has applied (its record's `renames_done`, the highest id), and
the sync answer and hello carry only the newer ones. Kobos apply them before doing anything else in a sync.

The website also still accepts the old name or folder from a Kobo (older plugins, or a Kobo that hasn't
synced yet) while a rename is "active": for 30 days, or until every Kobo seen in those 30 days has applied
it, whichever comes first. After that the old name means nothing again (it may be given to someone else).

Piece files that are renamed aren't logged: a renamed file keeps its contents, so Kobos and the website
recognise it by its Dropbox content hash.
"""

import json
import threading
import time

from . import site
from .storage import NotFound

FILE = "/Renames.json"
ACTIVE_DAYS = 30
_lock = threading.Lock()
_memo = {"at": 0, "data": None}


def load(fresh=False):
    """Every rename, oldest first."""
    if not fresh and _memo["data"] is not None and time.time() - _memo["at"] < 30:
        return _memo["data"]
    store = site.settings_store()
    out = []
    if store is not None:
        try:
            data = json.loads(store.read(FILE))
            out = [r for r in data.get("renames", []) if isinstance(r, dict) and isinstance(r.get("id"), int)]
        except (NotFound, ValueError):
            out = []
    _memo.update(at=time.time(), data=out)
    return out


def last_id():
    rs = load()
    return max((r["id"] for r in rs), default=0)


def add(kind, frm, to, ensemble=None, by=""):
    """Log one rename. Returns the entry."""
    with _lock:
        rs = list(load(fresh=True))
        entry = {"id": max((r["id"] for r in rs), default=0) + 1, "kind": kind, "from": frm, "to": to,
                 "at": int(time.time()), "by": by}
        if ensemble:
            entry["ensemble"] = ensemble
        rs.append(entry)
        site.settings_store().write(FILE, json.dumps({"v": 1, "renames": rs}, ensure_ascii=False, indent=1))
        _memo.update(at=time.time(), data=rs)
    return entry


def since(done):
    """The renames after id `done`, for a Kobo's sync answer / hello."""
    try:
        done = int(done or 0)
    except (TypeError, ValueError):
        done = 0
    return [{k: r[k] for k in ("id", "kind", "ensemble", "from", "to") if k in r} for r in load() if r["id"] > done]


def _seen_epoch(rec):
    try:
        return time.mktime(time.strptime(rec.get("last_seen", ""), "%Y-%m-%d %H:%M"))
    except ValueError:
        return 0


def waiting(entry, kobos=None):
    """The Kobos that still have to apply a rename: seen in the last 30 days and not applied it."""
    from . import kobo as K
    kobos = K.load() if kobos is None else kobos
    cutoff = time.time() - ACTIVE_DAYS * 86400
    return [k for k in kobos if _seen_epoch(k) >= cutoff and int(k.get("renames_done") or 0) < entry["id"]]


def active(kobos=None):
    """Renames whose old name the website still accepts."""
    from . import kobo as K
    out = []
    recent = [r for r in load() if time.time() - r.get("at", 0) < ACTIVE_DAYS * 86400]
    if recent and kobos is None:
        kobos = K.load()
    for r in recent:
        if False:
            continue
        if waiting(r, kobos):
            out.append(r)
    return out


def player_alias(name):
    """The new name for an old player name that's still accepted, else None. Follows chains (A → B → C)."""
    low = str(name or "").strip().lower()
    acts = [r for r in active() if r["kind"] == "player"]
    seen = set()
    hit = None
    while low and low not in seen:
        seen.add(low)
        r = next((r for r in reversed(acts) if r["from"].lower() == low), None)
        if not r:
            break
        hit = r["to"]
        low = hit.lower()
    return hit


def folder_alias(ensemble, folder):
    """The new number for an ensemble's old part folder that's still accepted, else None."""
    f = str(folder or "")
    acts = [r for r in active() if r["kind"] == "folder" and r.get("ensemble") == ensemble]
    seen, hit = set(), None
    while f and f not in seen:
        seen.add(f)
        r = next((r for r in reversed(acts) if r["from"] == f), None)
        if not r:
            break
        hit = f = r["to"]
    return hit


def taken_names():
    """Old player names still in use as aliases (not to be given to anyone else yet), lower case."""
    return {r["from"].lower() for r in active() if r["kind"] == "player"}
