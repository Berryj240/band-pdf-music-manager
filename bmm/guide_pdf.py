"""The "Getting started" PDF for players' Kobos. Created by John Berry.

Made on the fly with the band's name and website address, so each band's copy is its own. The
Kobo setup page puts it in the Band Music folder (the Kobo's home folder), and the website offers
it to download. Landscape A5 pages with big print, as Kobos are read in landscape.

Keep it in step with what the plugins and the gestures file (kobo-setup/koreader/settings/
gestures.lua) actually do: it's the players' manual.
"""

import io

from reportlab.lib import colors
from reportlab.lib.enums import TA_CENTER
from reportlab.lib.pagesizes import A5, landscape
from reportlab.lib.styles import ParagraphStyle
from reportlab.platypus import (Flowable, KeepInFrame, KeepTogether, PageBreak, Paragraph, SimpleDocTemplate, Spacer,
                                Table, TableStyle)

PAGE = landscape(A5)
MARGIN = 26
INK = colors.HexColor("#1d2421")
SOFT = colors.HexColor("#5d6762")
LINE = colors.HexColor("#9aa39f")
SHADE = colors.HexColor("#e9eeeb")

BODY = ParagraphStyle("body", fontName="Helvetica", fontSize=12.5, leading=16.5, textColor=INK, spaceAfter=6)
SMALL = ParagraphStyle("small", parent=BODY, fontSize=10.5, leading=13.5, textColor=SOFT)
H1 = ParagraphStyle("h1", parent=BODY, fontName="Helvetica-Bold", fontSize=21, leading=25, spaceAfter=8)
H2 = ParagraphStyle("h2", parent=BODY, fontName="Helvetica-Bold", fontSize=15, leading=19, spaceBefore=4, spaceAfter=6)
STEP = ParagraphStyle("step", parent=BODY, leftIndent=22, bulletIndent=2, spaceAfter=5)
COVER = ParagraphStyle("cover", parent=H1, fontSize=30, leading=36, alignment=TA_CENTER)
COVER_SUB = ParagraphStyle("coversub", parent=BODY, fontSize=15, leading=20, alignment=TA_CENTER, textColor=SOFT)
CELL = ParagraphStyle("cell", parent=BODY, fontSize=11.5, leading=14.5, spaceAfter=0)
CELL_B = ParagraphStyle("cellb", parent=CELL, fontName="Helvetica-Bold")

GT = " &#8250; "   # › between menu steps (Helvetica has it; it has no arrows)


def _esc(s):
    return str(s).replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def _steps(items):
    return [Paragraph(text, STEP, bulletText=f"{i}.") for i, text in enumerate(items, 1)]


def _bullets(items):
    return [Paragraph(text, STEP, bulletText="•") for text in items]


def _table(rows, widths):
    data = [[Paragraph(a, CELL_B), Paragraph(b, CELL)] for a, b in rows]
    t = Table(data, colWidths=widths)
    t.setStyle(TableStyle([
        ("VALIGN", (0, 0), (-1, -1), "TOP"),
        ("LINEBELOW", (0, 0), (-1, -2), 0.5, LINE),
        ("TOPPADDING", (0, 0), (-1, -1), 4), ("BOTTOMPADDING", (0, 0), (-1, -1), 5),
        ("LEFTPADDING", (0, 0), (-1, -1), 2),
    ]))
    return t


class Gestures(Flowable):
    """The screen with what each corner, edge and swipe does while reading music."""

    def __init__(self, width, height):
        super().__init__()
        self.width, self.height = width, height

    def wrap(self, *_a):
        return self.width, self.height

    def draw(self):
        c = self.canv
        w, h = self.width, self.height
        sw, sh = w * 0.62, h * 0.86            # the screen
        x0, y0 = (w - sw) / 2, (h - sh) / 2
        cw, ch = sw / 5, sh / 5                # corner tap zones (drawn bigger than they are, to be read)
        c.setStrokeColor(INK)
        c.setLineWidth(2)
        c.roundRect(x0, y0, sw, sh, 6)
        # page turning zones
        c.setFillColor(SHADE)
        c.rect(x0 + 1, y0 + 1, sw / 4 - 1, sh - 2, stroke=0, fill=1)
        c.setFillColor(SOFT)
        c.setFont("Helvetica", 10)
        c.drawCentredString(x0 + sw / 8, y0 + sh / 2 + 6, "Tap here:")
        c.drawCentredString(x0 + sw / 8, y0 + sh / 2 - 7, "back a page")
        c.drawCentredString(x0 + sw * 5 / 8, y0 + sh / 2 + 6, "Tap anywhere here:")
        c.drawCentredString(x0 + sw * 5 / 8, y0 + sh / 2 - 7, "next page")
        # corners
        c.setFillColor(INK)
        for cx, cy in ((x0, y0 + sh - ch), (x0 + sw - cw, y0 + sh - ch), (x0, y0), (x0 + sw - cw, y0)):
            c.setFillColor(colors.white)
            c.setStrokeColor(INK)
            c.setLineWidth(1)
            c.rect(cx + 2, cy + 2, cw - 4, ch - 4, stroke=1, fill=1)
        c.setFillColor(INK)
        c.setFont("Helvetica-Bold", 10)
        labels = [
            (x0 + cw / 2, y0 + sh - ch / 2, ["List of", "pieces"]),
            (x0 + sw - cw / 2, y0 + sh - ch / 2, ["Previous", "document"]),
            (x0 + cw / 2, y0 + ch / 2, ["Light", "on / off"]),
            (x0 + sw - cw / 2, y0 + ch / 2, ["Draw", "(annotate)"]),
        ]
        for lx, ly, lines in labels:
            c.drawCentredString(lx, ly + 2, lines[0])
            c.drawCentredString(lx, ly - 10, lines[1])

        def arrow(xa, ya, xb, yb):
            c.line(xa, ya, xb, yb)
            import math
            ang = math.atan2(yb - ya, xb - xa)
            for d in (2.6, -2.6):
                c.line(xb, yb, xb - 7 * math.cos(ang + d / 6), yb - 7 * math.sin(ang + d / 6))

        c.setLineWidth(1.4)
        c.setStrokeColor(INK)
        # left edge: brightness, right edge: warmth (both up/down)
        for ex, label, side in ((x0 - 14, ["Slide up / down:", "brightness"], "left"),
                                (x0 + sw + 14, ["Slide up / down:", "warmth"], "right")):
            arrow(ex, y0 + sh * 0.35, ex, y0 + sh * 0.65)
            arrow(ex, y0 + sh * 0.65, ex, y0 + sh * 0.35)
            c.setFont("Helvetica", 10)
            if side == "left":
                c.drawRightString(ex - 8, y0 + sh / 2 + 4, label[0])
                c.drawRightString(ex - 8, y0 + sh / 2 - 9, label[1])
            else:
                c.drawString(ex + 8, y0 + sh / 2 + 4, label[0])
                c.drawString(ex + 8, y0 + sh / 2 - 9, label[1])
        # top edge: swipe left = lock
        arrow(x0 + sw * 0.66, y0 + sh + 12, x0 + sw * 0.34, y0 + sh + 12)
        c.setFont("Helvetica", 10)
        c.drawCentredString(x0 + sw / 2, y0 + sh + 19, "Swipe left along the top edge: lock / unlock the screen")
        # menus
        c.setFont("Helvetica", 9)
        c.setFillColor(SOFT)
        c.drawCentredString(x0 + sw / 2, y0 + sh - 14, "Tap the top middle:")
        c.drawCentredString(x0 + sw / 2, y0 + sh - 25, "KOReader's menu")
        c.drawCentredString(x0 + sw / 2, y0 + 19, "Tap the bottom middle:")
        c.drawCentredString(x0 + sw / 2, y0 + 8, "page settings")
        # diagonal swipe
        c.setStrokeColor(SOFT)
        arrow(x0 + sw * 0.52, y0 + sh * 0.26, x0 + sw * 0.62, y0 + sh * 0.36)
        c.drawString(x0 + sw * 0.64, y0 + sh * 0.27, "Short diagonal swipe:")
        c.drawString(x0 + sw * 0.64, y0 + sh * 0.27 - 11, "clear the screen")


def _cover_logo(png, max_w=150, max_h=90):
    """The site logo as a centred picture for the cover, or None."""
    if not png:
        return None
    try:
        from reportlab.lib.utils import ImageReader
        from reportlab.platypus import Image
        w, h = ImageReader(io.BytesIO(png)).getSize()
        k = min(max_w / w, max_h / h)
        return Image(io.BytesIO(png), width=w * k, height=h * k, hAlign="CENTER")
    except Exception:
        return None


class _GuideDoc(SimpleDocTemplate):
    """Each page heading (H1) becomes a bookmark, so the PDF has a table of contents: KOReader's top-left tap
    lists the guide's pages just as it lists a setlist's pieces."""

    def afterFlowable(self, flowable):
        if isinstance(flowable, Paragraph) and flowable.style.name in ("h1", "cover"):
            key = f"p{self.page}"
            self.canv.bookmarkPage(key)
            title = "Getting started" if flowable.style.name == "cover" else flowable.getPlainText()
            self.canv.addOutlineEntry(title, key, level=0)


def build_guide(band_name, site_url, logo=None):
    """-> PDF bytes. logo = the site logo's PNG bytes (shown on the cover), or None."""
    band = _esc(band_name or "The band")
    site = _esc(site_url or "the band website")
    out = io.BytesIO()
    doc = _GuideDoc(out, pagesize=PAGE, leftMargin=MARGIN, rightMargin=MARGIN, topMargin=MARGIN,
                            bottomMargin=MARGIN + 6, title=f"{band_name} · Getting started",
                            author="Band Music Manager", subject="Getting started with your Kobo")
    W = PAGE[0] - 2 * MARGIN
    s = []

    # 1. cover (the site logo above the band's name, when there is one)
    # The cover is one block shrunk to fit its page if it must (a tall logo or a long band name used to push the
    # credit line onto a second page).
    pic = _cover_logo(logo, max_w=140, max_h=70)
    cover = ([Spacer(1, 6), pic, Spacer(1, 10)] if pic else [Spacer(1, 60)])
    cover += [Paragraph(band, COVER), Paragraph("Getting started with your Kobo", COVER_SUB), Spacer(1, 22),
          Paragraph("Your music, your setlists and your annotations, ready on the stand. This guide shows the few "
                    "gestures to remember, how to get the music, and how to annotate it.",
                    ParagraphStyle("c", parent=BODY, alignment=TA_CENTER)),
          Spacer(1, 24),
          Paragraph(f"The band website: <b>{site}</b>", ParagraphStyle("c2", parent=BODY, alignment=TA_CENTER)),
          Spacer(1, 18),
          Paragraph("Tap the <b>top-left corner</b> for this guide's contents. In a setlist, the same tap lists "
                    "its pieces.", ParagraphStyle("c3", parent=SMALL, alignment=TA_CENTER)),
          Spacer(1, 10),
          Paragraph("Band Music Manager · created by John Berry", ParagraphStyle("c4", parent=SMALL, alignment=TA_CENTER))]
    frame_h = PAGE[1] - 2 * MARGIN - 6 - 12     # the page's frame, less its own padding
    s += [KeepInFrame(W - 12, frame_h - 2, cover, mode="shrink"), PageBreak()]

    # 2. opening KOReader (a Kobo starts in its own home screen, not in KOReader)
    s += [Paragraph("Opening KOReader", H1),
          Paragraph("The band's music is read in <b>KOReader</b>. A Kobo always starts in its own home screen, "
                    "so open KOReader whenever you switch the Kobo on:", BODY),
          *_steps([
              "On the Kobo's home screen, tap <b>NickelMenu</b> at the <b>bottom right</b>.",
              "Tap <b>KOReader</b>. It takes a few seconds to start, then shows the band's <b>home screen</b> "
              "(next page).",
          ]),
          Paragraph("If your Kobo was set up with the KOReader “book”, you can also tap the <b>KOReader</b> book "
                    "in the Kobo's library.", BODY),
          Paragraph("Putting the Kobo to sleep with the power button keeps KOReader open: press it again and "
                    "you're back where you were. Only a full switch-off or a restart takes you back to the Kobo's "
                    f"home screen. After a week asleep it switches itself off to save the battery. To leave KOReader yourself: "
                    f"KOReader's menu{GT}the last tab{GT}<b>Exit</b>.", SMALL),
          PageBreak()]

    # 3. Band Home, the band's home screen
    s += [Paragraph("The band's home screen", H1),
          Paragraph("<b>Band Home</b> opens when KOReader starts: big buttons for the things you do most.", BODY),
          _table([
              ("Along the top", "The band's logo and name, <b>Who are you</b> and <b>Part</b>: which of your "
                                "parts the list shows (swap it to play another part). The three dots hold updates "
                                "and the band's settings; the cross closes the screen and shows the files."),
              ("Your setlists", "Your part's setlists, A to Z: the band's, then <b>My own setlists</b>, then "
                                "this <b>Getting started</b> guide. Tap one to open it; the arrows at the bottom "
                                "turn the page when they don't all fit. <b>Press and hold</b> one to open it, <b>open another part</b> of it, "
                                "<b>edit a copy</b> of it, or <b>delete it from this Kobo</b> (the band's setlists come back at the next sync)."),
              ("The buttons", "<b>New cloud setlist</b> (shared with the band, needs Wi-Fi), <b>New device setlist</b> (just for you) and <b>Band Tools &amp; Games</b>."),
              ("The row along the bottom", "<b>Wi-Fi</b>, <b>Light</b> and <b>Sync</b> (with when you last synced): tap one to "
                                           "use it; a line through means it's off. Then the battery and the time."),
              ("The three dots", "<b>Start on this screen</b> (turn it off to start in the file browser instead), "
                                 "<b>Icons along the bottom</b>, <b>Storage and the whole library</b>, each band "
                                 "plugin's settings, updates and <b>About</b>."),
          ], [130, W - 132]),
          Spacer(1, 6),
          Paragraph("<b>To get back to it</b> at any time, even in the middle of a piece: tap the top of the screen, "
                    "then the <b>band logo</b>. The light swipes and the bottom-left tap work on it too.", BODY),
          PageBreak()]

    # 4. the gestures
    s += [Paragraph("The gestures to remember", H1),
          Gestures(W, 300),
          Paragraph("While you're drawing, the screen is all yours: none of these work until you tap <b>Done</b>.", SMALL),
          PageBreak()]

    # 5. finding your way
    s += [Paragraph("Finding your way round", H1),
          *_bullets([
              "<b>KOReader's menu:</b> tap the top middle of the screen. The tabs along its top are "
              "groups; the band's tools are under <b>Tools</b> (the spanner and screwdriver).",
              "<b>Your music:</b> the file browser opens in the <b>Band Music</b> folder: "
              f"Band Music{GT}<i>the ensemble</i>{GT}<i>the setlist</i>{GT}<i>your part</i>. Tap a file to open it.",
              "<b>Back to the files:</b> open the menu and tap the house (Home), or the folder icon. The "
              "<b>band logo</b> next to them opens the band's home screen.",
              "<b>Back to what you had open before:</b> tap the top-right corner.",
              "<b>The bar along the bottom</b> shows the time, battery, how far through you are, the light and Wi-Fi.",
          ]),
          PageBreak()]

    # 6. getting the music
    s += [Paragraph("Getting the music", H1),
          Paragraph(f"On the home screen, tap <b>Sync music now</b> (or Menu{GT}Tools{GT}<b>Band Sync Tool</b>"
                    f"{GT}<b>Sync music now</b>). Wi-Fi turns itself on, and off again when it's done.", BODY),
          Paragraph("The first time:", H2),
          *_steps([
              "Choose <b>who you are</b> from the band's names list.",
              "Tick the <b>parts</b> to keep on this Kobo and confirm. When you're given a new part later, the "
              "sync asks again: nothing is added without you saying so.",
              "Wait while it downloads. A little snake plays while it waits for the website; tap the screen "
              "to stop the sync (nothing is changed).",
          ]),
          Paragraph("Sync before every rehearsal and gig: you get new and changed setlists, the band's updates to "
                    "the music, your annotations from other devices, and new versions of the band's tools.", BODY),
          Paragraph(f"<b>Sharing a Kobo, or depping?</b> Band Sync Tool{GT}<b>Who are you</b> switches name at any "
                    f"time. <b>Choose parts</b> changes which parts this Kobo keeps. Settings{GT}"
                    "<b>Download the whole library of my parts</b> brings every piece of your parts, not just "
                    "the ones in setlists.", SMALL),
          PageBreak()]

    # 7. reading a setlist
    s += [Paragraph("Playing from a setlist", H1),
          *_bullets([
              "Each setlist is one file per part. It starts with a <b>title page</b> and an <b>index</b> (the running order on one page).",
              "<b>Turn pages</b> with a tap on the right of the page (back: the left quarter).",
              "<b>Jump to a piece</b> out of order: tap the <b>top-left corner</b> for the list of pieces and tap one.",
              "<b>A piece from another setlist, then back:</b> open the other setlist and go to the piece. When "
              "you've played it, tap the <b>top-right corner</b>: you're back in the setlist you were in, on the "
              "same page. Tap it again to go back the other way.",
              "<b>Rain, wind or a bump?</b> Swipe left along the top edge to lock the screen; the same swipe "
              "unlocks it.",
              "<b>Faint marks left on the screen?</b> A short diagonal swipe clears it.",
              "<b>Music too small?</b> Turn on <b>Pinch and spread to zoom</b> (the three dots on the band's home screen): spread two "
              "fingers for page width (two-page sheets one page at a time), pinch for the whole page. <b>In the rain</b>, "
              "lock touch (swipe along the top) and turn on <b>Long press a page button to zoom</b>: hold right to zoom "
              "in, left for the whole page.",
              "A page saying <b>“Not in the … music yet”</b> holds the place of a piece your part doesn't have yet.",
          ]),
          PageBreak()]

    # 8. annotating
    s += [Paragraph("Annotating your music", H1),
          *_bullets([
              "<b>Start:</b> tap the <b>bottom-right corner</b> on a page of music.",
              "<b>Tools</b> along the bar: Pen, Line, Arrow, Eraser, Undo / Redo, three thicknesses, ◀ ▶ to change "
              "page, ⇧ to move the bar to the top. <b>Done</b> (bottom right) finishes.".replace("◀ ▶", "the arrows")
              .replace("⇧", "the up arrow"),
              "Your annotations go to the band website at your next <b>Sync music now</b> (or straight away with "
              f"Tools{GT}Band PDF Annotator{GT}<b>Sync my annotations now</b>). They follow you to every setlist "
              "with that piece, to your other devices and to the website.",
              f"<b>On your phone:</b> Band PDF Annotator{GT}<b>Annotate on your phone (QR code)</b> opens the piece "
              "you're on, ready to write on. Sync the Kobo afterwards to bring the annotations back.",
              "<b>On a computer:</b> the band website's <b>Annotate</b> page.",
              "Only your own annotations sync. Annotations on PDFs that aren't the band's stay on this Kobo.",
          ]),
          PageBreak()]

    # 9. more
    s += [Paragraph("More you can do", H1),
          _table([
              ("Make a setlist for the band", f"Tools{GT}<b>Band Online Setlist Builder</b> (needs Wi-Fi). <b>Make the "
                                              "setlist for all band Kobos</b> saves it to the band website and puts your "
                                              "parts on this Kobo; everyone else's Kobo builds theirs at its next sync. "
                                              "<b>Back to music</b> (top right, beside the three dots) takes you straight "
                                              "back; the band logo at the top left goes to Band Home."),
              ("Make a setlist just for you", f"Tools{GT}<b>Band Offline Setlist Builder</b>, from the music already "
                                              "on this Kobo, no Wi-Fi needed. It stays on this Kobo, in "
                                              "<i>My Offline Setlists</i>."),
              ("Tools and games", f"Tools{GT}<b>Band Tools &amp; Games</b>: a metronome, a speech timer, and games "
                                  "against the computer or another band member. <b>More tools &amp; games</b> at "
                                  "the end of the list adds others."),
              ("Updates", "The band's tools update themselves when you sync. KOReader may restart once afterwards."),
              ("The band's settings back", f"Turned the band's taps, gestures or page settings down, or changed them? "
                                           f"Tools{GT}More tools{GT}Band Updater{GT}<b>Restore band taps, gestures, "
                                           "sleep and view settings…</b> lists what's different and puts it back."),
              ("The band website", f"<b>{site}</b>, with the band password: setlists, printing your part (with "
                                   "your annotations, if you like) and annotating on a computer."),
          ], [150, W - 152]),
          PageBreak()]

    # 10. if something's wrong
    s += [Paragraph("If something's not right", H1),
          _table([
              ("Screen not responding", "It may be locked: swipe left along the top edge. Still stuck? Press "
                                             "the power button to sleep, and again to wake."),
              ("Completely frozen", "Hold the power button <b>10 seconds or more</b> until it switches off, then switch "
                                    "it on. Never <b>factory reset</b>: it wipes KOReader and the music."),
              ("KOReader not in menu", f"After a Kobo update: on a computer, open <b>{site}/koreader-setup</b>{GT}A Kobo"
                                              f"{GT}<b>Just put the menu back</b>. Saved as an app, it works offline."),
              ("“Signed out”", "Sync music now asks for the band website and band password once more. Your music stays."),
              ("No internet", "Move nearer the Wi-Fi; the music works without it. Wi-Fi stuck? The "
                              "sync turns it off and on once by itself."),
              ("A setlist is missing", "Sync. Only active setlists come to Kobos, and only the parts you keep "
                                       f"(Band Sync Tool{GT}Choose parts)."),
              ("Wrong name", f"Band Sync Tool{GT}Who are you (annotations are saved under it)."),
              ("Running out of space", f"Band Home's three dots{GT}<b>Storage and the whole library</b>{GT}<b>Empty cache</b>."),
              ("Anything else", "Ask the band's digital library administrator."),
          ], [150, W - 152])]

    def page_number(canv, d):
        canv.saveState()
        canv.setFont("Helvetica", 9)
        canv.setFillColor(SOFT)
        if d.page > 1:
            canv.drawRightString(PAGE[0] - MARGIN, 14, f"{band_name} · Getting started · {d.page}")
        canv.restoreState()

    doc.build(s, onFirstPage=page_number, onLaterPages=page_number)
    return out.getvalue()
