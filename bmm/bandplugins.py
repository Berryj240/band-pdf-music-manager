"""The band's own choice of plugins (13 Nov 2026, John): for each plugin in the repo, who gets it.

    everyone   every Kobo gets it, and players can't remove it (sent to Kobos as `essential`)
    choose     players choose (Band Updater's "Add or remove band plugins", Set up a Kobo unticked)
    none       not offered, and removed from Kobos that have it (sent on the remove list)

Kept in the admin's settings folder as /Plugins.json:
    {"v": 1, "plugins": {"<folder>": "everyone" | "choose" | "none"}, "updated": "...", "by": "..."}
Only choices that differ from a plugin's own default are stored, so a site with no file (or a plugin
the file doesn't mention, e.g. one added to the repo later) follows the plugin's _meta.lua:
band_essential = true → everyone, otherwise players choose.

What stays as it was: which versions exist (the repo: kobo-plugins/ and kobo-plugins-beta/), beta-only
plugins only reaching Kobos with Beta test versions on, and each player's own beta switch.

Rules applied on top of the choices (`effective`):
- Band Sync Tool and Band Updater are always "everyone" (without them nothing else updates).
- A plugin needing one that's "none" is "none" too (the games follow Band Chat & Games).
- A plugin that's "everyone" makes what it needs "everyone" too (else Kobos would wait for it forever).
"""

import json
import threading
import time

from . import plugins as Plugins
from . import site
from .storage import NotFound

FILE = "/Plugins.json"
CHOICES = ("everyone", "choose", "none")
LOCKED = {"bandsync.koplugin", "bandupdater.koplugin"}
NAMES = {"everyone": "Every Kobo gets it", "choose": "Players choose", "none": "Not offered"}

_lock = threading.Lock()
_memo = {"at": 0.0, "data": None}
MEMO_SECONDS = 30


def _store():
    return site.settings_store()


def load(fresh=False):
    """The stored choices: {folder: choice} ({} with no settings folder or no file)."""
    now = time.time()
    if not fresh and _memo["data"] is not None and now - _memo["at"] < MEMO_SECONDS:
        return dict(_memo["data"])
    data = {}
    st = _store()
    if st is not None:
        try:
            raw = json.loads(st.read(FILE, cache=not fresh))
            for folder, choice in (raw.get("plugins") or {}).items():
                if isinstance(folder, str) and choice in CHOICES:
                    data[folder] = choice
        except NotFound:
            pass
        except (ValueError, AttributeError):
            data = {}
    _memo.update(at=now, data=data)
    return dict(data)


def default_for(entry):
    return "everyone" if entry.get("essential") else "choose"


def save(choices, by=""):
    """Store the admin's choices (a {folder: choice} for every plugin shown). Defaults aren't stored."""
    catalogue = {p["folder"]: p for p in catalogue_entries()}
    keep = {}
    for folder, choice in choices.items():
        entry = catalogue.get(folder)
        if entry is None or choice not in CHOICES or folder in LOCKED:
            continue
        if choice != default_for(entry):
            keep[folder] = choice
    # choices for plugins no longer in the repo are kept (they may come back)
    for folder, choice in load(fresh=True).items():
        if folder not in catalogue:
            keep[folder] = choice
    body = {"v": 1, "plugins": dict(sorted(keep.items())), "updated": time.strftime("%Y-%m-%d %H:%M"), "by": by}
    with _lock:
        _store().write(FILE, json.dumps(body, indent=1))
        _memo.update(at=time.time(), data=dict(keep))
    return keep


def catalogue_entries():
    """Every plugin in the repo once (the newer of beta and release), as the beta manifest lists them."""
    return Plugins.manifest("beta")["plugins"]


def effective(entries, choices=None):
    """{folder: (choice, reason)} for these manifest entries, with the rules applied. reason: "" (as
    chosen or the default), "locked", "needs <folder>" (follows a plugin that's not offered) or
    "needed by <folder>" (made everyone because an everyone plugin needs it)."""
    choices = load() if choices is None else choices
    by_folder = {e["folder"]: e for e in entries}
    out = {}
    for folder, e in by_folder.items():
        if folder in LOCKED:
            out[folder] = ["everyone", "locked"]
        else:
            out[folder] = [choices.get(folder, default_for(e)), ""]
    changed = True
    while changed:
        changed = False
        for folder, e in by_folder.items():
            for req in e.get("requires") or []:
                need = req.get("folder")
                if need not in out:
                    continue
                if out[need][0] == "none" and out[folder][0] != "none" and folder not in LOCKED:
                    out[folder] = ["none", "needs " + need]
                    changed = True
                elif out[folder][0] == "everyone" and out[need][0] == "choose":
                    out[need] = ["everyone", "needed by " + folder]
                    changed = True
    return {f: (c, r) for f, (c, r) in out.items()}


def apply_to_manifest(manifest, choices=None):
    """A Kobo manifest with the band's choices: everyone → essential, choose → not essential,
    none → left out and put on the remove list."""
    eff = effective(catalogue_entries(), choices)
    plugins, remove = [], list(manifest.get("remove") or [])
    for p in manifest.get("plugins") or []:
        choice = eff.get(p["folder"], (default_for(p), ""))[0]
        if choice == "none":
            if p["folder"] not in remove:
                remove.append(p["folder"])
            continue
        plugins.append(dict(p, essential=(choice == "everyone")))
    # not offered but not in this manifest (e.g. a beta-only plugin on a stable Kobo): still removed
    for folder, (choice, _r) in eff.items():
        if choice == "none" and folder not in remove:
            remove.append(folder)
    return dict(manifest, plugins=plugins, remove=remove)


def kobo_manifest(channel="stable"):
    return apply_to_manifest(Plugins.kobo_manifest(channel))


def kobo_file_path(folder, rel, channel="stable"):
    """A file of a plugin this band offers (refused for plugins that aren't offered)."""
    for p in kobo_manifest(channel)["plugins"]:
        if p["folder"] == folder:
            return Plugins.kobo_file_path(folder, rel, channel)
    return None


def page_rows():
    """The Plugins page: one row per plugin in the repo."""
    stable = {p["folder"]: p for p in Plugins.manifest("stable")["plugins"]}
    entries = catalogue_entries()
    stored = load(fresh=True)
    eff = effective(entries, stored)
    rows = []
    for e in entries:
        folder = e["folder"]
        rel = stable.get(folder)
        beta_v = e["version"] if e["channel"] == "beta" else None
        choice, reason = eff[folder]
        rows.append({
            "folder": folder,
            "name": e.get("fullname") or e["name"],
            "description": e.get("description") or "",
            "released": rel["version"] if rel else None,
            "beta": beta_v,
            "beta_only": bool(e.get("beta_only")) and not rel,
            "default": default_for(e),
            "chosen": stored.get(folder, default_for(e)),
            "effective": choice,
            "reason": reason,
            "locked": folder in LOCKED,
            "requires": [r["folder"] for r in e.get("requires") or []],
        })
    rows.sort(key=lambda r: (not r["locked"], r["name"].lower()))
    return rows
