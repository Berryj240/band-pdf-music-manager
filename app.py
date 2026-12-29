"""Band Music Manager website. Created by John Berry.

Run on a host:   gunicorn app:app --bind 0.0.0.0:$PORT --workers 1 --threads 16 --timeout 300
Run locally:     BMM_LOCAL_DROPBOX=/tmp/bmm ADMIN_PASSWORD=a USER_PASSWORD=u FLASK_SECRET_KEY=x \
                 TOKEN_KEY=y flask --app app run
Settings: see bmm/config.py. Always one worker: the connect step and caches live in memory.
"""

import functools
import hashlib
import hmac
import io
import json
import os
import re
import secrets as pysecrets
import threading
import time
from urllib.parse import quote, urlparse

from flask import (Flask, abort, flash, jsonify, make_response, redirect, render_template, request, send_file,
                   session, url_for)
from werkzeug.middleware.proxy_fix import ProxyFix

from bmm import CREDIT, accounts, keepsafe, kobo, lockout, site, workbook, youtube
from bmm import setup as kobosetup
from bmm import setlist as Setlist
from bmm import issues as Issues
from bmm import games as Games, webgames as WebGames
from bmm import library as Library
from bmm import logos as Logos
from bmm import settings_editor as SettingsEditor
from bmm.build import BuildError, _fetch, build_part
from bmm.config import config, hash_password as config_hash_password
from bmm.ensemble import PLANS as PLANS_FOLDER, EnsembleView, forget_plans, safe_name, site_names
from bmm.annotations import Annotations, AnnotationsError
from bmm.storage import NotFound, StoreError

app = Flask(__name__)
# A website login lasts a day from when it was made, however much it's used (John, 16 Dec: logging in often helps
# people remember the password, and a lost laptop or someone who has left is logged out within a day). Devices use
# their own keys and aren't affected.
LOGIN_SECONDS = 24 * 60 * 60
# The host's proxy adds the visitor's address (X-Forwarded-For): needed for the login lockout.
app.wsgi_app = ProxyFix(app.wsgi_app, x_for=1, x_proto=1, x_host=1)
app.secret_key = config.secret_key or pysecrets.token_hex(16)
app.config.update(SESSION_COOKIE_SECURE=not site.local_mode(), SESSION_COOKIE_SAMESITE="Lax",
                  PERMANENT_SESSION_LIFETIME=LOGIN_SECONDS,
                  # the biggest upload is one piece sent through the website (bmm.library.MAX_UPLOAD, 100 MB)
                  MAX_CONTENT_LENGTH=110 * 1024 * 1024)

PUBLIC = {"login", "static", "lead_signup", "reset_password", "dropbox_callback", "health", "privacy_page", "kobo_register",
          "kobo_api", "kobo_plugins", "kobo_band_settings", "local_file", "local_upload",
          "reader_page", "reader_page_slash", "reader_manifest", "reader_sw", "reader_icon", "reader_redeem"}
ROLES = ("admin", "lead", "user")
BROWSER_COOKIE = "bmm_browser"
OWN_SETLIST_SECONDS = 3600      # a band member may change a setlist they made for an hour

# Connect steps waiting for Dropbox to send the person back: state -> details (memory only;
# a restart in between just means trying again). Holds an app secret briefly, never in a cookie.
_pending = {}
_pending_lock = threading.Lock()


# ---------------------------------------------------------------------------
# Finding your way round: the tabs along the top (one per job), the ensemble chosen within
# the job (remembered, so changing job keeps it), the trail and each job's own tabs.
# ---------------------------------------------------------------------------

# endpoint -> (job, its own tab)
SECTIONS = {
    "home": ("home", ""),
    "setlists_home": ("setlists", "setlists"), "setlists_page": ("setlists", "setlists"),
    "builder": ("setlists", "setlists"), "plan_page": ("setlists", "setlists"),
    "filters_page": ("setlists", "filters"), "filter_edit": ("setlists", "filters"),
    "annotate_home": ("annotate", ""), "annotations_page": ("annotate", ""),
    "manage_home": ("manage", "pieces"), "library_choose": ("manage", "pieces"),
    "library_page": ("manage", "pieces"), "library_add": ("manage", "pieces"),
    "library_piece": ("manage", "pieces"), "ensemble_settings": ("manage", "parts"), "folder_change": ("manage", "parts"),
    "storage_page": ("manage", "storage"), "issues_page": ("manage", "fix"),
    "ensemble_new": ("manage", ""),
    "kobo_setup_page": ("kobo", ""),
    "admin_page": ("admin", ""), "setup": ("admin", "setup"), "guide": ("admin", "setup"),
    "kobos_page": ("admin", "kobos"), "leads_page": ("admin", "leads"), "logos_page": ("admin", "logos"),
    "plugins_page": ("admin", "plugins"),
    "account_page": ("account", ""), "account_password": ("account", ""),
}
SECTION_NAMES = {"setlists": "Setlists", "annotate": "Annotate", "manage": "Manage music",
                 "kobo": "Set up a device", "admin": "Site admin", "account": "Your account"}
# Changing ensemble on these pages opens the same page for the other ensemble; elsewhere, the job's
# first page (a setlist or a piece belongs to one ensemble).
SWITCH_SAME = {"setlists_page", "builder", "filters_page", "annotations_page", "library_page", "library_add",
               "ensemble_settings", "storage_page", "issues_page", "manage_home"}
SWITCH_FIRST = {"setlists": "setlists_page", "annotate": "annotations_page", "manage": "manage_home"}

_names_memo = {}            # ensemble id -> (time, name): the workbook's name, read at most once a minute
_fix_memo = {}              # ensemble id -> (time, count) for the Things to fix tab


def ens_name(ens):
    hit = _names_memo.get(ens["id"])
    if hit and time.time() - hit[0] < 60:
        return hit[1]
    try:
        name = EnsembleView(ens).name
    except Exception:       # an unreadable workbook mustn't stop the page
        name = ens.get("label") or ens["id"]
    _names_memo[ens["id"]] = (time.time(), name)
    return name


def fix_count(view, fresh=False):
    """How many things to fix (not hidden) an ensemble has; worked out at most once a minute."""
    hit = _fix_memo.get(view.id)
    if hit and not fresh and time.time() - hit[0] < 60:
        return hit[1]
    try:
        n = len(Issues.shown(view)[0]) if view.connected else 0
    except Exception:
        n = 0
    _fix_memo[view.id] = (time.time(), n)
    return n


def ens_choices(job):
    """The ensembles to choose between in a job: [{id, name, connected}]. Managing: the ones you look
    after; setlists and annotating: every connected one."""
    if session.get("role") not in ROLES or site.settings_store() is None:
        return []
    out = []
    for e in site.load_ensembles():
        connected = bool(e.get("connected"))
        if job == "manage":
            if can_manage(e):
                out.append({"id": e["id"], "name": ens_name(e), "connected": connected})
        elif connected:
            out.append({"id": e["id"], "name": ens_name(e), "connected": True})
    return out


def chosen_ensemble(job):
    """The ensemble to open a job with: the one chosen last time if it's on the job's list, else the first."""
    choices = ens_choices(job)
    for c in choices:
        if c["id"] == session.get("ens"):
            return c
    return choices[0] if choices else None


@app.context_processor
def inject():
    role = session.get("role") if session.get("role") in ROLES else None
    ens_id = (request.view_args or {}).get("ens_id")
    ens = site.get_ensemble(ens_id) if ens_id and role else None
    job, tab = SECTIONS.get(request.endpoint or "", ("", ""))
    out = {"band_name": config.band_name, "credit": CREDIT, "role": role,
           "lead_name": session.get("lead_name", ""), "manage": bool(ens and can_manage(ens)),
           "local_mode": site.local_mode(), "job": job, "job_tab": tab, "job_name": SECTION_NAMES.get(job, ""),
           "who": (session.get("lead_name", "") if role == "lead" else "Admin" if role == "admin" else "Band member"),
           "cur_ens": None, "ens_list": [], "fix_n": 0, "site_logo": None}
    try:
        lg = Logos.site_logo()
        if lg:
            out["site_logo"] = {"name": lg["name"],
                                "url": url_for("site_logo_image", v=(lg.get("hash") or "")[:10])}
    except Exception:
        pass
    if ens and job in SWITCH_FIRST:
        session["ens"] = ens["id"]
        out["cur_ens"] = {"id": ens["id"], "name": ens_name(ens)}
        out["ens_list"] = ens_choices(job)
        if job == "manage" and can_manage(ens):
            try:
                v = EnsembleView(ens)
                out["fix_n"] = fix_count(v) if v.connected else 0
            except Exception:
                pass
    return out


@app.template_filter("when")
def when(value):
    """2026-11-08T19:29:43 (or a datetime) -> 8 Nov 2026, 19:29."""
    import datetime
    if isinstance(value, str):
        try:
            value = datetime.datetime.fromisoformat(value.replace("Z", ""))
        except ValueError:
            return value
    if not isinstance(value, datetime.datetime):
        return value or ""
    return f"{value.day} {value:%b %Y, %H:%M}"


def is_admin():
    return session.get("role") == "admin"


def lead_key():
    """The logged-in lead's account key, or "" (band member, admin)."""
    return session.get("lead", "") if session.get("role") == "lead" else ""


def can_manage(ens):
    """Admin: every ensemble. A lead: the ensembles their account looks after. Band members: none."""
    if not ens:
        return False
    if is_admin():
        return True
    return bool(lead_key()) and ens.get("lead") == lead_key()


def admin_only(fn):
    @functools.wraps(fn)
    def wrapper(*a, **kw):
        if not is_admin():
            abort(403)
        return fn(*a, **kw)
    return wrapper


def manager_only(fn):
    """The ensemble's lead or the admin (routes with an ens_id)."""
    @functools.wraps(fn)
    def wrapper(*a, **kw):
        if not can_manage(site.get_ensemble(kw.get("ens_id", ""))):
            abort(403)
        return fn(*a, **kw)
    return wrapper


@app.before_request
def same_site_only():
    """A form or request that changes something must come from this site's own pages. Browsers say where a
    request came from (Origin, else Referer); one from another website is refused, so a page elsewhere can't
    act for someone logged in here. Devices and other servers send neither, and use keys, not the login."""
    if request.method in ("GET", "HEAD", "OPTIONS"):
        return None
    came_from = request.headers.get("Origin") or request.headers.get("Referer")
    if not came_from:
        return None
    host = "" if came_from == "null" else urlparse(came_from).netloc   # "null": a sandboxed or hidden page
    if host.lower() != request.host.lower():
        abort(403)
    return None


@app.after_request
def safety_headers(resp):
    """Browsers mustn't guess a file's type, and other websites mustn't show these pages inside theirs."""
    resp.headers.setdefault("X-Content-Type-Options", "nosniff")
    resp.headers.setdefault("X-Frame-Options", "SAMEORIGIN")
    resp.headers.setdefault("Referrer-Policy", "same-origin")
    if not site.local_mode():
        resp.headers.setdefault("Strict-Transport-Security", "max-age=31536000")
    return resp


@app.before_request
def nightly_update():
    """(12 Dec) Other bands' sites update themselves once a night (bmm/selfupdate.py)."""
    from bmm import selfupdate
    try:
        selfupdate.maybe_check()
    except Exception as e:  # never let it stop a page
        app.logger.warning("self-update check: %s", e)
    return None


@app.before_request
def need_login():
    if request.endpoint in PUBLIC or request.endpoint is None:
        return None
    if session.get("role") not in ROLES:
        return redirect(url_for("login", next=request.full_path))
    at = session.get("at")
    if not isinstance(at, int) or time.time() - at > LOGIN_SECONDS:
        # a day since logging in (or a login from before logins had a time): log in again
        session.clear()
        flash("Please log in again: logins last a day.")
        return redirect(url_for("login", next=request.full_path))
    if session.get("role") == "lead" and not accounts.get(session.get("lead", "")):
        # the account was removed by the admin
        session.clear()
        flash("That lead account no longer exists.")
        return redirect(url_for("login"))
    return None


def browser_id():
    """A random id for this browser (a long-lived cookie), so a band member can still change a
    setlist they've just made. Stored in setlists only as a hash."""
    bid = request.cookies.get(BROWSER_COOKIE, "")
    if not re.match(r"^[A-Za-z0-9_-]{20,64}$", bid):
        bid = getattr(request, "_new_browser", None) or pysecrets.token_urlsafe(24)
        request._new_browser = bid
    return bid


def browser_hash():
    return hashlib.sha256(("bmm-browser\n" + browser_id()).encode()).hexdigest()[:24]


@app.after_request
def keep_browser_id(resp):
    bid = getattr(request, "_new_browser", None)
    if bid:
        resp.set_cookie(BROWSER_COOKIE, bid, max_age=60 * 60 * 24 * 400, httponly=True,
                        secure=not site.local_mode(), samesite="Lax")
    return resp


def made_here(plan):
    """A setlist this browser made, less than an hour ago."""
    by = plan.get("made_by") if isinstance(plan.get("made_by"), dict) else {}
    if not by.get("browser") or not hmac.compare_digest(str(by["browser"]), browser_hash()):
        return False
    try:
        made = time.mktime(time.strptime(str(plan.get("created", ""))[:19], "%Y-%m-%dT%H:%M:%S"))
    except ValueError:
        return False
    return time.time() - made < OWN_SETLIST_SECONDS


def can_change_plan(view, plan):
    """Replace, edit or archive this setlist: the ensemble's lead, the admin, or the band member
    who made it in this browser in the last hour."""
    return can_manage(view.ens) or made_here(plan)


def made_by():
    return {"role": session.get("role"), "lead": lead_key() or None, "browser": browser_hash()}


def return_address():
    base = config.public_url or request.url_root.rstrip("/")
    return base + url_for("dropbox_callback")


@app.errorhandler(StoreError)
def store_error(e):
    return render_template("message.html", title="Dropbox problem", text=str(e)), 502


# ---------------------------------------------------------------------------
# Logging in
# ---------------------------------------------------------------------------

def own_page(address):
    """Is this an address on this site ("/...") to send someone on to? Not "//elsewhere", nor one that becomes
    that once a browser drops a tab or line break or turns a \\ round."""
    return (address.startswith("/") and not address.startswith("//") and "\\" not in address
            and all(ord(c) >= 32 and ord(c) != 127 for c in address))


@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        address = request.remote_addr or "?"
        wait = lockout.wait_left(address)
        if wait:
            flash(lockout.message(wait))
            return render_template("login.html", not_set=bool(config.missing())), 429
        pw = request.form.get("password", "")
        who = request.form.get("who", "")
        lead = ""
        if who == "lead":
            lead = accounts.check(request.form.get("username", ""), pw)
            role = "lead" if lead else None
        else:
            role = "admin" if config.admin_matches(pw) else "user" if config.user_matches(pw) else None
        if role:
            lockout.succeeded(address, admin=role == "admin")
            session.clear()
            session.permanent = True
            session["at"] = int(time.time())
            session["role"] = role
            if lead:
                session["lead"] = lead
                session["lead_name"] = (accounts.get(lead) or {}).get("username", lead)
                accounts.logged_in(lead)
            nxt = request.args.get("next") or url_for("home")
            return redirect(nxt if own_page(nxt) else url_for("home"))
        lockout.failed(address)
        time.sleep(1)
        wait = lockout.wait_left(address)
        flash(lockout.message(wait) if wait else
              ("That username and password don't match." if who == "lead" else "That password isn't right."))
        return render_template("login.html", not_set=bool(config.missing()), who=who,
                               username=request.form.get("username", ""))
    return render_template("login.html", not_set=bool(config.missing()), who="", username="")


@app.route("/logout", methods=["GET", "POST"])
def logout():
    """Asks first ("Are you sure you want to log out of …?"); the account menu asks in a pop-up and
    sends the POST straight away."""
    if request.method == "POST":
        session.clear()
        return redirect(url_for("login"))
    return render_template("logout.html")


@app.route("/privacy")
def privacy_page():
    """Public: Google asks for a privacy policy page before the YouTube sign-in can be published."""
    return render_template("privacy.html")


@app.route("/health")
def health():
    return {"ok": True}


# ---------------------------------------------------------------------------
# Home and setup
# ---------------------------------------------------------------------------

@app.route("/")
def home():
    """The landing page: a few steps for getting going, depending on who's logged in."""
    ready = site.settings_store() is not None
    mine, notes = [], []
    if ready and session.get("role") in ("admin", "lead"):
        for e in site.load_ensembles():
            if not can_manage(e):
                continue
            v = EnsembleView(e)
            if v.connected:
                try:
                    v.settings()
                except StoreError as err:        # say so here: otherwise it looks as if there's nothing to fix
                    notes.append(f"{ens_name(e)}: {err}")
            mine.append({"id": e["id"], "name": ens_name(e), "connected": v.connected,
                         "fix": fix_count(v) if v.connected else 0})
    if ready and is_admin():
        try:
            waiting = [l for l in accounts.open_links() if l.get("kind") == "lead"]
        except StoreError:
            waiting = []
        if waiting:
            notes.append(f"{len(waiting)} lead invite link{'s' if len(waiting) != 1 else ''} not used yet (Site admin → Leads).")
        if config.missing():
            notes.append("Some of the site's settings are missing (Site admin → Setup).")
        plain = [p["name"] for p in config.password_states() if p["state"] == "plain"]
        if plain:
            notes.append(f"{' and '.join(plain)} {'is' if len(plain) == 1 else 'are'} stored in plain text on the host: "
                         "Site admin → Setup → Passwords turns them into hashes.")
        for m in mine:
            if not m["connected"]:
                notes.append(f"{m['name']} is waiting for its lead to connect Dropbox.")
    return render_template("home.html", ready=ready, mine=mine, notes=notes, missing=config.missing())


@app.route("/setlists")
def setlists_home():
    c = chosen_ensemble("setlists")
    if not c:
        return render_template("nothing.html", job="Setlists", text="There are no ensembles with music on the site yet.")
    return redirect(url_for("setlists_page", ens_id=c["id"]))


@app.route("/annotate")
def annotate_home():
    c = chosen_ensemble("annotate")
    if not c:
        return render_template("nothing.html", job="Annotate", text="There are no ensembles with music on the site yet.")
    return redirect(url_for("annotations_page", ens_id=c["id"], player=request.args.get("player") or None))


@app.route("/manage")
def manage_start():
    if not (is_admin() or lead_key()):
        abort(403)
    c = chosen_ensemble("manage")
    if not c:
        return redirect(url_for("ensemble_new"))
    return redirect(url_for("manage_home", ens_id=c["id"]))


@app.route("/ensembles/<ens_id>/manage")
@manager_only
def manage_home(ens_id):
    """Manage music for one ensemble: its pieces, or connecting Dropbox when that's still to do."""
    ens = site.get_ensemble(ens_id) or abort(404)
    view = EnsembleView(ens)
    if view.connected:
        return redirect(url_for("library_page", ens_id=ens_id))
    lead = accounts.get(ens["lead"]) if ens.get("lead") else None
    return render_template("ensemble_connect.html", ens=ens, view=view, lead_account=lead)


@app.route("/switch")
def switch_ensemble():
    """The ensemble choice in the trail: the same page for the chosen ensemble where there is one."""
    to, ep = request.args.get("to", ""), request.args.get("from", "")
    if to == "+new":
        return redirect(url_for("ensemble_new"))
    ens = site.get_ensemble(to) or abort(404)
    job = SECTIONS.get(ep, ("", ""))[0]
    if job not in SWITCH_FIRST:
        job = "setlists"
    if job == "manage" and not can_manage(ens):
        abort(403)
    session["ens"] = ens["id"]
    target = ep if ep in SWITCH_SAME else SWITCH_FIRST[job]
    if job != "manage" and not ens.get("connected"):
        target = SWITCH_FIRST[job]
    extra = {"player": request.args["player"]} if request.args.get("player") and target == "annotations_page" else {}
    return redirect(url_for(target, ens_id=ens["id"], **extra))


@app.route("/admin")
@admin_only
def admin_page():
    """Site admin: setup, leads, Kobos, logos, and every ensemble on the site."""
    ready = site.settings_store() is not None
    ens = []
    if ready:
        for e in site.load_ensembles():
            lead = accounts.get(e["lead"]) if e.get("lead") else None
            ens.append({"id": e["id"], "name": ens_name(e), "connected": bool(e.get("connected")),
                        "account": e.get("account", ""), "lead": lead["username"] if lead else ""})
    return render_template("admin.html", ready=ready, ensembles=ens, missing=config.missing())


@app.route("/setup")
@admin_only
def setup():
    return _setup_page()


def _setup_page(names_typed=None, made_hash=None):
    """names_typed: what the admin typed in the names editor, shown again (opened) after a refusal."""
    import hashlib
    store = site.settings_store()
    info = {"missing": config.missing(), "linked": store is not None, "account": None,
            "names": [], "has_site_file": False, "names_rev": "", "names_typed": names_typed}
    if store is not None:
        info["account"] = store.account_name()
        try:
            data = store.read(workbook.SITE_FILE, cache=True)
            info["has_site_file"] = True
            info["names"] = site_names()
            info["names_rev"] = hashlib.sha256(data).hexdigest()[:16]
        except NotFound:
            pass
    from bmm import selfupdate
    return render_template("setup.html", info=info, return_address=return_address(),
                           yt=youtube.status(), yt_return=youtube_return_address(), yt_site=_site_parts(),
                           upd=selfupdate.status(),
                           waiting=selfupdate.waiting() if selfupdate.hook() else None,
                           passwords=config.password_states(), made_hash=made_hash)


@app.route("/setup/update-now", methods=["POST"])
@admin_only
def setup_update_now():
    """(15 Dec, John) The admin's Update now button (bmm/selfupdate.py)."""
    from bmm import selfupdate
    flash(selfupdate.update_now())
    return redirect(url_for("setup") + "#updates")


@app.route("/setup/password-hash", methods=["POST"])
@admin_only
def setup_password_hash():
    """(15 Dec) The hash of a typed password, to paste into the host in place of ADMIN_PASSWORD or
    USER_PASSWORD. Nothing is kept: the page shows it once."""
    pw, again = request.form.get("password", ""), request.form.get("again", "")
    if not pw:
        flash("Type a password first.")
    elif pw != again:
        flash("The two passwords don't match: nothing was made.")
    else:
        resp = make_response(_setup_page(made_hash=config_hash_password(pw)))
        resp.headers["Cache-Control"] = "no-store"
        return resp
    return redirect(url_for("setup") + "#passwords")


@app.route("/setup/rename-player", methods=["POST"])
@admin_only
def setup_rename_player():
    """(15 Nov) Rename a player everywhere (bmm/players.py)."""
    from bmm import players as Players
    try:
        r = Players.rename(request.form.get("old", ""), request.form.get("new", ""), by="admin")
        _names_memo.clear()
        _fix_memo.clear()
        flash(f"{r['old']} is now {r['new']}: {r['ensembles']} ensemble{'s' if r['ensembles'] != 1 else ''} and "
              f"{r['annotations']} annotation record{'s' if r['annotations'] != 1 else ''} changed. Kobos follow at their next sync.")
    except Players.RenameError as e:
        flash(str(e))
    except (StoreError, ValueError) as e:
        flash(f"Dropbox stopped part way through ({e}). Nothing is lost: rename them again to finish.")
    return redirect(url_for("setup") + "#names")


def workbook_names_now():
    from bmm.ensemble import site_names
    return site_names()


@app.route("/setup/names", methods=["POST"])
@admin_only
def setup_names():
    """The names list edited on the Setup page: one name per line, in the order typed. Refused if
    Site Settings.xlsx changed since the page was opened (what was typed is shown again)."""
    import hashlib
    typed = request.form.get("names", "")
    names, seen, dupes = [], set(), []
    for line in typed.splitlines():
        n = " ".join(line.split())[:60]
        if not n:
            continue
        if n.lower() in seen:
            dupes.append(n)
            continue
        seen.add(n.lower())
        names.append(n)
    if dupes:
        flash("Each name can only be on the list once: " + ", ".join(dupes) + ". Nothing was saved.")
        return _setup_page(typed)
    if not names:
        flash("The list can't be empty. Nothing was saved.")
        return _setup_page(typed)
    from bmm import renames as Renames
    held = [n for n in names if n.lower() in Renames.taken_names()
            and n.lower() not in {x.lower() for x in workbook_names_now()}]
    if held:
        flash("Renamed lately, and Kobos are still being told (up to 30 days): " + ", ".join(held)
              + ". Add them again later. Nothing was saved.")
        return _setup_page(typed)
    store = site.settings_store()
    try:
        data = store.read(workbook.SITE_FILE)
    except NotFound:
        flash("There's no Site Settings.xlsx yet: create it first.")
        return redirect(url_for("setup"))
    if hashlib.sha256(data).hexdigest()[:16] != request.form.get("rev", ""):
        flash("Site Settings.xlsx changed since you opened this page (edited in Dropbox or Excel, perhaps). "
              "The list below is what you typed; the saved list is above it. Check them and save again.")
        return _setup_page(typed)
    before = workbook.read_site_names(data)
    store.write(workbook.SITE_FILE, workbook.write_site_names(data, names))
    old = {n.lower() for n in before}
    added = [n for n in names if n.lower() not in old]
    gone = [n for n in before if n.lower() not in seen]
    bits = []
    if added:
        bits.append("added " + ", ".join(added))
    if gone:
        bits.append("taken off " + ", ".join(gone))
    flash(f"Names list saved: {len(names)} name{'' if len(names) == 1 else 's'}" +
          (" (" + "; ".join(bits) + ")." if bits else "."))
    return redirect(url_for("setup") + "#names")


@app.route("/setup/connect", methods=["POST"])
@admin_only
def setup_connect():
    if not (config.app_key and config.app_secret):
        flash("Set DBX_APP_KEY and DBX_APP_SECRET on the host first.")
        return redirect(url_for("setup"))
    state = pysecrets.token_urlsafe(24)
    with _pending_lock:
        _pending[state] = {"kind": "setup", "at": time.time()}
    return redirect(site.authorize_url(config.app_key, return_address(), state))


def _site_parts():
    """The site's addresses as Google's Branding page asks for them."""
    from urllib.parse import urlparse
    base = (config.public_url or request.url_root).rstrip("/")
    return {"home": base + "/", "privacy": base + url_for("privacy_page"), "domain": urlparse(base).hostname or ""}


def youtube_return_address():
    base = config.public_url or request.url_root.rstrip("/")
    return base + url_for("youtube_callback")


@app.route("/setup/youtube/connect", methods=["POST"])
@admin_only
def youtube_connect():
    if not youtube.configured():
        flash("Add YT_CLIENT_ID and YT_CLIENT_SECRET on the host first (steps 1 to 4), then redeploy.")
        return redirect(url_for("setup") + "#youtube")
    if site.settings_store() is None:
        flash("Connect the site's Dropbox first.")
        return redirect(url_for("setup"))
    state = pysecrets.token_urlsafe(24)
    with _pending_lock:
        _pending[state] = {"kind": "youtube", "at": time.time()}
    return redirect(youtube.connect_url(youtube_return_address(), state))


@app.route("/youtube/callback")
@admin_only
def youtube_callback():
    """Google sends the admin back here after they allow the site to use their YouTube channel."""
    state = request.args.get("state", "")
    with _pending_lock:
        pending = _pending.pop(state, None)
    if not pending or pending.get("kind") != "youtube":
        return render_template("message.html", title="Please try again",
                               text="This connection step had expired or was already used (the website may "
                                    "have restarted in between). Choose Connect YouTube again."), 400
    if request.args.get("error"):
        return render_template("message.html", title="YouTube not connected",
                               text=f"Google said: {request.args['error']}. Nothing was changed."), 400
    try:
        channel = youtube.finish_connect(request.args.get("code", ""), youtube_return_address())
    except youtube.YouTubeError as e:
        return render_template("message.html", title="YouTube not connected", text=str(e)), 400
    flash(f"YouTube connected: playlists will be made on the channel “{channel}”.")
    return redirect(url_for("setup") + "#youtube")


@app.route("/setup/youtube/disconnect", methods=["POST"])
@admin_only
def youtube_disconnect():
    youtube.disconnect()
    flash("YouTube disconnected. Playlists already made stay on the channel; setlists keep their links.")
    return redirect(url_for("setup") + "#youtube")


@app.route("/setup/site-file", methods=["POST"])
@admin_only
def setup_site_file():
    store = site.settings_store()
    try:
        store.read(workbook.SITE_FILE)
        flash("Site Settings.xlsx is already there; nothing changed.")
    except NotFound:
        store.write(workbook.SITE_FILE, workbook.site_template())
        flash("Site Settings.xlsx has been put in the site's app folder in your Dropbox. Add the names, then reload this page.")
    return redirect(url_for("setup"))


@app.route("/setup/site-settings.xlsx")
@admin_only
def site_file_download():
    store = site.settings_store()
    try:
        data = store.read(workbook.SITE_FILE)
    except (NotFound, AttributeError):
        data = workbook.site_template()
    return send_file(io.BytesIO(data), as_attachment=True, download_name="Site Settings.xlsx")


@app.route("/guide")
def guide():
    return render_template("guide.html", return_address=return_address())


# ---------------------------------------------------------------------------
# Dropbox sends people back here after they allow an app
# ---------------------------------------------------------------------------

@app.route("/dropbox/callback")
def dropbox_callback():
    """Dropbox sends people back here after they allow the site's app."""
    state = request.args.get("state", "")
    with _pending_lock:
        now = time.time()
        for k in [k for k, v in _pending.items() if now - v["at"] > 1800]:
            _pending.pop(k, None)
        pending = _pending.pop(state, None)
    if not pending:
        return render_template("message.html", title="Please try again",
                               text="This connection step had expired or was already used (the website may "
                                    "have restarted in between). Start the connection again."), 400
    if request.args.get("error"):
        detail = (request.args.get("error_description") or request.args["error"]).splitlines()[0]
        return render_template("message.html", title="Not connected", text=f"Dropbox said: {detail}"), 400
    token = site.exchange_code(config.app_key, config.app_secret, request.args.get("code", ""), return_address())
    if pending["kind"] == "setup":
        return render_template("setup_token.html", token=token)
    ens = site.get_ensemble(pending["ens_id"])
    if not ens:
        abort(404)
    if pending["kind"] == "storage":
        return _storage_added(ens, token)
    if pending["kind"] == "storage_again":
        return _storage_reconnected(ens, pending["n"], token)
    try:
        found = site.check_account(ens, token)
    except site.StorageProblem as e:
        return render_template("message.html", title="That's a different Dropbox account", text=str(e)), 409
    if found["kind"] == "move":
        state = pysecrets.token_urlsafe(24)
        with _pending_lock:
            _pending[state] = {"kind": "move", "ens_id": ens["id"], "token": token, "at": time.time()}
        return render_template("ensemble_move.html", ens=ens, found=found, state=state)
    return _connected(ens, token)


@app.route("/ensembles/<ens_id>/connect/move", methods=["POST"])
@manager_only
def ensemble_move(ens_id):
    """(29 Dec, John) The lead's yes to moving an ensemble to another Dropbox account (site.check_account found a
    copy of its folder there)."""
    ens = site.get_ensemble(ens_id) or abort(404)
    with _pending_lock:
        pending = _pending.pop(request.form.get("state", ""), None)
    if (not pending or pending["kind"] != "move" or pending["ens_id"] != ens_id
            or time.time() - pending["at"] > 1800):
        flash("That step had expired, so nothing was changed. Connect with Dropbox again.")
        return redirect(url_for("storage_page", ens_id=ens_id))
    return _connected(ens, pending["token"])


def _connected(ens, token):
    """Keep a Dropbox connection that's been checked. Afterwards: what to do next for a new ensemble, the
    Storage page for one that was connected before."""
    again = bool(ens.get("connected"))
    account = site.connect_ensemble(ens["id"], token)
    forget_plans(ens["id"])
    ens = site.get_ensemble(ens["id"])
    _names_memo.pop(ens["id"], None)
    _fix_memo.pop(ens["id"], None)
    there = _ensure_workbook(ens, again)
    if not again:
        return render_template("joined.html", ens=ens, account=account)
    if ens.get("extra"):
        site.write_links(ens)
    flash(f"{ens.get('label', '')} is connected to {account}'s Dropbox." if there else
          f"Connected to {account}'s Dropbox, but Ensemble Settings.xlsx isn't in the folder “{ens.get('folder', '')}” there. "
          "Devices keep the music they have until it's back: see Things to fix.")
    return redirect(url_for("storage_page", ens_id=ens["id"]))


def _ensure_workbook(ens, again=False):
    """A new ensemble's folder: a blank settings workbook and Music/01, unless it already has a workbook.
    again: it was connected before, so a missing workbook has been moved or deleted, and a blank one in its place
    would take everyone's parts away: none is made unless the folder is empty and never had music.
    -> whether there's a workbook now"""
    store = site.ensemble_store(ens)
    try:
        store.read(workbook.ENSEMBLE_FILE)
    except NotFound:
        if again and (keepsafe.seen(ens["id"]) or store.list_files("/")):
            return False
        try:
            names = site_names()
        except StoreError:
            names = []
        data = workbook.ensemble_template(ens.get("label", ""), names=names)
        store.write(workbook.ENSEMBLE_FILE, data)
        store.create_folder("/Music/01")
    return True


# ---------------------------------------------------------------------------
# Ensembles: adding (admin), the lead's invite, the ensemble page
# ---------------------------------------------------------------------------

@app.route("/ensembles/new", methods=["GET", "POST"])
def ensemble_new():
    """A lead (or the admin) adds an ensemble: its name, then straight on to connecting Dropbox."""
    if not (is_admin() or lead_key()):
        abort(403)
    if site.settings_store() is None:
        flash("The site isn't set up yet." if not is_admin() else "Connect your Dropbox first (Setup).")
        return redirect(url_for("setup") if is_admin() else url_for("home"))
    if request.method == "POST":
        label = " ".join(request.form.get("label", "").split())
        if not label:
            flash("Give the ensemble a name.")
        else:
            try:
                ens = site.add_ensemble(label, lead=lead_key())
            except ValueError as e:
                flash(str(e))
                return render_template("ensemble_new.html", label=label)
            return _connect(ens)
    return render_template("ensemble_new.html", label="")


def _connect(ens):
    """Off to Dropbox to connect (or connect again) an ensemble's folder."""
    if site.local_mode():
        return _connected(ens, "")
    if not (config.app_key and config.app_secret):
        return render_template("message.html", title="Not ready yet",
                               text="This site's Dropbox app isn't set up yet. Ask the site's admin."), 503
    state = pysecrets.token_urlsafe(24)
    with _pending_lock:
        _pending[state] = {"kind": "join", "ens_id": ens["id"], "at": time.time()}
    return redirect(site.authorize_url(config.app_key, return_address(), state))


@app.route("/ensembles/<ens_id>/connect", methods=["POST"])
@manager_only
def ensemble_connect(ens_id):
    """Connect the ensemble's Dropbox folder (first time, or again if the connection broke)."""
    return _connect(site.get_ensemble(ens_id))


@app.route("/ensembles/<ens_id>")
def ensemble_page(ens_id):
    """Old address of the ensemble page: its setlists now (or, before Dropbox is connected, Manage music)."""
    ens = site.get_ensemble(ens_id) or abort(404)
    if not ens.get("connected"):
        if can_manage(ens):
            return redirect(url_for("manage_home", ens_id=ens_id))
        return render_template("message.html", title=ens_name(ens),
                               text="Waiting for the ensemble's lead to connect its Dropbox folder."), 404
    return redirect(url_for("setlists_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/issues")
@manager_only
def issues_page(ens_id):
    view = _view(ens_id)
    to_fix, hidden = Issues.shown(view)
    _fix_memo[view.id] = (time.time(), len(to_fix))
    return render_template("issues.html", ens=view.ens, view=view, to_fix=to_fix, hidden_issues=hidden,
                           open_issue=request.args.get("open", ""), s=view.settings())


@app.route("/ensembles/<ens_id>/storage")
@manager_only
def storage_page(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    view = EnsembleView(ens)
    lead = accounts.get(ens["lead"]) if ens.get("lead") else None
    stor, trouble = [], ""
    if view.connected:
        try:
            stor = view.storage_list()
        except StoreError as e:          # still show the page: Connect again is on it
            trouble = str(e)
    return render_template("storage.html", ens=ens, view=view, lead_account=lead, stor=stor, trouble=trouble)


@app.route("/ensembles/<ens_id>/issues/fix", methods=["POST"])
@manager_only
def issue_fix(ens_id):
    view = _view(ens_id)
    issue, action = request.form.get("issue", ""), request.form.get("action", "")
    try:
        if action == "add_name" and not is_admin():
            raise Issues.FixProblem("Only the site's admin can add names to the site names list. Ask them, "
                                    "or use one of the other fixes.")
        if action == "ignore":
            Issues.ignore(view.ens, issue)
            flash("Hidden. \u201cCheck for issues\u201d shows hidden issues again.")
        else:
            flash(Issues.fix(view, issue, action, request.form))
    except Issues.FixProblem as e:
        flash(str(e))
    except StoreError as e:
        flash(f"That didn't work: {e}")
    group = request.form.get("group") if action != "ignore" else None
    _fix_memo.pop(ens_id, None)
    return redirect(url_for("issues_page", ens_id=ens_id, open=group or None))


@app.route("/ensembles/<ens_id>/issues/check", methods=["POST"])
@manager_only
def issue_check(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    n = Issues.unhide_all(ens)
    for _n, store in site.storages(ens):
        store.forget()
    st = site.settings_store()
    if st is not None and hasattr(st, "forget"):
        st.forget()
    flash("Checked again" + (f": {n} hidden issue{'s are' if n != 1 else ' is'} shown again." if n else "."))
    _fix_memo.pop(ens_id, None)
    return redirect(url_for("issues_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/storage/add", methods=["POST"])
@manager_only
def storage_add(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    if site.local_mode():
        return _storage_added(ens, "")
    state = pysecrets.token_urlsafe(24)
    with _pending_lock:
        _pending[state] = {"kind": "storage", "ens_id": ens["id"], "at": time.time()}
    return redirect(site.authorize_url(config.app_key, return_address(), state))


def _storage_added(ens, token):
    try:
        n = site.add_storage(ens["id"], token)
    except site.StorageProblem as e:
        flash(str(e))
        return redirect(url_for("storage_page", ens_id=ens["id"]))
    flash(f"Storage {n} added. Its Music folder has the same part folders as storage 1: put new pieces in "
          "whichever has room.")
    return redirect(url_for("storage_page", ens_id=ens["id"]))


@app.route("/ensembles/<ens_id>/storage/<int:n>/connect", methods=["POST"])
@manager_only
def storage_connect(ens_id, n):
    """Connect an extra storage again, with the same Dropbox account (after its sign-in stopped
    working, or so new app permissions apply). Nothing in its folder changes."""
    ens = site.get_ensemble(ens_id) or abort(404)
    if n not in [x["n"] for x in ens.get("extra") or []]:
        abort(404)
    if site.local_mode():
        return _storage_reconnected(ens, n, "")
    state = pysecrets.token_urlsafe(24)
    with _pending_lock:
        _pending[state] = {"kind": "storage_again", "ens_id": ens["id"], "n": n, "at": time.time()}
    return redirect(site.authorize_url(config.app_key, return_address(), state))


def _storage_reconnected(ens, n, token):
    try:
        account = site.reconnect_storage(ens["id"], n, token)
    except site.StorageProblem as e:
        flash(str(e))
        return redirect(url_for("storage_page", ens_id=ens["id"]))
    flash(f"Storage {n} ({account}) is connected again.")
    return redirect(url_for("storage_page", ens_id=ens["id"]))


@app.route("/ensembles/<ens_id>/storage/<int:n>/remove", methods=["POST"])
@manager_only
def storage_remove(ens_id, n):
    ens = site.get_ensemble(ens_id) or abort(404)
    if n == 1 or n not in [x["n"] for x in ens.get("extra") or []]:
        abort(404)
    if request.form.get("confirm") != "disconnect":
        flash("Type disconnect to confirm.")
        return redirect(url_for("storage_page", ens_id=ens_id))
    site.remove_storage(ens_id, n)
    flash(f"Storage {n} has been disconnected. Its Dropbox folder hasn't been touched, but its pieces are no "
          "longer in the library.")
    return redirect(url_for("storage_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/remove", methods=["POST"])
@manager_only
def ensemble_remove(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    if request.form.get("confirm") != "remove":
        flash("Type remove to confirm.")
        return redirect(url_for("storage_page", ens_id=ens_id))
    site.remove_ensemble(ens_id)
    flash(f"{ens_name(ens)} has been removed from this site. Its Dropbox folder hasn't been touched.")
    if session.get("ens") == ens_id:
        session.pop("ens", None)
    return redirect(url_for("home"))


@app.route("/ensembles/<ens_id>/template.xlsx")
@manager_only
def ensemble_template_download(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    return send_file(io.BytesIO(workbook.ensemble_template(ens.get("label", ""))), as_attachment=True,
                     download_name="Ensemble Settings.xlsx")


@app.route("/ensembles/<ens_id>/workbook.xlsx")
@manager_only
def ensemble_workbook_download(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    store = site.ensemble_store(ens) or abort(404)
    return send_file(io.BytesIO(store.read(workbook.ENSEMBLE_FILE)), as_attachment=True,
                     download_name="Ensemble Settings.xlsx")


@app.route("/ensembles/<ens_id>/refresh", methods=["POST"])
@manager_only
def ensemble_refresh(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    for _n, store in site.storages(ens):
        store.forget()
    _fix_memo.pop(ens_id, None)
    back = request.form.get("back") or ""
    return redirect(back if own_page(back) else url_for("library_page", ens_id=ens_id))


# ---------------------------------------------------------------------------
# Setlists: the builder, plans, downloads
# ---------------------------------------------------------------------------

def _view(ens_id):
    ens = site.get_ensemble(ens_id) or abort(404)
    view = EnsembleView(ens)
    if not view.connected:
        abort(404)
    return view


app.jinja_env.tests["divider"] = Setlist.is_divider
app.jinja_env.filters["divider_name"] = Setlist.divider_name


def _youtube_playlist(view, title, pieces, choice):
    """Start keeping a setlist's YouTube playlist in step, when it has (or is given) the tick.
    -> (playlist {id, url} or None = keep the stored one, a note for the admin or "")."""
    if choice is None:
        try:
            choice = bool(view.load_plan(title, parts=False).get("youtube"))
        except (NotFound, ValueError):
            choice = False
        quiet = True
    else:
        quiet = False
    if not choice:
        return None, ""
    if not youtube.connected():
        return None, ("" if quiet else "YouTube isn't connected (Setup → YouTube), so there's no playlist yet: "
                      "save the setlist again once it is.")
    try:
        return youtube.start(view, title, pieces), ("" if quiet else "The YouTube playlist is being updated.")
    except youtube.YouTubeError as e:
        return None, ("" if quiet else f"The YouTube playlist wasn't updated: {e}")


def _setlist_base(title):
    """The setlist as the builder's page had it when opened, if it's the one being saved; else None."""
    same = lambda t: safe_name(t).lower()
    if not request.form.get("editing") or same(request.form["editing"]) != same(title):
        return None
    try:
        base = json.loads(request.form.get("base") or "null")
    except ValueError:
        base = None
    return base if isinstance(base, dict) else None


def _setlist_clash(title, old):
    """(29 Dec, John) Would saving undo someone else's work? Yes when the setlist on the site isn't the one this page
    was opened with, unless they've been shown that version and chose Save mine anyway, or were asked "replace
    it?" about one that was there already and hasn't been saved since."""
    if request.form.get("replace") == Setlist.mark(old):
        return False
    base = _setlist_base(title)
    if base is not None:
        return Setlist.mark(base) != Setlist.mark(old)
    knew = request.form.get("knew", "").strip().lower() == title.lower()
    return not (knew and str(old.get("updated") or "") <= request.form.get("opened", ""))


@app.route("/ensembles/<ens_id>/builder", methods=["GET", "POST"])
def builder(ens_id):
    view = _view(ens_id)
    clash = None
    if request.method == "POST":
        title = request.form.get("title", "").strip()
        try:
            pieces = [p for p in json.loads(request.form.get("pieces", "[]")) if isinstance(p, str) and p.strip()]
        except ValueError:
            pieces = []
        # Dividers: tidy the name; an empty one is dropped.
        pieces = [Setlist.make_divider(Setlist.divider_name(p)) if Setlist.is_divider(p) else p for p in pieces]
        pieces = [p for p in pieces if p]
        try:
            old = view.load_plan(title, parts=False) if title else None
        except NotFound:
            old = None
        if not title:
            flash("Give the setlist a title.")
        elif not any(not Setlist.is_divider(p) for p in pieces):
            flash("Add at least one piece.")
        elif old is not None and not can_change_plan(view, old):
            flash(f"There's already a setlist called “{old.get('title', title)}”. Only its ensemble's lead can "
                  "replace it, so give yours another title (for example with V2 on the end).")
        elif old is not None and _setlist_clash(title, old):
            clash = {"title": old.get("title", title), "mark": Setlist.mark(old),
                     "pieces": sum(1 for p in old.get("pieces") or [] if not Setlist.is_divider(p))}
            base = _setlist_base(title)
            clash["changes"] = Setlist.changes(base, old) if base is not None else None
        else:
            # YouTube playlist: only the lead and admin see the tick box; anyone else's save keeps the
            # setlist's choice.
            choice = (request.form.get("youtube") == "on") if can_manage(view.ens) else None
            playlist, yt_note = _youtube_playlist(view, title, pieces, choice)
            view.save_plan(title, pieces, request.form.get("include_title") == "on",
                           request.form.get("include_index") == "on", youtube=choice, playlist=playlist,
                           made_by=None if old is not None else made_by(),
                           logo=request.form.get("logo", "") if "logo" in request.form else None)
            saved = view.load_plan(title, parts=False)
            flash(f"Saved “{title}”." + (" Kobos pick it up at their next sync." if saved.get("status") != "archived"
                                          else " It's archived, so Kobos don't get it until it's made active.")
                  + (" " + yt_note if yt_note else ""))
            return redirect(url_for("plan_page", ens_id=ens_id, title=title))
        plan = {"title": title, "pieces": pieces, "include_title": request.form.get("include_title") == "on",
                "include_index": request.form.get("include_index") == "on",
                "youtube": request.form.get("youtube") == "on", "logo": request.form.get("logo", "")}
    else:
        plan = None
        if request.args.get("plan"):
            try:
                plan = view.load_plan(request.args["plan"], parts=False)
                if not can_change_plan(view, plan):
                    flash("Only the ensemble's lead can change this setlist (or whoever made it, for an hour "
                          "after). Start a new one from it instead.")
                    return redirect(url_for("builder", ens_id=ens_id, **{"from": plan.get("title", "")}))
            except NotFound:
                flash("That setlist wasn't found.")
        elif request.args.get("from"):
            # Start a new setlist from an existing one (often an archived one): same pieces and
            # options, a new title; the original isn't touched.
            try:
                src = view.load_plan(request.args["from"], parts=False)
                plan = {"title": time.strftime("%Y%m%d - "), "pieces": src.get("pieces", []),
                        "include_title": src.get("include_title", False),
                        "include_index": src.get("include_index", True), "from": src.get("title"),
                        "youtube": bool(src.get("youtube")), "logo": src.get("logo", "")}
            except NotFound:
                flash("That setlist wasn't found.")
        if plan is None:
            plan = {"title": time.strftime("%Y%m%d - "), "pieces": [], "include_title": False,
                    "include_index": True}
    videos = view.settings()["videos"]
    library = [{"title": t, "length": workbook.fmt_length((videos.get(k) or {}).get("length"))}
               for k, t in view.pieces_sorted()]
    all_plans = view.plans()
    existing = [p["title"] for p in all_plans]
    editing = request.form.get("editing") or request.args.get("plan") or ""
    # the setlist as it was when this page was first opened, and when that was (kept through a refused save)
    base = request.form.get("base", "") if request.method == "POST" else \
        json.dumps(Setlist.contents(plan)) if plan.get("created") else ""
    opened = request.form.get("opened", "") if request.method == "POST" else time.strftime("%Y-%m-%dT%H:%M:%S")
    return render_template("builder.html", mode="setlist", view=view, plan=plan, library=library, existing=existing,
                           base=base, opened=opened, clash=clash,
                           editing=editing, all_plans=all_plans, filters=view.filters(), divider=Setlist.DIVIDER,
                           yt=youtube.status() if can_manage(view.ens) and any(v.get("link") for v in videos.values()) else None,
                           logos=Logos.list_logos(),
                           mine=[p["title"] for p in all_plans if can_change_plan(view, p)])


@app.route("/ensembles/<ens_id>/settings", methods=["GET", "POST"])
@manager_only
def ensemble_settings(ens_id):
    """Edit Ensemble Settings.xlsx (Ensemble + Parts sheets) on the website."""
    view = _view(ens_id)
    error, state = None, None
    if request.method == "POST":
        try:
            payload = json.loads(request.form.get("data") or "{}")
        except ValueError:
            payload = {}
        try:
            flash(SettingsEditor.save(view, payload, request.form.get("rev", "")))
            _names_memo.pop(ens_id, None)
            return redirect(url_for("ensemble_settings", ens_id=ens_id))
        except SettingsEditor.EditError as e:
            error = str(e)
        except StoreError as e:
            error = f"Dropbox didn't take it: {e}"
        try:
            state = SettingsEditor.state(view)
        except (SettingsEditor.EditError, StoreError) as e:
            flash(str(e))
            return redirect(url_for("manage_home", ens_id=ens_id))
        if "rev" in request.form and state["rev"] == request.form.get("rev"):
            # keep what they typed (the workbook hasn't changed under them)
            for k in ("name", "allow_downloads", "lead", "players", "parts", "videos"):
                if k in payload:
                    state[k] = payload[k]
    else:
        try:
            state = SettingsEditor.state(view)
        except (SettingsEditor.EditError, StoreError) as e:
            flash(str(e))
            return redirect(url_for("manage_home", ens_id=ens_id))
    return render_template("ensemble_settings.html", view=view, state=state, error=error,
                           yt_connected=youtube.connected())


@app.route("/ensembles/<ens_id>/settings/folder", methods=["GET", "POST"])
@manager_only
def folder_change(ens_id):
    """(15 Nov) Give a part folder a new number, safely: its music in every storage, players' annotations,
    the Parts sheet (row and Also include) and the rename log for Kobos."""
    view = _view(ens_id)
    old = workbook.norm_folder(request.values.get("from", ""))
    new = request.form.get("to", "").strip()
    busy = view.ens.get("busy") if isinstance(view.ens.get("busy"), dict) else None
    error = None
    if request.method == "POST":
        try:
            r = Library.change_folder(view, old, new, by=session.get("lead_name") or session.get("role", ""))
            _names_memo.pop(ens_id, None)
            _fix_memo.pop(ens_id, None)
            flash(f"Folder {r['from']} is now folder {r['to']}: its music and {r['annotations']} annotation "
                  f"record{'s' if r['annotations'] != 1 else ''} moved. Kobos follow at their next sync.")
            return redirect(url_for("ensemble_settings", ens_id=ens_id))
        except Library.LibraryError as e:
            error = str(e)
        except StoreError as e:
            error = (f"Dropbox stopped part way through ({e}). Nothing is lost: press the button again to "
                     "finish the change.")
            view = _view(ens_id)
            busy = view.ens.get("busy") if isinstance(view.ens.get("busy"), dict) else None
    parts = view.settings()["parts"]
    part = next((p for p in parts if p["folder"] == old), None)
    if busy and not old:
        old, new = busy.get("from", ""), busy.get("to", "")
    return render_template("folder_change.html", view=view, parts=parts, part=part, old=old,
                           new=new or (busy or {}).get("to", "") or Library.next_folder(view), busy=busy, error=error)


@app.route("/ensembles/<ens_id>/filters")
@manager_only
def filters_page(ens_id):
    view = _view(ens_id)
    return render_template("filters.html", view=view, filters=view.filters())


@app.route("/ensembles/<ens_id>/filters/edit", methods=["GET", "POST"])
@manager_only
def filter_edit(ens_id):
    """The filter maker: the setlist builder's layout, saving /Filters/<name>.txt."""
    view = _view(ens_id)
    editing = request.form.get("editing") or request.args.get("name") or ""
    keep = []
    if request.method == "POST":
        name = " ".join(request.form.get("title", "").split())
        try:
            pieces = [p for p in json.loads(request.form.get("pieces", "[]")) if isinstance(p, str) and p.strip()]
        except ValueError:
            pieces = []
        try:
            keep = [x for x in json.loads(request.form.get("keep", "[]")) if isinstance(x, str)]
        except ValueError:
            keep = []
        if request.form.get("keep_unknown") != "on":
            keep = []
        if not name:
            flash("Give the filter a name.")
        elif not pieces and not keep:
            flash("Add at least one piece.")
        else:
            saved = view.save_filter(name, pieces, keep, old_name=editing or None)
            renamed = editing and editing.strip().lower() != saved.lower()
            flash(f"Saved the filter “{saved}”." + (f" (Renamed from “{editing}”.)" if renamed else "") +
                  " It's a button in the setlist builder now.")
            return redirect(url_for("filters_page", ens_id=ens_id))
        plan = {"title": name, "pieces": pieces}
    else:
        plan = {"title": "", "pieces": []}
        src_filter = request.args.get("name") or request.args.get("from_filter")
        if src_filter:
            f = view.get_filter(src_filter)
            if f is None:
                flash("That filter wasn't found.")
                editing = ""
            else:
                plan["pieces"] = [Setlist.make_divider(i["divider"]) if "divider" in i else i["piece"] for i in f["items"]]
                keep = f["unknown"]
                if request.args.get("name"):
                    plan["title"] = f["name"]
                else:
                    plan["from"] = f["name"]
        elif request.args.get("from"):
            try:
                src = view.load_plan(request.args["from"], parts=False)
                plan = {"title": "", "pieces": src.get("pieces", []), "from": src.get("title")}
            except NotFound:
                flash("That setlist wasn't found.")
    videos = view.settings()["videos"]
    library = [{"title": t, "length": workbook.fmt_length((videos.get(k) or {}).get("length"))}
               for k, t in view.pieces_sorted()]
    filters = view.filters()
    return render_template("builder.html", mode="filter", view=view, plan=plan, library=library,
                           existing=[f["name"] for f in filters], editing=editing, keep=keep,
                           all_plans=view.plans(), filters=filters, divider=Setlist.DIVIDER)


@app.route("/ensembles/<ens_id>/filters/delete", methods=["POST"])
@manager_only
def filter_delete(ens_id):
    view = _view(ens_id)
    name = request.form.get("name", "")
    try:
        view.delete_filter(name)
        flash(f"Deleted the filter “{name}”.")
    except NotFound:
        flash("That filter wasn't found.")
    return redirect(url_for("filters_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/plans/<path:title>")
def plan_page(ens_id, title):
    view = _view(ens_id)
    try:
        plan = view.load_plan(title)
    except NotFound:
        abort(404)
    return render_template("plan.html", view=view, plan=plan, names=site_names(), mine=can_change_plan(view, plan),
                           yt_job=youtube.job(view.id, plan["title"]) if plan.get("youtube") else {})


@app.route("/ensembles/<ens_id>/settings/video-lengths", methods=["POST"])
@manager_only
def settings_video_lengths(ens_id):
    """The settings editor's Get length buttons: {links: [...]} -> {lengths {link: "m:ss"}, unknown}."""
    _view(ens_id)
    links = [str(x) for x in (request.get_json(silent=True) or {}).get("links") or []][:200]
    if not youtube.connected():
        return jsonify(error="YouTube isn't connected (Setup → YouTube)."), 400
    try:
        lengths, unknown = SettingsEditor.youtube_lengths(links)
    except youtube.YouTubeError as e:
        return jsonify(error=str(e)), 502
    return jsonify(lengths=lengths, unknown=unknown)


@app.route("/ensembles/<ens_id>/youtube-status")
def plan_youtube_status(ens_id):
    view = _view(ens_id)
    return jsonify(youtube.job(view.id, request.args.get("title", "")))


@app.route("/ensembles/<ens_id>/setlists", methods=["GET", "POST"])
def setlists_page(ens_id):
    """Manage setlists: make active (anyone logged in), archive (the lead and admin; a band member
    their own for an hour), delete archived ones (the lead and admin)."""
    view = _view(ens_id)
    if request.method == "POST":
        action = "delete" if request.form.get("delete_one") else request.form.get("action", "")
        titles = request.form.getlist("title")
        if action in ("archive", "activate"):
            done, refused = [], []
            for t in titles:
                try:
                    if action == "archive" and not can_change_plan(view, view.load_plan(t, parts=False)):
                        refused.append(t)
                        continue
                    view.set_status(t, "archived" if action == "archive" else "active")
                    done.append(t)
                except NotFound:
                    pass
            if refused:
                flash(f"Not archived: {', '.join(refused)}. Only the ensemble's lead can archive setlists "
                      "(or whoever made one, for an hour after).")
            if not done:
                if not refused:
                    flash("Tick at least one setlist first.")
            elif action == "archive":
                flash(f"Archived {len(done)} setlist{'s' if len(done) != 1 else ''}: Kobos remove "
                      f"{'them' if len(done) != 1 else 'it'} at their next sync.")
            else:
                flash(f"Made {len(done)} setlist{'s' if len(done) != 1 else ''} active: Kobos get "
                      f"{'them' if len(done) != 1 else 'it'} at their next sync.")
        elif action == "delete":
            if not can_manage(view.ens):
                abort(403)
            t = request.form.get("delete_one", "")
            try:
                if (view.load_plan(t, parts=False).get("status") or "active") != "archived":
                    flash("Archive a setlist before deleting it.")
                else:
                    view.delete_plan(t)
                    flash(f"Deleted the setlist “{t}”.")
            except NotFound:
                flash("That setlist wasn't found.")
        for _n, store in site.storages(view.ens):
            store.forget(PLANS_FOLDER)
        return redirect(url_for("setlists_page", ens_id=ens_id))
    plans = view.plans()
    return render_template("setlists.html", view=view,
                           active=[dict(p, can_archive=can_change_plan(view, p)) for p in plans if p["status"] != "archived"],
                           archived=[p for p in plans if p["status"] == "archived"])


@app.route("/ensembles/<ens_id>/plans/<path:title>/status", methods=["POST"])
def plan_status(ens_id, title):
    view = _view(ens_id)
    status = "archived" if request.form.get("status") == "archived" else "active"
    try:
        if status == "archived" and not can_change_plan(view, view.load_plan(title, parts=False)):
            flash("Only the ensemble's lead can archive this setlist (or whoever made it, for an hour after).")
            return redirect(url_for("plan_page", ens_id=ens_id, title=title))
        view.set_status(title, status)
    except NotFound:
        abort(404)
    flash(f"“{title}” is archived: Kobos remove it at their next sync. It stays here, and the setlist "
          "builder can start a new setlist from it." if status == "archived"
          else f"“{title}” is active again: Kobos get it at their next sync.")
    return redirect(url_for("plan_page", ens_id=ens_id, title=title))


@app.route("/ensembles/<ens_id>/plans/<path:title>/delete", methods=["POST"])
@manager_only
def plan_delete(ens_id, title):
    view = _view(ens_id)
    try:
        if (view.load_plan(title, parts=False).get("status") or "active") != "archived":
            flash("Archive a setlist before deleting it.")
            return redirect(url_for("plan_page", ens_id=ens_id, title=title))
    except NotFound:
        abort(404)
    view.delete_plan(title)
    flash(f"Deleted the setlist “{title}”.")
    return redirect(url_for("setlists_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/download", methods=["POST"])
def part_download(ens_id):
    view = _view(ens_id)
    if not view.settings()["allow_downloads"]:
        abort(403)
    title = request.form.get("title", "")
    folder = request.form.get("folder", "")
    annotations_of, who = None, ""
    if request.form.get("player"):
        # with a player's annotations printed on (anyone logged in can see annotations in the Annotate page too)
        m = Annotations(view, site_names())
        try:
            who = m.player(request.form["player"])
        except AnnotationsError as e:
            return render_template("message.html", title="Couldn't build that part", text=str(e)), 400
        annotations_of = lambda num, filename: m._read(m._path(who, num, filename))
    try:
        plan = view.load_plan(title)
        data, name = build_part(view.music, plan, folder, view.settings()["videos"], annotations=annotations_of)
        if who:
            name = f"{name[:-4]} ({who}'s annotations).pdf"
    except NotFound:
        abort(404)
    except BuildError as e:
        return render_template("message.html", title="Couldn't build that part", text=str(e)), 400
    resp = send_file(io.BytesIO(data), as_attachment=True, download_name=name, mimetype="application/pdf")
    token = request.form.get("dl_token", "")
    if re.fullmatch(r"[a-z0-9]{6,40}", token):
        resp.set_cookie("bmm_dl", token, max_age=120, samesite="Lax")   # tells the page the download started (busy.js)
    return resp


# Part downloads put together in the browser (static/part_build.js; bmm/build.py browser_pages):
# 1. part-sources: Dropbox temporary links for the part's music, so the browser fetches it itself;
# 2. part-pages: with each file's page count and the first page's size, the pages the website
#    draws (title, index, dividers, missing pieces, annotation overlays) and how to put it together.
# Anything that goes wrong in the browser falls back to POST /download (built here, as before).

def _browser_part(ens_id):
    """(view, plan, folder, files) for a part download, or a JSON error response."""
    view = _view(ens_id)
    if not view.settings()["allow_downloads"]:
        return None, (jsonify(status="error", message="Part downloads are turned off for this ensemble."), 403)
    body = request.get_json(silent=True) or {}
    try:
        plan = view.load_plan(str(body.get("title", "")))
    except NotFound:
        return None, (jsonify(status="error", message="That setlist isn't there any more."), 404)
    folder = str(body.get("folder", ""))
    part = (plan.get("parts") or {}).get(folder)
    if not part:
        return None, (jsonify(status="error", message="That part isn't in this setlist."), 404)
    return (view, plan, folder, part["files"], body), None


@app.route("/ensembles/<ens_id>/part-sources", methods=["POST"])
def part_sources(ens_id):
    from concurrent.futures import ThreadPoolExecutor
    from bmm.build import is_source
    got, err = _browser_part(ens_id)
    if err:
        return err
    view, _plan, _folder, files, _body = got

    def link(f):
        return view.music.temporary_link(f["path"]) if is_source(f) else None
    try:
        with ThreadPoolExecutor(max_workers=8) as pool:
            urls = list(pool.map(link, files))
    except StoreError as e:
        return jsonify(status="error", message=str(e)), 502
    return jsonify(status="success", files=[
        {"file": f["file"], "size": f.get("size"), "hash": f.get("hash"), "url": u} if u else None
        for f, u in zip(files, urls)])


@app.route("/ensembles/<ens_id>/part-pages", methods=["POST"])
def part_pages_route(ens_id):
    import base64
    from bmm.build import browser_pages, is_source
    got, err = _browser_part(ens_id)
    if err:
        return err
    view, plan, folder, files, body = got
    counts, hashes, size = body.get("counts"), body.get("hashes"), body.get("size")
    try:
        if not isinstance(counts, list) or len(counts) != len(files) or not isinstance(hashes, list) or len(hashes) != len(files):
            raise ValueError
        counts = [None if not is_source(f) else int(n) for f, n in zip(files, counts)]
        if any(n is not None and not 0 <= n <= 5000 for n in counts):
            raise ValueError
        w, h = float(size[0]), float(size[1])
        if not (10 <= w <= 20000 and 10 <= h <= 20000):
            raise ValueError
    except (TypeError, ValueError, IndexError):
        return jsonify(status="error", message="The page sent something the website didn't expect."), 400
    if [f.get("hash") if is_source(f) else None for f in files] != hashes:
        return jsonify(status="error", changed=True, message="The music changed while the PDF was being made. Please try again."), 409
    annotations_of, who = None, ""
    if body.get("player"):
        m = Annotations(view, site_names())
        try:
            who = m.player(str(body["player"]))
        except AnnotationsError as e:
            return jsonify(status="error", message=str(e)), 400
        annotations_of = lambda num, filename: m._read(m._path(who, num, filename))
    try:
        out = browser_pages(plan, folder, counts, (w, h), view.settings()["videos"], annotations=annotations_of)
    except BuildError as e:
        return jsonify(status="error", message=str(e)), 400
    if who:
        out["name"] = f"{out['name'][:-4]} ({who}'s annotations).pdf"
    out["made"] = base64.b64encode(out["made"]).decode("ascii")
    return jsonify(status="success", **out)


# ---------------------------------------------------------------------------
# Annotations editor (players' annotations on an ensemble's music)
# ---------------------------------------------------------------------------

@app.route("/ensembles/<ens_id>/annotations")
def annotations_page(ens_id):
    view = _view(ens_id)
    return render_template("editor.html", view=view, num=request.args.get("num", ""),
                           filename=request.args.get("file", ""))


@app.route("/annotate/api/ensembles")
def annotate_ensembles():
    """For the Annotate page's ensemble choice: the ensembles where this name has parts."""
    player = (request.args.get("player") or "").strip().lower()
    out = []
    for c in ens_choices("annotate"):
        try:
            v = EnsembleView(site.get_ensemble(c["id"]))
            if player and any(v.may_have(request.args["player"], p["folder"]) for p in v.settings()["parts"]):
                out.append(c["id"])
        except Exception:
            continue
    return jsonify(status="success", ensembles=out)


@app.errorhandler(AnnotationsError)
def annotations_error(e):
    return jsonify(status="error", message=str(e)), e.status


def _annotations(ens_id):
    return Annotations(_view(ens_id), site_names())


def _ok(**data):
    return jsonify(status="success", **data)


@app.route("/ensembles/<ens_id>/annotations/api/<what>")
def annotations_api(ens_id, what):
    m = _annotations(ens_id)
    a = request.args
    if what == "players":
        return _ok(players=list(m.names.values()))
    if what == "parts":
        return _ok(parts=m.parts())
    if what == "pieces":
        return _ok(files=[e.name for e in m.files(a.get("num", ""))])
    if what == "annotated":
        return _ok(files=m.annotated_files(a.get("player"), a.get("num", "")))
    if what == "music":
        return _ok(**m.music(a.get("num", ""), a.get("file", "")))
    if what == "annotations":
        record, can_restore = m.get(a.get("player"), a.get("num", ""), a.get("file", ""))
        return _ok(pages=record.get("pages", {}), hash=record.get("hash"), size=record.get("size"),
                   can_restore=can_restore)
    if what == "pdf":
        e = m.entry(a.get("num", ""), a.get("file", ""))
        if site.local_mode() or a.get("proxy"):
            data = _fetch(m.view.music, {"path": e.path, "size": e.size, "hash": e.hash})
            return send_file(io.BytesIO(data), mimetype="application/pdf", max_age=0)
        return redirect(m.view.music.temporary_link(e.path))
    abort(404)


@app.route("/ensembles/<ens_id>/annotations/api/annotations", methods=["POST"], defaults={"action": ""})
@app.route("/ensembles/<ens_id>/annotations/api/annotations/<action>", methods=["POST"])
def annotations_save(ens_id, action):
    m = _annotations(ens_id)
    d = request.get_json(silent=True)
    if not isinstance(d, dict):
        raise AnnotationsError("Bad request.")
    who, num, file = d.get("player"), str(d.get("num", "")), str(d.get("file", ""))
    if action == "":
        add, remove = d.get("add") or {}, d.get("remove") or []
        if not isinstance(add, dict) or not isinstance(remove, list):
            raise AnnotationsError("Bad request.")
        record = m.save(who, num, file, add, remove[:20000], d.get("size"), d.get("hash"))
    elif action == "clear":
        record = m.clear(who, num, file)
    elif action == "restore":
        record = m.restore(who, num, file)
    elif action == "fingerprint":
        if d.get("size") is None or not d.get("hash"):
            raise AnnotationsError("Bad request.")
        record = m.set_fingerprint(who, num, file, d["size"], d["hash"])
    else:
        abort(404)
    return _ok(pages=record.get("pages", {}))


# ---------------------------------------------------------------------------
# Kobos (Band Sync Tool): sign in once with the band password, then a key of their own
# ---------------------------------------------------------------------------

@app.errorhandler(kobo.KoboError)
def kobo_error(e):
    return jsonify(status="error", code=e.code, message=str(e), **e.extra), e.status


@app.route("/api/kobo/register", methods=["POST"])
def kobo_register():
    """The band password (once) -> this Kobo's own key. Same lockout as the login page."""
    d = request.get_json(silent=True) or {}
    address = request.remote_addr or "?"
    wait = lockout.wait_left(address)
    if wait:
        raise kobo.KoboError(lockout.message(wait), 429, "locked")
    pw = str(d.get("password", ""))
    # any valid password signs a Kobo in (band, admin or a lead's): it always gets band-member rights
    if not (config.user_matches(pw) or config.admin_matches(pw) or accounts.any_password(pw)):
        lockout.failed(address)
        time.sleep(1)
        wait = lockout.wait_left(address)
        raise kobo.KoboError(lockout.message(wait) if wait else "That isn't the band password.", 403,
                             "locked" if wait else "wrong_password")
    lockout.succeeded(address)
    if site.settings_store() is None:
        raise kobo.KoboError("The band website isn't set up yet.", 503, "not_ready")
    # (8 Dec) the Web Reader signs in here too, with kind "web", so it shows as a Web Reader on Devices
    kind = "web" if d.get("kind") == "web" else None
    rec, key = kobo.register(d.get("device", ""), kind=kind)
    return jsonify(status="success", key=key, kobo=rec["id"], code=kobo.code(rec["id"]), name=rec["name"],
                   **kobo.hello(rec))


@app.route("/api/kobo/<what>", methods=["GET", "POST"])
def kobo_api(what):
    rec = kobo.check(request.headers.get("X-Kobo-Key", ""))
    d = (request.get_json(silent=True) or {}) if request.method == "POST" else {}
    player = (d.get("player") if request.method == "POST" else request.args.get("player")) or ""
    done = request.args.get("renames_done")      # Band Sync Tool 1.6.16+: the renames it has applied
    if done is not None:
        kobo.note_renames(rec, done)
    if what == "hello":
        kobo.seen(rec)
        return jsonify(status="success", **kobo.hello(rec, done))
    if what == "sync" and request.method == "GET":
        try:
            skip = json.loads(request.args.get("skip") or "{}")
        except ValueError:
            skip = {}
        out = kobo.sync_for(player, skip=skip, rec=rec, done=done)
        try:
            out["guide"] = {"fp": guide_fingerprint(request.host)}     # Band Sync Tool 1.6.17 refreshes its copy
        except Exception:
            out["guide"] = None
        kobo.seen(rec, out["player"])
        return jsonify(status="success", **out)
    if what == "links" and request.method == "POST":
        return jsonify(status="success", files=kobo.links(player, str(d.get("ensemble", "")), d.get("files")))
    if what == "filters" and request.method == "GET":
        return jsonify(status="success", filters=kobo.filters_for(request.args.get("ensemble", "")))
    if what == "builder" and request.method == "GET":
        return jsonify(status="success", **kobo.builder_for(request.args.get("ensemble", ""), player))
    if what == "setlist" and request.method == "POST":
        return jsonify(status="success", **kobo.save_setlist(player, d, rec))
    if what == "setlist-archive" and request.method == "POST":
        return jsonify(status="success", **kobo.archive_setlist(d, rec))   # trusted builders only
    if what == "annotations-pull" and request.method == "POST":
        out = kobo.annotations_pull(player, str(d.get("cursor") or ""))
        kobo.seen(rec, player)
        return jsonify(status="success", **out)
    if what == "guide" and request.method == "GET":
        # (15 Nov) the Getting started guide for a Kobo to keep its copy up to date (the sync answer's guide fp)
        from bmm.guide_pdf import build_guide
        try:
            logo = Logos.site_logo_png()
        except (NotFound, StoreError):
            logo = None
        return send_file(io.BytesIO(build_guide(config.band_name, request.host, logo=logo)), mimetype="application/pdf",
                         download_name="Getting started.pdf", max_age=0)
    if what == "annotations-push" and request.method == "POST":
        return jsonify(status="success", results=kobo.annotations_push(player, d.get("items")))
    if what == "logo" and request.method == "GET":
        # a title-page logo (the sync answer names it, with its size and hash)
        try:
            return send_file(io.BytesIO(Logos.read(request.args.get("name", ""))), mimetype="image/png")
        except NotFound:
            abort(404)
    if what == "home-button" and request.method == "GET":
        # the small picture a Kobo uses for its Home button
        try:
            return send_file(io.BytesIO(Logos.home_button_png()), mimetype="image/png")
        except (NotFound, StoreError):
            abort(404)
    if what == "web-games" and request.method == "GET":
        # (9 Dec) the Web Reader's games: which games the band offers and their Lua rule files
        return jsonify(status="success", **WebGames.offered())
    if what == "web-lua" and request.method == "GET":
        path = WebGames.lua_path(request.args.get("folder", ""), request.args.get("file", ""))
        if not path:
            abort(404)
        return send_file(path, mimetype="text/plain; charset=utf-8", max_age=0)
    if what == "signout" and request.method == "POST":
        kobo.remove(rec["id"])
        return jsonify(status="success")
    if what == "chat":
        # (17 Dec) the band chat was removed; a device still on an older version is told so
        return jsonify(status="error", message="Band chat has been removed. Sync your music (or close and reopen the Web Reader) to update."), 410
    if what == "games" and request.method == "POST":
        # Band Tools & Games' online lobby: may hold the request until something changes (threaded server only).
        can_wait = bool(request.environ.get("wsgi.multithread"))
        try:
            return jsonify(status="success", **Games.exchange(d, can_wait=can_wait))
        except Games.GamesError as e:
            return jsonify(status="error", message=str(e)), e.status
        except StoreError as e:
            return jsonify(status="error", message=f"The band website couldn't reach its storage: {e}"), 502
    abort(404)


@app.route("/api/kobo/band-settings")
def kobo_band_settings():
    """Band Updater 1.2.0's "Restore band taps, gestures, sleep and view settings": the same settings Set up a
    Kobo writes (kobo-setup/band_settings.json) and the band's gestures file (this Kobo's key needed)."""
    kobo.check(request.headers.get("X-Kobo-Key", ""))
    return jsonify(status="success", gestures=kobosetup.band_gestures(), **kobosetup.band_settings())


@app.route("/api/kobo/plugins/<what>")
def kobo_plugins(what):
    """Band Updater: the plugin manifest, and single plugin files (this Kobo's key needed)."""
    from bmm import bandplugins
    rec = kobo.check(request.headers.get("X-Kobo-Key", ""))
    # every device gets the plugins on this site's branch; older Band Updaters may still ask for "beta"
    if what == "manifest":
        # Band Updater 1.3.0+ says which band plugins it has (shown on the Kobos page)
        if "have" in request.args:
            try:
                kobo.note_plugins(rec, kobo.parse_have(request.args.get("have", "")))
            except Exception as e:  # never stop an update check over the Kobos list
                app.logger.warning("couldn't note a Kobo's plugins: %s", e)
        # the band's choices (Site admin → Plugins) on top of what's in the repo
        return jsonify(status="success", **bandplugins.kobo_manifest())
    if what == "file":
        path = bandplugins.kobo_file_path(request.args.get("folder", ""), request.args.get("path", ""))
        if not path:
            abort(404)
        resp = send_file(path, mimetype="application/octet-stream", max_age=0)
        resp.headers["Cache-Control"] = "no-store"
        return resp
    abort(404)


@app.route("/local-file")
def local_file():
    """Test mode only: stands in for Dropbox's temporary download links."""
    import os
    if not site.local_mode():
        abort(404)
    root = os.path.realpath(config.local_dropbox)
    f = os.path.realpath(request.args.get("f", ""))
    if not f.startswith(root + os.sep) or not os.path.isfile(f):
        abort(404)
    return send_file(f, mimetype="application/pdf")


@app.route("/local-upload", methods=["POST", "OPTIONS"])
def local_upload():
    """Test mode only: stands in for Dropbox's temporary upload links (never overwrites)."""
    import os
    if not site.local_mode():
        abort(404)
    if request.method == "OPTIONS":
        return ""
    root = os.path.realpath(config.local_dropbox)
    f = os.path.realpath(request.args.get("f", ""))
    if not f.startswith(root + os.sep) or not f.lower().endswith((".pdf", ".pdf.uploading")):
        abort(404)
    if os.path.exists(f):
        return jsonify(error="exists"), 409
    os.makedirs(os.path.dirname(f), exist_ok=True)
    with open(f, "wb") as out:
        out.write(request.get_data())
    return jsonify(ok=True)


# ---------------------------------------------------------------------------
# Music library manager (admin): pieces, rename, delete, add
# ---------------------------------------------------------------------------

@app.route("/library")
def library_choose():
    """Old address of the music library: Manage music now."""
    return redirect(url_for("manage_start"))


@app.route("/ensembles/<ens_id>/library")
@manager_only
def library_page(ens_id):
    view = _view(ens_id)
    try:
        items = Library.pieces(view)
        _files, odd = Library.music_files(view)
        used = Library.usage(view)
    except StoreError as e:
        flash(f"Couldn't read the library: {e}")
        items, odd, used = [], [], {}
    s = view.settings()
    videos = s["videos"]
    return render_template("library.html", view=view, pieces=items, odd=odd, used=used, parts=s["parts"],
                           videos=videos, piece_key=workbook.piece_key, fmt_length=workbook.fmt_length,
                           any_video=any(v.get("link") or v.get("length") for v in videos.values()),
                           not_in_music=[v for k, v in videos.items() if k not in {workbook.piece_key(p["title"]) for p in items}],
                           yt_connected=youtube.connected())


@app.route("/ensembles/<ens_id>/library/annotators")
@manager_only
def library_annotators(ens_id):
    """The Download… dialog: who has annotated this piece (players with at least one annotation)."""
    view = _view(ens_id)
    piece = Library.find_piece(view, request.args.get("title", ""))
    if not piece:
        return jsonify(status="error", message="That piece isn't in the library any more."), 404
    try:
        found = Library.piece_annotations(view, piece)
    except StoreError as e:
        return jsonify(status="error", message=str(e)), 502
    players = sorted({who for v in found.values() for who, _r in v}, key=str.lower)
    return jsonify(status="success", players=players, copies=sum(len(v) for v in found.values()))


@app.route("/ensembles/<ens_id>/library/download-plan", methods=["POST"])
@manager_only
def library_download_plan(ens_id):
    """Download… put together in the browser (static/part_build.js): Dropbox temporary links for the
    piece's files, the bookmarks and the annotation overlays. The website carries no music; if the
    browser can't do it, the form falls back to /library/download (made here)."""
    import base64
    from concurrent.futures import ThreadPoolExecutor
    view = _view(ens_id)
    body = request.get_json(silent=True) or {}
    try:
        plan = Library.piece_plan(view, str(body.get("title", "")), bool(body.get("annotations")))
        with ThreadPoolExecutor(max_workers=8) as pool:
            urls = list(pool.map(lambda f: view.music.temporary_link(f["path"]), plan["files"]))
    except Library.LibraryError as e:
        return jsonify(status="error", message=str(e)), 404
    except StoreError as e:
        return jsonify(status="error", message=str(e)), 502
    for f, u in zip(plan["files"], urls):
        f["url"] = u
        del f["path"]
    plan["overlay"] = base64.b64encode(plan["overlay"]).decode()
    return jsonify(status="success", **plan)


@app.route("/ensembles/<ens_id>/library/download", methods=["POST"])
@manager_only
def library_download(ens_id):
    """Download a piece: every part's file in one PDF, in folder order, optionally with each player's
    annotated copies after each part."""
    view = _view(ens_id)
    try:
        data, name = Library.piece_pdf(view, request.form.get("title", ""), bool(request.form.get("annotations")))
    except (Library.LibraryError, StoreError) as e:
        return render_template("message.html", title="Couldn't make the PDF", text=str(e)), 400
    resp = send_file(io.BytesIO(data), as_attachment=True, download_name=name, mimetype="application/pdf")
    token = request.form.get("dl_token", "")
    if re.fullmatch(r"[a-z0-9]{6,40}", token):
        resp.set_cookie("bmm_dl", token, max_age=120, samesite="Lax")   # tells the page the download started (busy.js)
    return resp


@app.route("/ensembles/<ens_id>/library/videos", methods=["POST"])
@manager_only
def library_videos(ens_id):
    """The Pieces list's video boxes: {rows: [{piece, link, length, notes}]} -> saved on the Videos sheet."""
    view = _view(ens_id)
    rows = (request.get_json(silent=True) or {}).get("rows") or []
    if not isinstance(rows, list) or not rows:
        return jsonify(status="error", message="Nothing to save."), 400
    try:
        n = SettingsEditor.save_videos(view, rows[:500])
    except SettingsEditor.EditError as e:
        return jsonify(status="error", message=str(e)), 400
    except StoreError as e:
        return jsonify(status="error", message=f"Dropbox didn't take it: {e}"), 502
    return jsonify(status="success", saved=n)


@app.route("/ensembles/<ens_id>/library/rename", methods=["POST"])
@manager_only
def library_rename(ens_id):
    view = _view(ens_id)
    try:
        r = Library.rename(view, request.form.get("title", ""), request.form.get("new", ""))
        bits = [f"{r['files']} file{'s' if r['files'] != 1 else ''}"]
        if r["setlists"]:
            bits.append(f"{r['setlists']} setlist{'s' if r['setlists'] != 1 else ''}")
        if r["filters"]:
            bits.append(f"{r['filters']} filter{'s' if r['filters'] != 1 else ''}")
        if r["annotations"]:
            bits.append(f"{r['annotations']} players' annotations")
        flash(f"Renamed “{r['old']}” to “{r['new']}”: " + ", ".join(bits) + " updated.")
        if request.form.get("back") == "piece":
            return redirect(url_for("library_piece", ens_id=ens_id, title=r["new"]))
    except (Library.LibraryError, StoreError) as e:
        flash(f"Couldn't rename it: {e}")
        if request.form.get("back") == "piece":
            return redirect(url_for("library_piece", ens_id=ens_id, title=request.form.get("title", "")))
    return redirect(url_for("library_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/library/delete", methods=["POST"])
@manager_only
def library_delete(ens_id):
    view = _view(ens_id)
    try:
        r = Library.delete(view, request.form.get("title", ""))
        flash(f"Deleted “{r['title']}” ({r['files']} file{'s' if r['files'] != 1 else ''})."
              + (f" It now shows as missing in {r['setlists']} setlist{'s' if r['setlists'] != 1 else ''}." if r["setlists"] else ""))
    except (Library.LibraryError, StoreError) as e:
        flash(f"Couldn't delete it: {e}")
    return redirect(url_for("library_page", ens_id=ens_id))


@app.route("/ensembles/<ens_id>/library/add")
@manager_only
def library_add(ens_id):
    """Add a piece from one PDF; with ?piece=, the same page replaces or adds parts of that piece."""
    view = _view(ens_id)
    piece = None
    if request.args.get("piece"):
        found = Library.find_piece(view, request.args["piece"])
        if not found:
            flash("That piece isn't in the library any more.")
            return redirect(url_for("library_page", ens_id=ens_id))
        piece = found["title"]
    return render_template("library_add.html", view=view, piece=piece)


def _piece_info(view, title):
    """A piece's files by part (every Parts sheet row, in order), for its edit page."""
    piece = Library.find_piece(view, title)
    if piece is None:
        return None
    used = Library.usage(view).get(piece["key"], {"active": [], "archived": []})
    rows, on_sheet = [], set()
    for p in view.settings()["parts"]:
        on_sheet.add(p["folder"])
        rows.append({"folder": p["folder"], "name": p["name"], "include": p.get("include") or [],
                     "files": [f for f in piece["files"] if f["folder"] == p["folder"]]})
    return {"title": piece["title"], "key": piece["key"], "parts": rows, "used": used,
            "files": len(piece["files"]), "stores": len(view.music.stores)}


@app.route("/ensembles/<ens_id>/library/piece")
@manager_only
def library_piece(ens_id):
    """Edit one piece: its files part by part (open, replace, add, delete), rename, delete."""
    view = _view(ens_id)
    try:
        info = _piece_info(view, request.args.get("title", ""))
    except StoreError as e:
        flash(f"Couldn't read the library: {e}")
        return redirect(url_for("library_page", ens_id=ens_id))
    if info is None:
        flash("That piece isn't in the library any more.")
        return redirect(url_for("library_page", ens_id=ens_id))
    return render_template("library_piece.html", view=view, piece=info)


@app.route("/ensembles/<ens_id>/library/api/<what>", methods=["GET", "POST"])
@manager_only
def library_api(ens_id, what):
    view = _view(ens_id)
    d = request.get_json(silent=True) or {}
    try:
        if what == "info":
            s = view.settings()
            return jsonify(
                ensemble=view.name,
                parts=[{"folder": p["folder"], "name": p["name"], "include": p.get("include") or []} for p in s["parts"]],
                pieces=[p["title"] for p in Library.pieces(view)],
                music_folders=Library.music_folder_names(view),
                next_folder=Library.next_folder(view),
                has_workbook=not s["missing"])
        if what == "piece":
            info = _piece_info(view, request.args.get("title", ""))
            if info is None:
                raise Library.LibraryError("That piece isn't in the library any more.")
            return jsonify(ok=True, **info)
        if what == "open":
            info = Library.find_piece(view, request.args.get("title", ""))
            f = next((f for f in (info or {}).get("files", []) if f["path"] == request.args.get("path")), None)
            if f is None:
                abort(404)
            return redirect(Library._store(view, f["storage"]).temporary_link(f["path"]))
        if what == "prepare-edit" and request.method == "POST":
            return jsonify(ok=True, **Library.prepare_edit(view, d.get("title"), d.get("files") or [],
                                                            d.get("replace") or [], d.get("new_parts")))
        if what == "finish-edit" and request.method == "POST":
            return jsonify(ok=True, **Library.finish_edit(view, d.get("title"), d.get("storage") or 1,
                                                           d.get("files") or [], d.get("replace") or [],
                                                           shift=d.get("shift") if isinstance(d.get("shift"), dict) else None))
        if what == "file":
            data = Library.file_bytes(view, request.args.get("title", ""), request.args.get("path", ""))
            return send_file(io.BytesIO(data), mimetype="application/pdf", max_age=0)
        if what == "rename-file" and request.method == "POST":
            return jsonify(ok=True, **Library.rename_file(view, d.get("title"), d.get("path"), d.get("part")))
        if what == "delete-file" and request.method == "POST":
            f = Library.delete_file(view, d.get("title"), d.get("path"))
            return jsonify(ok=True, name=f["name"])
        if what == "check-name" and request.method == "POST":
            name = Library.clean_piece_name(d.get("title"))
            other = Library.find_piece(view, name)
            return jsonify(ok=True, title=name, exists=bool(other), existing=other["title"] if other else None)
        if what == "prepare" and request.method == "POST":
            return jsonify(ok=True, **Library.prepare(view, d.get("title"), d.get("files") or [], d.get("new_parts")))
        if what == "upload" and request.method == "POST":
            Library.proxy_upload(view, request.args.get("storage", "1"), request.args.get("path", ""), request.get_data())
            return jsonify(ok=True)
        if what == "done" and request.method == "POST":
            Library.finished(view)
            return jsonify(ok=True)
    except Library.LibraryError as e:
        return jsonify(ok=False, error=str(e)), 400
    except StoreError as e:
        return jsonify(ok=False, error=f"Dropbox: {e}"), 502
    abort(404)


# ---------------------------------------------------------------------------
# Accounts: the lead's own page, the admin's leads page, invite and reset links
# ---------------------------------------------------------------------------

def _link_url(endpoint, token):
    path = url_for(endpoint, token=token)
    return (config.public_url + path) if config.public_url else url_for(endpoint, token=token, _external=True)


def _until(expires):
    """A link's expiry in the band's time zone, e.g. 05:41 on 11 Nov."""
    import datetime
    from zoneinfo import ZoneInfo
    t = datetime.datetime.fromtimestamp(expires, ZoneInfo(config.time_zone))
    return f"{t:%H:%M} on {t.day} {t:%b}"


@app.route("/account")
def account_page():
    """Your account: a lead's ensembles; band members and the admin are told where their passwords live."""
    key = lead_key()
    mine = [EnsembleView(e) for e in accounts.ensembles_of(key)] if key else []
    return render_template("account.html", acct=accounts.get(key) if key else None, mine=mine)


@app.route("/account/password", methods=["GET", "POST"])
def account_password():
    """A lead changes their own password (the band and admin passwords live on the host)."""
    key = lead_key()
    if not key:
        return redirect(url_for("account_page"))
    if request.method == "POST":
        if not accounts.check(key, request.form.get("current", "")):
            flash("Your current password isn't right.")
        else:
            try:
                accounts.check_new_password(request.form.get("new", ""), request.form.get("again", ""))
                accounts.set_password(key, request.form.get("new", ""))
                flash("Your password has been changed.")
                return redirect(url_for("account_page"))
            except accounts.AccountError as e:
                flash(str(e))
    return render_template("password.html", acct=accounts.get(key))


@app.route("/leads", methods=["GET", "POST"])
@admin_only
def leads_page():
    """The admin's page: lead accounts, invite links for new leads, reset links."""
    shown = None
    if request.method == "POST":
        action = request.form.get("action", "")
        try:
            if action == "invite":
                token, expires = accounts.make_link("lead")
                shown = {"kind": "lead", "url": _link_url("lead_signup", token), "until": _until(expires)}
            elif action == "reset":
                user = request.form.get("user", "")
                token, expires = accounts.make_link("reset", user)
                shown = {"kind": "reset", "user": (accounts.get(user) or {}).get("username", user),
                         "url": _link_url("reset_password", token), "until": _until(expires)}
            elif action == "cancel":
                accounts.cancel_link(request.form.get("link", ""))
                flash("That link no longer works.")
                return redirect(url_for("leads_page"))
            elif action == "remove":
                user = request.form.get("user", "")
                rec = accounts.get(user)
                if rec and request.form.get("confirm", "").strip().lower() == "remove":
                    accounts.remove_lead(user)
                    flash(f"{rec['username']}'s account has been removed. Their ensembles stay on the site; "
                          "you look after them now.")
                else:
                    flash("Type remove to confirm.")
                return redirect(url_for("leads_page"))
        except accounts.AccountError as e:
            flash(str(e))
    ens_by_lead = {}
    for e in site.load_ensembles():
        ens_by_lead.setdefault(e.get("lead") or "", []).append(e)
    links = [dict(l, until=_until(l["expires"]),
                  who=(accounts.get(l["user"]) or {}).get("username", l.get("user")) if l.get("user") else "")
             for l in accounts.open_links()]
    return render_template("leads.html", leads=accounts.leads(), ens_by_lead=ens_by_lead, links=links,
                           shown=shown, hours=accounts.LINK_HOURS)


@app.route("/lead/<token>", methods=["GET", "POST"])
def lead_signup(token):
    """A new lead: choose a username and password, name the first ensemble, then connect Dropbox."""
    if not accounts.link(token, "lead"):
        return render_template("message.html", title="Invite not valid",
                               text="This invite link has been used, has expired or was cancelled. Ask the "
                                    "site's admin for a new one."), 404
    form = {"username": "", "label": ""}
    if request.method == "POST":
        form = {"username": " ".join(request.form.get("username", "").split()),
                "label": " ".join(request.form.get("label", "").split())}
        try:
            accounts.check_new_username(form["username"])
            accounts.check_new_password(request.form.get("password", ""), request.form.get("again", ""))
            if not form["label"]:
                raise accounts.AccountError("Give your ensemble a name.")
            if any(e.get("label", "").strip().lower() == form["label"].lower() for e in site.load_ensembles()):
                raise accounts.AccountError(f"There's already an ensemble called “{form['label']}” on this site.")
            if not accounts.link(token, "lead"):
                raise accounts.AccountError("This invite link has just been used or has expired.")
            key = accounts.add_lead(form["username"], request.form.get("password", ""))
            accounts.use_link(token)
            ens = site.add_ensemble(form["label"], lead=key)
            session.clear()
            session.permanent = True
            session["at"] = int(time.time())
            session.update(role="lead", lead=key, lead_name=form["username"])
            accounts.logged_in(key)
            return _connect(ens)
        except (accounts.AccountError, ValueError) as e:
            flash(str(e))
    return render_template("lead_signup.html", form=form, min_password=accounts.MIN_PASSWORD)


@app.route("/reset/<token>", methods=["GET", "POST"])
def reset_password(token):
    rec = accounts.link(token, "reset")
    if not rec:
        return render_template("message.html", title="Link not valid",
                               text="This password link has been used, has expired or was cancelled. Ask the "
                                    "site's admin for a new one."), 404
    acct = accounts.get(rec["user"])
    if request.method == "POST":
        try:
            accounts.check_new_password(request.form.get("password", ""), request.form.get("again", ""))
            accounts.set_password(rec["user"], request.form.get("password", ""))
            accounts.use_link(token)
            flash("Your password has been changed. Log in with it as an ensemble lead.")
            return redirect(url_for("login"))
        except accounts.AccountError as e:
            flash(str(e))
    return render_template("reset.html", acct=acct, min_password=accounts.MIN_PASSWORD)


@app.route("/admin/logos", methods=["GET", "POST"])
@admin_only
def logos_page():
    """Logos for setlists' title pages: up to Logos.MAX, greyscale, in the settings folder."""
    if request.method == "POST":
        try:
            if "home_button" in request.form:
                hb = Logos.set_home_button(request.form["home_button"])
                flash("Kobos will use the small picture of “%s” as their Home button after their next sync and restart." % hb["name"]
                      if hb else "Kobos will go back to the treble clef as their Home button after their next sync and restart.")
            elif "site" in request.form:
                lg = Logos.set_site_logo(request.form["site"])
                flash(f"“{lg['name']}” is now the site logo." if lg else "The site has no site logo now.")
                if lg:
                    return redirect(url_for("logos_page", offer=lg["name"]))
            elif request.form.get("delete"):
                Logos.delete(request.form["delete"])
                flash(f"Deleted the logo “{request.form['delete']}”. Setlists that used it get a title page without it.")
            else:
                f = request.files.get("picture")
                if not f or not f.filename:
                    raise Logos.LogoError("Choose a picture first.")
                name = request.form.get("name") or f.filename.rsplit(".", 1)[0]
                flash(f"Added the logo “{Logos.add(name, f.read())}”.")
        except Logos.LogoError as e:
            flash(str(e))
        except StoreError as e:
            flash(f"Dropbox didn't take it: {e}")
        return redirect(url_for("logos_page"))
    offer = request.args.get("offer", "")
    return render_template("logos.html", logos=Logos.list_logos(), most=Logos.MAX,
                           site_logo_name=(Logos.site_logo(fresh=True) or {}).get("name", ""),
                           home_button=Logos.home_button(fresh=True),
                           offer=(Logos.get(offer) or {}).get("name", "") if offer else "")


@app.route("/admin/logos/home-button/<path:name>.png")
@admin_only
def home_button_preview(name):
    """what a logo looks like as the Kobos' small Home button."""
    try:
        return send_file(io.BytesIO(Logos.button_preview(name)), mimetype="image/png", max_age=0)
    except (Logos.LogoError, NotFound, StoreError):
        abort(404)


@app.route("/logos/<path:name>.png")
def logo_image(name):
    """A logo for the website's own pages (Site admin, the setlist builder)."""
    try:
        return send_file(io.BytesIO(Logos.read(name)), mimetype="image/png", max_age=300)
    except NotFound:
        abort(404)


@app.route("/site-logo.png")
def site_logo_image():
    """The site logo (public: the login page and the browser tab's icon show it). Only that one."""
    try:
        return send_file(io.BytesIO(Logos.site_logo_png()), mimetype="image/png", max_age=300)
    except (NotFound, StoreError):
        abort(404)


PUBLIC.add("site_logo_image")


@app.route("/kobos")
@admin_only
def kobos_page():
    from bmm import bandplugins
    from bmm import plugins as Plugins
    rows = sorted(kobo.load(), key=lambda k: k.get("last_seen", ""), reverse=True)
    # what each Kobo has (Band Updater 1.3.0+ reports it), against what the band offers now
    names = {p["folder"]: p.get("fullname") or p["name"] for p in bandplugins.catalogue_entries()}
    offer = bandplugins.kobo_manifest()
    now = {p["folder"]: p["version"] for p in offer["plugins"]}
    for k in rows:
        have = k.get("plugins")
        if isinstance(have, dict):
            k["plugin_rows"] = [{
                "name": names.get(f, f[:-len(".koplugin")]), "version": v,
                "newer": now.get(f) if f in now and Plugins.version_key(now[f]) > Plugins.version_key(v) else None,
                "going": f not in now and f in offer["remove"],
            } for f, v in sorted(have.items(), key=lambda kv: names.get(kv[0], kv[0]).lower())]
    for k in rows:
        k["code"] = kobo.code(k.get("id"))
        k["trusted_now"] = kobo.trusted(k)
        k["trusted_text"] = ("Until stopped" if k.get("trusted_always") is True
                             else "Until " + time.strftime("%-d %b %Y", time.localtime(k["trusted_until"]))
                             if k["trusted_now"] else "")
    from bmm import renames as Renames
    by_id = {k["id"]: k for k in rows}
    passing = []
    for r in Renames.load()[::-1]:
        if time.time() - r.get("at", 0) >= Renames.ACTIVE_DAYS * 86400:
            continue
        wait = Renames.waiting(r, rows)
        what = (f"{r['from']} → {r['to']}" if r["kind"] == "player"
                else f"{(site.get_ensemble(r.get('ensemble', '')) or {}).get('label', r.get('ensemble', ''))}: "
                     f"part folder {r['from']} → {r['to']}")
        passing.append({"what": what, "when": time.strftime("%-d %b", time.localtime(r["at"])),
                        "waiting": [f"{k.get('name', 'Kobo')} ({kobo.code(k['id'])})" for k in wait]})
    return render_template("kobos.html", kobos=rows, trust_days=kobo.TRUST_DAYS, trust_always=kobo.TRUST_ALWAYS,
                           passing=passing)


@app.route("/plugins", methods=["GET", "POST"])
@admin_only
def plugins_page():
    """Site admin → Plugins: which plugins this band sends to every Kobo, lets players choose, or doesn't offer."""
    from bmm import bandplugins
    if request.method == "POST":
        if site.settings_store() is None:
            flash("Connect the site's settings folder first (Site admin → Setup).")
            return redirect(url_for("plugins_page"))
        choices = {k[len("c_"):]: v for k, v in request.form.items() if k.startswith("c_")}
        bandplugins.save(choices, by=session.get("lead_name") or "admin")
        flash("Saved. Kobos follow these choices the next time they check for updates (every sync).")
        return redirect(url_for("plugins_page"))
    return render_template("plugins.html", rows=bandplugins.page_rows(), names=bandplugins.NAMES,
                           ready=site.settings_store() is not None)


@app.route("/kobos/<kobo_id>/trust", methods=["POST"])
@admin_only
def kobo_trust(kobo_id):
    try:
        days = int(request.form.get("days") or 0)
    except ValueError:
        days = 0
    if days and days not in kobo.TRUST_DAYS and days != kobo.TRUST_ALWAYS:
        abort(400)
    kobo.set_trust(kobo_id, days)
    flash("It may now replace and archive setlists, until you stop it." if days == kobo.TRUST_ALWAYS
          else "It may now replace and archive setlists, for " + str(days) + " days." if days
          else "It may no longer replace or archive setlists.")
    return redirect(url_for("kobos_page"))


@app.route("/kobos/<kobo_id>/remove", methods=["POST"])
@admin_only
def kobo_remove(kobo_id):
    kobo.remove(kobo_id)
    flash("That Kobo has been signed out. It will ask for the band password next time it syncs.")
    return redirect(url_for("kobos_page"))


# ---------------------------------------------------------------------------
# Annotating one piece on a phone: a link signed by the Kobo (kobo.phone_check), no login.
# The page is the Annotate page, locked to that piece and name.
# ---------------------------------------------------------------------------

PUBLIC |= {"phone_page", "phone_api", "phone_save"}


def _phone():
    p = kobo.phone_check(request.args)
    p["annotations"] = Annotations(p["view"], site_names())
    p["annotations"].entry(p["num"], p["file"])          # the piece must still be in that part's music
    return p


@app.route("/p")
def phone_page():
    try:
        p = _phone()
    except (kobo.KoboError, AnnotationsError) as e:
        return render_template("message.html", title="Annotate on your phone", text=str(e)), 403
    token = "&".join(f"{k}={quote(str(request.args.get(k, '')), safe='')}" for k in (*kobo.PHONE_FIELDS, "s"))
    phone = {"token": token, "player": p["player"], "num": p["num"], "file": p["file"],
             "piece": p["file"][:-4] if p["file"].lower().endswith(".pdf") else p["file"],
             "part": next((x["name"] for x in p["view"].settings()["parts"] if x["folder"] == p["num"]), p["num"]),
             "expires": p["expires"]}
    return render_template("editor.html", view=p["view"], num=p["num"], filename=p["file"], phone=phone)


@app.route("/p/api/<what>")
def phone_api(what):
    p = _phone()
    m = p["annotations"]
    if what == "music":
        return _ok(**m.music(p["num"], p["file"]))
    if what == "annotations":
        record, can_restore = m.get(p["player"], p["num"], p["file"])
        return _ok(pages=record.get("pages", {}), hash=record.get("hash"), size=record.get("size"),
                   can_restore=can_restore)
    if what == "pdf":
        e = m.entry(p["num"], p["file"])
        if site.local_mode() or request.args.get("proxy"):
            data = _fetch(m.view.music, {"path": e.path, "size": e.size, "hash": e.hash})
            return send_file(io.BytesIO(data), mimetype="application/pdf", max_age=0)
        return redirect(m.view.music.temporary_link(e.path))
    abort(404)


@app.route("/p/api/annotations", methods=["POST"], defaults={"action": ""})
@app.route("/p/api/annotations/<action>", methods=["POST"])
def phone_save(action):
    p = _phone()
    m, who, num, file = p["annotations"], p["player"], p["num"], p["file"]
    d = request.get_json(silent=True)
    if not isinstance(d, dict):
        raise AnnotationsError("Bad request.")
    if action == "":
        add, remove = d.get("add") or {}, d.get("remove") or []
        if not isinstance(add, dict) or not isinstance(remove, list):
            raise AnnotationsError("Bad request.")
        record = m.save(who, num, file, add, remove[:20000], d.get("size"), d.get("hash"))
    elif action == "clear":
        record = m.clear(who, num, file)
    elif action == "restore":
        record = m.restore(who, num, file)
    elif action == "fingerprint":
        if d.get("size") is None or not d.get("hash"):
            raise AnnotationsError("Bad request.")
        record = m.set_fingerprint(who, num, file, d["size"], d["hash"])
    else:
        abort(404)
    return _ok(pages=record.get("pages", {}))


# ---------------------------------------------------------------------------
# Kobo setup pages (bmm/setup.py): the page installs onto a plugged-in Kobo from the browser.
# The band page (/kobo-setup) needs a login; the public one (/koreader-setup) doesn't, and its
# routes hand out only public software, the KOReader settings files and band_public plugins.
# ---------------------------------------------------------------------------

PUBLIC |= {"koreader_setup_public", "setup_public_info", "setup_koreader", "setup_koreader_link", "setup_koboroot",
           "setup_kfmon", "setup_files", "setup_public_plugin", "koreader_setup_manifest", "koreader_setup_sw",
           "koreader_setup_icon"}


@app.errorhandler(kobosetup.SetupError)
def setup_error(e):
    return jsonify(status="error", message=str(e)), e.status


def _setup_bytes(data, name, mimetype):
    resp = send_file(io.BytesIO(data), mimetype=mimetype, as_attachment=True, download_name=name, max_age=0)
    resp.headers["Cache-Control"] = "no-store"
    return resp


def _site_address():
    return config.public_url or request.url_root.rstrip("/")


@app.route("/kobo-setup")
def kobo_setup_page():
    try:
        names = site_names()
    except Exception:
        names = []
    return render_template("kobo_setup.html", public=False, names=names, site_address=_site_address(),
                           band_settings=kobosetup.band_settings())


@app.route("/koreader-setup")
def koreader_setup_public():
    return render_template("kobo_setup.html", public=True, names=[], site_address="",
                           band_settings=kobosetup.band_settings())


# (12 Dec) The public page can be installed as an app and used with no internet: its manifest, service worker
# (static/koreader-setup-sw.js, served from the top so its scope can be /koreader-setup) and icons.
@app.route("/koreader-setup.webmanifest")
def koreader_setup_manifest():
    page = url_for("koreader_setup_public")
    data = {"id": page, "name": "Put KOReader on a Kobo", "short_name": "KOReader setup", "start_url": page,
            "scope": page, "display": "standalone", "background_color": "#ffffff", "theme_color": "#1f5c4f",
            "description": "Install KOReader on a Kobo, or put its menu back, with or without the internet.",
            "icons": [{"src": url_for("koreader_setup_icon", size=192), "sizes": "192x192", "type": "image/png"},
                      {"src": url_for("koreader_setup_icon", size=512), "sizes": "512x512", "type": "image/png"}]}
    resp = app.response_class(json.dumps(data), mimetype="application/manifest+json")
    resp.headers["Cache-Control"] = "no-cache"
    return resp


@app.route("/koreader-setup-sw.js")
def koreader_setup_sw():
    resp = send_file(app.static_folder + "/koreader-setup-sw.js", mimetype="text/javascript", max_age=0)
    resp.headers["Cache-Control"] = "no-cache"
    return resp


@app.route("/koreader-setup-icon-<int:size>.png")
def koreader_setup_icon(size):
    if size not in (192, 512):
        abort(404)
    return send_file(f"{app.static_folder}/koreader-setup-icon-{size}.png", mimetype="image/png", max_age=3600)


def guide_fingerprint(host):
    """(15 Nov) What the Getting started guide would come out as: its code (so any change of wording counts), the band
    name, the website address and the site logo. Kobos fetch the guide again when this changes."""
    import hashlib
    from bmm import guide_pdf
    try:
        logo = (Logos.site_logo() or {}).get("name") or ""
        info = kobo._site_logo() or {}
        logo += "|" + str(info.get("hash") or "")
    except (NotFound, StoreError):
        logo = ""
    try:
        code = open(guide_pdf.__file__, "rb").read()
    except OSError:
        code = b""
    h = hashlib.sha256(code)
    h.update(("\n" + config.band_name + "\n" + host + "\n" + logo).encode())
    return h.hexdigest()[:20]


@app.route("/getting-started.pdf")
def getting_started_pdf():
    """The players' "Getting started" guide, with this band's name and website address (logged in).
    The Kobo setup page puts it on each Kobo; the home page links to it."""
    from bmm.guide_pdf import build_guide
    try:
        logo = Logos.site_logo_png()
    except (NotFound, StoreError):
        logo = None
    pdf = build_guide(config.band_name, request.host, logo=logo)
    return send_file(io.BytesIO(pdf), mimetype="application/pdf", as_attachment=request.args.get("download") == "1",
                     download_name="Getting started.pdf", max_age=0)


@app.route("/api/kobo-setup/info")
def setup_info():
    return jsonify(status="success", **kobosetup.info(public=False))


@app.route("/api/kobo-setup/public-info")
def setup_public_info():
    return jsonify(status="success", **kobosetup.info(public=True))


@app.route("/api/kobo-setup/koreader.zip")
def setup_koreader():
    """Fetched by the page in pieces (Range requests), so each request is short."""
    import os
    import re
    path = kobosetup.koreader_zip_path()
    if not path:
        # Normally only the copy in Dropbox is used; this one is fetched when a browser couldn't use that.
        return jsonify(status="error", preparing=True, message="KOReader isn't ready on the website yet."), 409
    if session.get("role") not in ROLES:
        # Public page: daily cap; logged-in people are never counted.
        size = os.path.getsize(path)
        start, end = 0, size - 1
        m = re.match(r"^bytes=(\d+)-(\d*)$", request.headers.get("Range", "").strip())
        if m:
            start = int(m.group(1))
            end = min(int(m.group(2)), size - 1) if m.group(2) else size - 1
        refused = kobosetup.public_take(start, max(0, end - start + 1), size)
        if refused:
            return jsonify(status="error", message=refused), 429
    resp = send_file(path, mimetype="application/zip", conditional=True, max_age=0)
    resp.headers["Cache-Control"] = "no-store"
    return resp


@app.route("/api/kobo-setup/koreader-link")
def setup_koreader_link():
    """Where the page downloads KOReader from: a Dropbox temporary link to the kept copy (so the
    40 MB never passes through the website), or the website's own route when there's no copy in
    Dropbox. The public page's daily cap is counted here for Dropbox links (the website's route
    counts its own bytes)."""
    try:
        link = kobosetup.koreader_link()
    except kobosetup.SetupError as e:
        return jsonify(status="error", message=str(e)), e.status
    if not link:
        return jsonify(status="error", preparing=True, message="KOReader isn't ready on the website yet."), 409
    if link["from"] == "dropbox" and session.get("role") not in ROLES:
        size = kobosetup.koreader_status(start=False).get("size") or 1
        refused = kobosetup.public_take(0, size, size)
        if refused:
            return jsonify(status="error", message=refused), 429
    return jsonify(status="success", **link)


@app.route("/api/kobo-setup/koboroot.tgz")
def setup_koboroot():
    data = kobosetup.koboroot(request.args.get("kfmon") == "1", request.args.get("kfmon_config") == "1")
    return _setup_bytes(data, "KoboRoot.tgz", "application/gzip")


@app.route("/api/kobo-setup/kfmon.zip")
def setup_kfmon():
    return _setup_bytes(kobosetup.kfmon_files_zip(), "kfmon.zip", "application/zip")


@app.route("/api/kobo-setup/koreader-files.zip")
def setup_files():
    return _setup_bytes(kobosetup.koreader_files_zip(), "koreader-files.zip", "application/zip")


@app.route("/api/kobo-setup/plugin.zip")
def setup_plugin():
    return _setup_bytes(kobosetup.plugin_zip(request.args.get("folder", "")), "plugin.zip", "application/zip")


@app.route("/api/kobo-setup/public-plugin.zip")
def setup_public_plugin():
    return _setup_bytes(kobosetup.plugin_zip(request.args.get("folder", ""), public=True), "plugin.zip",
                        "application/zip")


@app.route("/api/kobo-setup/library-plan", methods=["POST"])
def setup_library_plan():
    """Load music onto a plugged-in Kobo from the computer: what this name may have, per ensemble
    (parts, each part folder's files with size and fingerprint, current setlists), as a Kobo's
    sync sees it. Needs a login."""
    d = request.get_json(silent=True) or {}
    return jsonify(status="success", **kobo.sync_for(str(d.get("player") or "")))


@app.route("/api/kobo-setup/library-links", methods=["POST"])
def setup_library_links():
    """Temporary Dropbox links for up to 25 of those files: the browser downloads them straight from
    Dropbox (no music passes through the website)."""
    d = request.get_json(silent=True) or {}
    files = kobo.links(str(d.get("player") or ""), str(d.get("ensemble") or ""), d.get("files") or [])
    return jsonify(status="success", files=files)


@app.route("/api/kobo-setup/kobo-key", methods=["POST"])
def setup_kobo_key():
    """Signs a plugged-in Kobo in for Band Sync Tool (no password on the Kobo): a key of its own,
    as /api/kobo/register gives, for someone already logged in to the website."""
    d = request.get_json(silent=True) or {}
    if site.settings_store() is None:
        raise kobo.KoboError("The band website isn't set up yet.", 503, "not_ready")
    player = str(d.get("player") or "").strip()
    if player:
        player = kobo.player_name(player)
    rec, key = kobo.register(d.get("device", ""))
    if player:
        kobo.seen(rec, player)
    return jsonify(status="success", key=key, kobo=rec["id"], site=_site_address(), player=player,
                   **kobo.hello(rec))


# ---------------------------------------------------------------------------
# The Web Reader (8 Dec): the band's music in a browser, for iPads and anything else with one. A web app
# (static/reader/) added to the Home Screen; it signs in once with a setup code made on Set up a device
# and then talks to the same /api/kobo/ routes as Band Sync Tool, with a key of its own (kind "web").
# ---------------------------------------------------------------------------

@app.route("/api/reader-setup/code", methods=["POST"])
def reader_setup_code():
    """Set up a device → The Web Reader: a one-time code for one device (someone logged in)."""
    d = request.get_json(silent=True) or {}
    code, minutes = kobo.make_code(str(d.get("player") or "").strip(), str(d.get("name") or ""))
    # (8 Dec) a QR code of the Web Reader's address with the code in it: an iPad's camera opens it, it's added to the
    # Home Screen from there and the installed app signs itself in with the code (manifest start_url keeps it)
    link = _site_address() + "/reader/?code=" + quote(code)
    return jsonify(status="success", code=code, minutes=minutes, address=_site_address() + "/reader/",
                   link=link, qr_svg=_qr_svg(link))


def _qr_svg(text):
    """A QR code as a small SVG (one path, black on white, a 4-module quiet zone)."""
    from reportlab.graphics.barcode.qr import QrCodeWidget
    w = QrCodeWidget(text, barLevel="M")
    w.draw()
    n, q = w.qr.getModuleCount(), 4
    cells = "".join(f"M{c + q} {r + q}h1v1h-1z" for r in range(n) for c in range(n) if w.qr.isDark(r, c))
    side = n + 2 * q
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {side} {side}" shape-rendering="crispEdges" '
            f'role="img" aria-label="QR code"><rect width="{side}" height="{side}" fill="#fff"/>'
            f'<path d="{cells}" fill="#000"/></svg>')


@app.route("/api/reader/redeem", methods=["POST"])
def reader_redeem():
    """The Web Reader typing its setup code -> its own key. A guessing target: the login page's lockout."""
    d = request.get_json(silent=True) or {}
    address = request.remote_addr or "?"
    wait = lockout.wait_left(address)
    if wait:
        raise kobo.KoboError(lockout.message(wait), 429, "locked")
    try:
        rec, key, player = kobo.redeem_code(d.get("code", ""), str(d.get("device") or ""))
    except kobo.KoboError as e:
        if e.code == "bad_code":
            lockout.failed(address)
            time.sleep(1)
            wait = lockout.wait_left(address)
            if wait:
                raise kobo.KoboError(lockout.message(wait), 429, "locked")
        raise
    lockout.succeeded(address)
    return jsonify(status="success", key=key, kobo=rec["id"], code=kobo.code(rec["id"]), name=rec["name"],
                   player=player, **kobo.hello(rec))


@app.route("/reader/")
def reader_page():
    # A setup code in the address (from the QR code) goes into the manifest too, so an iPad's Home Screen app,
    # which keeps its own storage, opens with it and signs itself in.
    code = re.sub(r"[^A-Za-z0-9-]", "", request.args.get("code", ""))[:12]
    return render_template("reader.html", band_name=config.band_name, credit=CREDIT, code=code)


@app.route("/reader/poster")
def reader_poster():
    """(10 Dec) A page to print and put on the practice-room wall: a QR code of the Web Reader's address. Opened in a
    browser the Web Reader only shows how to install it, so people can set themselves up with the band password."""
    address = _site_address() + "/reader/"
    return render_template("reader_poster.html", band_name=config.band_name, address=address, qr_svg=_qr_svg(address))


@app.route("/reader")
def reader_page_slash():
    return redirect(url_for("reader_page"))


@app.route("/reader/manifest.webmanifest")
def reader_manifest():
    name = config.band_name or "Band"
    code = re.sub(r"[^A-Za-z0-9-]", "", request.args.get("code", ""))[:12]
    start = url_for("reader_page", code=code) if code else url_for("reader_page")
    # "id" keeps one app whatever code the start address carries (Android installs by id)
    data = {"id": url_for("reader_page"), "name": f"{name} Web Reader", "short_name": "Web Reader", "start_url": start,
            "scope": url_for("reader_page"), "display": "fullscreen", "background_color": "#ffffff",
            "theme_color": "#ffffff", "orientation": "any",
            "icons": [{"src": url_for("reader_icon", size=180), "sizes": "180x180", "type": "image/png"},
                      {"src": url_for("reader_icon", size=192), "sizes": "192x192", "type": "image/png"},
                      {"src": url_for("reader_icon", size=512), "sizes": "512x512", "type": "image/png"}]}
    resp = app.response_class(json.dumps(data), mimetype="application/manifest+json")
    resp.headers["Cache-Control"] = "no-cache"
    return resp


@app.route("/reader/sw.js")
def reader_sw():
    """The service worker, served from /reader/ so it looks after the whole app (offline at gigs)."""
    resp = send_file(app.static_folder + "/reader/sw.js", mimetype="text/javascript", max_age=0)
    resp.headers["Cache-Control"] = "no-cache"
    return resp


@app.route("/reader/icon-<int:size>.png")
def reader_icon(size):
    """The Home Screen icon: the site logo on white when it's roughly square, else a treble clef (Noto Music, OFL)."""
    if size not in (180, 192, 512):
        abort(404)
    try:
        from PIL import Image
        img = Image.open(io.BytesIO(Logos.site_logo_png()), formats=["PNG"]).convert("RGBA")
        if not 0.5 <= img.width / max(1, img.height) <= 2:
            raise ValueError("not square enough")
        room = int(size * 0.8)
        img.thumbnail((room, room), Image.LANCZOS)
        out = Image.new("RGB", (size, size), (255, 255, 255))
        out.paste(img, ((size - img.width) // 2, (size - img.height) // 2), img)
        buf = io.BytesIO()
        out.save(buf, "PNG")
        buf.seek(0)
        return send_file(buf, mimetype="image/png", max_age=3600)
    except Exception:
        return send_file(f"{app.static_folder}/reader/icon-{size}.png", mimetype="image/png", max_age=3600)


if __name__ == "__main__":
    # for trying it on a computer only (the real site runs under gunicorn); FLASK_DEBUG=1 for Flask's debugger
    app.run(debug=os.environ.get("FLASK_DEBUG") == "1")
