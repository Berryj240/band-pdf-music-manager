"""Setlist rules shared by the website's builder, the Kobo sync answer and (later) a setlist
builder plugin: dividers and filters. Kept in one place so they all agree.

Dividers
    A setlist entry "@divider:<name>" is a section divider: a plain page with the name on it, a
    bookmark with the name and a bold row in the index. It isn't a piece: no music file, no
    length, no annotations. (The same "@divider:" form as the older ensemble builder.)

Filters ("packs")
    Plain text files in the ensemble's Filters folder (storage 1, beside Music):
    /Filters/<filter name>.txt, one piece per line, as the older system's DATA/filters/*.txt, so an old
    filters folder can be copied straight across. A line may be:
      - a piece title ("Abide With Me", "Glorious Victory - Kingston"), or a music file name
        ("Abide With Me - 01 - Sop.pdf", whose piece is everything before " - 01 - "): capitals,
        extra spaces and ".pdf" don't matter;
      - "@divider:<name>";
      - blank, or a note starting "#": ignored.
    Nothing else is special: a line that doesn't name a piece in the music is shown as it is
    written ("not in the music"), so what the builder lists always matches the files.
    Choosing filters in the builder shows only their pieces (and their dividers, ready to add).
"""

import hashlib
import json
import re

DIVIDER = "@divider:"
# "<Piece> - NN - <Part>": the piece is everything before the first " - NN - " (a space, dash,
# space either side of the number). Strict on purpose (John, 10 Nov): a file that isn't named
# this way isn't a piece, and is listed under Things to fix so the typo gets mended.
_NUMBERED = re.compile(r"^(.*?)\s+-\s+(\d{1,3})\s+-\s+(\S.*)$")


def split_music_name(filename):
    """A music file name -> (piece, "NN", part label), or (None, None, "") when it isn't named
    "<Piece> - NN - <Part>.pdf" (then it isn't a piece at all)."""
    stem = re.sub(r"\.pdf$", "", str(filename or "").strip(), flags=re.I).strip()
    m = _NUMBERED.match(stem)
    if m and m.group(1).strip():
        return " ".join(m.group(1).split()), m.group(2).zfill(2), m.group(3).strip()
    return None, None, ""


def music_name(piece, folder, part):
    """The file name for a piece's part: "<Piece> - NN - <Part>.pdf"."""
    return f"{piece} - {folder} - {part}.pdf"
FILTERS = "/Filters"


def is_divider(entry):
    return isinstance(entry, str) and entry.startswith(DIVIDER)


def divider_name(entry):
    return entry[len(DIVIDER):].strip() if is_divider(entry) else ""


def make_divider(name):
    name = " ".join(str(name or "").split())[:80]
    return DIVIDER + name if name else ""


# Two people changing one setlist (29 Dec 2026, John): the builder's page carries the setlist as it was when
# opened; a save that finds it changed since shows what changed and asks (app.builder).

def contents(plan):
    """What someone sets in the builder, to tell whether a setlist has changed: not its status (archiving), its
    playlist's address or its times."""
    plan = plan if isinstance(plan, dict) else {}
    pieces = [" ".join(p.split()) for p in plan.get("pieces") or [] if isinstance(p, str)]
    return {"pieces": pieces, "include_title": bool(plan.get("include_title")),
            "include_index": bool(plan.get("include_index")), "youtube": bool(plan.get("youtube")),
            "logo": str(plan.get("logo") or "")}


def mark(plan):
    """A short fingerprint of contents()."""
    return hashlib.sha256(json.dumps(contents(plan), sort_keys=True).encode("utf-8")).hexdigest()[:16]


def changes(before, now):
    """What was changed from one version of a setlist to the next, in words: ["Added: Slaidburn", ...]."""
    a, b = contents(before), contents(now)
    name = lambda p: f"{divider_name(p)} (divider)" if is_divider(p) else p
    gone, came = list(a["pieces"]), []
    for p in b["pieces"]:
        if p in gone:
            gone.remove(p)
        else:
            came.append(p)
    out = []
    if came:
        out.append("Added: " + ", ".join(map(name, came)))
    if gone:
        out.append("Removed: " + ", ".join(map(name, gone)))
    if [p for p in a["pieces"] if p in b["pieces"]] != [p for p in b["pieces"] if p in a["pieces"]]:
        out.append("The order")
    for key, label in (("include_title", "Title page"), ("include_index", "Index page"), ("youtube", "YouTube playlist")):
        if a[key] != b[key]:
            out.append(f"{label} turned {'on' if b[key] else 'off'}")
    if a["logo"] != b["logo"]:
        out.append(f"Logo: {b['logo'] or 'none'}")
    return out


def _strip_pdf(s):
    return re.sub(r"\.pdf$", "", s.strip(), flags=re.I).strip()


def parse_filter_line(line):
    """('piece', title text) | ('divider', name) | None for a blank line or a note."""
    s = _strip_pdf(str(line or ""))
    if not s or s.startswith("#"):
        return None
    if s.lower().startswith(DIVIDER):
        name = s[len(DIVIDER):].strip()
        return ("divider", name) if name else None
    # a music file name ("Piece - NN - Part") -> its piece; otherwise the line is a title as
    # written (titles may contain " - ", e.g. "Glorious Victory - Kingston")
    piece, num, _part = split_music_name(s)
    return ("piece", piece if num else s)


def parse_filter(text):
    """A filter file's text → [(kind, value, line as written)], kind 'piece' or 'divider',
    in file order, no repeats."""
    out, seen = [], set()
    for line in str(text or "").splitlines():
        item = parse_filter_line(line)
        if item and (item[0], item[1].lower()) not in seen:
            seen.add((item[0], item[1].lower()))
            out.append((item[0], item[1], line.strip()))
    return out


def filter_text(entries, keep_lines=()):
    """A filter file's text from setlist-style entries: one piece title per line, dividers as
    "@divider:<name>", then any lines kept as they were. Written by the website's filter
    maker; any text editor can change it afterwards."""
    lines = []
    for e in entries:
        e = str(e or "").strip()
        if is_divider(e):
            e = make_divider(divider_name(e))
        if e:
            lines.append(e)
    lines += [str(x).strip() for x in keep_lines if str(x).strip()]
    return "\n".join(lines) + "\n"
