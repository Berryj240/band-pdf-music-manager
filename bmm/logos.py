"""Logos for setlists' title pages, and the site logo. Created by John Berry.

The site admin uploads up to MAX logos; each is kept in the site's settings folder as
/Logos/<name>.png, turned into greyscale (e-ink shows grey, not colour) and made at most
MAX_SIDE pixels across. A setlist names the logo it wants (plan field "logo"); the website's
part downloads and Band Sync Tool draw it on the title page (Kobos fetch it by name with their key,
GET /api/kobo/logo?name=, and keep it by its hash).

The PNGs are always 8-bit greyscale, not interlaced, so Kobos can put the picture data straight
into a PDF without decoding it (bspdf: FlateDecode with the PNG predictor).
"""

import hashlib
import io
import json
import re
import threading
import time

from . import site
from .storage import NotFound, StoreError

FOLDER = "/Logos"
MAX = 10
MAX_SIDE = 800
MAX_UPLOAD = 15 * 1024 * 1024
SITE_FILE = FOLDER + "/Site logo.json"     # {"name": <logo>}: the one logo used as the site's own
BUTTON_FOLDER = "/Home button"
BUTTON_PNG = BUTTON_FOLDER + "/Home button.png"
BUTTON_JSON = BUTTON_FOLDER + "/Home button.json"   # {name, size, hash} of the small picture Kobos use
BUTTON_SIDE = 96                           # pixels; shown about 36 across on a Kobo, so twice as sharp as needed
SITE_SECONDS = 60                          # how long pages trust the remembered site logo

_site_lock = threading.Lock()
_site_cache = {"at": 0.0, "logo": None}
_button_cache = {"at": 0.0, "info": None}


class LogoError(Exception):
    pass


def _store():
    st = site.settings_store()
    if st is None:
        raise LogoError("The site's settings folder isn't linked yet (Setup).")
    return st


def clean_name(name):
    name = " ".join(str(name or "").split())
    name = re.sub(r'[\\/:*?"<>|\x00-\x1f]', "", name).strip(" .")
    return name[:60]


def list_logos():
    """[{name, size, hash}] in name order. An unlinked settings folder or no Logos folder = []."""
    st = site.settings_store()
    if st is None:
        return []
    try:
        files = st.list_files(FOLDER)
    except NotFound:
        return []
    except StoreError:
        return []
    out = [{"name": e.name[:-4], "size": e.size, "hash": e.hash} for e in files
           if e.name.lower().endswith(".png") and "/" not in e.path[len(FOLDER) + 1:]]
    return sorted(out, key=lambda x: x["name"].lower())


def get(name):
    """The logo's {name, size, hash}, or None (names compared ignoring capitals)."""
    for lg in list_logos():
        if name and lg["name"].lower() == str(name).lower():
            return lg
    return None


def read(name):
    lg = get(name)
    if not lg:
        raise NotFound(name)
    return _store().read(f"{FOLDER}/{lg['name']}.png", cache=True)


ALLOWED_FORMATS = ["PNG", "JPEG", "GIF", "WEBP", "BMP"]


def prepare(data):
    """Any picture -> (greyscale PNG bytes, width, height). Transparent parts become white."""
    from PIL import Image, UnidentifiedImageError
    if len(data) > MAX_UPLOAD:
        raise LogoError("That picture is too big (over 15 MB).")
    try:
        # Only plain picture formats: never EPS/PostScript or PDF, which Pillow hands to Ghostscript
        # (a crafted file could run commands on the server).
        im = Image.open(io.BytesIO(data), formats=ALLOWED_FORMATS)
        im.load()
    except (UnidentifiedImageError, OSError, ValueError):
        raise LogoError("That isn't a picture this site can read. Use a PNG or JPEG.")
    if im.mode in ("RGBA", "LA", "PA") or (im.mode == "P" and "transparency" in im.info):
        im = im.convert("RGBA")
        white = Image.new("RGBA", im.size, (255, 255, 255, 255))
        white.alpha_composite(im)
        im = white
    im = im.convert("L")
    # trim plain white margins, so the picture fills its space on the page
    box = im.point(lambda v: 255 if v < 245 else 0).getbbox()
    if box:
        pad = max(2, int(max(box[2] - box[0], box[3] - box[1]) * 0.02))
        im = im.crop((max(0, box[0] - pad), max(0, box[1] - pad), min(im.width, box[2] + pad), min(im.height, box[3] + pad)))
    im.thumbnail((MAX_SIDE, MAX_SIDE), Image.LANCZOS)
    out = io.BytesIO()
    im.save(out, "PNG", optimize=True)          # 8-bit greyscale, not interlaced
    return out.getvalue(), im.width, im.height


def add(name, data):
    name = clean_name(name)
    if not name:
        raise LogoError("Give the logo a name.")
    have = list_logos()
    if any(lg["name"].lower() == name.lower() for lg in have):
        raise LogoError(f"There's already a logo called “{name}”. Delete it first, or choose another name.")
    if len(have) >= MAX:
        raise LogoError(f"There can be up to {MAX} logos. Delete one first.")
    png, _w, _h = prepare(data)
    _store().write(f"{FOLDER}/{name}.png", png)
    return name


def delete(name):
    lg = get(name)
    if not lg:
        raise LogoError("That logo isn't there any more.")
    _store().delete(f"{FOLDER}/{lg['name']}.png")
    if (site_logo() or {}).get("name", "").lower() == lg["name"].lower():
        set_site_logo("")
    if (home_button(fresh=True) or {}).get("name", "").lower() == lg["name"].lower():
        set_home_button("")


def _read_site_name():
    st = site.settings_store()
    if st is None:
        return ""
    try:
        d = json.loads(st.read(SITE_FILE).decode("utf-8"))
    except (NotFound, StoreError, ValueError, UnicodeDecodeError):
        return ""
    return d.get("name", "") if isinstance(d, dict) and isinstance(d.get("name"), str) else ""


def site_logo(fresh=False):
    """The site logo's {name, size, hash}, or None. Only one logo at a time is the site logo;
    it's shown beside the band's name at the top of every page, on the login page, as the
    browser tab's icon and on the Getting started guide's cover. Remembered for a minute."""
    with _site_lock:
        if not fresh and time.time() - _site_cache["at"] < SITE_SECONDS:
            return _site_cache["logo"]
    name = _read_site_name()
    lg = get(name) if name else None
    with _site_lock:
        _site_cache.update(at=time.time(), logo=lg)
    return lg


def set_site_logo(name):
    """Make this logo the site logo ("" = none). Replaces any other."""
    st = _store()
    if name:
        lg = get(name)
        if not lg:
            raise LogoError("That logo isn't there any more.")
        st.write(SITE_FILE, json.dumps({"name": lg["name"]}).encode("utf-8"))
    else:
        try:
            st.delete(SITE_FILE)
        except NotFound:
            pass
        lg = None
    with _site_lock:
        _site_cache.update(at=time.time(), logo=lg)
    return lg


def site_logo_png():
    lg = site_logo()
    if not lg:
        raise NotFound("site logo")
    return read(lg["name"])


# ---------------------------------------------------------------------------------------------
# (John, 15 Nov) a small black-and-white
# version of a logo that Kobos use instead of the treble clef for their Home button.
# ---------------------------------------------------------------------------------------------

def button_png(data):
    """A logo's PNG -> the Home button picture: BUTTON_SIDE pixels square, the logo fitted inside
    on white (never stretched), contrast raised, sharpened, then pure black and white (e-ink shows
    soft greys at this size as mud). 8-bit greyscale PNG."""
    from PIL import Image, ImageFilter, ImageOps
    im = Image.open(io.BytesIO(data), formats=["PNG"]).convert("L")
    im = ImageOps.autocontrast(im, cutoff=1)
    inner = int(BUTTON_SIDE * 0.92)
    im.thumbnail((inner, inner), Image.LANCZOS)
    im = im.filter(ImageFilter.UnsharpMask(radius=1, percent=120, threshold=2))
    canvas = Image.new("L", (BUTTON_SIDE, BUTTON_SIDE), 255)
    canvas.paste(im, ((BUTTON_SIDE - im.width) // 2, (BUTTON_SIDE - im.height) // 2))
    canvas = canvas.point(lambda v: 0 if v < 170 else 255)
    out = io.BytesIO()
    canvas.save(out, "PNG", optimize=True)
    return out.getvalue()


def button_preview(name):
    """The Home button picture for one of the logos, made on the spot (the Logos page shows it)."""
    lg = get(name)
    if not lg:
        raise LogoError("That logo isn't there any more.")
    return button_png(read(lg["name"]))


def home_button(fresh=False):
    """{name, size, hash} of the picture Kobos use as their Home button, or None (= the treble clef)."""
    with _site_lock:
        if not fresh and time.time() - _button_cache["at"] < SITE_SECONDS:
            return _button_cache["info"]
    info = None
    st = site.settings_store()
    if st is not None:
        try:
            d = json.loads(st.read(BUTTON_JSON).decode("utf-8"))
            if isinstance(d, dict) and isinstance(d.get("hash"), str) and isinstance(d.get("size"), int):
                info = {"name": str(d.get("name", "")), "size": d["size"], "hash": d["hash"]}
        except (NotFound, ValueError, UnicodeDecodeError):
            info = None
        except StoreError:
            with _site_lock:             # unreadable just now: keep what we knew
                return _button_cache["info"]
    with _site_lock:
        _button_cache.update(at=time.time(), info=info)
    return info


def set_home_button(name):
    """Use this logo's small version as the Kobos' Home button ("" = back to the treble clef)."""
    st = _store()
    info = None
    if name:
        lg = get(name)
        if not lg:
            raise LogoError("That logo isn't there any more.")
        png = button_png(read(lg["name"]))
        info = {"name": lg["name"], "size": len(png), "hash": hashlib.sha256(png).hexdigest()[:32]}
        st.write(BUTTON_PNG, png)
        st.write(BUTTON_JSON, json.dumps(info).encode("utf-8"))
    else:
        for path in (BUTTON_JSON, BUTTON_PNG):
            try:
                st.delete(path)
            except NotFound:
                pass
    with _site_lock:
        _button_cache.update(at=time.time(), info=info)
    return info


def home_button_png():
    if not home_button():
        raise NotFound("home button")
    return _store().read(BUTTON_PNG)
