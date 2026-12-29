"""Renaming a player (15 Nov 2026): Site admin → Setup → Rename a player.

One button changes the name on the site names list, in every ensemble's Parts sheet (and as its lead, where
it's theirs) and moves their annotations to the new name. The rename log (renames.py) tells Kobos, which
follow it before anything else at their next sync; the website accepts the old name meanwhile (30 days at
most). Game scores keep the name they were made under. A name already on the list (or
an old name still being passed to Kobos) is refused: two people can't be merged this way.
"""

import json

from . import renames, site, workbook
from .ensemble import ANNOTATIONS, EnsembleView, safe_name, site_names
from .storage import NotFound, StoreError


class RenameError(Exception):
    pass


def check(old, new):
    old = " ".join(str(old or "").split())
    new = " ".join(str(new or "").split())
    names = {n.lower(): n for n in site_names()}
    if old.lower() not in names:
        raise RenameError(f"{old or 'That name'} isn't on the names list.")
    old = names[old.lower()]
    if not new:
        raise RenameError("Type the new name.")
    if new == old:
        raise RenameError("That's the name they have already.")
    if new.lower() in names and new.lower() != old.lower():
        raise RenameError(f"{names[new.lower()]} is already on the names list. Choose another name.")
    same = next((n for low, n in names.items() if low != old.lower() and safe_name(n).lower() == safe_name(new).lower()), None)
    if same:                                  # "John S" and "John S.": Dropbox would keep them in one folder
        raise RenameError(f"{new} is too like {same}: their annotations would be mixed up. Choose another name.")
    if new.lower() in renames.taken_names():
        raise RenameError(f"{new} was renamed lately and Kobos are still being told; choose another name for now.")
    return old, new


def _move_annotations(view, old, new):
    """/Annotations/<old>/… → /Annotations/<new>/…, each record's player too. Returns how many. The folders are the
    names made safe for Dropbox (safe_name: "John S." is in "John S"), which takes no notice of capitals."""
    others = {n.lower() for n in site_names()} - {old.lower(), new.lower()}
    n = 0
    prefix = f"{ANNOTATIONS}/"
    emptied = set()
    for e in view.store.list_files(ANNOTATIONS):
        rel = e.path[len(prefix):]
        bits = rel.split("/")
        if len(bits) != 3 or bits[0].lower() != safe_name(old).lower():
            continue
        try:
            record = json.loads(view.store.read(e.path))
        except (NotFound, ValueError):
            continue
        if isinstance(record, dict):
            if str(record.get("player") or "").lower() in others:
                continue            # another player's, in the same folder (their names differ only by a dot, say)
            record["player"] = new
        dst = f"{ANNOTATIONS}/{safe_name(new)}/{bits[1]}/{bits[2]}"
        view.store.write(dst, json.dumps(record, ensure_ascii=False, separators=(",", ":")))
        if dst.lower() != e.path.lower():      # else it's the same file to Dropbox: deleting it would lose it
            view.store.delete(e.path)
            emptied.add(f"{ANNOTATIONS}/{bits[0]}")
        n += 1
    for folder in emptied:
        try:
            if not view.store.list_files(folder):
                view.store.delete(folder)
        except (NotFound, StoreError):
            pass
    return n


def rename(old, new, by=""):
    """Rename a player everywhere. Returns a summary dict. Safe to run again if Dropbox stopped half way
    (the names list changes last, so the button is still there)."""
    old, new = check(old, new)
    out = {"old": old, "new": new, "ensembles": 0, "annotations": 0}
    for ens in site.load_ensembles():
        if not ens.get("connected"):
            continue
        view = EnsembleView(ens)
        try:
            data = view.store.read(workbook.ENSEMBLE_FILE)
        except NotFound:
            data = None
        changed = workbook.rename_player_everywhere(data, old, new) if data else None
        if changed:
            view.store.write(workbook.ENSEMBLE_FILE, changed)
            out["ensembles"] += 1
        out["annotations"] += _move_annotations(view, old, new)
    store = site.settings_store()
    store.write(workbook.SITE_FILE, workbook.rename_site_name(store.read(workbook.SITE_FILE), old, new))
    if hasattr(store, "forget"):
        store.forget()
    renames.add("player", old, new, by=by)
    return out
