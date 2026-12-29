"""Building one part of a setlist plan as a PDF, on request (website downloads).

Pages of each piece are copied as they are (nothing redrawn), in the plan's order, with a
bookmark per piece. Optional title page and index page (each index line jumps to its piece).
A piece missing from this part gets one plain page saying so. Page size for the title, index
and missing pages = the first piece's page as seen (default landscape A5).

The same rules are used by the Kobo (Band Sync Tool) and by part downloads put together in the
browser (part_pages, browser_pages), so page numbers
match everywhere: title page first, then index pages, then the pieces.
"""

import hashlib
import io
import os
import tempfile

from pypdf import PdfReader, PdfWriter
from pypdf.annotations import Link
from pypdf.generic import RectangleObject
from reportlab.lib.pagesizes import A5, landscape
from reportlab.pdfbase.pdfmetrics import stringWidth
from reportlab.pdfgen import canvas

from .workbook import fmt_length, piece_key
from .setlist import split_music_name

CACHE_DIR = os.path.join(tempfile.gettempdir(), "bmm-source-cache")
DEFAULT_SIZE = landscape(A5)


class BuildError(Exception):
    pass


def _fetch(store, f):
    """A source PDF's bytes, cached on this server's disk by its content hash (lost on restart)."""
    os.makedirs(CACHE_DIR, exist_ok=True)
    key = hashlib.sha1((f.get("hash") or f["path"] + str(f.get("size"))).encode()).hexdigest()
    cached = os.path.join(CACHE_DIR, key + ".pdf")
    if os.path.exists(cached):
        with open(cached, "rb") as fh:
            return fh.read()
    data = store.read(f["path"])
    tmp = cached + ".tmp"
    with open(tmp, "wb") as fh:
        fh.write(data)
    os.replace(tmp, cached)
    return data


def _shown_size(page):
    box = page.mediabox
    w, h = float(box.width), float(box.height)
    if (page.get("/Rotate") or 0) % 180 == 90:
        w, h = h, w
    return w, h


def _fit(text, font, size, width):
    if stringWidth(text, font, size) <= width:
        return text
    while text and stringWidth(text + "…", font, size) > width:
        text = text[:-1]
    return text + "…"


def _wrap(text, font, size, width):
    words, lines, cur = text.split(), [], ""
    for w in words:
        trial = (cur + " " + w).strip()
        if stringWidth(trial, font, size) <= width or not cur:
            cur = trial
        else:
            lines.append(cur)
            cur = w
    if cur:
        lines.append(cur)
    return lines


def _title_page(title, subtitle, size):
    w, h = size
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=size)
    margin = max(36, w * 0.08)
    fs = 40
    while True:
        lines = _wrap(title, "Helvetica-Bold", fs, w - 2 * margin)
        if len(lines) <= 3 or fs <= 16:
            break
        fs -= 2
    block = len(lines) * fs * 1.2 + (fs * 0.9 if subtitle else 0)
    y = h / 2 + block / 2 - fs
    c.setFont("Helvetica-Bold", fs)
    for line in lines:
        c.drawCentredString(w / 2, y, _fit(line, "Helvetica-Bold", fs, w - 2 * margin))
        y -= fs * 1.2
    if subtitle:
        c.setFont("Helvetica", max(12, fs * 0.45))
        c.drawCentredString(w / 2, y - fs * 0.2, subtitle)
    c.showPage()
    c.save()
    return PdfReader(io.BytesIO(buf.getvalue())).pages[0]


def _title_page_qr(title, subtitle, size, url, caption="Scan or tap to play the videos"):
    """A title page with the setlist's YouTube playlist as a QR code (kept for older callers)."""
    return _title_page_art(title, subtitle, size, url=url, caption=caption)


# The title page with pictures (a logo, the playlist's QR code or both), as a cover a band would
# make by hand: the setlist's title in bold at the top, the pictures in a row across the middle
# (side by side when there are two, centred when there's one), the part's name underneath.
# Band Sync Tool draws the same layout (bspages.title_page_art); change both together.
ART = {"top": 0.09, "title_max": 30, "title_min": 14, "pic_h": 0.46, "pic_w": 0.8, "gap": 0.06,
       "sub": 0.055, "caption": 10}


def art_layout(w, h, title_size, title_lines, has_sub, n_pics):
    """Where everything goes on an art title page, in PDF points (y up). The same sums are in
    bspages.lua: {title_y [line baselines], pics [(x, y, side)], caption_y, sub_y, sub_size}."""
    top = h * ART["top"]
    ys, y = [], h - top - title_size
    for _i in range(title_lines):
        ys.append(y)
        y -= title_size * 1.2
    title_bottom = y + title_size * 1.2 - title_size * 0.3
    sub_size = max(12, h * ART["sub"]) if has_sub else 0
    sub_y = h * 0.12 if has_sub else 0
    cap = ART["caption"]
    room_top = title_bottom - h * 0.05
    room_bottom = (sub_y + sub_size * 1.2) if has_sub else h * 0.08
    room_bottom += cap * 2.2
    gap = w * ART["gap"]
    per = (w * ART["pic_w"] - (n_pics - 1) * gap) / max(1, n_pics)     # each picture's share of the width
    side = max(36, min(room_top - room_bottom, h * ART["pic_h"], per))
    total = n_pics * side + (n_pics - 1) * gap
    x = (w - total) / 2
    y0 = room_bottom + max(0, (room_top - room_bottom - side) / 2)
    pics = [(x + i * (side + gap), y0, side) for i in range(n_pics)]
    return {"title_y": ys, "pics": pics, "caption_y": y0 - cap * 1.6, "sub_y": sub_y, "sub_size": sub_size}


def _title_page_art(title, subtitle, size, logo=None, url=None, caption="Scan or tap to play the videos"):
    """logo = PNG bytes (greyscale, bmm/logos.py) or None; url = the playlist link for the QR code or None."""
    from reportlab.lib.utils import ImageReader
    w, h = size
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=size)
    margin = max(36, w * 0.08)
    fs = ART["title_max"]
    while True:
        lines = _wrap(title, "Helvetica-Bold", fs, w - 2 * margin)
        if len(lines) <= 2 or fs <= ART["title_min"]:
            break
        fs -= 2
    pics = [k for k, v in (("logo", logo), ("qr", url)) if v]
    L = art_layout(w, h, fs, len(lines), bool(subtitle), len(pics))
    c.setFont("Helvetica-Bold", fs)
    for line, y in zip(lines, L["title_y"]):
        c.drawCentredString(w / 2, y, _fit(line, "Helvetica-Bold", fs, w - 2 * margin))
    for kind, (x0, y0, side) in zip(pics, L["pics"]):
        if kind == "logo":
            img = ImageReader(io.BytesIO(logo))
            iw, ih = img.getSize()
            s = min(side / iw, side / ih)
            dw, dh = iw * s, ih * s
            c.drawImage(img, x0 + (side - dw) / 2, y0 + (side - dh) / 2, dw, dh)
        else:
            from reportlab.graphics.barcode.qr import QrCodeWidget
            from reportlab.graphics.shapes import Drawing
            from reportlab.graphics import renderPDF
            qr = QrCodeWidget(url)
            qr.barBorder = 2
            b = qr.getBounds()
            d = Drawing(side, side, transform=[side / (b[2] - b[0]), 0, 0, side / (b[3] - b[1]), 0, 0])
            d.add(qr)
            renderPDF.draw(d, c, x0, y0)
            c.linkURL(url, (x0, y0, x0 + side, y0 + side), relative=0, thickness=0)
            c.setFont("Helvetica", ART["caption"])
            c.drawCentredString(x0 + side / 2, L["caption_y"], caption)
    if subtitle:
        c.setFont("Helvetica", L["sub_size"])
        c.drawCentredString(w / 2, L["sub_y"], _fit(subtitle, "Helvetica", L["sub_size"], w - 2 * margin))
    c.showPage()
    c.save()
    return PdfReader(io.BytesIO(buf.getvalue())).pages[0]


def _logo_bytes(plan):
    """The setlist's title-page logo (PNG bytes), or None when it has none or it's gone."""
    if not plan.get("logo"):
        return None
    from . import logos
    try:
        return logos.read(plan["logo"])
    except Exception:
        return None


def playlist_link(plan):
    """The setlist's YouTube playlist link when its title page should carry the QR code."""
    pl = plan.get("playlist") if plan.get("youtube") else None
    url = pl.get("url") if isinstance(pl, dict) else None
    return url if isinstance(url, str) and url.startswith("https://") else None


def _index_layout(n, size):
    """(rows per page, number of index pages): the index always fits on one page."""
    return max(1, n), 1


INDEX_MARGIN, INDEX_GUTTER = 40, 20
INDEX_MAX_FONT, INDEX_MIN_FONT = 14, 3


def _index_pages(heading, rows, size):
    """The index page, laid out as Band Sync Tool's (bspages.contents_pages), so a printed part and a Kobo's
    match: the heading centred in bold with a rule under it, then "1.  Title  (3:12)" in the largest font
    (14 down to 3 points) that fits every row on one page, in as many columns as that needs. Dividers are bold
    and not numbered. No page numbers (John, 12 Nov); each row is a link to its piece (the Kobo's aren't).
    rows = [(title, page_number, length_text, is_divider)]. Returns (pages, [[(rect, row), …]])."""
    w, h = size
    margin, gutter = INDEX_MARGIN, INDEX_GUTTER
    available = w - 2 * margin
    hsize = 18
    while hsize > 12 and stringWidth(heading, "Helvetica-Bold", hsize) > available:
        hsize -= 1
    hlines = _wrap(heading, "Helvetica-Bold", hsize, available) or [heading]
    hgap = hsize * 1.25
    hbase = h - margin - hsize
    rule_y = hbase - (len(hlines) - 1) * hgap - 12
    top = rule_y - 12

    texts, bold, num = [], [], 0
    for title, _number, length, divider in rows:
        if divider:
            texts.append(title)
            bold.append(True)
        else:
            num += 1
            texts.append(f"{num}.  {title}" + (f"  ({length})" if length else ""))
            bold.append(False)
    n = len(texts)

    def font(b):
        return "Helvetica-Bold" if b else "Helvetica"

    def layout(fs):
        lh = fs * 1.5 if fs >= 6 else fs + max(1.5, fs * 0.5)
        first = top - fs
        return lh, first, max(1, int((first - margin) // lh) + 1)

    fs = None
    k = 0
    while INDEX_MAX_FONT - 0.5 * k >= INDEX_MIN_FONT:
        sz = INDEX_MAX_FONT - 0.5 * k
        lh, first, nrows = layout(sz)
        widest = max([stringWidth(t, font(b), sz) for t, b in zip(texts, bold)] or [0])
        max_cols = max(1, int((available + gutter) // (widest + gutter)))
        need = -(-n // nrows)
        if need <= max_cols:
            fs, cols = sz, need
            break
        k += 1
    if fs is None:
        # still too many at the smallest size: squeeze in enough columns for one page (titles shortened)
        fs = INDEX_MIN_FONT
        lh, first, nrows = layout(fs)
        cols = max(1, -(-n // nrows))
    cols = max(1, cols)
    colw = (available - gutter * (cols - 1)) / cols

    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=size)
    c.setFillGray(0)
    c.setFont("Helvetica-Bold", hsize)
    for i, line in enumerate(hlines):
        c.drawCentredString(w / 2, hbase - i * hgap, line)
    c.setStrokeGray(0.5)
    c.setLineWidth(0.8)
    c.line(margin, rule_y, w - margin, rule_y)
    nrows = -(-n // cols) if n else 0
    rects = []
    for idx, (text, b) in enumerate(zip(texts, bold)):
        col, row = idx // nrows, idx % nrows
        x = margin + col * (colw + gutter)
        y = first - row * lh
        while stringWidth(text, font(b), fs) > colw and len(text) > 3:
            text = text[:-2] + "…"
        c.setFont(font(b), fs)
        c.drawString(x, y, text)
        # each row jumps to its piece when tapped (website parts only; the Kobo's index has no links)
        rects.append(((x, y - fs * 0.3, x + max(colw * 0.9, stringWidth(text, font(b), fs)), y + fs), idx))
    c.setStrokeGray(0.6)
    c.setLineWidth(0.5)
    for ci in range(1, cols):
        if n <= ci * nrows:
            break
        dx = margin + ci * colw + (ci - 1) * gutter + gutter / 2
        c.line(dx, first + fs + 3, dx, first - (nrows - 1) * lh - 3)
    c.showPage()
    c.save()
    return PdfReader(io.BytesIO(buf.getvalue())).pages, [rects]


def _missing_page(title, part_name, size):
    w, h = size
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=size)
    c.setFont("Helvetica-Bold", 24)
    c.drawCentredString(w / 2, h / 2 + 12, _fit(title, "Helvetica-Bold", 24, w - 72))
    c.setFont("Helvetica", 14)
    c.drawCentredString(w / 2, h / 2 - 20, f"Not in the {part_name} music yet")
    c.showPage()
    c.save()
    return PdfReader(io.BytesIO(buf.getvalue())).pages[0]


# ---------------------------------------------------------------------------
# A player's annotations printed onto the music (part downloads "with <name>'s annotations")
# ---------------------------------------------------------------------------

ANNOTATION_COLOUR = (0x1E / 255, 0x3A / 255, 0x8A / 255)     # the Annotate page's colour for saved annotations


def _annotations_overlay(ops, w, h):
    """One page (w x h as shown) with the annotations drawn on it. Annotations are stored as the Annotate page
    and the Kobo see the page: points from the top-left corner of the page as shown, y down."""
    buf = io.BytesIO()
    c = canvas.Canvas(buf, pagesize=(w, h))
    c.setStrokeColorRGB(*ANNOTATION_COLOUR)
    c.setFillColorRGB(*ANNOTATION_COLOUR)
    c.setLineCap(1)
    c.setLineJoin(1)
    Y = lambda y: h - float(y)

    def stroke(pts, width):
        if not pts:
            return
        c.setLineWidth(float(width))
        p = c.beginPath()
        p.moveTo(float(pts[0][0]), Y(pts[0][1]))
        if len(pts) == 1:
            p.lineTo(float(pts[0][0]) + 0.01, Y(pts[0][1]))
        for x, y in pts[1:]:
            p.lineTo(float(x), Y(y))
        c.drawPath(p, stroke=1, fill=0)

    import math
    for op in ops:
        t = op.get("t")
        try:
            if t == "path":
                stroke(op.get("pts") or [], op.get("w", 3))
            elif t == "line":
                a, b, wd = op["a"], op["b"], op.get("w", 3)
                stroke([a, b], wd)
                if op.get("arrow"):
                    ang = math.atan2(float(b[1]) - float(a[1]), float(b[0]) - float(a[0]))
                    head = 10 + 2 * float(wd)
                    for d in (0.4887, -0.4887):
                        stroke([b, [float(b[0]) - head * math.cos(ang - d), float(b[1]) - head * math.sin(ang - d)]], wd)
            elif t == "text":
                size = float(op.get("size", 18))
                c.setFont("Helvetica-Bold", size)
                for i, line in enumerate(str(op.get("text", "")).split("\n")):
                    c.drawString(float(op["x"]), Y(float(op["y"]) + size * 0.85 + i * size * 1.2), line)
        except (KeyError, TypeError, ValueError, IndexError):
            continue                    # one odd annotation never spoils the download
    c.showPage()
    c.save()
    return PdfReader(io.BytesIO(buf.getvalue())).pages[0]


def _shown_to_page(page):
    """(a, b, c, d, e, f): from "as shown" points (y up, from the shown page's bottom-left) to the
    page's own coordinates, allowing for /Rotate and the crop box (what pdf.js shows)."""
    from pypdf import Transformation
    box = page.cropbox
    llx, lly = float(box.left), float(box.bottom)
    W, H = float(box.width), float(box.height)
    rot = (page.get("/Rotate") or 0) % 360
    m = {0: (1, 0, 0, 1, llx, lly),
         90: (0, 1, -1, 0, llx + W, lly),
         180: (-1, 0, 0, -1, llx + W, lly + H),
         270: (0, -1, 1, 0, llx, lly + H)}.get(rot, (1, 0, 0, 1, llx, lly))
    return Transformation(ctm=m), ((H, W) if rot in (90, 270) else (W, H))


def add_annotations(page, ops):
    """Draw annotations (the ops of one page) onto a pypdf page that's already in a PdfWriter (what add_page
    returned): pypdf 7 won't change a page still in the file it was read from."""
    if not ops:
        return
    tr, (w, h) = _shown_to_page(page)
    page.merge_transformed_page(_annotations_overlay(ops, w, h), tr)


def part_pages(plan, folder, counts, size, videos=None):
    """How one part's PDF is laid out, worked out from each file's page count (None for a missing
    piece or a divider), so the website's builder and the browser's (part downloads put together in
    the browser, static/part_build.js) make the same PDF. Returns
      seq      the pages in order: ("made", k) = made[k], a page the website draws; ("file", i, j) =
               page j of the plan file i
      made     pypdf pages: title page, index pages, divider and "not in the music yet" pages
      links    (page index, rect, target page index): the index lines
      outline  (label, page index): the bookmarks, in order
      title, name   the PDF's title and file name"""
    part = plan["parts"].get(folder)
    if not part:
        raise BuildError("That part isn't in this setlist.")
    files = part["files"]
    made, seq = [], []

    def add_made(pg):
        made.append(pg)
        seq.append(("made", len(made) - 1))

    front = 0
    if plan.get("include_title"):
        url = playlist_link(plan)
        logo = _logo_bytes(plan)
        add_made(_title_page_art(plan["title"], part["name"], size, logo=logo, url=url) if (url or logo)
                 else _title_page(plan["title"], part["name"], size))
        front += 1
    # A piece may have several files in a part (one after another in the plan): the index lists it
    # once, at its first file; each file gets its own bookmark, named with its part label.
    first_of = first_of_piece(files)
    count = {}
    for k in {(piece_key(f["piece"]), f.get("folder") or "", f.get("file") or "")
              for f in files if is_source(f)}:
        count[k[0]] = count.get(k[0], 0) + 1
    index_count = 0
    if plan.get("include_index"):
        index_count = _index_layout(sum(first_of), size)[1]
    start_pages, page_no = [], front + index_count
    for f, n in zip(files, counts):
        start_pages.append(page_no)
        page_no += n if n is not None else 1

    index_rects, row_pages = [], []
    if plan.get("include_index"):
        rows = []
        for f, start, first in zip(files, start_pages, first_of):
            if not first:
                continue
            row_pages.append(start)
            if f.get("divider") is not None:
                rows.append((f["divider"], start + 1, "", True))
                continue
            v = (videos or {}).get(piece_key(f["piece"]))
            rows.append((f["piece"], start + 1, fmt_length(v.get("length")) if v else "", False))
        pages, index_rects = _index_pages(f"{plan['title']} · {part['name']}", rows, size)
        for pg in pages:
            add_made(pg)

    for i, (f, n) in enumerate(zip(files, counts)):
        if f.get("divider") is not None:
            add_made(_title_page(f["divider"], "", size))
        elif n is None:
            add_made(_missing_page(f["piece"], part["name"], size))
        else:
            seq.extend(("file", i, j) for j in range(n))

    links = [(front + p, rect, row_pages[n]) for p, page_rects in enumerate(index_rects) for rect, n in page_rects]
    outline = []
    if front:
        outline.append(("Title page", 0))
    if index_rects:
        outline.append(("Index", front))
    for f, start in zip(files, start_pages):
        if f.get("divider") is not None:
            label = f["divider"]
        elif count.get(piece_key(f["piece"]), 0) > 1:
            label = f"{f['piece']} · {split_music_name(f.get('file', ''))[2] or f.get('file', '')}"
        else:
            label = f["piece"]
        outline.append((label, start))
    return {"seq": seq, "made": made, "links": links, "outline": outline,
            "title": f"{plan['title']} - {part['name']}", "name": f"{plan['title']} - {folder} - {part['name']}.pdf"}


def first_of_piece(files):
    """For each plan file entry: does it start a piece (an index row)? A piece's files come one after
    another; a divider or missing piece stands alone, and a file seen again in the same run means the
    piece is played twice in a row (each time gets its own row; 9 Dec 2026, John)."""
    out, prev, seen = [], None, set()
    for f in files:
        key = (f.get("folder") or "", f.get("file") or "") if is_source(f) else None
        first = (prev is None or f.get("divider") is not None or prev.get("divider") is not None
                 or key is None or prev.get("missing")
                 or piece_key(prev.get("piece", "")) != piece_key(f.get("piece", "")) or key in seen)
        if first:
            seen = set()
        if key:
            seen.add(key)
        out.append(first)
        prev = f
    return out


def is_source(f):
    """A plan file entry that is real music (not a missing piece or a divider)."""
    return not f.get("missing") and f.get("divider") is None


def build_part(store, plan, folder, videos=None, annotations=None):
    """The part's PDF as bytes, and its file name. annotations = function(music folder, file name) ->
    a player's annotations record or None: those annotations are printed on the music."""
    part = plan["parts"].get(folder)
    if not part:
        raise BuildError("That part isn't in this setlist.")
    files = part["files"]
    readers = []
    for f in files:
        if not is_source(f):
            readers.append(None)
            continue
        try:
            readers.append(PdfReader(io.BytesIO(_fetch(store, f))))
        except Exception as e:
            raise BuildError(f"Couldn't read {f.get('file')}: {e}")
        if readers[-1].is_encrypted:
            raise BuildError(f"{f.get('file')} is locked (encrypted), so it can't be merged.")
    size = DEFAULT_SIZE
    for r in readers:
        if r is not None and len(r.pages):
            size = _shown_size(r.pages[0])
            break
    L = part_pages(plan, folder, [len(r.pages) if r is not None else None for r in readers], size, videos)

    writer = PdfWriter()
    records = {}
    for item in L["seq"]:
        if item[0] == "made":
            writer.add_page(L["made"][item[1]])
            continue
        _kind, i, j = item
        if i not in records:
            f = files[i]
            records[i] = ((annotations(f.get("folder") or folder, f["file"]) if annotations else None) or {}).get("pages") or {}
        pg = readers[i].pages[j]
        ops = records[i].get(str(j + 1))
        pg = writer.add_page(pg)
        if isinstance(ops, list) and ops:
            add_annotations(pg, ops)

    for page, rect, target in L["links"]:
        writer.add_annotation(page_number=page, annotation=Link(rect=RectangleObject(rect), target_page_index=target))
    for label, page in L["outline"]:
        writer.add_outline_item(title=label, page_number=page)
    writer.add_metadata({"/Title": L["title"], "/Producer": "Band Music Manager"})

    buf = io.BytesIO()
    writer.write(buf)
    return buf.getvalue(), L["name"]


# ---------------------------------------------------------------------------
# Part downloads put together in the browser (static/part_build.js)
# ---------------------------------------------------------------------------
# The browser fetches the music straight from Dropbox (temporary links), so the website never
# carries it; it asks the website only for the pages the website draws (part_pages' made pages,
# drawn here with the same code as above) and for annotation overlays, then copies everything
# into one PDF with pdf-lib. Overlays are drawn on a tall page (y measured down from its top,
# OVERLAY_SIDE high) because the browser knows each page's shown height and the website doesn't:
# the browser moves the overlay up by (shown height - OVERLAY_SIDE), then applies the same
# rotation/crop-box sums as _shown_to_page.

OVERLAY_SIDE = 5000


def browser_pages(plan, folder, counts, size, videos=None, annotations=None):
    """{name, title, made (PDF bytes: the made pages, then the overlays), pages [{made: k} |
    {file: i, page: j, overlay?: k}], links [{page, rect, to}], outline [{label, page}], overlay_side}."""
    files = plan["parts"][folder]["files"]
    L = part_pages(plan, folder, counts, size, videos)
    writer = PdfWriter()
    for pg in L["made"]:
        writer.add_page(pg)
    pages, records = [], {}
    for item in L["seq"]:
        if item[0] == "made":
            pages.append({"made": item[1]})
            continue
        _kind, i, j = item
        entry = {"file": i, "page": j}
        if annotations:
            if i not in records:
                f = files[i]
                records[i] = (annotations(f.get("folder") or folder, f["file"]) or {}).get("pages") or {}
            ops = records[i].get(str(j + 1))
            if isinstance(ops, list) and ops:
                writer.add_page(_annotations_overlay(ops, OVERLAY_SIDE, OVERLAY_SIDE))
                entry["overlay"] = len(writer.pages) - 1
        pages.append(entry)
    buf = io.BytesIO()
    writer.write(buf)
    return {"name": L["name"], "title": L["title"], "made": buf.getvalue(), "pages": pages,
            "links": [{"page": p, "rect": list(r), "to": t} for p, r, t in L["links"]],
            "outline": [{"label": lab, "page": p} for lab, p in L["outline"]],
            "overlay_side": OVERLAY_SIDE}
