"""Part folders that had music and are suddenly empty (29 Dec 2026, John).

A folder renamed, moved or emptied by hand in Dropbox looks the same as music deleted on purpose, and devices
delete what the website no longer lists. So the site remembers which part folders have held music, in the
admin's settings folder:

  /Music seen.json   {"v": 1, "ensembles": {<ensemble id>: ["01", "02", ...]}}

A part folder on that list with no music in it now is **held**: devices that keep the part (or one that includes
it) are told the ensemble can't be reached, so they leave everything as it is (kobo._ensemble_for), until the music is back or
the lead says it's meant to be empty (Things to fix). Music deleted on the website itself needs no such answer
(release). A folder taken off the Parts sheet is forgotten.
"""

import json
import threading

from . import site
from .storage import NotFound

FILE = "/Music seen.json"
_lock = threading.Lock()


def _load(fresh=False):
    store = site.settings_store()
    if store is None:
        return {}
    try:
        data = json.loads(store.read(FILE, cache=not fresh))
        ens = data.get("ensembles")
    except (NotFound, ValueError, AttributeError):
        return {}
    return {k: set(v) for k, v in ens.items() if isinstance(v, list)} if isinstance(ens, dict) else {}


def _change(ens_id, fn):
    with _lock:
        data = _load(fresh=True)
        before = data.get(ens_id, set())
        after = fn(set(before))
        if after == before:
            return
        data[ens_id] = after
        site.settings_store().write(FILE, json.dumps(
            {"v": 1, "ensembles": {k: sorted(v) for k, v in sorted(data.items()) if v}}, indent=1))


def _now(view):
    """(part folders on the Parts sheet, those with music in them)."""
    sheet = {p["folder"] for p in view.settings()["parts"]}
    lib = view.library()["folders"]
    return sheet, {f for f in sheet if (lib.get(f) or {}).get("files")}


def held(view):
    """The ensemble's part folders that had music and have none now. Remembers the ones that have some."""
    if site.settings_store() is None or view.settings()["missing"]:
        return set()
    sheet, full = _now(view)
    seen = _load().get(view.id, set())
    if (full - seen) or (seen - sheet):
        _change(view.id, lambda s: (s & sheet) | full)
    return (seen & sheet) - full


def seen(ens_id):
    return _load(fresh=True).get(ens_id, set())


def release(view, folders):
    """These folders were emptied on purpose: forget the ones with no music in them now."""
    from .ensemble import EnsembleView
    _sheet, full = _now(EnsembleView(view.ens))
    empty = set(folders) - full
    if empty:
        _change(view.id, lambda s: s - empty)


def forget(ens_id):
    """The ensemble was removed from the site."""
    _change(ens_id, lambda s: set())
