"""The site's settings and the list of ensembles.

One Dropbox app for the whole site (registered by the admin; key + secret in the
environment variables). Everyone who connects gets that app's own folder in THEIR Dropbox,
Apps/<app name>/, and pays for what's in it.

The admin's app folder (linked by DBX_REFRESH_TOKEN):
  /ensembles.json        every ensemble: id, label, folder, lead (account key), encrypted Dropbox token
  /Site Settings.xlsx    the site names list (who people are)
  /Site data/            the games lobby, KOReader's copy … (no ensemble may use this folder name)
Each ensemble = a subfolder named after it in its lead's app folder, /<folder>/ (so the
admin's own ensembles sit beside the settings files, and one lead can run several).
More storage: an admin can add further Dropbox accounts to an ensemble (ens["extra"]); each
gets the same /<folder>/Music/<part>/ layout and holds some of the pieces. Every storage
folder has "Storage link.json" saying which ensemble it belongs to and its neighbours.
What's inside an ensemble's folder: see ensemble.py.
"""

import json
import os
import threading
import time
import urllib.parse

import requests

from . import secrets
from .config import config
from .storage import Cached, DropboxStore, LocalStore, MultiStore, NotFound, Prefixed, StoreError

ENSEMBLES_FILE = "/ensembles.json"
_lock = threading.Lock()
_settings_store = None
_ensemble_stores = {}


def local_mode():
    return bool(config.local_dropbox)


# ---------------------------------------------------------------------------
# Stores
# ---------------------------------------------------------------------------

def settings_store():
    """The settings folder, or None when it isn't linked yet (no refresh token)."""
    global _settings_store
    if _settings_store is None:
        if local_mode():
            _settings_store = Cached(LocalStore(os.path.join(config.local_dropbox, "_settings")))
        elif config.app_key and config.app_secret and config.refresh_token:
            _settings_store = Cached(DropboxStore(config.app_key, config.app_secret, config.refresh_token))
    return _settings_store


def ensemble_store(ens):
    """The ensemble's own app folder, or None when it isn't connected."""
    if not ens.get("connected"):
        return None
    with _lock:
        store = _ensemble_stores.get(ens["id"])
        if store is None:
            store = _make_store(ens, 1, ens.get("refresh_token", ""))
            _ensemble_stores[ens["id"]] = store
        return store


def _make_store(ens, n, sealed_token):
    folder = ens.get("folder") or ens["id"]
    if local_mode():
        base = "_lead_" + ens["id"] + ("" if n == 1 else f"_s{n}")
        return Cached(LocalStore(os.path.join(config.local_dropbox, base, folder)))
    try:
        token = secrets.unseal(sealed_token)
    except RuntimeError:
        return Cached(LockedStore())
    return Cached(Prefixed(DropboxStore(config.app_key, config.app_secret, token), "/" + folder))


class LockedStore:
    """Stands in for a Dropbox whose saved connection can't be unlocked (TOKEN_KEY changed, or not set): everything
    asked of it is a StoreError, so pages say what's wrong, Storage still opens to connect again, and devices keep
    their music."""

    def __getattr__(self, name):
        if name.startswith("__"):
            raise AttributeError(name)

        def refuse(*_a, **_kw):
            raise StoreError("The saved Dropbox connection can't be unlocked, because the site's TOKEN_KEY has changed. Put the old "
                             "TOKEN_KEY back in the host's settings; if it's lost, choose Connect with Dropbox again on the "
                             "ensemble's Storage page.")
        return refuse


def storages(ens):
    """[(number, store)] for every Dropbox account holding this ensemble's music, main first."""
    main = ensemble_store(ens)
    if main is None:
        return []
    out = [(1, main)]
    for x in ens.get("extra") or []:
        key = (ens["id"], x["n"])
        with _lock:
            store = _ensemble_stores.get(key)
            if store is None:
                store = _ensemble_stores[key] = _make_store(ens, x["n"], x.get("refresh_token", ""))
        out.append((x["n"], store))
    return out


def music_store(ens):
    """The ensemble's music across all its storage, read as one."""
    return MultiStore(storages(ens))


# ---------------------------------------------------------------------------
# The ensemble list
# ---------------------------------------------------------------------------

def load_ensembles(fresh=False, strict=False):
    """fresh: read it again rather than trust the minute-old copy (always before saving it back).
    strict: a missing file is a StoreError, not "no ensembles" (devices would delete everything)."""
    store = settings_store()
    if store is None:
        return []
    try:
        data = json.loads(store.read(ENSEMBLES_FILE, cache=not fresh))
    except NotFound:
        if strict:
            raise StoreError("The site's list of ensembles (ensembles.json) isn't in its Dropbox folder. If it was "
                             "there before, put it back from Deleted files on dropbox.com.")
        return []
    except ValueError:
        raise StoreError("The site's list of ensembles (ensembles.json) can't be read. Its Version history on "
                         "dropbox.com has earlier copies.")
    return [e for e in data.get("ensembles", []) if isinstance(e, dict) and e.get("id")]


def save_ensembles(ensembles):
    store = settings_store()
    store.write(ENSEMBLES_FILE, json.dumps({"v": 1, "ensembles": ensembles}, indent=1))


def get_ensemble(ens_id):
    for e in load_ensembles():
        if e["id"] == ens_id:
            return e
    return None


def _slug(text):
    s = "".join(ch.lower() if ch.isalnum() else "-" for ch in text).strip("-")
    while "--" in s:
        s = s.replace("--", "-")
    return s[:40] or "ensemble"


RESERVED = {"site data", "ensembles.json", "site settings.xlsx"}


def folder_name(label):
    """The ensemble's folder name in Dropbox: its name, made safe for a folder."""
    name = "".join("_" if ch in '\\/:*?"<>|' or ord(ch) < 32 else ch for ch in label).strip().strip(".")
    name = name or "Ensemble"
    return name + " (ensemble)" if name.lower() in RESERVED else name


def add_ensemble(label, lead=""):
    """A new, not-yet-connected ensemble, looked after by a lead account (`lead` = its key; "" =
    the admin's). Its lead connects Dropbox next. Refuses a name already on the site."""
    from . import kobo
    with _lock:
        ensembles = load_ensembles(fresh=True)
        if not ensembles and kobo.load() and not settings_store().exists(ENSEMBLES_FILE):
            # a new list with only this ensemble in it would make every device delete the others' music
            raise ValueError("The site's list of ensembles (ensembles.json) has gone from its Dropbox folder, but devices "
                             "have signed in. Put it back from Deleted files on dropbox.com first. (If this site "
                             "never had an ensemble, remove its devices on Site admin → Devices.)")
        if any(e.get("label", "").strip().lower() == label.strip().lower() for e in ensembles):
            raise ValueError(f"There's already an ensemble called “{label.strip()}” on this site.")
        base = _slug(label)
        ens_id, n = base, 2
        while any(e["id"] == ens_id for e in ensembles):
            ens_id, n = f"{base}-{n}", n + 1
        ens = {"id": ens_id, "label": label.strip(), "folder": folder_name(label),
               "created": time.strftime("%Y-%m-%d %H:%M"),
               "lead": lead or "", "connected": False}
        ensembles.append(ens)
        save_ensembles(ensembles)
    return ens


def update_ensemble(ens_id, **changes):
    with _lock:
        ensembles = load_ensembles(fresh=True, strict=True)
        for e in ensembles:
            if e["id"] == ens_id:
                e.update(changes)
        save_ensembles(ensembles)
        for k in [k for k in _ensemble_stores if k == ens_id or (isinstance(k, tuple) and k[0] == ens_id)]:
            _ensemble_stores.pop(k, None)


def remove_ensemble(ens_id):
    """Forget the ensemble and its Dropbox keys. The lead's own folder is untouched."""
    with _lock:
        ensembles = [e for e in load_ensembles(fresh=True, strict=True) if e["id"] != ens_id]
        save_ensembles(ensembles)
        for k in [k for k in _ensemble_stores if k == ens_id or (isinstance(k, tuple) and k[0] == ens_id)]:
            _ensemble_stores.pop(k, None)
    from . import keepsafe
    keepsafe.forget(ens_id)


# ---------------------------------------------------------------------------
# Connecting a Dropbox app (OAuth, code flow with offline access)
# ---------------------------------------------------------------------------

AUTHORIZE_URL = "https://www.dropbox.com/oauth2/authorize"
TOKEN_URL = "https://api.dropboxapi.com/oauth2/token"


def authorize_url(app_key, redirect_uri, state):
    q = {"client_id": app_key, "response_type": "code", "redirect_uri": redirect_uri,
         "token_access_type": "offline", "state": state,
         "force_reapprove": "true"}  # always show which Dropbox account is being connected
    return AUTHORIZE_URL + "?" + urllib.parse.urlencode(q)


def exchange_code(app_key, app_secret, code, redirect_uri):
    """The code from Dropbox's return -> a refresh token. Raises StoreError with a readable reason."""
    try:
        r = requests.post(TOKEN_URL, data={"code": code, "grant_type": "authorization_code",
                                           "redirect_uri": redirect_uri},
                          auth=(app_key, app_secret), timeout=30)
    except requests.RequestException as e:
        raise StoreError(f"Couldn't reach Dropbox: {e}")
    if r.status_code != 200:
        try:
            detail = r.json().get("error_description") or r.json().get("error")
        except ValueError:
            detail = r.text[:200]
        raise StoreError(f"Dropbox didn't accept the connection: {detail}")
    token = r.json().get("refresh_token")
    if not token:
        raise StoreError("Dropbox didn't give a long-lived token. Check the app uses App folder access.")
    return token


def check_account(ens, refresh_token):
    """(29 Dec, John) Which Dropbox someone has just signed in to, before it's kept for an ensemble:
    {"kind": "first" | "same" | "move", "account", and for a move "new", "old" (folder_contents; old = None when
    the old account can't be read)}. A different account is only accepted when it already holds a copy of the
    ensemble's folder ("move": the website asks before switching); else StorageProblem."""
    if not ens.get("connected"):
        return {"kind": "first", "account": ""}
    new = DropboxStore(config.app_key, config.app_secret, refresh_token)
    acct_id, account = new.account_info()
    for x in ens.get("extra") or []:
        if x.get("account_id") == acct_id:
            raise StorageProblem(f"That's {account}'s Dropbox, which is already this ensemble's storage {x['n']}. "
                                 "Nothing was changed. Sign out of Dropbox in this browser, then connect again with "
                                 f"{ens.get('account') or 'the main account'}'s.")
    known = ens.get("account_id")
    if not known:                              # connected before account ids were kept
        try:
            known = ensemble_store(ens).account_info()[0]
        except (StoreError, RuntimeError):
            known = None
    folder = "/" + (ens.get("folder") or ens["id"])
    there = Prefixed(new, folder)
    if known == acct_id:
        return {"kind": "same", "account": account}
    if not there.exists("/Ensemble Settings.xlsx"):
        was = ens.get("account") or "another account"
        raise StorageProblem(
            f"You signed in to {account}'s Dropbox, but {ens.get('label', '')}'s music is in {was}'s. Nothing was changed. "
            f"To connect {was}'s again, sign out of Dropbox in this browser first. To move the ensemble to {account}'s "
            f"Dropbox for good, copy the whole folder “{folder[1:]}” into the same Apps folder there, then connect again.")
    try:
        old = folder_contents(ensemble_store(ens))
    except (StoreError, RuntimeError):
        old = None
    return {"kind": "move", "account": account, "new": folder_contents(there), "old": old}


def folder_contents(store):
    """{music, setlists, annotations}: how many files of each an ensemble's folder holds."""
    out = {"music": 0, "setlists": 0, "annotations": 0}
    for e in store.list_files("/"):
        p = e.path.lower()
        for key, start, end in (("music", "/music/", ".pdf"), ("setlists", "/plans/", ".json"),
                                ("annotations", "/annotations/", ".json")):
            if p.startswith(start) and p.endswith(end) and not p.endswith(".cleared.json"):
                out[key] += 1
    return out


def connect_ensemble(ens_id, refresh_token):
    """Store the lead's token (encrypted) and check it works. Returns the account name."""
    if local_mode():
        acct_id, account = f"local:_lead_{ens_id}", "Local test folder"
    else:
        acct_id, account = DropboxStore(config.app_key, config.app_secret, refresh_token).account_info()
    update_ensemble(ens_id, connected=True, account_id=acct_id,
                    refresh_token=secrets.seal(refresh_token) if refresh_token else "",
                    account=account, connected_at=time.strftime("%Y-%m-%d %H:%M"))
    return account


# ---------------------------------------------------------------------------
# More storage for an ensemble
# ---------------------------------------------------------------------------

LINK_FILE = "/Storage link.json"


class StorageProblem(Exception):
    pass


def add_storage(ens_id, refresh_token):
    """Add another Dropbox account to an ensemble. Returns its storage number."""
    ens = get_ensemble(ens_id)
    if not ens or not ens.get("connected"):
        raise StorageProblem("Connect the ensemble's first Dropbox before adding more.")
    if local_mode():
        n_new = 1 + max([1] + [x["n"] for x in ens.get("extra") or []])
        acct_id, account = f"local:_lead_{ens_id}_s{n_new}", "Local test folder"
    else:
        acct_id, account = DropboxStore(config.app_key, config.app_secret, refresh_token).account_info()
    used_ids = {ens.get("account_id")} | {x.get("account_id") for x in ens.get("extra") or []}
    if not ens.get("account_id"):
        used_ids.add(ensemble_store(ens).account_info()[0])
    if acct_id in used_ids:
        raise StorageProblem(f"That Dropbox account ({account}) already holds this ensemble's music. "
                             "Sign in to a different Dropbox account to add more storage.")
    with _lock:
        ensembles = load_ensembles(fresh=True, strict=True)
        for e in ensembles:
            if e["id"] == ens_id:
                n = 1 + max([1] + [x["n"] for x in e.get("extra") or []])
                e.setdefault("extra", []).append({
                    "n": n, "account": account, "account_id": acct_id,
                    "refresh_token": secrets.seal(refresh_token) if refresh_token else "",
                    "connected_at": time.strftime("%Y-%m-%d %H:%M")})
        save_ensembles(ensembles)
    ens = get_ensemble(ens_id)
    # Same part folders as the main storage, so the lead can put any piece in either.
    main_store, new_store = ensemble_store(ens), dict(storages(ens))[n]
    folders = sorted({e.path.split("/")[2] for e in main_store.list_files("/Music") if e.path.count("/") >= 3})
    for f in folders or ["01"]:
        new_store.create_folder(f"/Music/{f}")
    write_links(ens)
    return n


def reconnect_storage(ens_id, n, refresh_token):
    """Connect an extra storage again (its sign-in stopped working, or a new app permission): it
    must be the same Dropbox account. Nothing in its folder changes."""
    ens = get_ensemble(ens_id)
    extra = {x["n"]: x for x in (ens or {}).get("extra") or []}
    if n not in extra:
        raise StorageProblem(f"There's no storage {n} on this ensemble.")
    if local_mode():
        acct_id, account = extra[n].get("account_id"), extra[n].get("account", "Local test folder")
    else:
        acct_id, account = DropboxStore(config.app_key, config.app_secret, refresh_token).account_info()
    if extra[n].get("account_id") and acct_id != extra[n]["account_id"]:
        raise StorageProblem(f"That's a different Dropbox account ({account}) from storage {n}'s "
                             f"({extra[n].get('account', '')}). Sign in to that one to connect it again.")
    with _lock:
        ensembles = load_ensembles(fresh=True, strict=True)
        for e in ensembles:
            if e["id"] == ens_id:
                for x in e.get("extra") or []:
                    if x["n"] == n:
                        if refresh_token:
                            x["refresh_token"] = secrets.seal(refresh_token)
                        x.update(account=account, account_id=acct_id,
                                 connected_at=time.strftime("%Y-%m-%d %H:%M"))
        save_ensembles(ensembles)
        _ensemble_stores.pop((ens_id, n), None)
    return account


def remove_storage(ens_id, n):
    """Disconnect one extra storage (its Dropbox folder is left as it is)."""
    with _lock:
        ensembles = load_ensembles(fresh=True, strict=True)
        for e in ensembles:
            if e["id"] == ens_id:
                e["extra"] = [x for x in e.get("extra") or [] if x["n"] != n]
        save_ensembles(ensembles)
        _ensemble_stores.pop((ens_id, n), None)
    ens = get_ensemble(ens_id)
    write_links(ens)


def write_links(ens):
    """'Storage link.json' in every storage folder: which ensemble, which storage, its neighbours."""
    if ens.get("account_id") is None and not local_mode():
        try:
            acct_id, _name = ensemble_store(ens).account_info()
            update_ensemble(ens["id"], account_id=acct_id)
            ens = get_ensemble(ens["id"])
        except StoreError:
            pass
    chain = [{"storage": 1, "account": ens.get("account", "")}] + \
            [{"storage": x["n"], "account": x.get("account", "")} for x in ens.get("extra") or []]
    for i, (n, store) in enumerate(storages(ens)):
        info = {"v": 1, "site": config.band_name, "ensemble": {"id": ens["id"], "name": ens.get("label", "")},
                "folder": ens.get("folder", ""), "storage": n, "of": len(chain), "main": chain[0],
                "previous": chain[i - 1] if i > 0 else None,
                "next": chain[i + 1] if i + 1 < len(chain) else None, "all": chain,
                "note": ("This folder holds part of the ensemble's music. Keep every storage folder's Music "
                         "layout the same; a piece can sit in any one of them. Settings, setlists and annotations "
                         "live in storage 1."),
                "updated": time.strftime("%Y-%m-%d %H:%M")}
        try:
            store.write(LINK_FILE, json.dumps(info, indent=1))
        except StoreError:
            pass  # a storage that can't be reached gets its link next time

