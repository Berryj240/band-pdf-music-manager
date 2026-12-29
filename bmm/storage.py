"""One Dropbox app folder, behind a small interface.

Every path is relative to the app folder and starts with "/" (Dropbox's own rule for app
folders: "/" is the app folder itself). Two kinds:

  DropboxStore  the real thing (an app key, secret and refresh token)
  LocalStore    a folder on this computer, for testing (BMM_LOCAL_DROPBOX)

Only what the website needs: list (recursive), read, write, delete, a temporary link, and
the account's display name.
"""

import hashlib
import os
import shutil
import threading
import time

import dropbox
from dropbox.exceptions import ApiError, AuthError, RateLimitError
from dropbox.files import CommitInfo, FileMetadata, WriteMode


class StoreError(Exception):
    pass


class NotFound(StoreError):
    pass


class Entry:
    __slots__ = ("path", "name", "size", "modified", "hash", "storage")

    def __init__(self, path, size, modified, hash_):
        self.storage = 1
        self.path = path
        self.name = path.rsplit("/", 1)[-1]
        self.size = size
        self.modified = modified
        self.hash = hash_

    def __repr__(self):
        return f"Entry({self.path!r}, {self.size})"


def _norm(path):
    path = "/" + (path or "").strip("/")
    return "" if path == "/" else path


def dropbox_content_hash(data):
    """Dropbox's content hash: SHA-256 of the SHA-256s of each 4 MB block (the test folder uses it
    too, so checks made against it behave as they will with Dropbox)."""
    blocks = b"".join(hashlib.sha256(data[i:i + 4194304]).digest() for i in range(0, len(data), 4194304))
    return hashlib.sha256(blocks).hexdigest()


class DropboxStore:
    def __init__(self, app_key, app_secret, refresh_token):
        # Dropbox's "too many requests": the library waits the time Dropbox asks for and tries
        # again, up to 4 times (left to itself it would try for ever and hold up a request).
        self.dbx = dropbox.Dropbox(oauth2_refresh_token=refresh_token, app_key=app_key,
                                   app_secret=app_secret, timeout=60, max_retries_on_rate_limit=4)

    def _call(self, fn, *args, **kwargs):
        try:
            return fn(*args, **kwargs)
        except RateLimitError:
            raise StoreError("Dropbox is busy just now (too many requests). Please try again in a minute.")
        except AuthError as e:
            raise StoreError(f"Dropbox refused the connection ({e.error}). It may have been disconnected.")
        except ApiError as e:
            text = str(e.error)
            if "not_found" in text:
                raise NotFound(text)
            raise StoreError(f"Dropbox error: {text}")
        except Exception as e:  # network trouble
            raise StoreError(f"Couldn't reach Dropbox: {e}")

    def account_name(self):
        return self.account_info()[1]

    def account_info(self):
        """(Dropbox's account id, the person's name)."""
        acct = self._call(self.dbx.users_get_current_account)
        return acct.account_id, acct.name.display_name

    def space(self):
        """(bytes used, bytes allowed) for the whole Dropbox account."""
        u = self._call(self.dbx.users_get_space_usage)
        alloc = u.allocation
        allowed = (alloc.get_individual().allocated if alloc.is_individual()
                   else alloc.get_team().allocated if alloc.is_team() else 0)
        return u.used, allowed

    def list_files(self, folder):
        """Every file under folder (recursive) as Entry objects. Missing folder -> []."""
        try:
            res = self._call(self.dbx.files_list_folder, _norm(folder), recursive=True)
        except NotFound:
            return []
        out = []
        while True:
            for m in res.entries:
                if isinstance(m, FileMetadata):
                    out.append(Entry(m.path_display, m.size, m.server_modified.isoformat(), m.content_hash))
            if not res.has_more:
                break
            res = self._call(self.dbx.files_list_folder_continue, res.cursor)
        return out

    def read(self, path):
        _meta, resp = self._call(self.dbx.files_download, _norm(path))
        return resp.content

    def write(self, path, data):
        if isinstance(data, str):
            data = data.encode("utf-8")
        self._call(self.dbx.files_upload, data, _norm(path), mode=WriteMode.overwrite, mute=True)

    UPLOAD_CHUNK = 8 * 1048576

    def upload_file(self, path, fileobj, size):
        """A big file (a whole KOReader zip) from an open file, in 8 MB pieces (Dropbox's one-call
        upload stops at 150 MB and holds everything in memory). Replaces a file of that name."""
        from dropbox.files import UploadSessionCursor
        first = fileobj.read(self.UPLOAD_CHUNK)
        if size <= self.UPLOAD_CHUNK:
            return self.write(path, first)
        sid = self._call(self.dbx.files_upload_session_start, first).session_id
        done = len(first)
        while True:
            chunk = fileobj.read(self.UPLOAD_CHUNK)
            cursor = UploadSessionCursor(session_id=sid, offset=done)
            if done + len(chunk) >= size or not chunk:
                info = CommitInfo(path=_norm(path), mode=WriteMode.overwrite, mute=True)
                self._call(self.dbx.files_upload_session_finish, chunk, cursor, info)
                return
            self._call(self.dbx.files_upload_session_append_v2, chunk, cursor)
            done += len(chunk)

    def delete(self, path):
        try:
            self._call(self.dbx.files_delete_v2, _norm(path))
        except NotFound:
            pass

    def temporary_link(self, path):
        return self._call(self.dbx.files_get_temporary_link, _norm(path)).link

    def upload_link(self, path, hours=4):
        """A link the browser POSTs a file's bytes to (Content-Type: application/octet-stream),
        straight to Dropbox: the file never passes through the website. Never overwrites: an
        existing file of that name makes the upload fail."""
        info = CommitInfo(path=_norm(path), mode=WriteMode.add, autorename=False, mute=True)
        return self._call(self.dbx.files_get_temporary_upload_link, info, duration=hours * 3600).link

    def exists(self, path):
        try:
            self._call(self.dbx.files_get_metadata, _norm(path))
            return True
        except NotFound:
            return False

    def move(self, src, dst):
        """Rename/move a file (a change of capitals only is fine too)."""
        self._call(self.dbx.files_move_v2, _norm(src), _norm(dst), autorename=False)

    def create_folder(self, path):
        """Make an empty folder (nothing happens if it's already there)."""
        try:
            self._call(self.dbx.files_create_folder_v2, _norm(path))
        except StoreError as e:
            if "conflict" not in str(e):
                raise


class LocalStore:
    """A folder standing in for one Dropbox app folder (testing only)."""

    def __init__(self, root):
        self.root = os.path.abspath(root)
        os.makedirs(self.root, exist_ok=True)

    def _p(self, path):
        full = os.path.abspath(os.path.join(self.root, _norm(path).lstrip("/")))
        if not (full == self.root or full.startswith(self.root + os.sep)):
            raise StoreError("Path outside the folder")
        return full

    def account_name(self):
        return "Local test folder"

    def list_files(self, folder):
        base = self._p(folder)
        out = []
        if not os.path.isdir(base):
            return out
        for dirpath, _dirs, files in os.walk(base):
            for name in files:
                full = os.path.join(dirpath, name)
                rel = "/" + os.path.relpath(full, self.root).replace(os.sep, "/")
                st = os.stat(full)
                with open(full, "rb") as f:
                    h = dropbox_content_hash(f.read())
                out.append(Entry(rel, st.st_size, time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(st.st_mtime)), h))
        return out

    def read(self, path):
        try:
            with open(self._p(path), "rb") as f:
                return f.read()
        except FileNotFoundError:
            raise NotFound(path)

    def write(self, path, data):
        if isinstance(data, str):
            data = data.encode("utf-8")
        full = self._p(path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        tmp = full + ".tmp"
        with open(tmp, "wb") as f:
            f.write(data)
        os.replace(tmp, full)

    def upload_file(self, path, fileobj, size):
        full = self._p(path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full + ".tmp", "wb") as f:
            shutil.copyfileobj(fileobj, f, 1 << 20)
        os.replace(full + ".tmp", full)

    def delete(self, path):
        full = self._p(path)
        if os.path.isdir(full):
            shutil.rmtree(full)
        elif os.path.exists(full):
            os.remove(full)

    def temporary_link(self, path):
        """Test mode only: the website's /local-file route serves it (relative to the site)."""
        import urllib.parse
        return "/local-file?f=" + urllib.parse.quote(self._p(path))

    def upload_link(self, path, hours=4):
        """Test mode only: the website's /local-upload route stands in for Dropbox's upload links."""
        import urllib.parse
        return "/local-upload?f=" + urllib.parse.quote(self._p(path))

    def exists(self, path):
        return os.path.exists(self._p(path))

    def move(self, src, dst):
        a, b = self._p(src), self._p(dst)
        if not os.path.exists(a):
            raise NotFound(src)
        if os.path.exists(b) and a.lower() != b.lower():
            raise StoreError(f"Dropbox error: {dst} already exists (conflict)")
        os.makedirs(os.path.dirname(b), exist_ok=True)
        os.replace(a, b)

    def create_folder(self, path):
        os.makedirs(self._p(path), exist_ok=True)

    def account_info(self):
        return "local:" + os.path.basename(os.path.dirname(self.root.rstrip("/"))) , "Local test folder"

    def space(self):
        used = sum(os.path.getsize(os.path.join(d, f)) for d, _s, fs in os.walk(self.root) for f in fs)
        return used, 2 * 1024 ** 3


class Prefixed:
    """One subfolder of a store, used as if it were the whole store (an ensemble's folder
    inside the site app's folder in its lead's Dropbox)."""

    def __init__(self, store, prefix):
        self.store = store
        self.prefix = _norm(prefix)

    def __getattr__(self, name):
        return getattr(self.store, name)

    def _p(self, path):
        return self.prefix + _norm(path)

    def list_files(self, folder):
        out = []
        for e in self.store.list_files(self._p(folder)):
            if e.path.lower().startswith(self.prefix.lower() + "/"):
                out.append(Entry(e.path[len(self.prefix):], e.size, e.modified, e.hash))
        return out

    def read(self, path):
        return self.store.read(self._p(path))

    def write(self, path, data):
        self.store.write(self._p(path), data)

    def delete(self, path):
        self.store.delete(self._p(path))

    def temporary_link(self, path):
        return self.store.temporary_link(self._p(path))

    def upload_link(self, path, hours=4):
        return self.store.upload_link(self._p(path), hours)

    def move(self, src, dst):
        self.store.move(self._p(src), self._p(dst))

    def exists(self, path):
        return self.store.exists(self._p(path))

    def create_folder(self, path):
        self.store.create_folder(self._p(path))


class Cached:
    """A short-lived cache in front of a store's listings and small reads (one process)."""

    def __init__(self, store, seconds=60):
        self.store = store
        self.seconds = seconds
        self._lock = threading.Lock()
        self._lists = {}
        self._reads = {}
        self._going = []           # reads and listings on their way: [path in lower case, is a listing, still good]

    def _begin(self, key, listing):
        going = [key.lower(), listing, True]
        with self._lock:
            self._going.append(going)
        return going

    def _end(self, going, kept=None, key=None, value=None):
        """Keep what was read, unless the file changed (forget) while it was being read: an old copy kept then
        could be saved back over the change (29 Dec: a device just signed in could be lost that way)."""
        with self._lock:
            self._going = [g for g in self._going if g is not going]
            if kept is not None and going[2]:
                kept[key] = (time.time(), value)

    def __getattr__(self, name):
        return getattr(self.store, name)

    def list_files(self, folder):
        key = _norm(folder)
        with self._lock:
            hit = self._lists.get(key)
            if hit and time.time() - hit[0] < self.seconds:
                return hit[1]
        going = self._begin(key, True)
        try:
            value = self.store.list_files(folder)
        except BaseException:
            self._end(going)
            raise
        self._end(going, self._lists, key, value)
        return value

    def read(self, path, cache=False):
        key = _norm(path)
        if cache:
            with self._lock:
                hit = self._reads.get(key)
                if hit and time.time() - hit[0] < self.seconds:
                    return hit[1]
        if not cache:
            return self.store.read(path)
        going = self._begin(key, False)
        try:
            value = self.store.read(path)
        except BaseException:
            self._end(going)
            raise
        self._end(going, self._reads, key, value)
        return value

    def write(self, path, data):
        self.store.write(path, data)
        self.forget(path)

    def delete(self, path):
        self.store.delete(path)
        self.forget(path)

    def upload_file(self, path, fileobj, size):
        self.store.upload_file(path, fileobj, size)
        self.forget(path)

    def create_folder(self, path):
        self.store.create_folder(path)
        self.forget(path)

    def move(self, src, dst):
        self.store.move(src, dst)
        self.forget(src)
        self.forget(dst)

    def forget(self, path=None):
        """Drop cached listings and reads: all of them, or only those a change at `path` affects
        (so saving annotations doesn't make the whole music library be listed again)."""
        with self._lock:
            if path is None:
                self._lists.clear()
                self._reads.clear()
                for g in self._going:
                    g[2] = False
                return
            p = _norm(path).lower()
            for g in self._going:
                if p == g[0] or (g[1] and p.startswith(g[0].rstrip("/") + "/")):
                    g[2] = False
            for k in [k for k in self._lists if p == k.lower() or p.startswith(k.lower().rstrip("/") + "/")]:
                self._lists.pop(k, None)
            for k in [k for k in self._reads if k.lower() == p]:
                self._reads.pop(k, None)


class MultiStore:
    """An ensemble's music across one or more Dropbox accounts, read as one library.

    stores = [(number, store)], the main storage first. list_files() joins every storage's
    files (each Entry gets .storage = its number; when the same path is in two storages, the
    first one listed wins and the others are reported in .duplicates). read() and
    temporary_link() find which storage holds a path, so setlists and annotations only ever record
    part folder + file name, never which account it's in.
    """

    def __init__(self, stores):
        self.stores = stores
        self.duplicates = {}       # path (as in the first storage) -> [storage numbers]
        self._where = {}           # path (lower case) -> store

    def list_files(self, folder):
        out, seen = [], {}
        dups = {}
        if len(self.stores) > 1:     # every storage listed side by side, then joined in order
            from concurrent.futures import ThreadPoolExecutor
            with ThreadPoolExecutor(max_workers=min(4, len(self.stores))) as pool:
                listings = list(pool.map(lambda ns: ns[1].list_files(folder), self.stores))
        else:
            listings = [store.list_files(folder) for _n, store in self.stores]
        for (n, store), listing in zip(self.stores, listings):
            for e in listing:
                key = e.path.lower()
                if key in seen:
                    dups.setdefault(seen[key][1], [seen[key][0]]).append(n)
                    continue
                seen[key] = (n, e.path)
                e.storage = n
                self._where[key] = store
                out.append(e)
        self.duplicates = dups
        return out

    def _find(self, path):
        store = self._where.get(_norm(path).lower())
        if store is not None:
            return [store]
        return [s for _n, s in self.stores]

    def read(self, path, cache=False):
        last = None
        for store in self._find(path):
            try:
                return store.read(path)
            except NotFound as e:
                last = e
        raise last or NotFound(path)

    def temporary_link(self, path):
        last = None
        for store in self._find(path):
            try:
                return store.temporary_link(path)
            except NotFound as e:
                last = e
        raise last or NotFound(path)

    def store_of(self, n):
        return dict(self.stores)[n]

