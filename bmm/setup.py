"""Kobo setup pages: what they install onto a plugged-in Kobo (or a device with KOReader).

The page itself does the installing: in Chrome or Edge it is given the Kobo's drive (or
KOReader's folder on another device), looks at what's there, shows what it will change and
writes the files. This module only hands it the pieces:

- KOReader for Kobo, the version in kobo-setup/kobo_setup.json ("koreader"). The website
  downloads it from KOReader's GitHub releases once and keeps it in the admin's Dropbox
  (DBX_DIR); pages then download it straight from Dropbox with a temporary link. GitHub's own
  links can't be fetched by a web page. Without a settings folder, or when a browser can't use
  the Dropbox link, the website's own copy (CACHE_DIR, until it restarts) is fetched in pieces
  (Range requests), so the host's request time limit can't break a 40 MB download.
- The menu: NickelMenu (GitHub, "nickelmenu": "latest" or a tag such as "v0.6.0") and KFMon
  (the zip in kobo-setup/, "kfmon_zip"), as one .kobo/KoboRoot.tgz that the Kobo installs
  when it's ejected.
- The plugins in kobo-plugins/ (released) and any plugin only in kobo-plugins-beta/ (not
  released yet, shown as a test version): bmm/plugins.py.
- KOReader settings for band music: kobo-setup/koreader/, laid out like KOReader's own
  folder (settings/gestures.lua, settings.reader.lua). Each is copied only if the device
  hasn't got it.

The public page (/koreader-setup, no login) gets KOReader, the menu, the settings files and
plugins marked band_public = true, with a daily cap on KOReader downloads.
"""

import fcntl
import hashlib
import io
import json
import os
import re
import tarfile
import threading
import time
import zipfile

import requests

from . import plugins as Plugins

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONFIG_PATH = os.path.join(HERE, "kobo-setup", "kobo_setup.json")
KOREADER_FILES = os.path.join(HERE, "kobo-setup", "koreader")
CACHE_DIR = os.environ.get("KOBO_SETUP_CACHE", "/tmp/kobo-setup-cache")
BAND_SETTINGS = os.path.join(HERE, "kobo-setup", "band_settings.json")


def band_settings():
    """The band's KOReader settings for playing music (kobo-setup/band_settings.json): touch, simple settings and
    the status bar. Set up a Kobo shows and writes them; Band Updater's "Restore band taps, gestures, sleep and
    view settings" asks for them (with the gestures file) through /api/kobo/band-settings."""
    with open(BAND_SETTINGS, encoding="utf-8") as f:
        data = json.load(f)
    return {k: v for k, v in data.items() if not k.startswith("_")}


def band_gestures():
    """The band's gestures file's text (kobo-setup/koreader/settings/gestures.lua)."""
    with open(os.path.join(KOREADER_FILES, "settings", "gestures.lua"), encoding="utf-8") as f:
        return f.read()

KOREADER_URL = "https://github.com/koreader/koreader/releases/download/{v}/koreader-kobo-{v}.zip"
NM_URL = "https://github.com/pgaskin/NickelMenu/releases/download/{v}/KoboRoot.tgz"
NM_LATEST = "https://github.com/pgaskin/NickelMenu/releases/latest"
NM_LATEST_FILE = "https://github.com/pgaskin/NickelMenu/releases/latest/download/KoboRoot.tgz"

DEFAULTS = {
    "koreader": "v2026.07.1",
    "nickelmenu": "latest",
    "kfmon_zip": "kobo-setup/KFMon-v1.4.6-179-ge000d65.zip",
    "exclude_sync_folders": r"(\\.(?!kobo|adobe).+|([^.][^/]*/)+\\..+)",
    "sleep_message_suffix": " - %b % %B",
    "public_daily_installs": 20,
}

TAG_OK = re.compile(r"^v[0-9][0-9A-Za-z.\-]{0,30}$")
TIMEOUT = (10, 60)

_lock = threading.Lock()
_mem = {}   # small cached things: NickelMenu, KoboRoot.tgz bytes


class SetupError(Exception):
    def __init__(self, message, status=502):
        super().__init__(message)
        self.status = status


def config():
    """kobo-setup/kobo_setup.json over the defaults (read each time; it's tiny)."""
    cfg = dict(DEFAULTS)
    try:
        with open(CONFIG_PATH, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict):
            cfg.update({k: v for k, v in data.items() if k in DEFAULTS})
    except (OSError, ValueError) as e:
        print(f"--- kobo setup: using built-in settings ({e!r}) ---")
    return cfg


def _check_tag(tag, what):
    if not isinstance(tag, str) or not TAG_OK.match(tag):
        raise SetupError(f"The {what} version in kobo_setup.json isn't a release name like v2026.07.1.", 500)
    return tag


# ---------------------------------------------------------------- KOReader

def _ko_paths(version):
    os.makedirs(CACHE_DIR, exist_ok=True)
    base = os.path.join(CACHE_DIR, f"koreader-kobo-{version}")
    return base + ".zip", base + ".json", base + ".part", base + ".lock", base + ".error"


# The kept copy: the first time a version is needed, the website fetches it from GitHub and puts
# it in the admin's Dropbox (DBX_DIR, beside its .json: version, size, sha1, files). After that,
# setup pages download it straight from Dropbox with a temporary link, so the website sends a
# link, not 40 MB per setup, and a restart doesn't lose it. A new version in kobo_setup.json is
# fetched the same way, and once it's in Dropbox the older ones there are deleted. The .json is
# written last, so a half-finished upload never counts. Deleting the files from Dropbox makes
# the website fetch the version again. No settings folder (a site not set up yet) = as before:
# the website's own copy only.
DBX_DIR = "/Site data/KOReader"
DBX_RETRY = 900                 # a failed upload to Dropbox is tried again after 15 minutes
_dbx_seen = {}                  # version -> (meta or None, when looked)
_dbx_tried = {}                 # version -> when an upload to Dropbox was last started


def _settings():
    try:
        from . import site
        return site.settings_store()
    except Exception as e:                       # a broken configuration: setup pages still work
        print(f"--- kobo setup: no settings folder ({e!r}) ---")
        return None


def _dbx_paths(version):
    base = f"{DBX_DIR}/koreader-kobo-{version}"
    return base + ".zip", base + ".json"


def dropbox_meta(version, fresh=False):
    """The kept copy's details ({version, size, sha1, files}) when that version is in the admin's
    Dropbox, else None. Remembered: an hour when found, two minutes when not."""
    store = _settings()
    if store is None:
        return None
    seen = _dbx_seen.get(version)
    if seen and not fresh and time.time() - seen[1] < (3600 if seen[0] else 120):
        return seen[0]
    from .storage import StoreError
    zip_name, meta_name = (p.rsplit("/", 1)[1] for p in _dbx_paths(version))
    try:
        files = {e.name: e for e in store.list_files(DBX_DIR)}
        meta = None
        if meta_name in files and zip_name in files:
            data = json.loads(store.read(_dbx_paths(version)[1]))
            if data.get("version") == version and data.get("size") == files[zip_name].size and data.get("sha1"):
                meta = data
    except (StoreError, ValueError) as e:
        print(f"--- kobo setup: couldn't look for KOReader in Dropbox ({e!r}) ---")
        return None
    _dbx_seen[version] = (meta, time.time())
    return meta


def _to_dropbox(version, zip_path, meta):
    """Copy the website's ready zip into the admin's Dropbox, then tidy older versions away there.
    True when it's there. Runs in the background; a failure is tried again later (DBX_RETRY)."""
    store = _settings()
    if store is None:
        return False
    _dbx_tried[version] = time.time()
    zip_dbx, meta_dbx = _dbx_paths(version)
    try:
        with open(zip_path, "rb") as f:
            store.upload_file(zip_dbx, f, meta["size"])
        store.write(meta_dbx, json.dumps(meta))
        _dbx_seen.pop(version, None)
        if dropbox_meta(version, fresh=True) is None:
            raise SetupError("the copy in Dropbox didn't read back right")
        keep = {p.rsplit("/", 1)[1] for p in _dbx_paths(version)}
        for e in store.list_files(DBX_DIR):
            if e.name not in keep and e.name.startswith("koreader-kobo-"):
                store.delete(e.path)
        print(f"--- kobo setup: KOReader {version} kept in Dropbox ({DBX_DIR}) ---")
        return True
    except Exception as e:
        print(f"--- kobo setup: couldn't put KOReader {version} in Dropbox: {e!r} ---")
        return False


def _upload_in_background(version):
    """Start copying the website's zip into Dropbox, unless that's running or failed recently."""
    zip_path, meta_path, _p, lock_path, _e = _ko_paths(version)
    if time.time() - _dbx_tried.get(version, 0) < DBX_RETRY:
        return
    fd = os.open(lock_path + ".up", os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        return
    _dbx_tried[version] = time.time()

    def run():
        try:
            with open(meta_path) as f:
                meta = json.load(f)
            if _to_dropbox(version, zip_path, {k: meta[k] for k in ("version", "size", "sha1", "files")}):
                meta["dropbox"] = True
                with open(meta_path + ".tmp", "w") as f:
                    json.dump(meta, f)
                os.replace(meta_path + ".tmp", meta_path)
        except Exception as e:
            print(f"--- kobo setup: KOReader upload stopped: {e!r} ---")
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
    threading.Thread(target=run, daemon=True).start()


def _download_koreader(version, lock_fd):
    """Get the zip onto this server: from the copy in Dropbox when there is one (only needed when a
    browser couldn't download from Dropbox itself), else from GitHub, then keep it in Dropbox."""
    zip_path, meta_path, part_path, _lockp, err_path = _ko_paths(version)
    try:
        sha = hashlib.sha1()
        size = 0
        from_dropbox = False
        if dropbox_meta(version):
            try:
                data = _settings().read(_dbx_paths(version)[0])
                with open(part_path, "wb") as f:
                    f.write(data)
                sha.update(data)
                size, from_dropbox = len(data), True
                del data
            except Exception as e:
                print(f"--- kobo setup: couldn't read KOReader from Dropbox ({e!r}); using GitHub ---")
        if not from_dropbox:
            with requests.get(KOREADER_URL.format(v=version), stream=True, timeout=TIMEOUT) as r:
                if r.status_code != 200:
                    raise SetupError(f"GitHub answered {r.status_code} for KOReader {version}.")
                with open(part_path, "wb") as f:
                    for chunk in r.iter_content(chunk_size=1 << 20):
                        f.write(chunk)
                        sha.update(chunk)
                        size += len(chunk)
        with zipfile.ZipFile(part_path) as z:
            rev = z.read("koreader/git-rev").decode("utf-8", "replace").strip()
            if rev != version:
                raise SetupError(f"The KOReader download says it is {rev!r}, not {version}.")
            if z.testzip() is not None:
                raise SetupError("The KOReader download is damaged.")
            count = sum(1 for i in z.infolist() if not i.is_dir())
        meta = {"version": version, "size": size, "sha1": sha.hexdigest(), "files": count}
        with open(meta_path + ".tmp", "w") as f:
            json.dump(dict(meta, dropbox=from_dropbox), f)
        os.replace(part_path, zip_path)
        os.replace(meta_path + ".tmp", meta_path)
        if os.path.exists(err_path):
            os.remove(err_path)
        print(f"--- kobo setup: KOReader {version} ready ({size} bytes, from {'Dropbox' if from_dropbox else 'GitHub'}) ---")
        if not from_dropbox:
            _upload_in_background(version)
    except Exception as e:
        msg = str(e) if isinstance(e, SetupError) else f"Could not download KOReader {version} from GitHub ({type(e).__name__})."
        print(f"--- kobo setup: KOReader download failed: {e!r} ---")
        with open(err_path, "w") as f:
            json.dump({"error": msg, "at": time.time()}, f)
        try:
            os.remove(part_path)
        except OSError:
            pass
    finally:
        fcntl.flock(lock_fd, fcntl.LOCK_UN)
        os.close(lock_fd)


def koreader_status(start=True, on_site=False):
    """{version, state: ready|downloading|error|not_started, size, sha1, files, got, error,
    dropbox: whether the kept copy in Dropbox is there}. start=True begins the download if nobody
    has. on_site=True: ready only when this website has its own copy (the fallback download)."""
    version = _check_tag(config()["koreader"], "KOReader")
    zip_path, meta_path, part_path, lock_path, err_path = _ko_paths(version)
    out = {"version": version}
    if os.path.exists(zip_path) and os.path.exists(meta_path):
        with open(meta_path) as f:
            out.update(json.load(f))
        if not out.get("dropbox"):
            out["dropbox"] = bool(dropbox_meta(version))
            if not out["dropbox"] and start:
                _upload_in_background(version)
        out["state"] = "ready"
        return out
    if not on_site:
        meta = dropbox_meta(version)
        if meta:
            out.update({k: meta[k] for k in ("size", "sha1", "files") if k in meta})
            out.update(state="ready", dropbox=True)
            return out
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        out["state"] = "downloading"
        try:
            out["got"] = os.path.getsize(part_path)
        except OSError:
            out["got"] = 0
        return out
    # Nobody is downloading. A recent failure is reported for a minute before trying again.
    try:
        with open(err_path) as f:
            err = json.load(f)
        if time.time() - err.get("at", 0) < 60 or not start:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)
            out.update(state="error", error=err.get("error"))
            return out
    except (OSError, ValueError):
        pass
    if not start:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)
        out["state"] = "not_started"
        return out
    threading.Thread(target=_download_koreader, args=(version, fd), daemon=True).start()
    out.update(state="downloading", got=0)
    return out


def koreader_zip_path():
    """The website's own ready KOReader zip, or None (it starts fetching one if needed)."""
    st = koreader_status(start=True, on_site=True)
    if st["state"] != "ready":
        return None
    return _ko_paths(st["version"])[0]


def koreader_link():
    """Where a setup page downloads KOReader from: {url, from: "dropbox"|"site"} (a Dropbox
    temporary link to the kept copy when there is one, else the website's own route), or None
    while it isn't ready."""
    st = koreader_status(start=True)
    if st["state"] != "ready":
        return None
    if st.get("dropbox"):
        try:
            return {"url": _settings().temporary_link(_dbx_paths(st["version"])[0]), "from": "dropbox"}
        except Exception as e:
            print(f"--- kobo setup: no Dropbox link for KOReader ({e!r}); the website sends it ---")
    return {"url": "/api/kobo-setup/koreader.zip", "from": "site"}


# ---------------------------------------------------------------- menu (NickelMenu + KFMon)

def _nm_check(data, label):
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as t:
        names = t.getnames()
    if not any(n.endswith("libnm.so") for n in names):
        raise SetupError(f"The NickelMenu {label} download doesn't look right.")


def _nm_fetch(url, label):
    r = requests.get(url, timeout=TIMEOUT)
    if r.status_code != 200:
        raise SetupError(f"GitHub answered {r.status_code} for NickelMenu {label}.")
    _nm_check(r.content, label)
    return r.content


def nickelmenu():
    """(version label, KoboRoot.tgz bytes). "latest" is looked up at most once an hour."""
    tag = config()["nickelmenu"]
    key = "nm:" + str(tag)
    with _lock:
        got = _mem.get(key)
    if got and (tag != "latest" or time.time() - got[0] < 3600):
        return got[1], got[2]
    try:
        if tag != "latest":
            label = _check_tag(tag, "NickelMenu")
            data = _nm_fetch(NM_URL.format(v=label), label)
        else:
            label = None
            try:
                r = requests.head(NM_LATEST, allow_redirects=False, timeout=TIMEOUT)
                m = re.search(r"/tag/(v[^/?#]+)$", r.headers.get("Location", ""))
                if m and TAG_OK.match(m.group(1)):
                    label = m.group(1)
            except requests.RequestException:
                pass
            if label:
                data = _nm_fetch(NM_URL.format(v=label), label)
            else:
                data = _nm_fetch(NM_LATEST_FILE, "latest")
                label = "latest (" + hashlib.sha1(data).hexdigest()[:7] + ")"
    except SetupError:
        if got:
            return got[1], got[2]
        raise
    except requests.RequestException as e:
        print(f"--- kobo setup: NickelMenu download failed: {e!r} ---")
        if got:
            return got[1], got[2]
        raise SetupError("Could not download NickelMenu from GitHub. Please try again.")
    with _lock:
        _mem[key] = (time.time(), label, data)
    return label, data


def nickelmenu_version():
    return nickelmenu()[0]


def _kfmon_zip():
    rel = config()["kfmon_zip"]
    path = os.path.normpath(os.path.join(HERE, rel))
    if not path.startswith(HERE + os.sep) or not os.path.isfile(path):
        raise SetupError("The KFMon zip named in kobo_setup.json isn't in the repo.", 500)
    m = re.search(r"KFMon-v(.+?)\.zip$", os.path.basename(path))
    with open(path, "rb") as f:
        return (m.group(1) if m else os.path.basename(path)), f.read()


def kfmon_version():
    return _kfmon_zip()[0]


def _tar_name(name):
    """'usr/bin', './usr/bin' and '/usr/bin' all become './usr/bin'; '.' becomes './'."""
    while name.startswith("./") or name.startswith("/"):
        name = name[2:] if name.startswith("./") else name[1:]
    return "./" if name in ("", ".") else "./" + name


# KFMon's own files on the Kobo's storage (.adds/kfmon/...: its .ini settings and a script).
# On Windows, Chrome won't let a web page create .ini files, so these travel inside
# KoboRoot.tgz instead, under ./mnt/onboard/ (the Kobo's storage, mounted while it installs).
# Only added when the Kobo hasn't got KFMon's settings yet.
KFMON_ONBOARD = re.compile(r"^\.adds/kfmon/", re.I)
KFMON_SKIP = re.compile(r"plato", re.I)


def _kfmon_onboard_members(kf_zip):
    out = []
    with zipfile.ZipFile(io.BytesIO(kf_zip)) as z:
        for info in z.infolist():
            name = info.filename
            if not KFMON_ONBOARD.match(name) or KFMON_SKIP.search(name):
                continue
            if info.is_dir():
                if name.rstrip("/").endswith("/log"):      # KFMon's empty log folder
                    out.append((name, None))
                continue
            out.append((name, z.read(info)))
    return out


def koboroot(with_kfmon, kfmon_config=False):
    """One KoboRoot.tgz with NickelMenu (and KFMon, optionally with KFMon's settings files),
    owned by root, as the Kobo wants."""
    nm_tag, nm_data = nickelmenu()
    kf_ver, kf_zip = _kfmon_zip() if with_kfmon else ("", b"")
    kfmon_config = bool(with_kfmon and kfmon_config)
    key = ("koboroot", nm_tag, kf_ver, kfmon_config)
    with _lock:
        if key in _mem:
            return _mem[key]
    sources = []
    if with_kfmon:
        with zipfile.ZipFile(io.BytesIO(kf_zip)) as z:
            sources.append(z.read(".kobo/KoboRoot.tgz"))
    sources.append(nm_data)
    out = io.BytesIO()
    seen = set()
    with tarfile.open(fileobj=out, mode="w:gz", format=tarfile.GNU_FORMAT) as dst:
        for src in sources:
            with tarfile.open(fileobj=io.BytesIO(src), mode="r:gz") as t:
                for m in t.getmembers():
                    name = _tar_name(m.name)
                    if ".." in name.split("/"):
                        raise SetupError("A menu package has a bad path in it.", 500)
                    if m.isdir() and name in seen:
                        continue
                    seen.add(name)
                    m.name = name
                    m.uid = m.gid = 0
                    m.uname = m.gname = "root"
                    dst.addfile(m, t.extractfile(m) if m.isfile() else None)
        if kfmon_config:
            now = int(time.time())
            for rel, data in _kfmon_onboard_members(kf_zip):
                m = tarfile.TarInfo("./mnt/onboard/" + rel.rstrip("/"))
                m.uid = m.gid = 0
                m.uname = m.gname = "root"
                m.mtime = now
                if data is None:
                    m.type, m.mode = tarfile.DIRTYPE, 0o755
                    dst.addfile(m)
                else:
                    m.size, m.mode = len(data), (0o755 if rel.endswith(".sh") else 0o644)
                    dst.addfile(m, io.BytesIO(data))
    data = out.getvalue()
    with _lock:
        _mem[key] = data
    return data


def kfmon_files_zip():
    """KFMon's files the browser can write itself: the two icons at the top of the Kobo's
    storage (kfmon.png, and koreader.png, the KOReader "book" KFMon watches)."""
    _ver, data = _kfmon_zip()
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(data)) as src, zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as dst:
        for info in src.infolist():
            if "/" in info.filename or info.is_dir() or KFMON_SKIP.search(info.filename):
                continue
            dst.writestr(info.filename, src.read(info))
    return out.getvalue()


# ---------------------------------------------------------------- plugins

def plugins():
    """Released plugins, plus any plugin that's only in kobo-plugins-beta/ so far (a test
    version, marked beta), as the page shows them."""
    from . import bandplugins
    stable = {p["folder"]: p for p in Plugins.manifest("stable")["plugins"]}
    # a `stable` site (other bands) offers no test versions (plugins.betas_on)
    beta = Plugins.manifest("beta" if Plugins.betas_on() else "stable")
    # the band's choices (Site admin → Plugins): every Kobo / players choose / not offered
    eff = bandplugins.effective(bandplugins.catalogue_entries())
    remove = list(Plugins.manifest("stable").get("remove", []))
    out = []
    for p in beta["plugins"]:
        choice = eff.get(p["folder"], (None, ""))[0]
        if choice == "none":
            if p["folder"] not in remove:
                remove.append(p["folder"])
            continue
        if p["folder"] in stable:
            p = stable[p["folder"]]
        e = {k: p.get(k) for k in ("folder", "name", "version", "fullname", "description", "requires", "channel")}
        for k in ("hidden", "essential", "public"):
            e[k] = bool(p.get(k))
        if choice:
            e["essential"] = choice == "everyone"
        if p.get("beta_only"):
            # a beta-only plugin is offered as a test version, unticked, even if it'll be essential once released
            e["essential"] = False
        e["beta"] = p["channel"] == "beta"
        e["files"] = [{"path": f["path"], "size": f["size"], "sha1": f["sha1"]} for f in p["files"]]
        out.append(e)
    return out, remove


def public_plugins():
    """Released plugins marked band_public = true (they work on their own), for the public page."""
    return [p for p in plugins()[0] if p["public"] and not p["hidden"] and not p["beta"]]


def plugin_zip(folder, public=False):
    """One plugin's files as a zip. public=True refuses anything the public page doesn't offer."""
    offered = public_plugins() if public else plugins()[0]
    for p in offered:
        if p["folder"] == folder:
            out = io.BytesIO()
            with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
                for f in p["files"]:
                    path = Plugins.file_path(folder, f["path"], p["channel"])
                    if not path:
                        raise SetupError("A plugin file went missing; please try again.")
                    with open(path, "rb") as src:
                        z.writestr(f["path"], src.read())
            return out.getvalue()
    raise SetupError("No such plugin.", 404)


# ---------------------------------------------------------------- KOReader settings files

def koreader_files():
    """[{path, size}] of kobo-setup/koreader/, paths relative to KOReader's folder."""
    out = []
    for root, dirs, files in os.walk(KOREADER_FILES):
        dirs.sort()
        for name in sorted(files):
            if name.startswith(".") or name.lower() in ("desktop.ini", "thumbs.db", "readme.md"):
                continue
            full = os.path.join(root, name)
            out.append({"path": os.path.relpath(full, KOREADER_FILES).replace(os.sep, "/"),
                        "size": os.path.getsize(full)})
    return out


def koreader_files_zip():
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for f in koreader_files():
            with open(os.path.join(KOREADER_FILES, *f["path"].split("/")), "rb") as src:
                z.writestr(f["path"], src.read())
    return out.getvalue()


# ---------------------------------------------------------------- public daily cap

# Daily cap on KOReader downloads from the public page, so strangers can't use up the host's
# monthly bandwidth. An install counts when it asks for the first piece of KOReader; pieces of
# an install already under way are always served, up to (cap + 5) whole downloads a day in
# bytes. Kept in CACHE_DIR, so a restart starts the count again. Days are UTC. Logged-in
# people are never counted.
def _public_day_path():
    os.makedirs(CACHE_DIR, exist_ok=True)
    return os.path.join(CACHE_DIR, "public-downloads-%s.json" % time.strftime("%Y-%m-%d", time.gmtime()))


def _public_cap():
    try:
        return max(0, int(config()["public_daily_installs"]))
    except (TypeError, ValueError):
        return DEFAULTS["public_daily_installs"]


def public_count():
    try:
        with open(_public_day_path()) as f:
            data = json.load(f)
        return int(data.get("installs", 0)), int(data.get("bytes", 0))
    except (OSError, ValueError):
        return 0, 0


def public_cap_reached():
    return public_count()[0] >= _public_cap()


CAP_MESSAGE = "Today's KOReader downloads from this page have all been used. Please try again tomorrow."


def public_take(start, nbytes, size):
    """Record a public download of nbytes from byte start. Returns None if allowed, else a message."""
    cap = _public_cap()
    path = _public_day_path()
    fd = os.open(path + ".lock", os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        installs, used = public_count()
        if start == 0:
            if installs >= cap:
                return CAP_MESSAGE
            installs += 1
        if used + nbytes > (cap + 5) * max(size, 1):
            return CAP_MESSAGE
        used += nbytes
        with open(path + ".tmp", "w") as f:
            json.dump({"installs": installs, "bytes": used}, f)
        os.replace(path + ".tmp", path)
        return None
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


# ---------------------------------------------------------------- what the page needs to plan

def info(public=False):
    cfg = config()
    out = {"exclude_sync_folders": cfg["exclude_sync_folders"],
           "sleep_message_suffix": cfg["sleep_message_suffix"],
           "koreader_files": koreader_files(), "problems": [], "remove": []}
    try:
        out["koreader"] = koreader_status(start=True)
    except SetupError as e:
        out["koreader"] = {"state": "error", "error": str(e)}
    for key, fn in (("nickelmenu", nickelmenu_version), ("kfmon", kfmon_version)):
        try:
            out[key] = fn()
        except SetupError as e:
            out[key] = None
            out["problems"].append(str(e))
    if public:
        out["plugins"] = public_plugins()
        out["public_cap_reached"] = public_cap_reached()
    else:
        out["plugins"], out["remove"] = plugins()
    return out
