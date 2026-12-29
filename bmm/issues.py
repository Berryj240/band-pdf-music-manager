"""Things to fix on an ensemble's page (admin): each issue with the ways to fix it.

Every issue has a stable id, so "Ignore" can hide it (the ids are kept in the ensemble's
record, ens["ignored_issues"]). An id includes what the issue is about (for a group, a short
hash of its files), so if the same kind of issue later covers different files it shows again.
"Check for issues" on the page clears the list and reads everything again.

Fixes only do small, plain things: add a name or a part row to a workbook, rename a heading,
or delete duplicate copies of music files (Dropbox keeps deleted files for a while, so they can
be brought back from dropbox.com's Deleted files).
"""

import difflib
import re
import hashlib

from . import setlist as Setlist
from . import keepsafe, site, workbook
from .storage import NotFound


def _short(*bits):
    return hashlib.sha1("\n".join(str(b) for b in bits).encode()).hexdigest()[:10]


def find(view):
    """[{id, text, items (list of lines, may be empty), fixes [{action, label, help, danger, input}]}]"""
    s = view.settings()
    out = []

    for p in s["problems"]:
        out.append({"id": "problem:" + _short(p), "text": p, "items": [],
                    "fixes": [], "workbook": True})

    _ok, bad = view.name_check()
    site_names = _site_names()
    on_sheet = {n.lower() for n in s["players"]}
    for name in bad:
        fixes = []
        close = difflib.get_close_matches(name.lower(), [n.lower() for n in site_names], n=2, cutoff=0.75)
        for c in close:
            real = next(n for n in site_names if n.lower() == c)
            if real.lower() in on_sheet:
                fixes.append({"action": "rename:" + real, "label": f"Move {name}'s ticks into {real}'s column",
                              "help": f"Looks like a spelling of {real}, who already has a column on the Parts "
                                      f"sheet: {name}'s ticks are added there and {name}'s column is emptied."})
            else:
                fixes.append({"action": "rename:" + real, "label": f"Change it to {real} on the Parts sheet",
                              "help": f"Looks like a spelling of {real}, who is on the site names list."})
        fixes.append({"action": "add_name", "label": f"Add {name} to the site names list",
                      "help": "They become someone who can be chosen on Kobos, and get the parts marked for them."})
        out.append({"id": "name:" + name.lower(), "name": name,
                    "text": f"{name} is on the Parts sheet but not on the site names list, so gets nothing.",
                    "items": [], "fixes": fixes})

    if not s["missing"]:
        from . import library
        half = library.unfinished_rename(view)
        if half:
            out.append({"id": "renaming:" + _short(half["from"], half["to"]), "group": "renaming", "items": [],
                        "text": f"Renaming “{half['from']}” to “{half['to']}” stopped part way, so its files are under both names. Nothing "
                                "is lost. Until it's finished, devices keep the music they have and get nothing new for this ensemble.",
                        "fixes": [{"action": "rename_finish", "label": "Finish the rename",
                                   "help": "Carries on from where it stopped."},
                                  {"action": "rename_stop", "label": "Leave it as it is",
                                   "confirm": "Leave some files under each name? They'll be two separate pieces, and setlists will be missing "
                                              "the piece for some parts until you sort them out.",
                                   "help": "Only if finishing keeps failing."}]})
        halfway = library.interrupted(view)
        if halfway:
            one = len(halfway) == 1
            items = []
            for x in halfway:
                buttons = [{"action": "half_old", "label": "Put the old copy back", "quiet": True,
                            "confirm": f"Put the old copy of {x['name']} back?"}]
                if x["new"]:
                    buttons.append({"action": "half_new", "label": "Use the new copy", "quiet": True,
                                    "confirm": f"Use the new copy of {x['name']}? If it was cropped or straightened, players' annotations "
                                               "won't have moved with it: then put the old copy back and do it again instead."})
                else:
                    buttons.append({"action": "half_none", "label": "Delete the old copy", "danger": True,
                                    "confirm": f"Delete the old copy of {x['name']}? Choose this if another file took its place."})
                items.append({"key": x["path"], "title": x["name"], "files": f"in folder {x['folder']}", "buttons": buttons})
            out.append({"id": "halfway:" + _short(*[x["path"] for x in halfway]), "group": "halfway", "noun": "file",
                        "text": f"Replacing {'a music file' if one else f'{len(halfway)} music files'} stopped half way, so "
                                f"{'it is' if one else 'they are'} missing from setlists. Nothing is lost: choose which copy to keep.",
                        "items": items, "fixes": []})
        gone = sorted(keepsafe.held(view))
        if gone:
            names = {p["folder"]: p["name"] for p in s["parts"]}
            one = len(gone) == 1
            sure = "Players who keep {} lose the music from their devices at their next sync. Carry on?"
            out.append({
                "id": "emptied:" + _short(*gone), "group": "emptied", "folders": gone, "noun": "part",
                "text": (f"{'Part folder' if one else f'{len(gone)} part folders'} {', '.join(gone)} had music and "
                         f"{'is' if one else 'are'} empty now. In case that's a mistake, devices that keep "
                         f"{'this part' if one else 'these parts'} aren't changed until you decide. If a folder was renamed or moved in "
                         "Dropbox, put it back; deleted files are under Deleted files on dropbox.com."),
                "items": [] if one else [
                    {"key": f, "title": f"{f} {names.get(f, '')}".strip(), "files": f"Music/{f} is empty",
                     "buttons": [{"action": "empty_one", "label": "It's meant to be empty", "quiet": True,
                                  "confirm": sure.format("this part")}]} for f in gone],
                "fixes": [{"action": "empty_all", "confirm": sure.format("this part" if one else "any of these parts"),
                           "label": "It's meant to be empty" if one else "They're all meant to be empty",
                           "help": "Devices then remove the music too."}]})
        for folder in view.stray_folders():
            key = workbook.norm_folder(folder)
            out.append({"id": "stray:" + key, "folder": key,
                        "text": f"Folder {folder} is in Music but isn't on the Parts sheet, so nobody gets its music.",
                        "items": [],
                        "fixes": [{"action": "add_part", "label": f"Add folder {key} to the Parts sheet",
                                   "help": "Give the part a name. Who may have it is then marked on the sheet.",
                                   "input": {"name": "part_name", "label": "Part name", "value": ""}}]})

        # "Also include": a file in a part's own folder that is the same file (same content) as one
        # in a folder the part includes. Builds use it once, so the own copy only takes up space.
        # (Different files are both used: no issue.)
        for own, inc, pairs in _same_copies(view):
            part = next(p for p in s["parts"] if p["folder"] == own)
            lib = view.library()
            own_name = (lib["folders"].get(own) or {}).get("name", own)
            inc_name = (lib["folders"].get(inc) or {}).get("name", inc)
            items = [{"key": e.path, "title": lib["pieces"].get(k, k),
                      "files": f"{e.name} in folder {own_name} is the same file as {o.name} in folder {inc_name}",
                      "buttons": [{"action": "delete_one", "danger": True,
                                   "label": f"Delete folder {own_name}'s copy",
                                   "confirm": f"Delete {e.name} from folder {own_name}?"}]}
                     for k, e, o in pairs]
            n = len(items)
            text = (f"{n} file{'s' if n != 1 else ''} in folder {own} {'are' if n != 1 else 'is'} the same as "
                    f"{'files' if n != 1 else 'a file'} in folder {inc}, which {part['name']} includes. Setlists "
                    f"use {'each' if n != 1 else 'it'} once, so folder {own}'s "
                    f"cop{'ies' if n != 1 else 'y'} only take{'' if n != 1 else 's'} up space.")
            fixes = [{"action": "delete_same", "danger": True,
                      "label": f"Delete all {n} of folder {own_name}'s copies",
                      "help": "Nothing changes for players: the same music comes from folder " + inc_name + "."}]
            group = f"overlap:{own}:{inc}"
            out.append({"id": group + ":" + _short(*[i["key"] for i in items]), "group": group,
                        "own": own, "inc": inc, "text": text, "items": items, "noun": "file", "fixes": fixes})

        # The same file in two storages: one issue per set of storages, each file fixed on its own.
        dups = {}
        for path, ns in view.duplicates():
            dups.setdefault(tuple(ns), []).append(path)
        for ns, paths in sorted(dups.items()):
            text = (f"{len(paths)} music file{'s are' if len(paths) != 1 else ' is'} in storage "
                    f"{' and '.join(map(str, ns))}. Storage {ns[0]}'s copy is used meanwhile.")
            items = []
            for path in sorted(paths, key=str.lower):
                name, folder = path.rsplit("/", 1)[-1], path.split("/")[2]
                items.append({"key": path, "title": name,
                              "files": f"{name} in folder {folder}, in storage {' and '.join(map(str, ns))}",
                              "buttons": [{"action": f"delete_copy:{n}", "danger": True,
                                           "label": f"Delete storage {n}'s copy",
                                           "confirm": f"Delete {name} (folder {folder}) from storage {n}?"}
                                          for n in ns]})
            fixes = [{"action": f"keep:{keep}", "danger": True,
                      "label": f"Keep storage {keep}'s copies, delete all the others ({len(paths)})",
                      "help": "Frees the space in the other storage." if keep == ns[0] else
                              f"Use this if storage {keep} is meant to hold these pieces."} for keep in ns]
            group = "dup:" + "-".join(map(str, ns))
            out.append({"id": group + ":" + _short(*sorted(paths)), "group": group, "ns": list(ns),
                        "paths": paths, "text": text, "items": items, "noun": "file", "fixes": fixes})

    out += _naming_issues(view)
    return out


def _same_copies(view):
    """[(own folder, included folder, [(piece key, own Entry, included Entry)])] for files in a
    part's own folder whose content matches a file of the same piece in a folder it includes."""
    lib = view.library()["folders"]
    out = []
    for p in view.settings()["parts"]:
        own = (lib.get(p["folder"]) or {}).get("pieces", {})
        for inc in p.get("include") or []:
            theirs = (lib.get(inc) or {}).get("pieces", {})
            pairs = []
            for k in sorted(own, key=lambda k: view.library()["pieces"].get(k, k).lower()):
                for e in own[k]:
                    o = next((o for o in theirs.get(k, []) if e.hash and o.hash == e.hash), None)
                    if o is not None:
                        pairs.append((k, e, o))
            if pairs:
                out.append((p["folder"], inc, pairs))
    return out


_ALMOST = re.compile(r"^(.*?)\s*-\s*(\d{1,3})\s*(?:-\s*)?(\S.*)$")


def suggest_name(filename, folder_key, part_name):
    """A "Piece - NN - Part.pdf" name for a misnamed file when the fix is clear, else None:
    "Slaidburn - 01 Sop" / "Slaidburn -01- Sop" -> "Slaidburn - 01 - Sop"; a name with no
    " - " at all -> "<name> - <folder> - <part name>"."""
    stem = re.sub(r"\.pdf$", "", filename.strip(), flags=re.I).strip()
    m = _ALMOST.match(stem)
    if m and m.group(1).strip(" -"):
        new = Setlist.music_name(" ".join(m.group(1).split()).strip(" -"), m.group(2).zfill(2), m.group(3).strip(" -"))
    elif " - " not in stem and "-" not in stem and part_name:
        new = Setlist.music_name(" ".join(stem.split()), folder_key, part_name)
    else:
        return None
    return new if Setlist.split_music_name(new)[1] else None


def _naming_issues(view):
    """Files not named "Piece - NN - Part.pdf" (not part of any piece), and pieces that look like
    one piece spelled two ways (similar names, never in the same folder)."""
    out = []
    lib = view.library()
    part_names = {p["folder"]: p["name"] for p in view.settings()["parts"]}
    existing = {e.path.lower() for f in lib["folders"].values() for e in f["files"]}
    items = []
    # The same file name in several folders (one in every part folder, say): one row per name,
    # all its copies renamed or deleted together.
    by_name = {}
    for e in lib.get("misnamed") or []:
        by_name.setdefault(e.path.rsplit("/", 1)[-1].lower(), []).append(e)
    singles = []
    for low in sorted(by_name, key=str.lower):
        group = sorted(by_name[low], key=lambda e: e.path.lower())
        if len(group) < 2:
            singles.extend(group)
            continue
        name = group[0].path.rsplit("/", 1)[-1]
        folders = sorted({e.path.split("/")[2] for e in group}, key=str.lower)
        n = len(group)
        buttons = []
        # real music with an older name (one in each part folder): renaming them all keeps it
        renames = {}
        for e in group:
            f = e.path.split("/")[2]
            new = suggest_name(name, workbook.norm_folder(f), part_names.get(workbook.norm_folder(f)))
            if not new or f"/music/{f}/{new}".lower() in existing:
                renames = None
                break
            renames[e.path] = new
        if renames:
            example = next(iter(renames.values()))
            buttons.append({"action": "rename_named", "quiet": True,
                            "label": f"Rename all {n} (like “{example}”)",
                            "confirm": f"Rename “{name}” in all {len(folders)} folders to “Piece - NN - Part.pdf” "
                                       f"(e.g. {example})?"})
        buttons.append({"action": "delete_named", "danger": True, "label": f"Delete all {n} copies",
                        "confirm": f"Delete “{name}” from all {len(folders)} folders ({n} files)?"})
        items.append({"key": "same:" + low, "title": name, "renames": renames or {},
                      "files": f"in {len(folders)} folders: {', '.join(folders)}", "buttons": buttons})
    for e in singles:
        folder = e.path.split("/")[2]
        name = e.path.rsplit("/", 1)[-1]
        new = suggest_name(name, workbook.norm_folder(folder), part_names.get(workbook.norm_folder(folder)))
        it = {"key": e.path, "title": name, "files": f"in folder {folder}", "buttons": []}
        if new and f"/music/{folder}/{new}".lower() not in existing:
            it["new"] = new
            it["buttons"].append({"action": "rename_one", "label": f"Rename to “{new}”",
                                  "confirm": f"Rename {name} to {new}?", "quiet": True})
        items.append(it)
    if items:
        n = len(lib.get("misnamed") or [])
        groups = sum(1 for i in items if i["key"].startswith("same:"))
        text = (f"{n} music file{'s are' if n != 1 else ' is'} not named “Piece - NN - Part.pdf”, so "
                f"{'they are' if n != 1 else 'it is'} in no piece and no setlist. Rename "
                f"{'them' if n != 1 else 'it'} in Dropbox (NN = the part folder's number), or here "
                "where the right name is clear.")
        if groups:
            text += (f" {groups} name{'s are' if groups != 1 else ' is'} the same in several folders: each can be "
                     "renamed or deleted in all its folders at once.")
        out.append({"id": "misnamed:" + _short(*[i["key"] for i in items]), "group": "misnamed",
                    "text": text, "items": items, "noun": "file name", "fixes": []})

    # A number in the file name that isn't its folder's (still used as that folder's music; it may be
    # on purpose, so Ignore is a fine answer).
    from . import library
    items = []
    for f in library.number_mismatches(view):
        it = {"key": f["path"], "title": f["name"], "files": f"in folder {f['folder_name']}", "buttons": []}
        if f["new"]:
            it["new"] = f["new"]
            it["buttons"].append({"action": "renumber_one", "quiet": True, "label": f"Rename to “{f['new']}”",
                                  "confirm": f"Rename {f['name']} to {f['new']}? Players' annotations follow."})
        else:
            it["files"] += f" (a file called {Setlist.music_name(f['piece'], f['folder'], f['part'] or 'Part')} is already there)"
        items.append(it)
    if items:
        n = len(items)
        can = sum(1 for i in items if i.get("new"))
        out.append({"id": "number:" + _short(*[i["key"] for i in items]), "group": "number",
                    "text": (f"{n} music file{'s have' if n != 1 else ' has'} a number in {'their names' if n != 1 else 'its name'} "
                             f"that isn't {'their' if n != 1 else 'its'} folder's. {'They are' if n != 1 else 'It is'} still used "
                             "as that folder's music, so this only matters if the number is a mistake. If it's on purpose, "
                             "choose Ignore."),
                    "items": items, "noun": "file",
                    "fixes": ([{"action": "renumber_all", "label": f"Rename all {can} to their folder's number",
                                "help": "Players' annotations follow the files; setlists don't change."}]
                              if can > 1 else [])})

    # Similar names that never share a folder: probably one piece spelled two ways.
    folders_of = {}
    for fk, slot in lib["folders"].items():
        for pk in slot["pieces"]:
            folders_of.setdefault(pk, set()).add(fk)
    keys = sorted(folders_of)
    items = []
    for i, a in enumerate(keys):
        for b in keys[i + 1:]:
            if folders_of[a] & folders_of[b] or abs(len(a) - len(b)) > 4:
                continue
            if difflib.SequenceMatcher(None, a, b).ratio() < 0.9:
                continue
            ta, tb = lib["pieces"][a], lib["pieces"][b]
            # the one in more folders is probably the right spelling: offer it first
            if len(folders_of[b]) > len(folders_of[a]):
                ta, tb, a, b = tb, ta, b, a
            items.append({"key": a + "|" + b, "title": f"{ta}  /  {tb}", "a": ta, "b": tb,
                          "files": f"“{ta}” in {_folders(folders_of[a])}; “{tb}” in {_folders(folders_of[b])}",
                          "buttons": [{"action": "join_a", "quiet": True, "label": f"Call both “{ta}”",
                                       "confirm": f"Rename “{tb}” to “{ta}”? Its files, players' annotations, filters "
                                                  "and setlists follow."},
                                      {"action": "join_b", "quiet": True, "label": f"Call both “{tb}”",
                                       "confirm": f"Rename “{ta}” to “{tb}”? Its files, players' annotations, filters "
                                                  "and setlists follow."}]})
    if items:
        n = len(items)
        out.append({"id": "spelling:" + _short(*[i["key"] for i in items]), "group": "spelling",
                    "text": (f"{n} pair{'s' if n != 1 else ''} of pieces have nearly the same name and never "
                             "share a part folder: maybe one piece spelled two ways. If they are different "
                             "pieces, choose Ignore."),
                    "items": items, "noun": "pair", "fixes": []})
    return out


def _folders(fs):
    fs = sorted(fs)
    return ("folder " if len(fs) == 1 else "folders ") + ", ".join(fs)


def shown(view, issues=None):
    """(issues to show, how many are hidden)."""
    issues = find(view) if issues is None else issues
    ignored = set(view.ens.get("ignored_issues") or [])
    keep = [i for i in issues if i["id"] not in ignored]
    return keep, len(issues) - len(keep)


def _site_names():
    from .ensemble import site_names
    return site_names()


# ---------------------------------------------------------------------------
# Fixing
# ---------------------------------------------------------------------------

class FixProblem(Exception):
    pass


def ignore(ens, issue_id):
    ids = list(ens.get("ignored_issues") or [])
    if issue_id not in ids:
        ids.append(issue_id)
    site.update_ensemble(ens["id"], ignored_issues=ids)


def unhide_all(ens):
    n = len(ens.get("ignored_issues") or [])
    site.update_ensemble(ens["id"], ignored_issues=[])
    return n


def fix(view, issue_id, action, form):
    """Carry out one fix. Returns a sentence saying what was done."""
    found = find(view)
    issue = next((i for i in found if i["id"] == issue_id), None)
    if issue is None and form.get("group"):
        issue = next((i for i in found if i.get("group") == form.get("group")), None)
    if issue is None:
        raise FixProblem("That issue isn't there any more (it may have been fixed already).")
    item_actions = {b["action"] for x in issue["items"] if isinstance(x, dict) for b in x["buttons"]}
    if action not in [f["action"] for f in issue["fixes"]] and action not in item_actions:
        raise FixProblem("That fix doesn't apply to this issue.")

    if action in ("rename_finish", "rename_stop"):
        from . import library
        if action == "rename_stop":
            library.stop_rename(view)
            return "Left as it is: rename or tidy up its files under Manage music → Pieces."
        try:
            r = library.finish_rename(view)
        except library.LibraryError as e:
            raise FixProblem(str(e))
        return f"Finished: “{r['old']}” is now “{r['new']}”."

    if action in ("half_old", "half_new", "half_none"):
        from . import library
        if form.get("file") not in [x["key"] for x in issue["items"]]:
            raise FixProblem("That file isn't part of this issue any more.")
        try:
            x = library.finish_interrupted(view, form.get("file"), action[len("half_"):])
        except library.LibraryError as e:
            raise FixProblem(str(e))
        return {"half_old": f"The old copy of {x['name']} is back.", "half_new": f"The new copy of {x['name']} is in place.",
                "half_none": f"Deleted the old copy of {x['name']}."}[action]

    if action in ("empty_one", "empty_all"):
        folders = issue["folders"] if action == "empty_all" else [f for f in issue["folders"] if f == form.get("file")]
        if not folders:
            raise FixProblem("That folder isn't part of this issue any more.")
        keepsafe.release(view, folders)
        return f"Folder{'s' if len(folders) != 1 else ''} {', '.join(folders)}: devices follow at their next sync."

    if action == "add_name":
        store = site.settings_store()
        if store is None:
            raise FixProblem("The site's settings folder isn't connected.")
        data = store.read(workbook.SITE_FILE)
        store.write(workbook.SITE_FILE, workbook.add_site_name(data, issue["name"]))
        return f"{issue['name']} has been added to the site names list."

    if action.startswith("rename:"):
        new = action.split(":", 1)[1]
        data = view.store.read(workbook.ENSEMBLE_FILE)
        try:
            view.store.write(workbook.ENSEMBLE_FILE, workbook.rename_parts_name(data, issue["name"], new))
        except ValueError as e:
            raise FixProblem(str(e))
        return f"{issue['name']}'s ticks are now under {new} on the Parts sheet."

    if action == "add_part":
        name = " ".join((form.get("part_name") or "").split())
        if not name:
            raise FixProblem("Type a name for the part.")
        data = view.store.read(workbook.ENSEMBLE_FILE)
        view.store.write(workbook.ENSEMBLE_FILE, workbook.add_parts_row(data, issue["folder"], name))
        return (f"Folder {issue['folder']} has been added to the Parts sheet as {name}. "
                "Mark who may have it on the sheet.")

    if action == "delete_same":
        # only the files this issue lists (each still the same as the included folder's copy)
        listed = {x["key"] for x in issue["items"]}
        stores = dict(view.music.stores)
        n = 0
        for own, inc, pairs in _same_copies(view):
            if own != issue["own"] or inc != issue["inc"]:
                continue
            for _k, e, _o in pairs:
                if e.path in listed:
                    stores[getattr(e, "storage", 1)].delete(e.path)
                    n += 1
        _forget(view)
        keepsafe.release(view, {issue["own"]})
        return f"Deleted {n} file{'s' if n != 1 else ''} from folder {issue['own']}."

    if action.startswith("keep:"):
        keep = int(action.split(":", 1)[1])
        stores = dict(view.music.stores)
        n = 0
        for path in issue["paths"]:
            for k in issue["ns"]:
                if k != keep:
                    try:
                        stores[k].delete(path)
                        n += 1
                    except NotFound:
                        pass
        _forget(view)
        return f"Deleted {n} file{'s' if n != 1 else ''}; storage {keep}'s copies are kept."

    if action in ("delete_named", "rename_named"):
        key = form.get("file", "")
        item = next((x for x in issue["items"] if x["key"] == key), None)
        if item is None or not key.startswith("same:") or action not in [b["action"] for b in item["buttons"]]:
            raise FixProblem("That isn't part of this issue any more (it may have been fixed already).")
        low = key[len("same:"):]
        group = [e for e in view.library()["misnamed"] if e.path.rsplit("/", 1)[-1].lower() == low]
        if action == "rename_named":
            for e in group:
                new = item["renames"].get(e.path)
                if new:
                    view.music.store_of(getattr(e, "storage", 1)).move(e.path, e.path.rsplit("/", 1)[0] + "/" + new)
            _forget(view)
            return f"Renamed {item['title']} in {len(group)} folder{'s' if len(group) != 1 else ''}."
        for e in group:
            view.music.store_of(getattr(e, "storage", 1)).delete(e.path)
        _forget(view)
        return f"Deleted {item['title']} from {len(group)} folder{'s' if len(group) != 1 else ''}."

    if action in ("rename_one", "join_a", "join_b"):
        key = form.get("file", "")
        item = next((x for x in issue["items"] if x["key"] == key), None)
        if item is None or action not in [b["action"] for b in item["buttons"]]:
            raise FixProblem("That isn't part of this issue any more (it may have been fixed already).")
        if action == "rename_one":
            e = next(e for e in view.library()["misnamed"] if e.path == key)
            folder = key.rsplit("/", 1)[0]
            view.music.store_of(getattr(e, "storage", 1)).move(key, f"{folder}/{item['new']}")
            _forget(view)
            return f"Renamed {item['title']} to {item['new']}."
        from . import library
        old, new = (item["b"], item["a"]) if action == "join_a" else (item["a"], item["b"])
        try:
            r = library.rename(view, old, new, join=True)
        except library.LibraryError as e:
            raise FixProblem(str(e))
        return (f"“{old}” is now “{r['new']}”: {r['files']} file{'s' if r['files'] != 1 else ''}, "
                f"{r['setlists']} setlist{'s' if r['setlists'] != 1 else ''} updated.")

    if action in ("renumber_one", "renumber_all"):
        from . import library
        if action == "renumber_one":
            key = form.get("file", "")
            item = next((x for x in issue["items"] if x["key"] == key), None)
            if item is None or not item.get("new"):
                raise FixProblem("That file isn't part of this issue any more (it may have been fixed already).")
            library.renumber(view, [key])
            return f"Renamed {item['title']} to {item['new']}."
        n = library.renumber(view, [x["key"] for x in issue["items"] if x.get("new")])
        return f"Renamed {n} file{'s' if n != 1 else ''} to their folder's number."

    if action == "delete_one" or action.startswith("delete_copy:"):
        path = form.get("file", "")
        item = next((x for x in issue["items"] if x["key"] == path), None)
        if item is None or action not in [b["action"] for b in item["buttons"]]:
            raise FixProblem("That file isn't part of this issue any more (it may have been fixed already).")
        stores = dict(view.music.stores)
        if action == "delete_one":
            e = next(e for e in view.library()["folders"][issue["own"]]["files"] if e.path == path)
            stores[getattr(e, "storage", 1)].delete(path)
            done = f"Deleted {path.rsplit('/', 1)[-1]} from folder {path.split('/')[2]}."
        else:
            n = int(action.split(":", 1)[1])
            stores[n].delete(path)
            done = f"Deleted {path.rsplit('/', 1)[-1]} (folder {path.split('/')[2]}) from storage {n}."
        _forget(view)
        if action == "delete_one":
            keepsafe.release(view, {issue["own"]})
        return done

    raise FixProblem("That fix doesn't apply to this issue.")


def _forget(view):
    for _n, store in view.music.stores:
        if hasattr(store, "forget"):
            store.forget()
