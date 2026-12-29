"""The Excel workbooks: Site Settings.xlsx (settings folder) and Ensemble Settings.xlsx (each
ensemble's folder). Templates to download, and reading what people typed.

Excel quirks handled (both found in the older system):
  - a part folder typed as 01 may be stored as the number 1 -> "01";
  - a length typed as 3:12 is stored as 3 h 12 min -> read as 3 min 12 s.
"""

import datetime
import io
import re

from openpyxl import Workbook, load_workbook
from openpyxl.styles import Alignment, Font, PatternFill

HEAD = Font(bold=True)
HEAD_FILL = PatternFill("solid", fgColor="E7F1FB")
WRAP = Alignment(wrap_text=True, vertical="top")

ENSEMBLE_FILE = "/Ensemble Settings.xlsx"
SITE_FILE = "/Site Settings.xlsx"

TEST_NAME = "Band Test Account"
ALLOW_ALL = "Allow all"
ALLOW_ALL_WORDS = {"allow all", "all", "everyone", "all players"}
INCLUDE_HEAD = "Also include in builds"
INCLUDE_WORDS = ("also include", "also uses", "also use")
ALLOW_ALL_ROWS = 100   # rows of the Parts sheet that start with Allow all marked
TEST_NOTE = "For trying things out (a Kobo, annotating music). Delete this row when it's no longer needed."

TWO_KINDS_OF_NAMES = (
    "There are two kinds of names. The site names list (Site Settings.xlsx, kept by the site's "
    "admin) says who people are: it's the name a player picks on their Kobo, and it's who their "
    "annotations and games belong to. The names along the top of this workbook's Parts sheet only "
    "say who may have which part of this ensemble's music. Use exactly the same spelling as the "
    "site names list (capital letters don't matter). A name that isn't on the site list gets "
    "nothing, and the website lists it as \"not on the site list\" so it can be fixed."
)


def _head(ws, row, values):
    for i, v in enumerate(values, start=1):
        c = ws.cell(row=row, column=i, value=v)
        c.font = HEAD
        c.fill = HEAD_FILL


def _save(wb):
    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


def _text(v):
    if v is None:
        return ""
    if isinstance(v, float) and v.is_integer():
        v = int(v)
    return str(v).strip()


# ---------------------------------------------------------------------------
# Site Settings.xlsx
# ---------------------------------------------------------------------------

def site_template(names=(TEST_NAME,)):
    wb = Workbook()
    ws = wb.active
    ws.title = "Names"
    _head(ws, 1, ["Name", "Notes"])
    for i, n in enumerate(names, start=2):
        ws.cell(row=i, column=1, value=n)
        if n == TEST_NAME:
            ws.cell(row=i, column=2, value=TEST_NOTE)
    ws.column_dimensions["A"].width = 28
    ws.column_dimensions["B"].width = 50
    rm = wb.create_sheet("Read me")
    rm.column_dimensions["A"].width = 100
    lines = [
        "Site Settings: the site names list",
        "",
        "Names sheet: one person per row in column A. This is who people are on this site: the name a "
        "player picks on their Kobo (\"Who are you?\"), and who their annotations and games belong to.",
        "Column B is for your own notes and is ignored.",
        "",
        TWO_KINDS_OF_NAMES,
    ]
    for i, line in enumerate(lines, start=1):
        c = rm.cell(row=i, column=1, value=line)
        c.alignment = WRAP
    rm.cell(row=1, column=1).font = Font(bold=True, size=13)
    return _save(wb)


def read_site_names(data):
    wb = load_workbook(io.BytesIO(data), data_only=True, read_only=True)
    ws = wb["Names"] if "Names" in wb.sheetnames else wb.worksheets[0]
    names, seen = [], set()
    for i, row in enumerate(ws.iter_rows(values_only=True)):
        if not row:
            continue
        name = _text(row[0])
        if i == 0 and name.lower() == "name":
            continue
        if name and name.lower() not in seen:
            seen.add(name.lower())
            names.append(name)
    return names


# ---------------------------------------------------------------------------
# Ensemble Settings.xlsx
# ---------------------------------------------------------------------------

ENSEMBLE_ROWS = [
    ("Ensemble name", "", "Shown everywhere on the website and on Kobos (not taken from the Dropbox folder's name)."),
    ("Allow part downloads from the website", "Yes", "Yes or No: shows or hides the Download PDF buttons. It doesn't keep the music from band "
     "members: they still see it in Annotate and on their devices."),
    ("Lead's name", "", "Optional."),
]


def copy_names(source_data, target_ws, first_col=5):
    """Copy the names along the top of another ensemble's Parts sheet (the people columns) into
    a new Parts sheet, from column first_col. Only the names: no parts, no marks, so a new
    ensemble starts with everyone listed and nothing to delete. Returns the names copied."""
    try:
        src = load_workbook(io.BytesIO(source_data), data_only=True)
    except Exception:
        return []
    if "Parts" not in src.sheetnames:
        return []
    header = next(src["Parts"].iter_rows(min_row=1, max_row=1, values_only=True), ()) or ()
    names = []
    for v in list(header)[2:]:
        name = _text(v)
        if not name or name.startswith("(") or name.lower() in ALLOW_ALL_WORDS or name.lower().startswith(INCLUDE_WORDS):
            continue
        if name.lower() not in {n.lower() for n in names}:
            names.append(name)
    return write_names(names, target_ws, first_col)


def write_names(names, target_ws, first_col=5):
    """Put names along the top of a Parts sheet, from column first_col (replacing the examples)."""
    names = [n for n in (str(x).strip() for x in names or []) if n]
    if not names:
        return []
    for c in range(first_col, target_ws.max_column + 1):
        target_ws.cell(row=1, column=c).value = None
    for k, name in enumerate(names):
        c = target_ws.cell(row=1, column=first_col + k, value=name)
        c.font, c.fill = HEAD, HEAD_FILL
    return names


def ensemble_template(name="", parts_from=None, names=None):
    """A new Ensemble Settings.xlsx. names = the site names list, put along the top of the Parts
    sheet as a starting point (parts_from = another ensemble's workbook whose people columns are
    copied instead); the parts start as one example row (folder 01). Just a copy: later changes
    aren't shared."""
    wb = Workbook()
    ws = wb.active
    ws.title = "Ensemble"
    _head(ws, 1, ["Setting", "Value", "About it"])
    for i, (k, v, about) in enumerate(ENSEMBLE_ROWS, start=2):
        ws.cell(row=i, column=1, value=k)
        ws.cell(row=i, column=2, value=(name if k == "Ensemble name" else v))
        ws.cell(row=i, column=3, value=about)
    ws.column_dimensions["A"].width = 38
    ws.column_dimensions["B"].width = 30
    ws.column_dimensions["C"].width = 70

    ps = wb.create_sheet("Parts")
    _head(ps, 1, ["Folder", "Part name", ALLOW_ALL, INCLUDE_HEAD, "(a name)", "(another name)"])
    ps.cell(row=2, column=1, value="01")
    ps.cell(row=2, column=2, value="Example Part Name")
    # Allow all is filled in ready: a part typed on any of these rows goes to everyone unless
    # its x is deleted. Rows without a folder are ignored.
    for r in range(2, 2 + ALLOW_ALL_ROWS):
        ps.cell(row=r, column=3, value="x")
    ps.column_dimensions["A"].width = 10
    ps.column_dimensions["B"].width = 26
    for col in "CDEFGH":
        ps.column_dimensions[col].width = 16

    vs = wb.create_sheet("Videos")
    _head(vs, 1, ["Piece", "YouTube link", "Length", "Notes"])
    vs.column_dimensions["A"].width = 34
    vs.column_dimensions["B"].width = 44
    vs.column_dimensions["C"].width = 10
    vs.column_dimensions["D"].width = 40

    if names:
        write_names(names, ps)
    elif parts_from:
        copy_names(parts_from, ps)

    rm = wb.create_sheet("Read me")
    rm.column_dimensions["A"].width = 100
    lines = [
        ("How to fill in this workbook", True),
        ("", False),
        ("Ensemble sheet", True),
        ("Type the ensemble's name, whether band members may download parts from the website (Yes or No), "
         "and optionally the lead's name, in the Value column.", False),
        ("", False),
        ("Parts sheet", True),
        ("One row per part. Folder = the name of the part's folder inside this Dropbox folder's Music "
         "folder (e.g. 01, 02 ... or any name). Part name = what players see, e.g. Solo Cornet.", False),
        ("Along the top, after Allow all: one column per person. Put any mark (x, Y, 1 ...) in a "
         "person's column on a part's row = they may have that part.", False),
        ("Also include in builds (column D): fill it in on the row of the part that should RECEIVE "
         "the extra music, with the folder(s) it should take music FROM. The folder named in the cell "
         "is not changed.", False),
        ("Example: folder 18 is Snare Drum and folder 19 is All Percussion. On the 19 row, type 18 in "
         "Also include in builds. Then the All Percussion setlists contain the snare music too, but the "
         "snare music is stored only once, in Music/18. The Snare Drum setlists stay as they are. "
         "To take music from two folders, type them both: 18, 17. If a piece has files in both "
         "folders, all of them are used: the included folder's (18) first, then the part's own (19). "
         "The same file in both folders is used once.", False),
        ("Allow all (column C): a mark there = everyone on the site names list may have that part. "
         "It comes already filled in, so for a full band there's nothing to do. To choose who may "
         "have a part instead, delete the x on that part's row and mark the name columns.", False),
        ("", False),
        ("Two kinds of names", True),
        (TWO_KINDS_OF_NAMES, False),
        ("", False),
        ("Videos sheet (optional)", True),
        ("Piece = the piece's name as its PDFs are named (everything before \" - NN - \"). YouTube link, Length "
         "(m:ss, e.g. 3:12) and Notes are optional.", False),
        ("", False),
        ("Music", True),
        ("Every music file must be named Piece - NN - Part.pdf, with a space, a dash and a space on "
         "both sides of the number, e.g. \"Slaidburn - 05 - Solo Cornet.pdf\". The piece is everything "
         "before \" - NN - \" (so \"Glorious Victory - Kingston - 01 - Soprano.pdf\" is the piece "
         "Glorious Victory - Kingston). Spell it the same way in every part's folder. A file named "
         "any other way isn't used: the website lists it under Things to fix.", False),
        ("The folder a file is in decides which part gets it, not the number in its name: put each "
         "part's PDFs in Music/<Folder>/ (the Folder column of the Parts sheet), and use that folder's "
         "number as NN. A folder may hold several files for one piece (e.g. Bass Drum and Cymbals in a "
         "percussion folder): all of them go into that part's setlists, in file-name order. Folders "
         "that aren't on the Parts sheet (e.g. a videos folder) are ignored.", False),
    ]
    for i, (line, bold) in enumerate(lines, start=1):
        c = rm.cell(row=i, column=1, value=line)
        c.alignment = WRAP
        if bold:
            c.font = Font(bold=True, size=13 if i == 1 else 11)
    return _save(wb)


def norm_folder(value):
    """01, 1, 1.0 -> '01'; other names kept as typed."""
    if isinstance(value, (int, float)) and float(value).is_integer():
        return f"{int(value):02d}"
    text = _text(value)
    if text.isdigit():
        return text.zfill(2)
    return text


def parse_length(value, number_format=""):
    """Seconds, or None. Excel stores a typed 3:12 as 3 h 12 min; read that as 3 min 12 s. A typed 0:45 is stored
    the same as 0:45:00: the cell's number format (no seconds in it) says it was meant as 45 s."""
    if (isinstance(value, (datetime.time, datetime.datetime, datetime.timedelta)) and "h" in number_format.lower()
            and "s" not in number_format.lower()):
        t = value.time() if isinstance(value, datetime.datetime) else value
        minutes = int(t.total_seconds()) // 60 if isinstance(t, datetime.timedelta) else t.hour * 60 + t.minute
        if minutes < 60:
            return minutes or None
    if value is None or value == "":
        return None
    if isinstance(value, datetime.datetime):
        value = value.time()
    if isinstance(value, datetime.time):
        h, m, s = value.hour, value.minute, value.second
        if h and not s:
            return h * 60 + m
        return h * 3600 + m * 60 + s
    if isinstance(value, datetime.timedelta):
        total = int(value.total_seconds())
        h, rem = divmod(total, 3600)
        m, s = divmod(rem, 60)
        if h and not s:
            return h * 60 + m
        return total
    if isinstance(value, (int, float)):
        total = round(float(value) * 86400)  # Excel days
        h, rem = divmod(total, 3600)
        m, s = divmod(rem, 60)
        if h and not s:
            return h * 60 + m
        return total
    text = _text(value)
    parts = text.split(":")
    try:
        nums = [int(p) for p in parts]
    except ValueError:
        return None
    if len(nums) == 2:
        return nums[0] * 60 + nums[1]
    if len(nums) == 3:
        return nums[0] * 3600 + nums[1] * 60 + nums[2]
    return None


def fmt_length(seconds):
    if seconds is None:
        return ""
    m, s = divmod(int(seconds), 60)
    if m >= 60:
        h, m = divmod(m, 60)
        return f"{h}:{m:02d}:{s:02d}"
    return f"{m}:{s:02d}"


def piece_key(name):
    return " ".join(str(name).lower().split())


def _yes(value):
    return _text(value).lower() in ("yes", "y", "true", "1", "x")


def read_ensemble(data):
    """Everything in Ensemble Settings.xlsx, plus a list of problems found."""
    out = {"name": "", "allow_downloads": False, "lead": "", "parts": [], "players": [],
           "videos": {}, "problems": []}
    wb = load_workbook(io.BytesIO(data), data_only=True)

    if "Ensemble" in wb.sheetnames:
        for row in wb["Ensemble"].iter_rows(values_only=True):
            if not row or row[0] is None:
                continue
            key = _text(row[0]).lower()
            val = row[1] if len(row) > 1 else None
            if key.startswith("ensemble name"):
                out["name"] = _text(val)
            elif key.startswith("allow"):
                out["allow_downloads"] = _yes(val)
            elif key.startswith("lead"):
                out["lead"] = _text(val)
    else:
        out["problems"].append("There's no Ensemble sheet.")

    if "Parts" in wb.sheetnames:
        rows = list(wb["Parts"].iter_rows(values_only=True))
        header = list(rows[0]) if rows else []
        people, all_cols, include_col = [], [], None
        for col in range(2, len(header)):
            name = _text(header[col])
            if name.lower() in ALLOW_ALL_WORDS:
                all_cols.append(col)
            elif name.lower().startswith(INCLUDE_WORDS):
                include_col = col
            elif name and not name.startswith("("):
                people.append((col, name))
        out["players"] = [n for _c, n in people]
        seen = set()
        for row in rows[1:]:
            if not row or row[0] is None or _text(row[0]) == "":
                continue
            folder = norm_folder(row[0])
            pname = _text(row[1]) if len(row) > 1 else ""
            if pname.startswith("("):
                pname = ""
            if folder in seen:
                out["problems"].append(f"Folder {folder} is listed twice on the Parts sheet.")
                continue
            seen.add(folder)
            allowed = [n for c, n in people if c < len(row) and _text(row[c]) != ""]
            everyone = any(c < len(row) and _text(row[c]) != "" for c in all_cols)
            include = []
            if include_col is not None and include_col < len(row) and row[include_col] is not None:
                raw = row[include_col]
                bits = [raw] if isinstance(raw, (int, float)) else re.split(r"[,;/\s]+", _text(raw))
                for b in bits:
                    f = norm_folder(b)
                    if f and f != folder and f not in include:
                        include.append(f)
            out["parts"].append({"folder": folder, "name": pname or f"Part {folder}", "players": allowed,
                                 "all": everyone, "include": include})
        if not out["parts"]:
            out["problems"].append("The Parts sheet has no parts yet.")
        listed = {p["folder"] for p in out["parts"]}
        for p in out["parts"]:
            for f in p["include"]:
                if f not in listed:
                    out["problems"].append(f"Part {p['folder']} ({p['name']}) includes folder {f}, "
                                           "which isn't on the Parts sheet.")
    else:
        out["problems"].append("There's no Parts sheet.")

    if "Videos" in wb.sheetnames:
        cells = list(wb["Videos"].iter_rows())
        rows = [[c.value for c in r] for r in cells]
        if rows:
            head = [_text(h).lower() for h in rows[0]]

            def col(word):
                for i, h in enumerate(head):
                    if h.startswith(word):
                        return i
                return None
            ci, cl, cn, cnotes = col("piece"), col("youtube"), col("length"), col("notes")
            for r, row in enumerate(rows[1:], start=1):
                if ci is None or ci >= len(row) or not _text(row[ci]):
                    continue
                piece = _text(row[ci])
                out["videos"][piece_key(piece)] = {
                    "piece": piece,
                    "link": _text(row[cl]) if cl is not None and cl < len(row) else "",
                    "length": parse_length(row[cn], cells[r][cn].number_format or "") if cn is not None and cn < len(row) else None,
                    "notes": _text(row[cnotes]) if cnotes is not None and cnotes < len(row) else "",
                }

    if not out["name"]:
        out["problems"].append("The ensemble's name is empty (Ensemble sheet).")
    return out


# ---------------------------------------------------------------------------
# Small edits made by the "Fix" buttons on an ensemble's page (admin). Each takes the
# workbook's bytes and returns the changed bytes; everything else in the workbook is kept as
# openpyxl reads it (formulas stay formulas).
# ---------------------------------------------------------------------------

def write_site_names(data, names):
    """The site names list replaced by `names` (Names sheet, column A, in this order). Each name
    keeps its Notes (column B) when it was there before (capitals ignored); the header row and the
    other sheets are left as they are."""
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Names"] if "Names" in wb.sheetnames else wb.worksheets[0]
    start = 2 if _text(ws.cell(row=1, column=1).value).lower() == "name" else 1
    notes = {}
    for r in range(start, ws.max_row + 1):
        n = _text(ws.cell(row=r, column=1).value)
        if n and n.lower() not in notes:
            notes[n.lower()] = ws.cell(row=r, column=2).value
        ws.cell(row=r, column=1).value = None
        ws.cell(row=r, column=2).value = None
    for i, n in enumerate(names):
        ws.cell(row=start + i, column=1, value=n)
        if notes.get(n.lower()) is not None:
            ws.cell(row=start + i, column=2, value=notes[n.lower()])
    return _save(wb)


def add_site_name(data, name):
    """Add a name to the bottom of the site names list (Names sheet, column A)."""
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Names"] if "Names" in wb.sheetnames else wb.worksheets[0]
    last = 1
    for r in range(1, ws.max_row + 1):
        if _text(ws.cell(row=r, column=1).value):
            last = r
    ws.cell(row=last + 1, column=1, value=name)
    return _save(wb)


def rename_parts_name(data, old, new):
    """Change a name along the top of the Parts sheet (capitals ignored when finding it). If
    `new` already has its own column, the old column's marks are added to it and the old
    column is emptied (heading and marks), so nobody is listed twice."""
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Parts"]
    heads = {c: _text(ws.cell(row=1, column=c).value).lower() for c in range(3, ws.max_column + 1)}
    src = next((c for c, h in heads.items() if h == old.lower()), None)
    if src is None:
        raise ValueError(f"{old} isn't along the top of the Parts sheet any more.")
    dst = next((c for c, h in heads.items() if h == new.lower() and c != src), None)
    if dst is None:
        ws.cell(row=1, column=src).value = new
    else:
        for r in range(1, ws.max_row + 1):
            v = ws.cell(row=r, column=src).value
            if r > 1 and _text(v) and not _text(ws.cell(row=r, column=dst).value):
                ws.cell(row=r, column=dst).value = v
            ws.cell(row=r, column=src).value = None
    return _save(wb)


def add_parts_row(data, folder, name, allow_all=False):
    """Add a part (folder + part name) below the last part on the Parts sheet. allow_all: put an
    x under Allow all (everyone on the site names list may have it), or clear one already there
    (new workbooks come with x's ready in the column)."""
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Parts"]
    last = 1
    for r in range(2, ws.max_row + 1):
        if _text(ws.cell(row=r, column=1).value):
            last = r
    row = last + 1
    ws.cell(row=row, column=1, value=folder).number_format = "@"
    ws.cell(row=row, column=2, value=name)
    cols = [col for col in range(3, ws.max_column + 1)
            if _text(ws.cell(row=1, column=col).value).lower() in ALLOW_ALL_WORDS]
    if allow_all and not cols:
        # an older sheet without the column: add it after the last heading
        last_head = max([c for c in range(1, ws.max_column + 1) if _text(ws.cell(row=1, column=c).value)] or [2])
        ws.cell(row=1, column=last_head + 1, value=ALLOW_ALL)
        cols = [last_head + 1]
    for col in cols:
        # set on the cell itself: ws.cell(..., value=None) leaves what's there (openpyxl), so the ready x stayed
        ws.cell(row=row, column=col).value = "x" if allow_all else None
    return _save(wb)


def write_ensemble_settings(data, settings):
    """Write the website's settings editor into Ensemble Settings.xlsx: the Ensemble sheet's values
    and the whole Parts sheet, and the Videos sheet when settings has "videos" (write_videos);
    every other sheet (Read me...) is left as it is.
    settings = {name, allow_downloads, lead, players [names, in column order],
                parts [{folder, name, all, include [folders], players [names]}], videos?}"""
    wb = load_workbook(io.BytesIO(data))
    # Ensemble sheet: change the values in place (add rows that are missing)
    ws = wb["Ensemble"] if "Ensemble" in wb.sheetnames else wb.create_sheet("Ensemble", 0)
    want = {"ensemble name": settings.get("name", ""),
            "allow": "Yes" if settings.get("allow_downloads") else "No",
            "lead": settings.get("lead", "")}
    labels = {"ensemble name": ENSEMBLE_ROWS[0][0], "allow": ENSEMBLE_ROWS[1][0], "lead": ENSEMBLE_ROWS[2][0]}
    found = set()
    for r in range(1, ws.max_row + 1):
        key = _text(ws.cell(row=r, column=1).value).lower()
        for k in want:
            if key.startswith(k) and k not in found:
                ws.cell(row=r, column=2, value=want[k])
                found.add(k)
    for k in want:
        if k not in found:
            r = ws.max_row + 1
            ws.cell(row=r, column=1, value=labels[k])
            ws.cell(row=r, column=2, value=want[k])

    # Parts sheet: written afresh
    if "Parts" in wb.sheetnames:
        ps = wb["Parts"]
        widths = {k: v.width for k, v in ps.column_dimensions.items()}
        idx = wb.sheetnames.index("Parts")
        wb.remove(ps)
        ps = wb.create_sheet("Parts", idx)
        for k, w in widths.items():
            if w:
                ps.column_dimensions[k].width = w
    else:
        ps = wb.create_sheet("Parts", 1)
        ps.column_dimensions["A"].width = 10
        ps.column_dimensions["B"].width = 26
    players = list(settings.get("players") or [])
    _head(ps, 1, ["Folder", "Part name", ALLOW_ALL, INCLUDE_HEAD] + players)
    row = 1
    for p in settings.get("parts") or []:
        row += 1
        ps.cell(row=row, column=1, value=p["folder"]).number_format = "@"
        ps.cell(row=row, column=2, value=p["name"])
        if p.get("all"):
            ps.cell(row=row, column=3, value="x")
        if p.get("include"):
            ps.cell(row=row, column=4, value=", ".join(p["include"])).number_format = "@"
        mine = {n.lower() for n in p.get("players") or []}
        for k, name in enumerate(players):
            if name.lower() in mine:
                ps.cell(row=row, column=5 + k, value="x")
    # As in a new workbook: a part typed into Excel below these goes to everyone unless its x
    # is deleted (rows without a folder are ignored).
    for r in range(row + 1, row + 1 + ALLOW_ALL_ROWS):
        ps.cell(row=r, column=3, value="x")
    if settings.get("videos") is not None:
        write_videos(wb, settings["videos"])
    return _save(wb)


VIDEO_HEAD = ["Piece", "YouTube link", "Length", "Notes"]


def write_videos(wb, rows):
    """Rewrite the Videos sheet (openpyxl workbook, changed in place) from the settings editor:
    rows = [{piece, link, length (seconds or None), notes}]. Lengths are written as text "m:ss",
    which Excel can't mistake for hours and minutes. Columns other than the four are not kept."""
    if "Videos" in wb.sheetnames:
        vs = wb["Videos"]
        widths = {k: v.width for k, v in vs.column_dimensions.items()}
        idx = wb.sheetnames.index("Videos")
        wb.remove(vs)
        vs = wb.create_sheet("Videos", idx)
        for k, w in widths.items():
            if w:
                vs.column_dimensions[k].width = w
    else:
        idx = wb.sheetnames.index("Read me") if "Read me" in wb.sheetnames else len(wb.sheetnames)
        vs = wb.create_sheet("Videos", idx)
        for col, w in zip("ABCD", (34, 44, 10, 40)):
            vs.column_dimensions[col].width = w
    _head(vs, 1, VIDEO_HEAD)
    for r, row in enumerate(rows, start=2):
        vs.cell(row=r, column=1, value=row["piece"])
        if row.get("link"):
            vs.cell(row=r, column=2, value=row["link"])
        if row.get("length"):
            vs.cell(row=r, column=3, value=fmt_length(row["length"])).number_format = "@"
        if row.get("notes"):
            vs.cell(row=r, column=4, value=row["notes"])


def rename_video_piece(data, old, new):
    """Rename a piece on the Videos sheet (capitals and spaces ignored when finding it).
    Returns the changed bytes, or None when the sheet doesn't mention the piece."""
    wb = load_workbook(io.BytesIO(data))
    if "Videos" not in wb.sheetnames:
        return None
    ws = wb["Videos"]
    head = [_text(c.value).lower() for c in ws[1]]
    col = next((i + 1 for i, h in enumerate(head) if h.startswith("piece")), None)
    if col is None:
        return None
    changed = False
    for r in range(2, ws.max_row + 1):
        cell = ws.cell(row=r, column=col)
        if _text(cell.value) and piece_key(_text(cell.value)) == piece_key(old):
            cell.value = new
            changed = True
    return _save(wb) if changed else None


def renumber_part(data, old, new):
    """Give a part a new folder number on the Parts sheet (15 Nov): its row's Folder, and the number in
    every Also include cell that names it. Everything else stays as it is. ValueError if old isn't there."""
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Parts"]
    include_col = None
    for col in range(3, ws.max_column + 1):
        if _text(ws.cell(row=1, column=col).value).lower().startswith(INCLUDE_WORDS):
            include_col = col
    found = False
    for r in range(2, ws.max_row + 1):
        v = ws.cell(row=r, column=1).value
        if v is not None and _text(v) != "" and norm_folder(v) == old:
            c = ws.cell(row=r, column=1, value=new)
            c.number_format = "@"
            found = True
        if include_col:
            cell = ws.cell(row=r, column=include_col)
            text = _text(cell.value)
            if text:
                bits = [b.strip() for b in re.split(r"[,;]", text) if b.strip()]
                if any(norm_folder(b) == old for b in bits):
                    cell.value = ", ".join(new if norm_folder(b) == old else b for b in bits)
                    cell.number_format = "@"
    if not found:
        raise ValueError(f"Folder {old} isn't on the Parts sheet.")
    return _save(wb)


def rename_site_name(data, old, new):
    """(15 Nov) One name on the site names list changed in place (its Notes stay). ValueError if not there."""
    wb = load_workbook(io.BytesIO(data))
    ws = wb["Names"] if "Names" in wb.sheetnames else wb.worksheets[0]
    for r in range(1, ws.max_row + 1):
        if _text(ws.cell(row=r, column=1).value).lower() == old.lower() and not (r == 1 and old.lower() == "name"):
            ws.cell(row=r, column=1).value = new
            return _save(wb)
    raise ValueError(f"{old} isn't on the names list.")


def rename_player_everywhere(data, old, new):
    """(15 Nov) A player renamed in an Ensemble Settings.xlsx: their Parts column heading and the lead's name
    when it's theirs. Returns the new bytes, or None when the workbook doesn't mention them."""
    wb = load_workbook(io.BytesIO(data))
    changed = False
    if "Parts" in wb.sheetnames:
        ws = wb["Parts"]
        for c in range(3, ws.max_column + 1):
            if _text(ws.cell(row=1, column=c).value).lower() == old.lower():
                ws.cell(row=1, column=c).value = new
                changed = True
    if "Ensemble" in wb.sheetnames:
        ws = wb["Ensemble"]
        for r in range(1, ws.max_row + 1):
            if _text(ws.cell(row=r, column=1).value).lower().startswith("lead") \
                    and _text(ws.cell(row=r, column=2).value).lower() == old.lower():
                ws.cell(row=r, column=2).value = new
                changed = True
    return _save(wb) if changed else None
