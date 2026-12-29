"""The ensemble settings editor (admin): Ensemble Settings.xlsx's Ensemble, Parts and Videos sheets as a
web page, written back into the same workbook (workbook.write_ensemble_settings), so Excel keeps
working for anyone who prefers it.

Tidy on the website, free in Excel (John, 10 Nov): on this page a new player column can only be
someone on the site names list (the full band); names already in the workbook that aren't on the
list (typed in Excel, perhaps on purpose) are kept as they are, marked, and can be removed.

Two people editing at once: the page carries a fingerprint of the workbook it was made from, and
saving is refused if the file has changed since (in Excel, Dropbox, or another browser).
"""

import hashlib

from . import workbook
from .ensemble import site_names
from .storage import NotFound


class EditError(Exception):
    pass


def _fingerprint(data):
    return hashlib.sha256(data).hexdigest()[:24]


def _read(view):
    try:
        data = view.store.read(workbook.ENSEMBLE_FILE)
    except NotFound:
        raise EditError("This ensemble has no Ensemble Settings.xlsx: see Things to fix.")
    if view.settings()["missing"]:
        raise EditError(view.settings()["why"])
    return data


def state(view):
    """What the page shows: {settings, rev, names (site list), extra (sheet names not on it),
    music_folders, next_folder}."""
    from . import library
    data = _read(view)
    s = workbook.read_ensemble(data)
    names = site_names()
    on_list = {n.lower() for n in names}
    return {
        "name": s["name"], "allow_downloads": s["allow_downloads"], "lead": s["lead"],
        "players": s["players"],
        "parts": [{"folder": p["folder"], "was": p["folder"], "name": p["name"], "all": bool(p.get("all")),
                   "include": list(p.get("include") or []), "players": list(p.get("players") or [])}
                  for p in s["parts"]],
        "rev": _fingerprint(data),
        "names": names,
        "extra": [n for n in s["players"] if n.lower() not in on_list],
        "music_folders": library.music_folder_names(view),
        "next_folder": library.next_folder(view),
        "problems": s.get("problems") or [],
        "videos": _video_rows(view, s["videos"]),
    }


def _video_rows(view, videos):
    """The Videos sheet as the page shows it: every piece in the music (A-Z), then rows for
    pieces that aren't in the music (kept, marked)."""
    rows, seen = [], set()
    for key, title in view.pieces_sorted():
        v = videos.get(key) or {}
        rows.append({"piece": title, "link": v.get("link", ""), "length": workbook.fmt_length(v.get("length")),
                     "notes": v.get("notes", ""), "music": True})
        seen.add(key)
    for key, v in videos.items():
        if key not in seen:
            rows.append({"piece": v["piece"], "link": v.get("link", ""), "length": workbook.fmt_length(v.get("length")),
                         "notes": v.get("notes", ""), "music": False})
    return rows


def _clean_videos(raw):
    """The page's video rows -> rows for workbook.write_videos (empty rows dropped)."""
    out, seen = [], set()
    for v in raw:
        piece = " ".join(str(v.get("piece") or "").split())
        if not piece or workbook.piece_key(piece) in seen:
            continue
        link = str(v.get("link") or "").strip()
        notes = str(v.get("notes") or "").strip()
        text = str(v.get("length") or "").strip()
        length = None
        if text:
            length = workbook.parse_length(text)
            if not length:
                raise EditError(f"The length for {piece} (“{text}”) should look like 3:25 (minutes:seconds).")
        if link or length or notes:
            seen.add(workbook.piece_key(piece))
            out.append({"piece": piece, "link": link, "length": length, "notes": notes})
    return out


def save(view, payload, rev):
    """Check the page's settings and write them. Returns a sentence saying what was saved."""
    data = _read(view)
    current = workbook.read_ensemble(data)
    if _fingerprint(data) != rev:
        raise EditError("Ensemble Settings.xlsx has changed since this page was opened (in Excel, in "
                        "Dropbox, or on another page), so nothing was saved. Open the settings again to "
                        "see the changes, then make yours.")
    names = site_names()
    by_lower = {n.lower(): n for n in names}
    kept = {n.lower(): n for n in current["players"]}      # already in the workbook: kept as they are

    name = " ".join(str(payload.get("name") or "").split())
    if not name:
        raise EditError("Give the ensemble a name.")
    lead = " ".join(str(payload.get("lead") or "").split())

    players, seen = [], set()
    for raw in payload.get("players") or []:
        n = " ".join(str(raw or "").split())
        low = n.lower()
        if not n or low in seen:
            continue
        if low in by_lower:
            n = by_lower[low]                  # the names list's own spelling
        elif low in kept:
            n = kept[low]                      # typed in Excel: kept, as it was
        else:
            raise EditError(f"{n} isn't on the band's names list. Add them there first (Site Settings.xlsx), "
                            "then add them here.")
        seen.add(low)
        players.append(n)
    allowed_cols = {n.lower(): n for n in players}

    parts, folders = [], set()
    for p in payload.get("parts") or []:
        folder = workbook.norm_folder(str(p.get("folder") or "").strip())
        pname = " ".join(str(p.get("name") or "").split())
        if not folder and not pname:
            continue
        if not folder:
            raise EditError(f"“{pname}” needs a folder.")
        if not pname:
            raise EditError(f"Folder {folder} needs a part name.")
        was = workbook.norm_folder(str(p.get("was") or "").strip())
        if was and folder != was:
            # (15 Nov) an existing part's folder number only changes on the Change folder number page,
            # which moves its music and annotations too
            raise EditError(f"Folder {was}'s number can't be changed here: use Change folder number, which moves "
                            "its music and players' annotations as well.")
        if folder in folders:
            raise EditError(f"Folder {folder} is on the list twice.")
        folders.add(folder)
        who = []
        for n in p.get("players") or []:
            col = allowed_cols.get(str(n).lower())
            if col and col not in who:
                who.append(col)
        parts.append({"folder": folder, "name": pname, "all": bool(p.get("all")),
                      "include": [workbook.norm_folder(str(f)) for f in p.get("include") or []], "players": who})
    for p in parts:
        p["include"] = [f for f in dict.fromkeys(p["include"]) if f and f != p["folder"]]
        bad = [f for f in p["include"] if f not in folders]
        if bad:
            raise EditError(f"{p['name']} includes folder {', '.join(bad)}, which isn't one of the parts.")
    if not parts:
        raise EditError("Keep at least one part.")

    videos = _clean_videos(payload["videos"]) if isinstance(payload.get("videos"), list) else None
    out = workbook.write_ensemble_settings(data, {
        "name": name, "allow_downloads": bool(payload.get("allow_downloads")), "lead": lead,
        "players": players, "parts": parts, "videos": videos})
    view.store.write(workbook.ENSEMBLE_FILE, out)
    view._settings = None
    view._library = None
    said = f"Saved: {len(parts)} part{'s' if len(parts) != 1 else ''}, {len(players)} player{'s' if len(players) != 1 else ''}"
    if videos is not None:
        said += f", {sum(1 for v in videos if v['link'])} video link{'s' if sum(1 for v in videos if v['link']) != 1 else ''}"
    return said + "."


def youtube_lengths(links):
    """{link: "m:ss"} for the YouTube links YouTube knows (the editor's Get length buttons), and
    the links it couldn't read."""
    from . import youtube
    ids = {link: youtube.video_id(link) for link in links if str(link or "").strip()}
    found = youtube.video_lengths([v for v in ids.values() if v])
    lengths = {link: workbook.fmt_length(found[v]) for link, v in ids.items() if v and v in found}
    return lengths, [link for link in ids if link not in lengths]


def save_videos(view, changes):
    """Change some pieces' rows on the Videos sheet, leaving the rest (and every other sheet) as they
    are: changes = [{piece, link, length ("m:ss" or ""), notes}]; a row left empty is taken off.
    Used by the Pieces list (one row at a time) and its "missing lengths" button. -> rows changed"""
    from openpyxl import load_workbook
    import io
    data = _read(view)
    current = workbook.read_ensemble(data)["videos"]
    rows = {k: {"piece": v["piece"], "link": v.get("link", ""), "length": v.get("length"),
                "notes": v.get("notes", "")} for k, v in current.items()}
    order = list(rows)
    for row in _clean_videos([dict(c, piece=c.get("piece")) for c in changes if str(c.get("piece") or "").strip()]):
        k = workbook.piece_key(row["piece"])
        if k not in rows:
            order.append(k)
        rows[k] = row
    # rows emptied on purpose come out of _clean_videos missing: take them off the sheet
    for c in changes:
        piece = " ".join(str(c.get("piece") or "").split())
        if piece and not any(str(c.get(f) or "").strip() for f in ("link", "length", "notes")):
            rows.pop(workbook.piece_key(piece), None)
    wb = load_workbook(io.BytesIO(data))
    workbook.write_videos(wb, [rows[k] for k in order if k in rows])
    out = io.BytesIO()
    wb.save(out)
    view.store.write(workbook.ENSEMBLE_FILE, out.getvalue())
    view._settings = None
    return len(changes)
