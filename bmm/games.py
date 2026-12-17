"""
Two-player games and Hangman band words for Band Tools & Games (ported from JBsKoboLibrary's
games.py). The website doesn't know any two-player game's rules: it only knows who is
playing, whose turn it is and a version number; the game's "state" is whatever the game
plugin on the Kobo sends (it checks the rules). A move from an out-of-date board is refused
("the board changed"), so two Kobos can't both move at once. Any game plugin can play
online without a website change: `type` is the game's short name (letters, digits, _).

Everything lives in one small file in the site's settings folder:

    /Site data/Games/lobby.json = {"v": 1, "games": {<id>: game, ...}}

A game:
    {"id", "type": "ttt", "status": "challenge" | "active" | "over" | "expired",
     "from": challenger, "to": name or null (null = open challenge: anyone may accept),
     "first": "me" | "them" | "random", "players": [first to move, second] (once accepted),
     "turn": name or null, "draw_offer": name or absent,
     "state": whatever the game's Kobo code sends (<= 60000 characters of JSON),
     "version": n (+1 per move), "moves": n,
     "result": {"winner": name or null (draw), "reason": "..."} (when over),
     "created", "updated" (seconds since 1970, website clock)}

A challenge nobody takes up ends after 15 minutes; a game in progress ends after 7 days with
no move. Finished and ended games stay visible for 2 days, then go.

HANGMAN BAND WORDS: anyone sets a word for the whole band; everyone else plays their own copy.
Same file, type "hangman", kind "word":
    {"id", "type": "hangman", "kind": "word", "status": "open" | "closed", "from": setter,
     "word": "TUBA", "hint": "Instrument", "day": the band's local day it was set,
     "created", "closes_at" (created + 24 h), "updated",
     "entries": {name: {"guessed": "TEU", "wrong": 1, "done": null | "solved" | "hanged",
                        "started", "at"}}}
Here the website does know the rules: it works out wrong letters and solved / hanged from the
letters a Kobo sends, so the leaderboards can be trusted. Per word: fewest wrong letters wins,
hanged after every solver, ties by who finished first. Daily board (per local day the words
were set): solved = 6 - wrong points, hanged 0, +1 to a setter for each of their words that
someone finished.
"""

import datetime
import hashlib
import json
import random
import re
import threading
import time

from zoneinfo import ZoneInfo

from . import site, waits as Waits
from .config import config
from .ensemble import site_names
from .storage import NotFound

GAMES_FILE = "/Site data/Games/lobby.json"
TOPIC = "games"
CHALLENGE_IDLE = 15 * 60      # a challenge nobody takes up ends after 15 minutes
GAME_IDLE = 7 * 24 * 3600     # a game in progress ends after 7 days without a move
TYPE_RE = re.compile(r"[a-z][a-z0-9_]{1,19}")
WORD_OPEN = 24 * 3600         # a Hangman band word can be played for 24 hours
WORD_MAX_WRONG = 6
WORD_RE = re.compile(r"[A-Z][A-Z \-]*[A-Z]")
KEEP_FINISHED = 2 * 24 * 3600  # finished / ended games stay visible this long
MAX_STATE = 60000             # characters of JSON per game state (Kingdoms sends its whole world)
DAY_NAMES = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
MONTH_NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


# The band's days (band words and their leaderboards), in the band's TIME_ZONE.
def _zone():
    try:
        return ZoneInfo(config.time_zone)
    except Exception:
        return ZoneInfo("Europe/London")


def local_day(ts):
    return datetime.datetime.fromtimestamp(int(ts), _zone()).date().isoformat()


def day_label(day):
    d = datetime.date.fromisoformat(day)
    return f"{DAY_NAMES[d.weekday()]} {d.day} {MONTH_NAMES[d.month - 1]}"


def shift_day(day, n):
    return (datetime.date.fromisoformat(day) + datetime.timedelta(days=n)).isoformat()
MAX_GAMES = 300               # safety limit for the lobby file
READ_CACHE_SECONDS = 20       # saves here update the copy at once (one process); this only
                              # catches a save made elsewhere (e.g. during a deploy)
ID_RE = re.compile(r"[A-Za-z0-9_\-]{8,40}")
REASON_RE = re.compile(r"[a-z_]{1,30}")


class GamesError(Exception):
    """A problem to report to the Kobo (message is safe to show)."""
    def __init__(self, message, status=400):
        super().__init__(message)
        self.status = status


# ---------------------------------------------------------------- the lobby file

_cache = {"at": 0, "data": None}
_cache_lock = threading.Lock()


def clear_cache():
    with _cache_lock:
        _cache["at"], _cache["data"] = 0, None


def _store():
    st = site.settings_store()
    if st is None:
        raise GamesError("The band website isn't set up yet.", 503)
    return st


def read_lobby(fresh=False):
    if not fresh:
        with _cache_lock:
            if _cache["data"] is not None and time.time() - _cache["at"] < READ_CACHE_SECONDS:
                return _cache["data"]
    try:
        data = json.loads(_store().read(GAMES_FILE))
    except (NotFound, ValueError):
        data = None
    if not isinstance(data, dict) or not isinstance(data.get("games"), dict):
        data = {"v": 1, "games": {}}
    with _cache_lock:
        _cache["at"], _cache["data"] = time.time(), data
    return data


def idle_limit(g):
    """Seconds without a move (or, for a challenge, without anyone taking it up) before it ends."""
    if g.get("status") == "challenge":
        return CHALLENGE_IDLE
    return GAME_IDLE


def tidy(data, now):
    """Expire idle games, forget long-finished ones. Returns True if anything changed."""
    changed = False
    for gid in list(data["games"]):
        g = data["games"][gid]
        idle = now - (g.get("updated") or 0)
        if g.get("kind") == "word":
            if g.get("status") == "open" and now >= (g.get("closes_at") or 0):
                g["status"] = "closed"
                g["updated"] = now
                changed = True
            elif g.get("status") == "closed" and idle >= KEEP_FINISHED:
                del data["games"][gid]
                changed = True
            continue
        if g.get("status") in ("challenge", "active"):
            if idle >= idle_limit(g):
                reason = "expired" if g.get("status") == "active" else "not_taken"
                g["status"] = "expired"
                g["turn"] = None
                g["result"] = {"winner": None, "reason": reason}
                g["updated"] = now
                changed = True
        elif idle >= KEEP_FINISHED:
            del data["games"][gid]
            changed = True
    return changed


_write_lock = threading.Lock()


def change(fn, now=None):
    """Read the lobby fresh, apply fn(data, now) (which may raise GamesError), save.
    One save at a time (the website is one process). Returns fn's result."""
    with _write_lock:
        now_t = time.time() if now is None else now
        data = json.loads(json.dumps(read_lobby(fresh=True)))   # a copy: the cache stays as saved
        tidy(data, now_t)
        result = fn(data, now_t)
        if len(data["games"]) > MAX_GAMES:
            raise GamesError("Too many games at once. Please try again later.", 507)
        _store().write(GAMES_FILE, json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
        with _cache_lock:
            _cache["at"], _cache["data"] = time.time(), data
        Waits.changed(TOPIC)
        return result


# ---------------------------------------------------------------- what a Kobo sees

def visible_to(g, me):
    if g.get("kind") == "word":
        # open words: everyone; closed ones: the setter and whoever played
        return g.get("status") == "open" or g.get("from") == me or me in (g.get("entries") or {})
    if g.get("status") == "challenge":
        return g.get("from") == me or g.get("to") == me or g.get("to") is None
    if g.get("players"):
        return me in g["players"]
    # a challenge that expired before anyone took it up
    return g.get("from") == me or g.get("to") == me


# ---------------------------------------------------------------- Hangman band words

def clean_word(text):
    w = re.sub(r"\s+", " ", str(text or "").upper()).strip()
    if not WORD_RE.fullmatch(w) or len(w) > 30 or len(re.findall("[A-Z]", w)) < 3:
        raise GamesError("A word or short phrase, letters only (spaces and hyphens allowed), 3 to 30 characters.")
    return w


def score_letters(word, guessed):
    """(wrong letters, done) for the letters guessed so far; letters after the end are ignored."""
    need = set(re.findall("[A-Z]", word))
    got, wrong, used = set(), 0, ""
    for c in guessed:
        used += c
        if c in need:
            got.add(c)
        else:
            wrong += 1
        if got == need:
            return wrong, "solved", used
        if wrong >= WORD_MAX_WRONG:
            return wrong, "hanged", used
    return wrong, None, used


def word_board(g, include_playing):
    """Ranked rows [{place, name, wrong, done ("solved" / "hanged" / None = still playing), at}]."""
    rows = []
    for name, e in (g.get("entries") or {}).items():
        if e.get("done") or include_playing:
            rows.append({"name": name, "wrong": e.get("wrong", 0), "done": e.get("done"), "at": e.get("at")})
    order = {"solved": 0, "hanged": 1, None: 2}
    rows.sort(key=lambda r: (order[r["done"]], r["wrong"] if r["done"] == "solved" else 0, r["at"] or 9e12, r["name"]))
    place = 0
    for r in rows:
        if r["done"]:
            place += 1
            r["place"] = place
    return rows


def word_points(e):
    if e.get("done") == "solved":
        return WORD_MAX_WRONG - e.get("wrong", 0)
    return 0


def day_board(data, day):
    """The daily leaderboard for one local day: [{place, name, points, solved, played, wrong, set}]."""
    people = {}
    def person(n):
        return people.setdefault(n, {"name": n, "points": 0, "solved": 0, "played": 0, "wrong": 0, "set": 0})
    for g in data["games"].values():
        if g.get("kind") != "word" or g.get("day") != day:
            continue
        finished = False
        for name, e in (g.get("entries") or {}).items():
            if not e.get("done"):
                continue
            finished = True
            p = person(name)
            p["played"] += 1
            p["points"] += word_points(e)
            p["wrong"] += e.get("wrong", 0)
            if e["done"] == "solved":
                p["solved"] += 1
        if finished:
            p = person(g["from"])
            p["set"] += 1
            p["points"] += 1
    rows = sorted(people.values(), key=lambda r: (-r["points"], -r["solved"], r["wrong"], r["name"]))
    for i, r in enumerate(rows):
        r["place"] = i + 1
    return {"day": day, "label": day_label(day), "rows": rows}


def present_word(g, me, now):
    entries = g.get("entries") or {}
    mine = entries.get(me)
    out = {k: g.get(k) for k in ("id", "type", "kind", "status", "from", "word", "hint", "day")}
    out["day_label"] = day_label(g["day"]) if g.get("day") else ""
    out["closes_in"] = max(0, int((g.get("closes_at") or now) - now)) if g.get("status") == "open" else 0
    out["played"] = len(entries)
    out["finished"] = sum(1 for e in entries.values() if e.get("done"))
    out["mine"] = mine
    out["setter"] = g.get("from") == me
    out["age"] = max(0, int(now - (g.get("updated") or now)))
    if g.get("from") == me:
        out["board"] = word_board(g, True)
    elif (mine and mine.get("done")) or g.get("status") == "closed":
        out["board"] = word_board(g, False)
    if mine and mine.get("done"):
        out["points"] = word_points(mine)
    return out


def present(g, me, now):
    if g.get("kind") == "word":
        return present_word(g, me, now)
    out = {k: g.get(k) for k in ("id", "type", "status", "from", "to", "first", "players", "turn",
                                 "state", "version", "moves", "result", "draw_offer")}
    if g.get("status") in ("challenge", "active"):
        out["expires_in"] = max(0, int(idle_limit(g) - (now - (g.get("updated") or 0))))
    out["age"] = max(0, int(now - (g.get("updated") or now)))
    out["mine"] = g.get("from") == me
    return out


def lobby_for(data, me, now):
    games = [present(g, me, now) for g in data["games"].values() if visible_to(g, me)]
    games.sort(key=lambda g: (g["age"], g["id"]))
    return games


# ---------------------------------------------------------------- actions

def _game(data, gid):
    g = data["games"].get(gid) if isinstance(gid, str) else None
    if not g:
        raise GamesError("That game has gone (nobody played for a while, or it was withdrawn).", 404)
    return g


def _state(value):
    if value is None:
        return None
    text = json.dumps(value)
    if len(text) > MAX_STATE:
        raise GamesError("That game is too big to save.")
    return value


def act(me, action, names, now=None):
    """Apply one action for player `me`. Returns the game (as `me` sees it) or None."""
    if not isinstance(action, dict):
        raise GamesError("Not understood.")
    kind = action.get("do")
    gid = action.get("id")

    def apply(data, now_t):
        if kind == "set_word":
            if not isinstance(gid, str) or not ID_RE.fullmatch(gid):
                raise GamesError("Not understood.")
            if gid in data["games"]:
                return data["games"][gid]          # sent twice (lost reply)
            word = clean_word(action.get("word"))
            hint = re.sub(r"\s+", " ", str(action.get("hint") or "")).strip()[:60]
            g = {"id": gid, "type": "hangman", "kind": "word", "status": "open", "from": me,
                 "word": word, "hint": hint or f"a word from {me}", "day": local_day(now_t),
                 "created": now_t, "closes_at": now_t + WORD_OPEN, "updated": now_t, "entries": {}}
            data["games"][gid] = g
            return g

        if kind in ("progress", "close_word"):
            g = _game(data, gid)
            if g.get("kind") != "word":
                raise GamesError("Not understood.")
            if kind == "close_word":
                if g["from"] != me:
                    raise GamesError("Only the player who set a word can close it.", 403)
                if g["status"] == "open":
                    g["status"] = "closed"
                    g["updated"] = now_t
                return g
            if g["from"] == me:
                raise GamesError("You can't play your own word.", 403)
            entries = g.setdefault("entries", {})
            e = entries.get(me)
            guessed = action.get("guessed")
            if not isinstance(guessed, str) or not re.fullmatch("[A-Z]{0,26}", guessed) or len(set(guessed)) != len(guessed):
                raise GamesError("Not understood.")
            if e and e.get("done"):
                return g                           # finished already (a repeat): nothing to change
            if g["status"] != "open":
                raise GamesError("That word has closed: nobody can play it any more.", 409)
            if e is None:
                e = {"guessed": "", "wrong": 0, "done": None, "started": now_t, "at": None}
                entries[me] = e
            old = e["guessed"]
            if not guessed.startswith(old):
                if old.startswith(guessed):
                    return g                       # an older copy of your letters (a repeat)
                raise GamesError("Those letters don't follow on from your earlier ones.", 409)
            wrong, done, used = score_letters(g["word"], guessed)
            e.update(guessed=used, wrong=wrong, done=done)
            if done:
                e["at"] = now_t
            g["updated"] = now_t
            return g

        if kind == "challenge":
            gtype = action.get("type")
            if not isinstance(gtype, str) or not TYPE_RE.fullmatch(gtype) or gtype == "hangman":
                raise GamesError("This game can't be played online.")
            if not isinstance(gid, str) or not ID_RE.fullmatch(gid):
                raise GamesError("Not understood.")
            if gid in data["games"]:
                return data["games"][gid]          # sent twice (lost reply): already there
            to = action.get("to")
            if to is not None:
                to = names.get(str(to).strip().lower())
                if not to:
                    raise GamesError(f'"{action.get("to")}" isn\'t on the band\'s names list.')
                if to == me:
                    raise GamesError("You can't challenge yourself.")
            first = action.get("first")
            if first not in ("me", "them", "random"):
                first = "random"
            g = {"id": gid, "type": gtype, "status": "challenge", "from": me, "to": to, "first": first,
                 "players": None, "turn": None, "state": _state(action.get("state")),
                 "version": 0, "moves": 0, "result": None, "created": now_t, "updated": now_t}
            data["games"][gid] = g
            return g

        g = _game(data, gid)
        status = g.get("status")

        if kind == "accept":
            if status == "active" and me in (g.get("players") or []):
                return g                           # accepted twice (lost reply)
            if status != "challenge":
                raise GamesError("That challenge has already been taken up or has ended.", 409)
            if g["from"] == me:
                raise GamesError("You can't accept your own challenge.")
            if g.get("to") not in (None, me):
                raise GamesError("That challenge is for someone else.", 403)
            first = g.get("first") or "random"
            if first == "me":
                players = [g["from"], me]          # the challenger chose to go first (chess: White)
            elif first == "them":
                players = [me, g["from"]]
            else:
                players = [g["from"], me]
                random.shuffle(players)            # luck of the draw
            g.update(status="active", to=me, players=players, turn=players[0], updated=now_t)
            return g

        if kind in ("decline", "withdraw"):
            if status != "challenge":
                raise GamesError("That challenge has already been taken up or has ended.", 409)
            if kind == "withdraw" and g["from"] != me:
                raise GamesError("Only the player who made a challenge can withdraw it.", 403)
            if kind == "decline" and g.get("to") != me:
                raise GamesError("Only the player challenged can say no.", 403)
            del data["games"][gid]
            return None

        if kind in ("move", "resign", "offer_draw", "answer_draw"):
            if me not in (g.get("players") or []):
                raise GamesError("You're not playing in that game.", 403)
            if status != "active":
                raise GamesError("That game has finished.", 409)
            other = g["players"][1] if g["players"][0] == me else g["players"][0]
            if kind == "resign":
                g.pop("draw_offer", None)
                g.update(status="over", turn=None, updated=now_t,
                         result={"winner": other, "reason": "resigned"})
                return g
            if kind == "offer_draw":
                if g.get("draw_offer") == other:   # both want a draw: that's agreement
                    g.pop("draw_offer", None)
                    g.update(status="over", turn=None, updated=now_t, result={"winner": None, "reason": "agreed"})
                else:
                    g["draw_offer"] = me
                    g["updated"] = now_t
                return g
            if kind == "answer_draw":
                if g.get("draw_offer") != other:
                    raise GamesError("There's no draw offer to answer (it may have been taken back by a move).", 409)
                g.pop("draw_offer", None)
                g["updated"] = now_t
                if action.get("accept") is True:
                    g.update(status="over", turn=None, result={"winner": None, "reason": "agreed"})
                return g
            if g.get("turn") != me:
                raise GamesError("It's not your turn.", 409)
            if action.get("version") != g.get("version"):
                raise GamesError("The board changed. Here it is as it is now.", 409)
            g["state"] = _state(action.get("state"))
            if g.get("draw_offer") == other:
                g.pop("draw_offer", None)          # moving instead of answering = no thanks
            g["version"] = (g.get("version") or 0) + 1
            g["moves"] = (g.get("moves") or 0) + 1
            g["updated"] = now_t
            result = action.get("result")
            if isinstance(result, dict):
                winner = result.get("winner")
                if winner not in (None, me, other):
                    raise GamesError("Not understood.")
                reason = result.get("reason") if isinstance(result.get("reason"), str) else "won"
                if not REASON_RE.fullmatch(reason):
                    reason = "won"
                g.pop("draw_offer", None)
                g.update(status="over", turn=None, result={"winner": winner, "reason": reason})
            elif action.get("keep_turn") is True:
                g["turn"] = me                     # hangman: the guesser keeps guessing
            else:
                g["turn"] = other
            return g

        raise GamesError("Not understood.")

    g = change(apply, now)
    return present(g, me, time.time() if now is None else now) if g else None


def exchange(body, now=None, can_wait=False):
    """One Kobo request: {me, action (optional), since, wait} -> {games (what `me` can see),
    players, result: {ok, game} or {ok: false, error, code}, tag, unchanged, hold}.
    A refused action still returns the lobby, so the Kobo can show how things really are.
    With no action and nothing different from `since` (the tag of the last reply), the
    request is held up to `wait` s until something changes (waits.py)."""
    if not isinstance(body, dict):
        raise GamesError("Not understood.")
    names = {n.lower(): n for n in site_names()}
    me = names.get(str(body.get("me") or "").strip().lower())
    if not me:
        raise GamesError(f'"{body.get("me")}" isn\'t on the band\'s names list.', 403)
    fixed_now = now
    now = time.time() if now is None else now
    result = None
    if body.get("action") is not None:
        try:
            result = {"ok": True, "game": act(me, body["action"], names, now)}
        except GamesError as e:
            if e.status >= 500:
                raise
            result = {"ok": False, "error": str(e), "code": e.status}
    since = body.get("since") if isinstance(body.get("since"), str) else None
    wait = Waits.wanted_wait(body) if can_wait else 0
    counter = Waits.seq(TOPIC)
    reply = _reply(me, list(names.values()), result, now)
    if result is None and since and wait and reply["tag"] == since:
        with Waits.slot() as ok:
            if ok:
                Waits.wait(TOPIC, counter, wait)
                now = time.time() if fixed_now is None else fixed_now
                reply = _reply(me, list(names.values()), None, now)
    reply["unchanged"] = bool(since) and reply["tag"] == since
    reply["hold"] = Waits.MAX_WAIT if can_wait else 0
    return reply


def tag_for(shown, me, names, days):
    """A short fingerprint of what `me` sees, leaving out the times that tick by
    (expires_in, closes_in, age), so it only changes when something really changes."""
    visible = sorted((g for g in shown["games"].values() if visible_to(g, me)), key=lambda g: str(g.get("id")))
    text = json.dumps({"g": visible, "p": names, "d": days}, sort_keys=True, default=str)
    return hashlib.sha1(text.encode("utf-8")).hexdigest()[:16]


def _reply(me, names, result, now):
    data = read_lobby()
    if result is None or not result.get("ok"):
        # Even just looking, expire what's due (and save it, so it's the same for everyone).
        snapshot = json.loads(json.dumps(data))
        if tidy(snapshot, now):
            try:
                change(lambda d, t: None, now)
            except GamesError:
                pass
            data = read_lobby()
    shown = json.loads(json.dumps(data))
    tidy(shown, now)
    today = local_day(now)
    players = [n for n in names if n != me]
    days = {"today": day_board(shown, today), "yesterday": day_board(shown, shift_day(today, -1))}
    return {"games": lobby_for(shown, me, now), "players": players,
            "result": result, "now": int(now), "days": days, "tag": tag_for(shown, me, players, days)}
