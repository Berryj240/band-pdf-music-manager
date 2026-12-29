"""Ensemble lead accounts (decided 10 Nov 2026).

Three levels: band members (the user password, and every Kobo), ensemble leads (a username and
password each, everything for their own ensembles) and the admin (the admin password). The band
and admin passwords live in the host's environment variables; lead accounts live here, in the
site's settings folder: /Leads.json = {v, leads {key: {username, hash, created, last_login}},
links {sha256(token): {kind "lead"|"reset", user?, made, expires}}}.

Passwords are stored only as salted, slow hashes (werkzeug's scrypt). Invite and reset links are
single use and last LINK_HOURS; only a hash of each link is kept, so the file alone can't be used
to sign up or reset a password.
"""

import hashlib
import json
import re
import secrets as pysecrets
import threading
import time

from werkzeug.security import check_password_hash, generate_password_hash

from . import site
from .storage import NotFound

LEADS_FILE = "/Leads.json"
LINK_HOURS = 6
MIN_PASSWORD = 8
USERNAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9 ._-]{1,29}$")

_lock = threading.Lock()


class AccountError(Exception):
    pass


def key_of(username):
    """Usernames are matched ignoring capitals and extra spaces."""
    return " ".join(str(username or "").split()).lower()


def _now():
    """Now, in the band's time zone (TIME_ZONE), as shown on the Leads page."""
    import datetime
    from zoneinfo import ZoneInfo
    from .config import config
    return datetime.datetime.now(ZoneInfo(config.time_zone)).strftime("%Y-%m-%d %H:%M")


def _token_hash(token):
    return hashlib.sha256(str(token).encode()).hexdigest()


def _store():
    store = site.settings_store()
    if store is None:
        raise AccountError("The site's settings folder isn't connected yet (Setup).")
    return store


def load(fresh=False):
    """fresh: read it again rather than trust the minute-old copy (always before saving it back)."""
    store = site.settings_store()
    if store is None:
        return {"v": 1, "leads": {}, "links": {}}
    try:
        data = json.loads(store.read(LEADS_FILE, cache=not fresh))
    except (NotFound, ValueError):
        data = {}
    leads = data.get("leads") if isinstance(data.get("leads"), dict) else {}
    links = data.get("links") if isinstance(data.get("links"), dict) else {}
    return {"v": 1, "leads": leads, "links": links}


def _save(data):
    now = time.time()
    data["links"] = {h: l for h, l in data["links"].items() if l.get("expires", 0) > now}
    _store().write(LEADS_FILE, json.dumps(data, indent=1, ensure_ascii=False))


# ---------------------------------------------------------------------------
# Leads
# ---------------------------------------------------------------------------

def leads():
    """Every lead account, by username: [{key, username, created, last_login}]."""
    out = [{"key": k, "username": v.get("username", k), "created": v.get("created", ""),
            "last_login": v.get("last_login", "")} for k, v in load()["leads"].items()]
    return sorted(out, key=lambda x: x["username"].lower())


def get(username):
    rec = load()["leads"].get(key_of(username))
    return dict(rec, key=key_of(username)) if rec else None


def check_new_username(username):
    name = " ".join(str(username or "").split())
    if not USERNAME_RE.match(name):
        raise AccountError("Choose a username of 2 to 30 letters or numbers (spaces, dots, dashes and "
                           "underscores are fine inside it).")
    if key_of(name) in load()["leads"]:
        raise AccountError("That username is taken. Choose another.")
    return name


def check_new_password(password, again=None):
    password = str(password or "")
    if len(password) < MIN_PASSWORD:
        raise AccountError(f"Choose a password of at least {MIN_PASSWORD} characters.")
    if again is not None and password != str(again):
        raise AccountError("The two passwords don't match.")
    return password


def add_lead(username, password):
    name = check_new_username(username)
    password = check_new_password(password)
    with _lock:
        data = load(fresh=True)
        if key_of(name) in data["leads"]:
            raise AccountError("That username is taken. Choose another.")
        data["leads"][key_of(name)] = {"username": name, "hash": generate_password_hash(password),
                                       "created": _now(), "last_login": ""}
        _save(data)
    return key_of(name)


def check(username, password):
    """The lead's key when the username and password match, else None."""
    rec = load()["leads"].get(key_of(username))
    if not rec or not password:
        # same work either way, so a wrong username takes as long as a wrong password
        check_password_hash(_DUMMY, str(password or "x"))
        return None
    return key_of(username) if check_password_hash(rec.get("hash", ""), str(password)) else None


def any_password(password):
    """Is this any lead's password? (Signing a Kobo in accepts a lead's password too.)"""
    password = str(password or "")
    if not password:
        return False
    return any(check_password_hash(rec.get("hash", ""), password) for rec in load()["leads"].values())


def logged_in(key):
    with _lock:
        data = load(fresh=True)
        if key in data["leads"]:
            data["leads"][key]["last_login"] = _now()
            _save(data)


def set_password(key, password):
    password = check_new_password(password)
    with _lock:
        data = load(fresh=True)
        if key not in data["leads"]:
            raise AccountError("That account no longer exists.")
        data["leads"][key]["hash"] = generate_password_hash(password)
        # any reset links for this account stop working
        data["links"] = {h: l for h, l in data["links"].items() if not (l.get("kind") == "reset" and l.get("user") == key)}
        _save(data)


def remove_lead(key):
    """Forget the account. Its ensembles stay; with no lead they're the admin's to look after."""
    with _lock:
        data = load(fresh=True)
        data["leads"].pop(key, None)
        data["links"] = {h: l for h, l in data["links"].items() if l.get("user") != key}
        _save(data)
    for e in site.load_ensembles():
        if e.get("lead") == key:
            site.update_ensemble(e["id"], lead="")


# ---------------------------------------------------------------------------
# Single-use links: lead invites and password resets
# ---------------------------------------------------------------------------

def make_link(kind, user=None):
    """A new link token (shown once): kind "lead" (sign up as a lead) or "reset" (user's password).
    -> (token, expires as seconds)."""
    token = pysecrets.token_urlsafe(24)
    expires = time.time() + LINK_HOURS * 3600
    with _lock:
        data = load(fresh=True)
        if kind == "reset":
            if user not in data["leads"]:
                raise AccountError("That account no longer exists.")
            # one reset link per account at a time
            data["links"] = {h: l for h, l in data["links"].items() if not (l.get("kind") == "reset" and l.get("user") == user)}
        data["links"][_token_hash(token)] = {"kind": kind, "user": user, "made": _now(), "expires": expires}
        _save(data)
    return token, expires


def link(token, kind):
    """The link's record if the token is a valid, unused, unexpired link of that kind, else None."""
    rec = load()["links"].get(_token_hash(token or ""))
    if not rec or rec.get("kind") != kind or rec.get("expires", 0) <= time.time():
        return None
    if kind == "reset" and rec.get("user") not in load()["leads"]:
        return None
    return rec


def use_link(token):
    with _lock:
        data = load(fresh=True)
        data["links"].pop(_token_hash(token or ""), None)
        _save(data)


def open_links():
    """Unused, unexpired links for the admin page (no tokens: those were shown once)."""
    now = time.time()
    out = []
    for h, l in load()["links"].items():
        if l.get("expires", 0) > now:
            out.append({"id": h[:16], "kind": l.get("kind"), "user": l.get("user"),
                        "made": l.get("made", ""), "expires": l["expires"]})
    return sorted(out, key=lambda x: x["expires"])


def cancel_link(link_id):
    with _lock:
        data = load(fresh=True)
        data["links"] = {h: l for h, l in data["links"].items() if h[:16] != link_id}
        _save(data)


def ensembles_of(key):
    return [e for e in site.load_ensembles() if key and e.get("lead") == key]


_DUMMY = generate_password_hash("not a real password")
