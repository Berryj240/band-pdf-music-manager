"""Updates for a band's site (12 Dec 2026; Update now button 15 Dec, John).

Every band's site, John's included, updates the same way: Render's own Auto-Deploy is off, and the site
calls its own Render deploy hook, either **once a night** (02:00-05:00 in the band's TIME_ZONE, only when
GitHub shows a newer commit on its branch) or when the admin presses **Update now** on Site admin -> Setup.
The Setup page also lists **what's waiting**: the first line of each newer commit's message, so those are
written in plain English.

On only when DEPLOY_HOOK_URL is set (Render -> the service -> Settings -> Deploy Hook; it's a secret: never
shown or logged). The nightly check needs a request in the window, which UptimeRobot's pings to /health
give a kept-awake site. GitHub is asked without signing in, so the checks (nightly, what's waiting) need
the repo to be public; until then Update now still works, it just can't say what's waiting.

GitHub is read through the branch's public **commits feed** (github.com/<repo>/commits/<branch>.atom, the
newest 20 commits), not its API (17 Dec, John's site: the API allows 60 questions an hour per address
without signing in, and Render's free sites share their outgoing addresses, so it was often used up). The
API is the fallback. When neither answers, the Setup page says why.
"""

import html
import os
import re
import threading
import xml.etree.ElementTree as ET
import time
from datetime import datetime
from zoneinfo import ZoneInfo

import requests

from .config import config

DEFAULT_REPO = "Berryj240/band-pdf-music-manager"   # the public repo, when Render doesn't say
WINDOW = (2, 5)          # local hours: from 02:00 up to 05:00
FEED = "https://github.com/{repo}/commits/{branch}.atom"
GITHUB = "https://api.github.com/repos/{repo}/commits/{branch}"
COMPARE = "https://api.github.com/repos/{repo}/compare/{base}...{branch}"
TIMEOUT = 20
WAITING_SECONDS = 600    # what's waiting is asked of GitHub at most every 10 minutes
SHOW = 8                 # changes listed on the Setup page
UPDATING_SECONDS = 300   # after an update is asked for, Update now waits this long (a new version restarts
                         # the site, which clears it; a deploy that failed leaves the old site running)

_lock = threading.Lock()
_state = {"day": None, "when": None, "result": "", "latest": None, "asked_for": None, "asked_at": None}
_waiting = {"at": 0, "key": None, "value": None}


def hook():
    return os.environ.get("DEPLOY_HOOK_URL", "").strip()


def on_render():
    return bool(os.environ.get("RENDER", "").strip())


def branch():
    """The branch this site runs. Render normally says; if it doesn't, a band's site is on `stable`
    (John's sets UPDATE_BRANCH=main if Render ever stops saying)."""
    return (os.environ.get("UPDATE_BRANCH", "").strip() or os.environ.get("RENDER_GIT_BRANCH", "").strip()
            or "stable")


def running():
    """(repo, branch, commit) this site was deployed from; commit blank when Render doesn't say."""
    return (os.environ.get("UPDATE_REPO", "").strip() or os.environ.get("RENDER_GIT_REPO_SLUG", "").strip()
            or DEFAULT_REPO,
            branch(),
            os.environ.get("RENDER_GIT_COMMIT", "").strip())


def _now():
    try:
        return datetime.now(ZoneInfo(config.time_zone))
    except Exception:
        return datetime.now()


def maybe_check(now=None):
    """Cheap: called on every request. Starts tonight's check (once a day, in the window) in the
    background. Returns True when it started one (for tests)."""
    if not hook():
        return False
    now = now or _now()
    if not (WINDOW[0] <= now.hour < WINDOW[1]):
        return False
    day = now.date().isoformat()
    with _lock:
        if _state["day"] == day:
            return False
        _state["day"] = day
    threading.Thread(target=check, daemon=True, name="self-update").start()
    return True


def _get(url, accept):
    return requests.get(url, timeout=TIMEOUT, headers={"Accept": accept, "User-Agent": "band-pdf-music-manager"})


_ATOM = "{http://www.w3.org/2005/Atom}"


def feed(repo, branch):
    """The branch's newest commits, newest first: [(sha, message)], from GitHub's public commits feed."""
    r = _get(FEED.format(repo=repo, branch=branch), "application/atom+xml")
    r.raise_for_status()
    root = ET.fromstring(r.content)
    out = []
    for e in root.findall(_ATOM + "entry"):
        sha = (e.findtext(_ATOM + "id") or "").rsplit("/", 1)[-1].strip().lower()
        if len(sha) < 7 or not all(c in "0123456789abcdef" for c in sha):
            continue
        body = e.findtext(_ATOM + "content") or e.findtext(_ATOM + "title") or ""
        message = html.unescape(re.sub(r"<[^>]+>", "", body)).strip()   # the content is the message in a <pre>
        out.append((sha, message))
    if not out:
        raise ValueError("GitHub's feed had no commits")
    return out


def why(e):
    """A short reason GitHub couldn't be asked, for the Setup page."""
    if isinstance(e, requests.HTTPError) and e.response is not None:
        code = e.response.status_code
        if code == 404:
            return "GitHub says there's no such repository or branch, or it isn't public"
        if code in (403, 429):
            return f"GitHub is refusing questions from this site's address for now ({code})"
        return f"GitHub answered {code}"
    if isinstance(e, (requests.Timeout, requests.ConnectionError)):
        return "GitHub didn't answer"
    return f"GitHub's answer couldn't be read ({type(e).__name__})"


def latest(repo, branch):
    """The newest commit on that branch, from GitHub (no sign-in: the repo is public)."""
    try:
        return feed(repo, branch)[0][0]
    except Exception:
        pass                                   # try the API before giving up
    r = _get(GITHUB.format(repo=repo, branch=branch), "application/vnd.github.sha")
    r.raise_for_status()
    sha = r.text.strip()
    if len(sha) < 7 or not all(c in "0123456789abcdef" for c in sha):
        raise ValueError("GitHub's answer wasn't a commit")
    return sha


def _deploy():
    r = requests.post(hook(), timeout=30)
    r.raise_for_status()


def check():
    """Ask GitHub; redeploy through the hook when there's something newer. Never raises."""
    repo, br, commit = running()
    result, sha = "", None
    try:
        if not commit:
            result = "This site doesn't know which version it runs, so it can't compare (Update now still works)."
        else:
            sha = latest(repo, br)
            if sha == commit:
                result = "Up to date."
            elif sha == _state.get("asked_for"):
                # asked for last night and still not running it: don't ask again and again
                result = "An update was asked for before but isn't running: see Render's Events."
            else:
                _deploy()
                _state["asked_for"] = sha
                _state["asked_at"] = time.time()
                result = f"Updating to {sha[:7]} (the site restarts in a few minutes)."
    except Exception as e:  # GitHub or Render not answering: try again tomorrow night
        result = f"Couldn't check: {why(e)}."
    with _lock:
        _state.update(when=_now().strftime("%d %b %Y %H:%M"), result=result, latest=sha)
    print(f"--- self-update: {result} ---", flush=True)
    return result


def _line(message):
    """A commit message's first line, as admins see it, or None for one they needn't see."""
    first = (message or "").strip().splitlines()[0].strip() if (message or "").strip() else ""
    if not first or first.lower().startswith("merge ") or "[skip render]" in first.lower():
        return None
    return first


def waiting(force=False):
    """What's newer on the branch than this site: {known, count, items [first lines], more}.
    known = False when GitHub can't be asked (a private repo, no network, Render didn't say the commit).
    Notes-only commits ([skip render]) and merges aren't listed or counted."""
    repo, br, commit = running()
    key = (repo, br, commit)
    with _lock:
        if not force and _waiting["key"] == key and time.time() - _waiting["at"] < WAITING_SECONDS:
            return _waiting["value"]
    value = {"known": False, "count": 0, "items": [], "more": 0, "beyond": False, "why": ""}
    if not commit:
        value["why"] = "Render didn't say which version this site runs"
    else:
        try:
            commits = feed(repo, br)
            shas = [sha for sha, _ in commits]
            here = next((i for i, sha in enumerate(shas) if commit.lower().startswith(sha) or sha.startswith(commit.lower())), None)
            newer = commits if here is None else commits[:here]  # not in the newest 20: more is waiting than shown
            lines = [x for x in (_line(m) for _, m in newer) if x]  # already newest first
            value = {"known": True, "count": len(lines), "items": lines[:SHOW], "more": max(0, len(lines) - SHOW),
                     "beyond": here is None, "why": ""}
        except Exception as e:
            value["why"] = why(e)
            try:                                                  # the API, in case only the feed is down
                r = _get(COMPARE.format(repo=repo, base=commit, branch=br), "application/vnd.github+json")
                r.raise_for_status()
                data = r.json()
                lines = [_line((c.get("commit") or {}).get("message")) for c in data.get("commits") or []]
                lines = [x for x in lines if x]
                lines.reverse()                                   # newest first
                value = {"known": True, "count": len(lines), "items": lines[:SHOW],
                         "more": max(0, len(lines) - SHOW), "beyond": False, "why": ""}
            except Exception:
                pass
    with _lock:
        _waiting.update(at=time.time(), key=key, value=value)
    return value


def update_now():
    """The admin's Update now button: redeploy straight away, whatever GitHub says. Returns a message."""
    if not hook():
        return "Updates aren't set up on this site yet (see below)."
    if updating():
        return "An update is already on its way: reload this page in a few minutes."
    try:
        _deploy()
    except Exception as e:
        return f"Render didn't take the request ({type(e).__name__}). Try again in a minute, or deploy from Render."
    with _lock:
        _state.update(when=_now().strftime("%d %b %Y %H:%M"), result="Update asked for by the admin.",
                      asked_at=time.time())
        _waiting.update(at=0)
    print("--- self-update: Update now pressed ---", flush=True)
    return ("Updating: the site is getting the newest version and will be away for a minute or two. "
            "Reload this page after that.")


def updating():
    """True while an update asked for in the last 5 minutes is on its way (Update now is greyed out)."""
    at = _state.get("asked_at")
    return bool(at) and time.time() - at < UPDATING_SECONDS


def status():
    """For the Setup page."""
    repo, br, commit = running()
    with _lock:
        s = dict(_state)
    return {"on": bool(hook()), "repo": repo, "branch": br, "commit": commit[:7],
            "checked": s["when"], "result": s["result"], "updating": updating()}
