"""The music library manager (admin): list an ensemble's pieces with all their files, rename or
delete a piece everywhere, and get files into the library from the "Add a piece" page.

Music files are "<Piece> - NN - <Part>.pdf" in the part folders under /Music (in any of the
ensemble's storages); a piece is every file whose name starts with it (setlist.split_music_name).
A score is just another part (a numbered folder on the Parts sheet); pages for a part with no
folder yet can go in a new part folder (prepare(new_parts=...) adds its Parts row first).

Adding: the browser does all the PDF work (reading, OCR, cropping, merging) and uploads each file
straight to Dropbox through a temporary upload link the website asks Dropbox for
(storage.upload_link): the music never passes through the website. New files go to the storage
with the most free space, and never replace an existing file.

Renaming moves every file (same folder, new piece name), then brings everything that names the
piece along: setlists (re-saved with the new title), filters, players' annotations (the record files
follow the file names) and the Videos sheet. Deleting removes the files and re-saves the setlists
that had the piece (it then shows as missing in them).
"""

import json
import time
import re

from . import keepsafe, setlist as Setlist, workbook
from .ensemble import ANNOTATIONS, MUSIC, PLANS, EnsembleView, safe_name, space_of
from .storage import NotFound, StoreError

MAX_NAME = 120
MAX_UPLOAD = 100 * 1024 * 1024   # per file


class LibraryError(Exception):
    pass


# ---------------------------------------------------------------------------
# Listing
# ---------------------------------------------------------------------------

def music_files(view):
    """Every PDF directly inside a part folder on the Parts sheet: [{folder (key), folder_name, name, path, size,
    storage, piece, num, part}], plus [(path, kind)] for files to point out: "misnamed" (not
    "Piece - NN - Part.pdf": not used; also under Things to fix), "loose" (a PDF straight in Music, in no
    part folder: not used) and "number" (its NN isn't its folder's number: still used, as its folder's music)."""
    files, odd = [], []
    s = view.settings()
    on_sheet = None if s["missing"] else {p["folder"] for p in s["parts"]}
    for e in view.music.list_files(MUSIC):
        rel = e.path[len(MUSIC) + 1:] if e.path.lower().startswith(MUSIC.lower() + "/") else ""
        if "/" not in rel:
            if rel.lower().endswith(".pdf"):
                odd.append((e.path, "loose"))
            continue
        folder, name = rel.split("/", 1)
        if "/" in name or not name.lower().endswith(".pdf"):
            continue
        if on_sheet is not None and workbook.norm_folder(folder) not in on_sheet:
            continue          # not a part folder (e.g. videos): left alone
        piece, num, part = Setlist.split_music_name(name)
        if num is None:
            odd.append((e.path, "misnamed"))
            continue
        files.append({"folder": workbook.norm_folder(folder), "folder_name": folder, "name": name,
                      "path": e.path, "size": e.size, "hash": e.hash, "storage": getattr(e, "storage", 1),
                      "piece": piece, "num": num, "part": part})
        if num != workbook.norm_folder(folder):
            odd.append((e.path, "number"))
    return files, odd


def pieces(view):
    """[{key, title, files [...], folders {folder: n files}, n}] sorted by title."""
    files, _odd = music_files(view)
    out = {}
    for f in files:
        k = workbook.piece_key(f["piece"])
        p = out.setdefault(k, {"key": k, "title": f["piece"], "files": [], "folders": {}})
        p["files"].append(f)
        p["folders"][f["folder"]] = p["folders"].get(f["folder"], 0) + 1
    for p in out.values():
        p["files"].sort(key=lambda f: (f["folder"], f["name"].lower()))
    return sorted(out.values(), key=lambda p: p["title"].lower())


def find_piece(view, title):
    k = workbook.piece_key(title)
    return next((p for p in pieces(view) if p["key"] == k), None)


def usage(view):
    """{piece key: {"active": [setlist titles], "archived": [...]}}."""
    out = {}
    for plan in view.plans():
        try:
            data = view.load_plan(plan["title"], cache=True, parts=False)
        except (NotFound, ValueError):
            continue
        status = "archived" if (data.get("status") == "archived") else "active"
        for t in data.get("pieces") or []:
            if isinstance(t, str) and not Setlist.is_divider(t):
                out.setdefault(workbook.piece_key(t), {"active": [], "archived": []})[status].append(data.get("title"))
    return out


def music_folder_names(view):
    """Every folder name directly inside Music in any storage (on the Parts sheet or not, music
    or not), as written."""
    out = {}
    for e in view.music.list_files(MUSIC):
        rel = e.path[len(MUSIC) + 1:] if e.path.lower().startswith(MUSIC.lower() + "/") else ""
        if "/" in rel:
            name = rel.split("/", 1)[0]
            out.setdefault(name.lower(), name)
    return sorted(out.values(), key=str.lower)


def next_folder(view):
    """A number for a new part folder: one more than the highest number in use (Parts sheet or
    Music), two digits."""
    used = [p["folder"] for p in view.settings()["parts"]] + music_folder_names(view)
    nums = [int(f) for f in used if str(f).isdigit()]
    return f"{(max(nums) + 1) if nums else 1:02d}"


def _exists(store, path):
    try:
        return store.exists(path)
    except (AttributeError, StoreError):
        return False


# ---------------------------------------------------------------------------
# Names
# ---------------------------------------------------------------------------

def clean_piece_name(name):
    """A tidy piece name, or LibraryError saying what's wrong with it."""
    name = " ".join(str(name or "").split())
    if not name:
        raise LibraryError("Give the piece a name.")
    if len(name) > MAX_NAME:
        raise LibraryError(f"That name is too long (at most {MAX_NAME} characters).")
    if re.search(r'[\\/:*?"<>|]', name):
        raise LibraryError('A piece name can\'t contain any of \\ / : * ? " < > |')
    if name.lower().endswith(".pdf"):
        name = name[:-4].rstrip()
    # It must come back whole from a file name, so no " - NN - " inside it.
    if Setlist.split_music_name(Setlist.music_name(name, "01", "X"))[0] != name:
        raise LibraryError('A piece name can\'t contain " - " followed by a number and " - ".')
    return name


def clean_part_label(label):
    label = " ".join(str(label or "").split())
    if not label:
        raise LibraryError("Every file needs a part name.")
    if re.search(r'[\\/:*?"<>|]', label):
        raise LibraryError('A part name can\'t contain any of \\ / : * ? " < > |')
    return label[:80]


# ---------------------------------------------------------------------------
# Rename and delete
# ---------------------------------------------------------------------------

def _store(view, n):
    return view.music.store_of(n)


def _forget(view):
    for _n, store in view.music.stores:
        if hasattr(store, "forget"):
            store.forget()


def _plans_with(view, key):
    out = []
    for plan in view.plans():
        try:
            data = view.load_plan(plan["title"], cache=True, parts=False)   # just checked by plans()
        except (NotFound, ValueError):
            continue
        if any(isinstance(t, str) and not Setlist.is_divider(t) and workbook.piece_key(t) == key
               for t in data.get("pieces") or []):
            out.append(data)
    return out


def _resave(view, plan, pieces_list):
    """Save a setlist again with a new piece list, keeping its status and options."""
    status = plan.get("status") or "active"
    fresh = EnsembleView(view.ens)
    playlist = None
    if plan.get("youtube"):
        from . import youtube
        if youtube.connected():
            try:
                playlist = youtube.start(fresh, plan["title"], pieces_list)   # keep its playlist in step
            except youtube.YouTubeError:
                pass
    fresh.save_plan(plan["title"], pieces_list, plan.get("include_title"), plan.get("include_index"),
                    playlist=playlist)
    if status == "archived":
        fresh.set_status(plan["title"], "archived")


def unfinished_rename(view):
    """A piece's rename that stopped part way ({from, to, join, files}), or None. Kept in the ensemble's record
    (ens["renaming"]) from before the first file moves until everything's done; devices leave the ensemble as it is
    meanwhile (kobo._changing), or a setlist would lose the piece for the parts already renamed."""
    r = view.ens.get("renaming")
    return r if isinstance(r, dict) and r.get("files") else None


def _none_unfinished(view):
    r = unfinished_rename(view)
    if r:
        raise LibraryError(f'Renaming "{r["from"]}" to "{r["to"]}" stopped part way. Finish it under Things to fix first.')


def rename(view, old_title, new_title, join=False):
    """Rename a piece everywhere. Returns a summary dict. With join=True the new name may be an
    existing piece's (a spelling fix): the files join it, as long as no file name clashes.
    If Dropbox stops part way, the same rename again (or finish_rename) carries on from there."""
    r = unfinished_rename(view)
    if r and workbook.piece_key(old_title) == workbook.piece_key(r["from"]) and " ".join(str(new_title).split()) == r["to"]:
        return finish_rename(view)
    _none_unfinished(view)
    piece = find_piece(view, old_title)
    if piece is None:
        raise LibraryError("That piece isn't in the library any more.")
    new = clean_piece_name(new_title)
    if new == piece["title"]:
        raise LibraryError("That's the same name.")
    other = find_piece(view, new)
    if other is not None and other["key"] != piece["key"]:
        if not join:
            raise LibraryError(f'There\'s already a piece called "{other["title"]}".')
        new = other["title"]
        taken = {(f["folder"], f["name"].lower()) for f in other["files"]}
        clash = [f["name"] for f in piece["files"]
                 if (f["folder"], Setlist.music_name(new, f["num"] or f["folder"], f["part"] or "Part").lower()) in taken]
        if clash:
            raise LibraryError(f'"{other["title"]}" already has a file named like {clash[0]}: rename one of them in Dropbox.')
    else:
        other = None

    part_names = {p["folder"]: p["name"] for p in view.settings()["parts"]}
    # Files are renamed into the "Piece - NN - Part" pattern (older names without the number
    # get their folder's number, and their part name or the Parts sheet's).
    files = [{"storage": f["storage"], "folder": f["folder"], "path": f["path"], "old": f["name"],
              "new": Setlist.music_name(new, f["num"] or f["folder"], f["part"] or part_names.get(f["folder"]) or "Part")}
             for f in piece["files"]]
    from . import site
    site.update_ensemble(view.id, renaming={"from": piece["title"], "to": new, "join": other is not None,
                                            "files": files, "since": int(time.time())})
    return finish_rename(view)


def finish_rename(view):
    """Carry out the rename in the ensemble's record, or what's left of it: every step looks at how things are now
    and does only what still needs doing."""
    from . import site
    view = EnsembleView(site.get_ensemble(view.id))
    r = unfinished_rename(view)
    if not r:
        raise LibraryError("There's no unfinished rename.")
    old, new, key = r["from"], r["to"], workbook.piece_key(r["from"])
    try:
        _forget(view)
        here = {(getattr(e, "storage", 1), e.path) for e in view.music.list_files(MUSIC)}
        for f in r["files"]:
            if (f["storage"], f["path"]) in here:
                _store(view, f["storage"]).move(f["path"], f["path"].rsplit("/", 1)[0] + "/" + f["new"])
        _forget(view)
        annotations_moved = move_annotations(view, [(f["folder"], f["old"], f["new"]) for f in r["files"]])
        filters_changed = _rename_in_filters(view, key, new)
        if not r.get("join"):               # joining: the existing piece's row on the Videos sheet stays
            try:
                changed = workbook.rename_video_piece(view.store.read(workbook.ENSEMBLE_FILE), old, new)
                if changed:
                    view.store.write(workbook.ENSEMBLE_FILE, changed)
            except NotFound:
                pass
        setlists = _rename_in_setlists(view, key, new, bool(r.get("join")))
        site.update_ensemble(view.id, renaming=None)
    except StoreError as e:
        raise StoreError(f"it stopped part way ({e}). Nothing is lost, and devices keep the music they have: choose "
                         "Finish the rename under Things to fix.")
    return {"old": old, "new": new, "files": len(r["files"]), "annotations": annotations_moved,
            "filters": filters_changed, "setlists": setlists}


def stop_rename(view):
    """Leave an unfinished rename as it is (some files under each name)."""
    from . import site
    site.update_ensemble(view.id, renaming=None)


def _rename_in_filters(view, key, new):
    """Filter lines naming the old piece now name the new one. -> filters changed"""
    n = 0
    for f in view.filters():
        try:
            text = view.store.read(f["path"]).decode("utf-8-sig")
        except NotFound:
            continue
        lines, changed = [], False
        for line in text.splitlines():
            item = Setlist.parse_filter_line(line)
            if item and item[0] == "piece" and workbook.piece_key(item[1]) == key and item[1] != new:
                lines.append(new)
                changed = True
            else:
                lines.append(line)
        if changed:
            view.store.write(f["path"], ("\n".join(lines) + "\n").encode("utf-8"))
            n += 1
    return n


def _rename_in_setlists(view, key, new, join):
    """Setlists with the old piece, saved again with the new title (their files are found afresh). -> how many"""
    n = 0
    for plan in _plans_with(view, key):
        if not any(isinstance(t, str) and workbook.piece_key(t) == key and t != new for t in plan.get("pieces") or []):
            continue                          # done already (only the capitals change)
        new_list, seen = [], set()
        for t in plan.get("pieces") or []:
            if isinstance(t, str) and not Setlist.is_divider(t):
                if workbook.piece_key(t) == key:
                    t = new
                k = workbook.piece_key(t)
                if join and k == workbook.piece_key(new):
                    if k in seen:
                        continue          # joined: the piece appears once
                    seen.add(k)
            new_list.append(t)
        _resave(view, plan, new_list)
        n += 1
    return n


def move_annotations(view, moved):
    """Players' annotations follow renamed files: /Annotations/<player>/<folder>/<file stem>.json (and
    .cleared.json). moved = [(folder key, old file name, new file name)]. Returns how many records moved."""
    n = 0
    renames = {(folder, old_name[:-4].lower()): new_name for folder, old_name, new_name in moved}
    if not renames:
        return 0
    for e in view.store.list_files(ANNOTATIONS):
        rel = e.path[len(ANNOTATIONS) + 1:]
        bits = rel.split("/")
        if len(bits) != 3:
            continue
        player, folder, fname = bits
        if fname.endswith(".json.renaming"):         # a change of capitals that stopped half way (below)
            if any(f == workbook.norm_folder(folder) and fname.lower().startswith(new[:-4].lower() + ".")
                   for (f, _o), new in renames.items()):
                at = e.path[: -len(".renaming")]
                view.store.delete(e.path) if view.store.exists(at) else view.store.move(e.path, at)
            continue
        suffix = ".cleared.json" if fname.endswith(".cleared.json") else ".json"
        stem = fname[: -len(suffix)]
        new_name = renames.get((workbook.norm_folder(folder), stem.lower())) or renames.get((folder, stem.lower()))
        if not new_name:
            continue
        try:
            record = json.loads(view.store.read(e.path))
            record["file"] = new_name
            dst = f"{ANNOTATIONS}/{player}/{folder}/{new_name[:-4]}{suffix}"
            text = json.dumps(record, ensure_ascii=False, separators=(",", ":"))
            if dst.lower() == e.path.lower():
                # only capitals changed (Dropbox ignores case): write it under a stand-in name first
                view.store.write(dst + ".renaming", text)
                view.store.delete(e.path)
                view.store.move(dst + ".renaming", dst)
            else:
                view.store.write(dst, text)
                view.store.delete(e.path)
            n += 1
        except (NotFound, ValueError):
            continue
    return n


def number_mismatches(view):
    """Music files whose " - NN - " isn't their folder's number, with the name it would have if it
    were: [{path, folder, folder_name, name, new, storage}] (new is None when that name is taken)."""
    files, _odd = music_files(view)
    taken = {f["path"].lower() for f in files}
    out = []
    for f in files:
        if f["num"] == f["folder"]:
            continue
        new = Setlist.music_name(f["piece"], f["folder"], f["part"] or "Part")
        dst = f"{MUSIC}/{f['folder_name']}/{new}"
        out.append(dict(f, new=None if dst.lower() in taken else new))
    return out


def renumber(view, paths):
    """Rename the given files (from number_mismatches) to their folder's number; annotations follow.
    Returns how many were renamed."""
    want = {p.lower() for p in paths}
    moved = []
    for f in number_mismatches(view):
        if f["path"].lower() not in want or not f["new"]:
            continue
        _store(view, f["storage"]).move(f["path"], f"{MUSIC}/{f['folder_name']}/{f['new']}")
        moved.append((f["folder"], f["name"], f["new"]))
    _forget(view)
    move_annotations(view, moved)
    return len(moved)


def delete(view, title):
    _none_unfinished(view)
    piece = find_piece(view, title)
    if piece is None:
        raise LibraryError("That piece isn't in the library any more.")
    for f in piece["files"]:
        _store(view, f["storage"]).delete(f["path"])
    _forget(view)
    keepsafe.release(view, {f["folder"] for f in piece["files"]})      # deleted on purpose
    setlists = 0
    for plan in _plans_with(view, piece["key"]):
        _resave(view, plan, plan.get("pieces") or [])
        setlists += 1
    return {"title": piece["title"], "files": len(piece["files"]), "setlists": setlists}


# ---------------------------------------------------------------------------
# Adding: upload links
# ---------------------------------------------------------------------------

def best_storage(view, total):
    """The storage number with the most free space (that has room for `total` bytes)."""
    best, best_free = None, -1
    for n, store in view.music.stores:
        try:
            used, allowed = space_of(store)
            free = (allowed - used) if allowed else 10 ** 15
        except (StoreError, AttributeError):
            free = 0
        if free > best_free:
            best, best_free = n, free
    if best is None or best_free < total:
        raise LibraryError("There isn't enough free space in this ensemble's Dropbox storage.")
    return best


def _new_parts(view, new_parts):
    """Check the new part folders asked for: [{folder, name}] -> [(folder, name)], or LibraryError."""
    on_sheet = {p["folder"] for p in view.settings()["parts"]}
    in_music = {n.lower() for n in music_folder_names(view)}
    out = {}
    for np_ in new_parts or []:
        folder = workbook.norm_folder(str(np_.get("folder") or "").strip())
        name = clean_part_label(np_.get("name"))
        if not folder or re.search(r'[\\/:*?"<>|]', folder) or folder.startswith(".") or len(folder) > 40:
            raise LibraryError(f"“{folder}” can't be a folder name.")
        if folder in on_sheet:
            raise LibraryError(f"Folder {folder} is already on the Parts sheet: choose it as the part instead.")
        if folder.lower() in in_music:
            raise LibraryError(f"There's already a folder called {folder} in Music: choose another number.")
        if folder in out and out[folder].lower() != name.lower():
            raise LibraryError(f"New folder {folder} is given two part names: {out[folder]} and {name}.")
        out.setdefault(folder, name)
    return list(out.items())


def prepare(view, piece_title, items, new_parts=None):
    """Check a new piece's files and get an upload link for each.
    items = [{folder, part, size}] (one per file); new_parts = [{folder, name}]: part folders to make
    first (a row on the Parts sheet with Allow all marked; the folder appears with its first file).
    -> {"storage": n, "title", "files": [{folder, name, path, url}], "new_parts": [{folder, name}]}"""
    title = clean_piece_name(piece_title)
    new = _new_parts(view, new_parts)
    parts = {p["folder"]: p for p in view.settings()["parts"]}
    parts.update({f: {"folder": f, "name": n} for f, n in new})
    lib_folders = view.library()["folders"]
    existing = {f["path"].lower() for f in music_files(view)[0]}
    plan, names_seen, total = [], set(), 0
    for it in items or []:
        folder = workbook.norm_folder(str(it.get("folder") or ""))
        if folder not in parts:
            raise LibraryError(f"Folder {folder} isn't on the Parts sheet.")
        label = clean_part_label(it.get("part"))
        name = Setlist.music_name(title, folder, label)
        folder_name = (lib_folders.get(folder) or {}).get("name", folder)
        path = f"{MUSIC}/{folder_name}/{name}"
        if path.lower() in existing:
            raise LibraryError(f"{name} is already in folder {folder}.")
        if path.lower() in names_seen:
            raise LibraryError(f"Two files would both be called {name} in folder {folder}: give one a different part name.")
        names_seen.add(path.lower())
        size = int(it.get("size") or 0)
        if size <= 0 or size > MAX_UPLOAD:
            raise LibraryError(f"{name} is empty or too big.")
        total += size
        plan.append({"folder": folder, "name": name, "path": path})
    if not plan:
        raise LibraryError("There's nothing to save.")
    n = best_storage(view, total)
    if new:
        # the new parts go on the Parts sheet first, so the files are music as soon as they land
        try:
            data = view.store.read(workbook.ENSEMBLE_FILE)
        except NotFound:
            raise LibraryError("This ensemble has no Ensemble Settings.xlsx to add the new parts to.")
        for f, name in new:
            data = workbook.add_parts_row(data, f, name, allow_all=True)
        view.store.write(workbook.ENSEMBLE_FILE, data)
        view._settings = view._library = None
    store = _store(view, n)
    for f in plan:
        f["url"] = store.upload_link(f["path"])
    return {"storage": n, "title": title, "files": plan,
            "new_parts": [{"folder": f, "name": name} for f, name in new]}


# ---------------------------------------------------------------------------
# Editing a piece: replace some of its files, or add more
#
# The new files are uploaded beside the old ones under a temporary name ("<name>.uploading",
# which nothing reads as music); finish_edit() then moves the files being replaced aside ("<name>.replaced"),
# moves the new ones into place and only then deletes the old. If Dropbox refuses part way, everything is put
# back; if the website itself stops there, Things to fix offers either copy (interrupted()). A file that keeps its
# name keeps its players' annotations (and Kobos see it has changed); a single file replaced by a
# single file keeps the old one's name for that reason.
# ---------------------------------------------------------------------------

UPLOADING = ".uploading"
REPLACED = ".replaced"


def _swap(view, store, gone, new):
    """One folder's replacement: gone (the piece's files to go) out, new ([{path, upload}]) in. All or nothing:
    the old music is deleted last, and put back if anything fails (then StoreError)."""
    aside, placed = [], []
    try:
        for f in gone:
            s = _store(view, f["storage"])
            if _exists(s, f["path"] + REPLACED):
                s.delete(f["path"] + REPLACED)       # left from an earlier replacement that did finish
            aside.append((s, f["path"]))
            s.move(f["path"], f["path"] + REPLACED)
        for x in new:
            placed.append(x)
            store.move(x["upload"], x["path"])
    except StoreError:
        # a move that failed may still have happened (the answer got lost), so each is checked, not assumed
        for x in placed:
            _put_back(store, x["path"], x["upload"])
        for s, path in aside:
            _put_back(s, path + REPLACED, path)
        _forget(view)
        raise
    for s, path in aside:
        try:
            s.delete(path + REPLACED)
        except StoreError:
            pass                                     # the new music is in place: only space is wasted


def _put_back(store, now, before):
    try:
        if store.exists(now) and not store.exists(before):
            store.move(now, before)
    except StoreError:
        pass                                         # still there under the other name: interrupted() finds it


def interrupted(view):
    """Replacements that stopped half way: the old copy is still aside and no music has its name.
    [{path (as music), folder, name, storage, new (the new copy is there too)}]"""
    every = {}
    for e in view.music.list_files(MUSIC):
        every[(getattr(e, "storage", 1), e.path.lower())] = e
    out = []
    for (n, low), e in sorted(every.items()):
        if not low.endswith(".pdf" + REPLACED):
            continue
        path = e.path[: -len(REPLACED)]
        if any((k, path.lower()) in every for k, _s in view.music.stores):
            continue
        out.append({"path": path, "folder": path.split("/")[2], "name": path.rsplit("/", 1)[-1], "storage": n,
                    "new": (n, path.lower() + UPLOADING) in every})
    return out


def finish_interrupted(view, path, keep):
    """Settle one of interrupted(): keep = "old", "new", or "none" (the old copy isn't wanted: a file of another
    name took its place)."""
    x = next((x for x in interrupted(view) if x["path"].lower() == str(path).lower()), None)
    if x is None or (keep == "new" and not x["new"]):
        raise LibraryError("That file has been sorted out already.")
    store = _store(view, x["storage"])
    if keep == "old":
        store.move(x["path"] + REPLACED, x["path"])
        if x["new"]:
            store.delete(x["path"] + UPLOADING)
    else:
        if keep == "new":
            store.move(x["path"] + UPLOADING, x["path"])
        store.delete(x["path"] + REPLACED)
    _forget(view)
    return x


def _piece_storage(view, piece):
    """The storage most of a piece's files are in (all of a piece's parts belong together)."""
    counts = {}
    for f in piece["files"]:
        counts[f["storage"]] = counts.get(f["storage"], 0) + 1
    return max(counts, key=lambda n: (counts[n], -n)) if counts else None


def prepare_edit(view, piece_title, items, replace=None, new_parts=None):
    """Upload links for changing an existing piece.
    items = [{folder, part, size}] new files; replace = [paths of the piece's files they replace]
    (others are kept); new_parts as in prepare().
    -> {"storage", "title", "files": [{folder, name, path, upload_path, url}], "replace": [paths], "new_parts"}"""
    _none_unfinished(view)
    piece = find_piece(view, piece_title)
    if piece is None:
        raise LibraryError("That piece isn't in the library any more.")
    title = piece["title"]
    by_path = {f["path"].lower(): f for f in piece["files"]}
    gone = []
    for path in replace or []:
        f = by_path.get(str(path).lower())
        if f is None:
            raise LibraryError(f"{str(path).rsplit('/', 1)[-1]} isn't one of {title}'s files any more: open the piece again.")
        if f not in gone:
            gone.append(f)
    new = _new_parts(view, new_parts)
    parts = {p["folder"]: p for p in view.settings()["parts"]}
    parts.update({f: {"folder": f, "name": n} for f, n in new})
    lib_folders = view.library()["folders"]
    staying = {f["path"].lower() for f in music_files(view)[0]} - {f["path"].lower() for f in gone}
    per_folder = {}
    for it in items or []:
        per_folder.setdefault(workbook.norm_folder(str(it.get("folder") or "")), []).append(it)
    plan, seen, total = [], set(), 0
    for it in items or []:
        folder = workbook.norm_folder(str(it.get("folder") or ""))
        if folder not in parts:
            raise LibraryError(f"Folder {folder} isn't on the Parts sheet.")
        replaced_here = [f for f in gone if f["folder"] == folder]
        if len(replaced_here) == 1 and len(per_folder[folder]) == 1:
            name = replaced_here[0]["name"]         # one file for one: same name, so its annotations stay
        else:
            name = Setlist.music_name(title, folder, clean_part_label(it.get("part")))
        folder_name = (lib_folders.get(folder) or {}).get("name", folder)
        path = f"{MUSIC}/{folder_name}/{name}"
        if path.lower() in staying:
            raise LibraryError(f"{name} is already in folder {folder}: choose to replace it, or give the new "
                               "file a different part name.")
        if path.lower() in seen:
            raise LibraryError(f"Two files would both be called {name} in folder {folder}: give one a different part name.")
        seen.add(path.lower())
        size = int(it.get("size") or 0)
        if size <= 0 or size > MAX_UPLOAD:
            raise LibraryError(f"{name} is empty or too big.")
        total += size
        plan.append({"folder": folder, "name": name, "path": path, "upload_path": path + UPLOADING})
    if not plan and not gone:
        raise LibraryError("There's nothing to change.")
    n = _piece_storage(view, piece) or best_storage(view, total)
    if new:
        try:
            data = view.store.read(workbook.ENSEMBLE_FILE)
        except NotFound:
            raise LibraryError("This ensemble has no Ensemble Settings.xlsx to add the new parts to.")
        for f, pname in new:
            data = workbook.add_parts_row(data, f, pname, allow_all=True)
        view.store.write(workbook.ENSEMBLE_FILE, data)
        view._settings = view._library = None
    store = _store(view, n)
    halfway = {x["path"].lower() for x in interrupted(view)}
    for f in plan:
        if f["path"].lower() in halfway:
            raise LibraryError(f"An earlier replacement of {f['name']} stopped half way. Choose which copy to keep under "
                               "Things to fix, then try again.")
        if _exists(store, f["upload_path"]):
            store.delete(f["upload_path"])        # left from an earlier try
        f["url"] = store.upload_link(f["upload_path"])
    return {"storage": n, "title": title, "files": plan, "replace": [f["path"] for f in gone],
            "new_parts": [{"folder": f, "name": pname} for f, pname in new]}


def finish_edit(view, piece_title, storage, files, replace, shift=None):
    """After the uploads: for each folder whose new files all arrived, delete the files they
    replace and move the new ones into place. A folder with a failed upload is left as it was
    (its arrived files are thrown away). shift = {path: {page: [dx, dy]}}: a re-cropped file, whose
    players' annotations move by that much (shift_annotations) once it's in place.
    -> {"saved": [names], "removed": [names], "kept": [folders], "annotations": n records moved}"""
    piece = find_piece(view, piece_title)
    if piece is None:
        raise LibraryError("That piece isn't in the library any more.")
    store = _store(view, int(storage))
    by_path = {f["path"].lower(): f for f in piece["files"]}
    gone = [by_path[str(p).lower()] for p in replace or [] if str(p).lower() in by_path]
    folders = {}
    for f in files or []:
        path = "/" + str(f.get("path") or "").lstrip("/")
        name = path.rsplit("/", 1)[-1]
        pc, num, _part = Setlist.split_music_name(name)
        if (not path.startswith(MUSIC + "/") or ".." in path or path.count("/") != 3 or num is None
                or workbook.piece_key(pc) != piece["key"]):
            raise LibraryError(f"{name} isn't one of this piece's files.")
        folder = workbook.norm_folder(path.split("/")[2])
        folders.setdefault(folder, []).append({"path": path, "upload": path + UPLOADING, "name": name,
                                               "there": _exists(store, path + UPLOADING)})
    for f in gone:
        folders.setdefault(f["folder"], [])
    saved, removed, kept = [], [], []
    for folder, new in folders.items():
        if not all(x["there"] for x in new):
            for x in new:
                if x["there"]:
                    store.delete(x["upload"])
            kept.append(folder)
            continue
        out = [f for f in gone if f["folder"] == folder]
        if new:
            _swap(view, store, out, new)
        else:
            for f in out:
                _store(view, f["storage"]).delete(f["path"])
        removed += [f["name"] for f in out]
        saved += [x["name"] for x in new]
    _forget(view)
    if removed:
        keepsafe.release(view, {f["folder"] for f in gone if f["folder"] not in kept})
    moved_annotations = 0
    for path, offsets in (shift or {}).items():
        path = "/" + str(path).lstrip("/")
        name = path.rsplit("/", 1)[-1]
        if name not in saved:
            continue
        now = find_piece(view, piece_title)
        f = next((f for f in (now or {}).get("files", []) if f["path"].lower() == path.lower()), None)
        if f:
            moved_annotations += shift_annotations(view, f["folder"], f["name"], offsets, size=f["size"], digest=f["hash"])
    return {"saved": saved, "removed": removed, "kept": kept, "annotations": moved_annotations}


def _op_x(op):
    """Where an annotation sits across the page (the middle of its points), to tell which half it's on."""
    if op.get("t") == "path":
        xs = [float(pt[0]) for pt in op.get("pts") or []]
        return (min(xs) + max(xs)) / 2
    if op.get("t") == "line":
        return (float(op["a"][0]) + float(op["b"][0])) / 2
    return float(op["x"])


def _turner(off):
    """A straightened page ({rot, w, h, W, H}): the page (w x h as shown) turned rot degrees clockwise
    round its middle and grown to W x H: where a point of the old page is on the new one."""
    import math
    a = math.radians(float(off["rot"]))
    c, s = math.cos(a), math.sin(a)
    cx, cy, nx, ny = float(off["w"]) / 2, float(off["h"]) / 2, float(off["W"]) / 2, float(off["H"]) / 2
    return lambda x, y: (nx + (x - cx) * c - (y - cy) * s, ny + (x - cx) * s + (y - cy) * c)


def _shifted(op, dx, dy, tag, fn=None):
    """A copy of an annotation moved by (-dx, -dy) (or put through fn(x, y) -> (x, y)), with a new id
    (Kobos replace the old one by its id)."""
    o = dict(op)
    o["id"] = (str(op.get("id") or "m")[:48] + "~" + tag)[:64]
    if fn is None:
        fn = lambda x, y: (x - dx, y - dy)

    def mv(pt):
        x, y = fn(float(pt[0]), float(pt[1]))
        return [round(x, 2), round(y, 2)]
    if o.get("t") == "path":
        o["pts"] = [mv(pt) for pt in op.get("pts") or []]
    elif o.get("t") == "line":
        o["a"], o["b"] = mv(op["a"]), mv(op["b"])
    elif o.get("t") == "text":
        o["x"], o["y"] = mv([op["x"], op["y"]])
    return o


def _remap_pages(record, remap, removed, stamp, tag):
    """Pages… on the edit page: pages split, joined, moved or deleted. remap = {"old page": [[new page,
    x from, x to, dx, dy], ...]} in old shown points: a mark whose middle is in [from, to) goes to that new
    page, moved by (-dx, -dy) (nearest slice if it's just outside them all); a page with no slices was
    deleted and its marks go. -> whether anything changed"""
    new_pages, changed = {}, False
    for key, ops in (record.get("pages") or {}).items():
        if not isinstance(ops, list):
            continue
        parts = remap.get(str(key))
        if parts is None:
            new_pages.setdefault(str(key), []).extend(ops)
            continue
        for op in ops:
            if not parts:
                removed[str(op.get("id"))] = stamp
                changed = True
                continue
            try:
                x = _op_x(op)
                part = next((p for p in parts if float(p[1]) <= x < float(p[2])), None) or \
                    min(parts, key=lambda p: min(abs(x - float(p[1])), abs(x - float(p[2]))))
                page, dx, dy = str(int(part[0])), float(part[3]), float(part[4])
            except (KeyError, TypeError, ValueError, IndexError):
                new_pages.setdefault(str(key), []).append(op)
                continue
            if page == str(key) and abs(dx) < 0.01 and abs(dy) < 0.01:
                n = op
            else:
                n = _shifted(op, dx, dy, tag)
                removed[str(op.get("id"))] = stamp
                changed = True
            new_pages.setdefault(page, []).append(n)
    record["pages"] = new_pages
    return changed


def shift_annotations(view, folder, filename, offsets, size=None, digest=None):
    """Every player's annotations on one file move to match a new crop: on page n, a point (x, y) of the
    old page as shown is (x - dx, y - dy) on the new one, offsets = {"n": [dx, dy]}; a sheet split into two
    pages and put back side by side has {"n": {"split": x, "parts": [[dx, dy], [dx, dy]]}}: marks whose
    middle is left of x take the first shift, the rest the second; a straightened page has {"n": {"rot": deg,
    "w", "h", "W", "H"}} (turned deg clockwise round its middle, grown from w x h to W x H). Each moved
    mark gets a new id and the old id is marked removed, so Kobos swap them at their next sync.
    The record's music fingerprint becomes the new file's (the annotations now fit it). -> records changed"""
    from .annotations import now_iso
    stem = filename[:-4].lower()
    tag = "c" + format(int(__import__("time").time()), "x")
    changed = 0
    for e in view.store.list_files(ANNOTATIONS):
        bits = e.path[len(ANNOTATIONS) + 1:].split("/")
        if len(bits) != 3 or workbook.norm_folder(bits[1]) != folder:
            continue
        fname = bits[2]
        suffix = ".cleared.json" if fname.endswith(".cleared.json") else ".json"
        if fname[: -len(suffix)].lower() != stem:
            continue
        try:
            record = json.loads(view.store.read(e.path))
        except (NotFound, ValueError):
            continue
        stamp = now_iso()
        removed = record.setdefault("removed", {})
        moved = False
        if isinstance(offsets.get("remap"), dict):
            moved = _remap_pages(record, offsets["remap"], removed, stamp, tag)
        for key, ops in ({} if "remap" in offsets else (record.get("pages") or {})).items():
            off = offsets.get(str(key))
            if not off or not isinstance(ops, list):
                continue
            if not isinstance(off, dict):
                dx, dy = float(off[0]), float(off[1])
                if abs(dx) < 0.01 and abs(dy) < 0.01:
                    continue
            new_ops = []
            for op in ops:
                try:
                    if isinstance(off, dict) and "rot" in off:
                        n = _shifted(op, 0, 0, tag, _turner(off))
                    elif isinstance(off, dict):
                        # a split sheet: marks left of the line go with the left page, the rest the right
                        part = off["parts"][0 if _op_x(op) < float(off["split"]) else 1]
                        n = _shifted(op, float(part[0]), float(part[1]), tag)
                    else:
                        n = _shifted(op, dx, dy, tag)
                except (KeyError, TypeError, ValueError, IndexError, ZeroDivisionError):
                    n = op
                if n is not op:
                    removed[str(op.get("id"))] = stamp
                new_ops.append(n)
            record["pages"][key] = new_ops
            moved = True
        if size is not None and digest:
            record["size"], record["hash"] = int(size), str(digest)
            moved = True
        if moved:
            record["updated"] = stamp
            view.store.write(e.path, json.dumps(record, ensure_ascii=False, separators=(",", ":")))
            changed += 1
    return changed


def file_bytes(view, piece_title, path):
    """One of a piece's files (the crop screen reads it through the website: no Dropbox CORS)."""
    piece = find_piece(view, piece_title)
    f = next((f for f in (piece or {}).get("files", []) if f["path"].lower() == str(path).lower()), None)
    if f is None:
        raise LibraryError("That file isn't in the library any more.")
    return _store(view, f["storage"]).read(f["path"])


def delete_file(view, piece_title, path):
    """Delete one of a piece's files (the edit page's Delete)."""
    piece = find_piece(view, piece_title)
    f = next((f for f in (piece or {}).get("files", []) if f["path"].lower() == str(path).lower()), None)
    if f is None:
        raise LibraryError("That file isn't in the library any more.")
    _store(view, f["storage"]).delete(f["path"])
    _forget(view)
    keepsafe.release(view, {f["folder"]})
    return f


def rename_file(view, piece_title, path, new_part):
    """The edit page's Rename…: one file's part words ("Piece - 05 - Perc" -> "Piece - 05 - Percussion");
    the piece name and number stay. Players' annotations follow. -> {name, new, annotations}"""
    piece = find_piece(view, piece_title)
    if not piece or not any(f["path"].lower() == str(path).lower() for f in piece["files"]):
        raise LibraryError("That file isn't in the library any more.")
    files, _odd = music_files(view)
    f = next((f for f in files if f["path"].lower() == str(path).lower()), None)
    if f is None:
        raise LibraryError("That file isn't in the library any more.")
    label = clean_part_label(new_part)
    new = Setlist.music_name(f["piece"], f["num"], label)
    if new == f["name"]:
        raise LibraryError("That's its name already.")
    if Setlist.split_music_name(new)[2] != label:
        raise LibraryError('A part name can\'t contain " - " followed by a number and " - ".')
    dst = f"{MUSIC}/{f['folder_name']}/{new}"
    if new.lower() != f["name"].lower() and any(g["folder"] == f["folder"] and g["name"].lower() == new.lower() for g in files):
        raise LibraryError(f"Folder {f['folder']} already has a file called {new}.")
    store = _store(view, f["storage"])
    if new.lower() == f["name"].lower():
        # only capitals change: some stores ignore case, so go round by another name
        tmp = dst + ".renaming"
        store.move(f["path"], tmp)
        store.move(tmp, dst)
    else:
        store.move(f["path"], dst)
    _forget(view)
    moved = move_annotations(view, [(f["folder"], f["name"], new)])
    return {"name": f["name"], "new": new, "annotations": moved}


def proxy_upload(view, storage, path, data):
    """Fallback when the browser can't reach Dropbox's upload link: the website writes the file
    (only paths a prepare() could have made, never over an existing file)."""
    path = "/" + str(path or "").lstrip("/")
    if not path.startswith(MUSIC + "/") or ".." in path \
            or not path.lower().endswith((".pdf", ".pdf" + UPLOADING)) or path.count("/") > 3:
        raise LibraryError("Not a library file.")
    if not data or len(data) > MAX_UPLOAD:
        raise LibraryError("Empty or too big.")
    store = _store(view, int(storage))
    if _exists(store, path):
        raise LibraryError(f"{path.rsplit('/', 1)[-1]} is already there.")
    store.write(path, data)


def finished(view):
    _forget(view)


# ---------------------------------------------------------------------------
# A part's folder given a new number (15 Nov): the Change folder number page
# ---------------------------------------------------------------------------

def folder_change_check(view, old, new):
    """(old, new) tidied, or LibraryError saying why not."""
    _none_unfinished(view)
    old, new = workbook.norm_folder(old), workbook.norm_folder(new)
    parts = {p["folder"] for p in view.settings()["parts"]}
    busy = view.ens.get("busy")
    resuming = isinstance(busy, dict) and busy.get("from") == old and busy.get("to") == new
    if not new:
        raise LibraryError("Type the new folder number.")
    if not re.fullmatch(r"[A-Za-z0-9 _\-]{1,30}", new):
        raise LibraryError("A folder number can only have letters, numbers, spaces, - and _.")
    if new == old:
        raise LibraryError("That's the number it has already.")
    if resuming:
        return old, new
    if old not in parts:
        raise LibraryError(f"Folder {old} isn't one of the parts.")
    if new in parts:
        raise LibraryError(f"Folder {new} is already a part. Give it a free number.")
    if any(workbook.norm_folder(n) == new for n in music_folder_names(view)):
        raise LibraryError(f"There's already a folder {new} in Music. Give it a free number, or sort that folder out first.")
    return old, new


def change_folder(view, old, new, by=""):
    """Give part folder `old` the number `new` everywhere: the Music folder in every storage, players'
    annotations, the Parts sheet (row and Also include), and the rename log so Kobos follow. Kobos are
    kept off the ensemble while it happens (ens["busy"]). Safe to run again if it stopped half way.
    Returns a summary dict."""
    from . import renames
    old, new = folder_change_check(view, old, new)
    from . import site as site_mod
    site_mod.update_ensemble(view.id, busy={"kind": "folder", "from": old, "to": new, "since": int(time.time())})
    summary = {"from": old, "to": new, "storages": 0, "annotations": 0}
    try:
        # 1. The Music folder, in each storage that has it ("5" or "05": as written there)
        for n, store in view.music.stores:
            names = set()
            for e in store.list_files(MUSIC):
                rel = e.path[len(MUSIC) + 1:] if e.path.lower().startswith(MUSIC.lower() + "/") else ""
                if "/" in rel:
                    names.add(rel.split("/", 1)[0])
            for name in names:
                if workbook.norm_folder(name) == old:
                    store.move(f"{MUSIC}/{name}", f"{MUSIC}/{new}")
                    summary["storages"] += 1
        _forget(view)
        # 2. Players' annotations: /Annotations/<player>/<old>/… → <new>, each record's num too
        emptied = set()
        for e in view.store.list_files(ANNOTATIONS):
            bits = e.path[len(ANNOTATIONS) + 1:].split("/")
            if len(bits) != 3 or workbook.norm_folder(bits[1]) != old:
                continue
            try:
                record = json.loads(view.store.read(e.path))
            except (NotFound, ValueError):
                continue
            if isinstance(record, dict):
                record["num"] = new
            view.store.write(f"{ANNOTATIONS}/{bits[0]}/{new}/{bits[2]}",
                             json.dumps(record, ensure_ascii=False, separators=(",", ":")))
            view.store.delete(e.path)
            emptied.add(f"{ANNOTATIONS}/{bits[0]}/{bits[1]}")
            summary["annotations"] += 1
        for folder in emptied:          # the old, now empty, folders (only if nothing else is in them)
            try:
                if not view.store.list_files(folder):
                    view.store.delete(folder)
            except (NotFound, StoreError):
                pass
        # 3. The Parts sheet
        data = view.store.read(workbook.ENSEMBLE_FILE)
        if old in {p["folder"] for p in view.settings()["parts"]}:
            view.store.write(workbook.ENSEMBLE_FILE, workbook.renumber_part(data, old, new))
        view._settings = None
        view._library = None
        # 4. The rename log (Kobos follow it), once
        if not any(r["kind"] == "folder" and r.get("ensemble") == view.id and r["from"] == old and r["to"] == new
                   for r in renames.load(fresh=True)):
            renames.add("folder", old, new, ensemble=view.id, by=by)
    except Exception:
        raise                     # ens["busy"] stays: the page offers to finish the change
    site_mod.update_ensemble(view.id, busy=None)
    return summary


# ---------------------------------------------------------------------------
# Download a piece: every part's file in one PDF, in folder order (Manage music → Pieces → Download…)
# ---------------------------------------------------------------------------

def _folder_order(folder):
    f = str(folder)
    return (0, int(f), f) if f.isdigit() else (1, 0, f.lower())


def piece_annotations(view, piece):
    """{(folder key, file name): [(player, record)]} for every player's record of the piece's files with at
    least one annotation, players A-Z."""
    want = {(f["folder"], f["name"][:-4].lower()): f["name"] for f in piece["files"]}
    out = {}
    for e in view.store.list_files(ANNOTATIONS):
        bits = e.path[len(ANNOTATIONS) + 1:].split("/")
        if len(bits) != 3 or not bits[2].endswith(".json") or bits[2].endswith(".cleared.json"):
            continue
        player, folder, fname = bits
        name = want.get((workbook.norm_folder(folder), fname[:-5].lower()))
        if not name:
            continue
        try:
            record = json.loads(view.store.read(e.path))
        except (NotFound, StoreError, ValueError):
            continue
        if any(isinstance(ops, list) and ops for ops in (record.get("pages") or {}).values()):
            out.setdefault((workbook.norm_folder(folder), name), []).append((record.get("player") or player, record))
    for v in out.values():
        v.sort(key=lambda pr: pr[0].lower())
    return out


def piece_plan(view, title, with_annotations=False):
    """What the browser needs to put a piece's PDF together itself (static/part_build.js), so the music
    never passes through the website: {title, name, files [{path, file, size, hash, label, copies [{label,
    overlays {page index: overlay index}}]}], overlay (PDF bytes of the annotation overlays, drawn as
    build.browser_pages draws them), overlay_side}. Same order and bookmarks as piece_pdf."""
    import io
    from pypdf import PdfWriter
    from . import build
    piece = find_piece(view, title)
    if not piece:
        raise LibraryError("That piece isn't in the library any more.")
    names = {p["folder"]: p["name"] for p in view.settings()["parts"]}
    notes = piece_annotations(view, piece) if with_annotations else {}
    files = sorted(piece["files"], key=lambda f: (_folder_order(f["folder"]), f["name"].lower()))
    several = {}
    for f in files:
        several[f["folder"]] = several.get(f["folder"], 0) + 1
    writer, out = PdfWriter(), []
    for f in files:
        label = f"{f['folder']} {names.get(f['folder']) or f.get('part') or ''}".strip()
        if several[f["folder"]] > 1 and f.get("part"):
            label += f" · {f['part']}"
        copies = []
        for who, rec in notes.get((f["folder"], f["name"]), []):
            overlays = {}
            for key, ops in sorted((rec.get("pages") or {}).items(), key=lambda kv: str(kv[0])):
                try:
                    j = int(key) - 1
                except (TypeError, ValueError):
                    continue
                if j >= 0 and isinstance(ops, list) and ops:
                    writer.add_page(build._annotations_overlay(ops, build.OVERLAY_SIDE, build.OVERLAY_SIDE))
                    overlays[j] = len(writer.pages) - 1
            copies.append({"label": f"{label} · {who}'s annotations", "overlays": overlays})
        out.append({"path": f["path"], "file": f["name"], "size": f.get("size"), "hash": f.get("hash"),
                    "label": label, "copies": copies})
    buf = io.BytesIO()
    writer.write(buf)
    name = safe_name(piece["title"]) + (" (all parts, with annotations)" if with_annotations else " (all parts)") + ".pdf"
    return {"title": piece["title"], "name": name, "files": out, "overlay": buf.getvalue(),
            "overlay_side": build.OVERLAY_SIDE}


def piece_pdf(view, title, with_annotations=False):
    """One PDF of the piece: every file in folder order (then by name), a bookmark each; with
    with_annotations, each file is followed by a copy per player who has annotated it, the annotations
    printed on (bookmark "… · <name>'s annotations"). -> (bytes, file name)"""
    import io
    from pypdf import PdfReader, PdfWriter
    from . import build
    piece = find_piece(view, title)
    if not piece:
        raise LibraryError("That piece isn't in the library any more.")
    names = {p["folder"]: p["name"] for p in view.settings()["parts"]}
    notes = piece_annotations(view, piece) if with_annotations else {}
    writer = PdfWriter()
    files = sorted(piece["files"], key=lambda f: (_folder_order(f["folder"]), f["name"].lower()))
    several = {}
    for f in files:
        several[f["folder"]] = several.get(f["folder"], 0) + 1
    for f in files:
        try:
            data = view.music.read(f["path"])
        except (NotFound, StoreError) as e:
            raise LibraryError(f"Couldn't read {f['name']}: {e}")
        label = f"{f['folder']} {names.get(f['folder']) or f.get('part') or ''}".strip()
        if several[f["folder"]] > 1 and f.get("part"):
            label += f" · {f['part']}"
        copies = [(label, None)] + [(f"{label} · {who}'s annotations", rec) for who, rec in notes.get((f["folder"], f["name"]), [])]
        for text, rec in copies:
            try:
                reader = PdfReader(io.BytesIO(data))
                if reader.is_encrypted:
                    reader.decrypt("")
            except Exception as e:
                raise LibraryError(f"Couldn't read {f['name']}: {e}")
            start = len(writer.pages)
            pages = (rec or {}).get("pages") or {}
            for j, pg in enumerate(reader.pages):
                ops = pages.get(str(j + 1))
                pg = writer.add_page(pg)
                if isinstance(ops, list) and ops:
                    build.add_annotations(pg, ops)
            if len(writer.pages) > start:
                writer.add_outline_item(title=text, page_number=start)
    if not writer.pages:
        raise LibraryError("The piece has no pages to put in a PDF.")
    writer.add_metadata({"/Title": piece["title"], "/Producer": "Band Music Manager"})
    buf = io.BytesIO()
    writer.write(buf)
    name = safe_name(piece["title"]) + (" (all parts, with annotations)" if with_annotations else " (all parts)") + ".pdf"
    return buf.getvalue(), name
