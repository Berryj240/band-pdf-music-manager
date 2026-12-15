"""Band chat for Band Chat & Games on the Kobos (ported from JBsKoboLibrary's chat.py).

Whole band only (everyone on the site names list). Kept in the site's settings folder:

    /Site data/Chat/<YYYY-MM-DD>.json      one file per day in the band's time zone (TIME_ZONE)

A day file:
    {"v": 1, "day": "2026-11-10",
     "messages": [{"id", "from", "to": "band", "text", "t": sent, "w": written}, ...]}
    t = when the website got it, w = when it was written on the Kobo (seconds since 1970, UTC).
    The Kobo sends how long ago it was written ("age"), never its own clock time, so a Kobo
    with a wrong clock still gets the right "written" time. Every message says who it's to
    ("band"), so other rooms could be added later without a new format.

Messages are only ever appended, so a Kobo keeps a cursor "<day>/<count>". Each message has
an id made on the Kobo; sending the same id again (a lost reply on bad Wi-Fi) is ignored.
One save at a time per day file (the website is one process). Tidying: delete a day's file.
"""

import datetime
import json
import re
import threading
import time
from zoneinfo import ZoneInfo

from . import site, waits as Waits
from .config import config
from .ensemble import site_names
from .storage import NotFound

CHAT_ROOT = "/Site data/Chat"
MAX_TEXT = 500           # characters per message
MAX_SEND = 20            # messages per request
MAX_DAY = 3000           # messages per day file (a safety limit)
RECENT_DAYS = 14         # how far back a Kobo starting afresh looks
RECENT_COUNT = 60        # how many messages it gets then
MAX_RETURN = 100         # most messages in one reply (more = start afresh with the latest)
READ_CACHE_SECONDS = 10
ID_RE = re.compile(r"[A-Za-z0-9_\-]{8,40}")
TOPIC = "chat"

DAY_NAMES = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
MONTH_NAMES = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


class ChatError(Exception):
    """A problem to report to the Kobo (message is safe to show)."""
    def __init__(self, message, status=400):
        super().__init__(message)
        self.status = status


# ---------------------------------------------------------------- the band's local time

def _zone():
    try:
        return ZoneInfo(config.time_zone)
    except Exception:
        return ZoneInfo("Europe/London")


def local(ts):
    return datetime.datetime.fromtimestamp(int(ts), _zone())


def local_day(ts):
    return local(ts).date().isoformat()


def day_label(day):
    d = datetime.date.fromisoformat(day)
    return f"{DAY_NAMES[d.weekday()]} {d.day} {MONTH_NAMES[d.month - 1]}"


def hhmm(ts):
    return local(ts).strftime("%H:%M")


def now_fields(ts):
    """The band's wall-clock time as separate numbers, for the Kobo's clock check."""
    t = local(ts)
    return {"y": t.year, "m": t.month, "d": t.day, "H": t.hour, "M": t.minute, "S": t.second}


def shift_day(day, n):
    return (datetime.date.fromisoformat(day) + datetime.timedelta(days=n)).isoformat()


# ---------------------------------------------------------------- checks

def clean_text(text):
    """Plain text, no control characters, at most MAX_TEXT characters."""
    if not isinstance(text, str):
        return ""
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = "".join(c for c in text if c == "\n" or (ord(c) >= 32 and ord(c) != 127))
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    return text[:MAX_TEXT].rstrip()


def valid_day(day):
    try:
        return isinstance(day, str) and len(day) == 10 and datetime.date.fromisoformat(day).isoformat() == day
    except ValueError:
        return False


def parse_cursor(cursor):
    if not isinstance(cursor, str) or "/" not in cursor:
        return None
    day, _sep, n = cursor.partition("/")
    if not valid_day(day) or not n.isdigit():
        return None
    return day, int(n)


# ---------------------------------------------------------------- storage

def _store():
    s = site.settings_store()
    if s is None:
        raise ChatError("The band website isn't set up yet.", 503)
    return s


def day_path(day):
    return f"{CHAT_ROOT}/{day}.json"


_cache = {}
_cache_lock = threading.Lock()
_write_lock = threading.Lock()


def clear_cache():
    with _cache_lock:
        _cache.clear()


def read_day(day, fresh=False):
    """The day's data, or None if there's no file for that day."""
    path = day_path(day)
    if not fresh:
        with _cache_lock:
            hit = _cache.get(path)
            if hit and time.time() - hit[0] < READ_CACHE_SECONDS:
                return hit[1]
    try:
        data = json.loads(_store().read(path))
    except NotFound:
        data = None
    except ValueError:
        data = None
    if data is not None and not isinstance(data.get("messages"), list):
        data["messages"] = []
    with _cache_lock:
        _cache[path] = (time.time(), data)
    return data


def _remember(day, data):
    with _cache_lock:
        _cache[day_path(day)] = (time.time(), data)


# ---------------------------------------------------------------- reading

def present(msg):
    t = int(msg.get("t") or 0)
    out = {"id": msg.get("id"), "from": msg.get("from"), "to": msg.get("to", "band"),
           "text": msg.get("text", ""), "t": t, "at": hhmm(t), "day": local_day(t),
           "day_label": day_label(local_day(t))}
    w = msg.get("w")
    if isinstance(w, (int, float)) and t - w >= 120:
        out["wrote"] = hhmm(w) if local_day(w) == local_day(t) else f"{day_label(local_day(w))} {hhmm(w)}"
    return out


def recent(today):
    found = []
    for back in range(RECENT_DAYS):
        data = read_day(shift_day(today, -back))
        if data:
            found = data["messages"] + found
            if len(found) >= RECENT_COUNT:
                break
    return found[-RECENT_COUNT:]


def fetch(cursor, now=None):
    """Messages after the cursor -> (messages, new cursor, reset)."""
    now = time.time() if now is None else now
    today = local_day(now)
    parsed = parse_cursor(cursor)
    if parsed and today >= parsed[0] >= shift_day(today, -RECENT_DAYS):
        day, n = parsed
        data = read_day(day)
        have = len(data["messages"]) if data else 0
        if n <= have:
            new = data["messages"][n:] if data else []
            last_count = have
            while day < today:
                day = shift_day(day, 1)
                data = read_day(day)
                msgs = data["messages"] if data else []
                new += msgs
                last_count = len(msgs)
            if len(new) <= MAX_RETURN:
                return [present(m) for m in new], f"{today}/{last_count}", False
    msgs = recent(today)
    data = read_day(today)
    return [present(m) for m in msgs], f"{today}/{len(data['messages']) if data else 0}", True


# ---------------------------------------------------------------- sending

def check_item(item, names):
    if not isinstance(item, dict):
        return None, "Not a message."
    mid = item.get("id")
    if not isinstance(mid, str) or not ID_RE.fullmatch(mid):
        return None, "Not a message."
    sender = names.get(str(item.get("from") or "").strip().lower())
    if not sender:
        return None, f'"{item.get("from")}" isn\'t on the band\'s names list.'
    text = clean_text(item.get("text"))
    if not text:
        return None, "Empty message."
    try:
        age = max(0, min(int(item.get("age") or 0), 7 * 86400))
    except (TypeError, ValueError):
        age = 0
    return {"id": mid, "from": sender, "to": "band", "text": text, "age": age}, None


def send(items, now=None):
    """Add a Kobo's waiting messages -> one result per item {id, ok, (message | error)}."""
    if not isinstance(items, list) or not items:
        return []
    if len(items) > MAX_SEND:
        raise ChatError(f"At most {MAX_SEND} messages at a time.")
    names = {n.lower(): n for n in site_names()}
    results, todo = [], []
    for item in items:
        clean, problem = check_item(item, names)
        if problem:
            results.append({"id": item.get("id") if isinstance(item, dict) else None, "ok": False, "error": problem})
        else:
            todo.append(clean)
            results.append({"id": clean["id"], "ok": True})
    if not todo:
        return results
    with _write_lock:
        now_t = time.time() if now is None else now
        today = local_day(now_t)
        data = read_day(today, fresh=True) or {"v": 1, "day": today, "messages": []}
        yesterday = read_day(shift_day(today, -1)) or {}
        stored = {m.get("id"): m for m in data["messages"]}
        for m in yesterday.get("messages", []):
            stored.setdefault(m.get("id"), m)
        added = []
        for item in todo:
            if item["id"] in stored:
                continue
            msg = {"id": item["id"], "from": item["from"], "to": item["to"], "text": item["text"],
                   "t": int(now_t), "w": int(now_t) - item["age"]}
            stored[msg["id"]] = msg
            added.append(msg)
        if added:
            if len(data["messages"]) + len(added) > MAX_DAY:
                raise ChatError("Band chat is full for today.", 507)
            data["messages"] = data["messages"] + added
            _store().write(day_path(today), json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
            _remember(today, data)
            Waits.changed(TOPIC)
    for r in results:
        if r["ok"] and r["id"] in stored:
            r["message"] = present(stored[r["id"]])
    return results


def exchange(body, now=None, can_wait=False):
    """One Kobo request: send what's waiting, then return what's new.
    body: {cursor, send: [{id, from, text, age}], wait}. With nothing to send and nothing new,
    the request is held up to `wait` s until someone sends a message (waits.py)."""
    fixed_now = now
    now = time.time() if now is None else now
    counter = Waits.seq(TOPIC)
    results = send(body.get("send") or [], now)
    cursor_in = body.get("cursor") or ""
    messages, cursor, reset = fetch(cursor_in, now)
    wait = Waits.wanted_wait(body) if can_wait else 0
    if wait and cursor_in and not results and not messages and not reset:
        with Waits.slot() as ok:
            if ok and Waits.wait(TOPIC, counter, wait):
                now = time.time() if fixed_now is None else fixed_now
                messages, cursor, reset = fetch(cursor_in, now)
    return {"results": results, "messages": messages, "cursor": cursor, "reset": reset,
            "now": now_fields(now), "today": local_day(now), "hold": Waits.MAX_WAIT if can_wait else 0}
