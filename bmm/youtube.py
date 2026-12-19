"""YouTube playlists for setlists, and video lengths (admin only). Adapted from an older
youtube_playlists.py.

Setting up (Setup page, admin): a Google Cloud project with the YouTube Data API v3 and a
"Web application" OAuth client whose redirect is /youtube/callback on this site. Its client ID
and secret go in the host's environment: YT_CLIENT_ID, YT_CLIENT_SECRET. "Connect YouTube" then
signs in to the channel that will own the playlists. The sign-in (refresh token) is kept sealed
with TOKEN_KEY in the site's settings folder (/YouTube.json): no Kobo holds a Dropbox login here,
so it's safe there, and connecting again needs no redeploy.

A setlist with "youtube" set (the builder's admin-only tick box) gets an unlisted playlist with its
title and its pieces in order (links from the ensemble's Videos sheet); saving it again keeps the
same playlist in step, so its link and the title page's QR code never change. The playlist is
updated in the background (one at a time).

Quota: 10,000 units a day. Reading 50 = 1 unit; adding, removing or creating = 50. A new 100-piece
playlist ~ 5,050. If it runs out part-way, saving again after it resets (midnight Pacific time,
~8 am UK) carries on.
"""

import json
import re
import threading
import time
import urllib.parse

import requests

from . import secrets as Secrets
from . import site
from .config import env
from .storage import NotFound

AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
API = "https://www.googleapis.com/youtube/v3"
SCOPE = "https://www.googleapis.com/auth/youtube"
TIMEOUT = (10, 30)
STORE_FILE = "/YouTube.json"

_lock = threading.Lock()
_token = {"access": None, "expires": 0, "refresh": None}
_jobs = {}            # (ensemble id, title) -> status


class YouTubeError(Exception):
    def __init__(self, message, quota=False):
        super().__init__(message)
        self.quota = quota


def _http(method, url, **kw):
    """Every call to Google goes through here (tests replace it)."""
    return requests.request(method, url, timeout=TIMEOUT, **kw)


def _json(r):
    try:
        return r.json()
    except ValueError:
        return {}


def client_id():
    return env("YT_CLIENT_ID")


def client_secret():
    return env("YT_CLIENT_SECRET")


def configured():
    return bool(client_id() and client_secret())


# ---------------------------------------------------------------- the stored sign-in

def _stored():
    store = site.settings_store()
    if store is None:
        return {}
    try:
        return json.loads(store.read(STORE_FILE, cache=True))
    except (NotFound, ValueError):
        return {}


def _refresh_token():
    with _lock:
        if _token["refresh"]:
            return _token["refresh"]
    rec = _stored()
    if rec.get("token"):
        try:
            tok = Secrets.unseal(rec["token"])
        except RuntimeError:
            return None
        with _lock:
            _token["refresh"] = tok
        return tok
    return None


def status():
    """{configured, connected, channel, connected_at} for the Setup page."""
    rec = _stored()
    return {"configured": configured(), "connected": configured() and bool(rec.get("token")),
            "channel": rec.get("channel"), "connected_at": rec.get("connected_at")}


def connected():
    return configured() and bool(_stored().get("token"))


def connect_url(redirect_uri, state):
    q = {"client_id": client_id(), "redirect_uri": redirect_uri, "response_type": "code",
         "scope": SCOPE, "access_type": "offline", "prompt": "consent",
         "include_granted_scopes": "true", "state": state}
    return AUTH_URL + "?" + urllib.parse.urlencode(q)


def finish_connect(code, redirect_uri):
    """Swap Google's one-time code for a sign-in and keep it (sealed). -> the channel's name."""
    r = _http("POST", TOKEN_URL, data={"code": code, "client_id": client_id(), "client_secret": client_secret(),
                                        "redirect_uri": redirect_uri, "grant_type": "authorization_code"})
    body = _json(r)
    if r.status_code != 200 or not body.get("refresh_token"):
        raise YouTubeError("Google didn't give a sign-in back ("
                           + str(body.get("error_description") or body.get("error") or r.status_code) + ").")
    access = body.get("access_token")
    channel_id, channel = _channel(access)
    if not channel_id:
        raise YouTubeError("That Google account has no YouTube channel. Make one on youtube.com first, "
                           "or sign in with the account that has the band's channel.")
    store = site.settings_store()
    if store is None:
        raise YouTubeError("The site's settings folder isn't connected yet (Setup → Dropbox).")
    store.write(STORE_FILE, json.dumps({"token": Secrets.seal(body["refresh_token"]), "channel": channel,
                                        "channel_id": channel_id,
                                        "connected_at": time.strftime("%Y-%m-%d %H:%M")}).encode("utf-8"))
    with _lock:
        _token.update(refresh=body["refresh_token"], access=access,
                      expires=time.time() + int(body.get("expires_in", 3000)) - 60)
    return channel


def disconnect():
    store = site.settings_store()
    if store is not None:
        try:
            store.delete(STORE_FILE)
        except NotFound:
            pass
    with _lock:
        _token.update(refresh=None, access=None, expires=0)


def _channel(access):
    r = _http("GET", API + "/channels", params={"part": "snippet", "mine": "true"},
              headers={"Authorization": "Bearer " + str(access)})
    items = (_json(r).get("items") or []) if r.status_code == 200 else []
    return (items[0].get("id"), items[0]["snippet"]["title"]) if items else (None, None)


def access_token():
    with _lock:
        if _token["access"] and time.time() < _token["expires"]:
            return _token["access"]
    refresh = _refresh_token() if configured() else None
    if not refresh:
        raise YouTubeError("YouTube isn't connected yet (Setup → YouTube).")
    r = _http("POST", TOKEN_URL, data={"client_id": client_id(), "client_secret": client_secret(),
                                        "refresh_token": refresh, "grant_type": "refresh_token"})
    body = _json(r)
    if r.status_code != 200 or not body.get("access_token"):
        raise YouTubeError("The YouTube sign-in no longer works (" + str(body.get("error") or r.status_code)
                           + "). Connect YouTube again on the Setup page.")
    with _lock:
        _token.update(access=body["access_token"], expires=time.time() + int(body.get("expires_in", 3000)) - 60)
    return body["access_token"]


def _call(method, path, params=None, body=None):
    r = _http(method, API + path, params=params, json=body, headers={"Authorization": "Bearer " + access_token()})
    if r.status_code in (200, 204):
        return _json(r) if r.content else {}
    err = _json(r).get("error") or {}
    reasons = [e.get("reason") for e in err.get("errors") or []]
    if "quotaExceeded" in reasons or "dailyLimitExceeded" in reasons:
        raise YouTubeError("YouTube's daily allowance is used up. Save the setlist again after 8 am to finish "
                           "the playlist.", quota=True)
    if r.status_code == 401:
        with _lock:
            _token["access"] = None
    raise YouTubeError(f"YouTube said: {err.get('message') or r.status_code}")


# ---------------------------------------------------------------- videos

_ID = re.compile(r"^[A-Za-z0-9_-]{11}$")


def video_id(link):
    """A YouTube video's id from a link (watch?v=, youtu.be/, shorts/, embed/, live/) or a bare id."""
    link = str(link or "").strip()
    if _ID.match(link):
        return link
    try:
        u = urllib.parse.urlparse(link if "://" in link else "https://" + link)
    except ValueError:
        return None
    host = (u.hostname or "").lower()
    if host.endswith("youtu.be"):
        cand = u.path.strip("/").split("/")[0]
    elif "youtube" in host:
        q = urllib.parse.parse_qs(u.query)
        if q.get("v"):
            cand = q["v"][0]
        else:
            m = re.match(r"^/(?:shorts|embed|live|v)/([^/?#]+)", u.path)
            cand = m.group(1) if m else ""
    else:
        return None
    return cand if _ID.match(cand or "") else None


def parse_duration(text):
    """YouTube's 'PT1H2M5S' -> seconds (None if unreadable or 0)."""
    m = re.fullmatch(r"P(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?", str(text or ""))
    if not m:
        return None
    d, h, mi, s = (int(x or 0) for x in m.groups())
    return (d * 86400 + h * 3600 + mi * 60 + s) or None


def video_lengths(ids):
    """{video id: seconds} for the videos YouTube knows (1 unit per 50)."""
    ids = list(dict.fromkeys(v for v in ids if _ID.match(str(v or ""))))
    out = {}
    for i in range(0, len(ids), 50):
        data = _call("GET", "/videos", {"part": "contentDetails", "id": ",".join(ids[i:i + 50]), "maxResults": 50})
        for item in data.get("items") or []:
            secs = parse_duration((item.get("contentDetails") or {}).get("duration"))
            if secs:
                out[item["id"]] = secs
    return out


# ---------------------------------------------------------------- playlists

def playlist_url(playlist_id):
    return f"https://www.youtube.com/playlist?list={playlist_id}"


def find_or_create_playlist(title):
    """The channel's playlist called exactly `title` (made, unlisted, if missing). -> (id, created)."""
    title = " ".join(str(title or "").split())[:150]
    page = None
    while True:
        params = {"part": "snippet", "mine": "true", "maxResults": 50}
        if page:
            params["pageToken"] = page
        data = _call("GET", "/playlists", params)
        for item in data.get("items") or []:
            if item["snippet"]["title"].strip().casefold() == title.casefold():
                return item["id"], False
        page = data.get("nextPageToken")
        if not page:
            break
    made = _call("POST", "/playlists", {"part": "snippet,status"}, {
        "snippet": {"title": title, "description": "Setlist playlist, kept in setlist order by the band website."},
        "status": {"privacyStatus": "unlisted"}})
    return made["id"], True


def _items(playlist_id):
    out, page = [], None
    while True:
        params = {"part": "snippet", "playlistId": playlist_id, "maxResults": 50}
        if page:
            params["pageToken"] = page
        data = _call("GET", "/playlistItems", params)
        for item in data.get("items") or []:
            out.append({"item": item["id"], "video": item["snippet"]["resourceId"].get("videoId")})
        page = data.get("nextPageToken")
        if not page:
            return out


def plan_changes(current, wanted):
    """Fewest removals/insertions turning `current` into `wanted` (keep the longest common
    subsequence). -> (indexes in current to remove, [(position, video id)] to insert)."""
    n, m = len(current), len(wanted)
    L = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n - 1, -1, -1):
        for j in range(m - 1, -1, -1):
            L[i][j] = L[i + 1][j + 1] + 1 if current[i] == wanted[j] else max(L[i + 1][j], L[i][j + 1])
    keep_cur, keep_want = set(), set()
    i = j = 0
    while i < n and j < m:
        if current[i] == wanted[j]:
            keep_cur.add(i); keep_want.add(j); i += 1; j += 1
        elif L[i + 1][j] >= L[i][j + 1]:
            i += 1
        else:
            j += 1
    return [k for k in range(n) if k not in keep_cur], [(j, wanted[j]) for j in range(m) if j not in keep_want]


def sync_playlist(playlist_id, wanted):
    """Make the playlist hold exactly `wanted` (video ids, in order). -> counts."""
    current = _items(playlist_id)
    removals, inserts = plan_changes([c["video"] for c in current], wanted)
    for k in removals:
        _call("DELETE", "/playlistItems", {"id": current[k]["item"]})
    skipped, shift = [], 0
    for pos, vid in inserts:
        try:
            _call("POST", "/playlistItems", {"part": "snippet"}, {"snippet": {
                "playlistId": playlist_id, "position": pos - shift,
                "resourceId": {"kind": "youtube#video", "videoId": vid}}})
        except YouTubeError as e:
            if e.quota:
                raise
            skipped.append(vid)   # deleted or private: left out
            shift += 1
    return {"removed": len(removals), "added": len(inserts) - len(skipped), "skipped": skipped}


# ---------------------------------------------------------------- a setlist's playlist

def setlist_videos(view, pieces):
    """(video ids in setlist order, [pieces with no usable link]) from the Videos sheet."""
    from . import setlist as Setlist
    from .workbook import piece_key
    videos = view.settings()["videos"]
    ids, missing = [], []
    for t in pieces:
        if Setlist.is_divider(t):
            continue
        vid = video_id((videos.get(piece_key(t)) or {}).get("link"))
        if vid:
            ids.append(vid)
        else:
            missing.append(t)
    return ids, missing


def job(ens_id, title):
    with _lock:
        return dict(_jobs.get((ens_id, title.lower())) or {})


def start(view, title, pieces):
    """Find or make the setlist's playlist (now) and fill it (in the background).
    -> {"id", "url"}; raises YouTubeError if it can't even start."""
    playlist_id, _created = find_or_create_playlist(title)
    key = (view.id, title.lower())
    ids, missing = setlist_videos(view, pieces)
    with _lock:
        _jobs[key] = {"status": "running", "message": "Updating the YouTube playlist…", "missing": missing,
                      "url": playlist_url(playlist_id), "started": time.time()}

    def run():
        try:
            r = sync_playlist(playlist_id, ids)
            msg = f"YouTube playlist ready: {len(ids) - len(r['skipped'])} videos."
            if missing:
                msg += f" {len(missing)} piece{'s' if len(missing) != 1 else ''} had no video on the Videos sheet."
            if r["skipped"]:
                msg += f" {len(r['skipped'])} video{'s' if len(r['skipped']) != 1 else ''} couldn't be added (deleted or private?)."
            state = {"status": "success", "message": msg}
        except YouTubeError as e:
            state = {"status": "error", "message": str(e)}
        except Exception as e:     # never let a background job take the site down
            state = {"status": "error", "message": f"The playlist wasn't finished ({e}). Save the setlist again to retry."}
        with _lock:
            _jobs[key].update(state, finished=time.time())

    threading.Thread(target=run, daemon=True).start()
    return {"id": playlist_id, "url": playlist_url(playlist_id)}
