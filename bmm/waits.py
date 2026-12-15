"""Holding a Kobo's request until something changes (from JBsKoboLibrary's waits.py).

Band Chat & Games could ask "anything new?" every few seconds. Now a Kobo can say
"this is what I last saw (since), and I'll wait up to N seconds (wait)"; the website keeps
the request open until a game or the chat changes, or the time is up, then answers.
So a move or message reaches the other Kobo at once, and a Kobo waiting makes 2-3
requests a minute instead of 12-20.

Only works because the website is ONE process (gunicorn --workers 1) with several
threads (--worker-class gthread): a held request uses a thread, so holding is only done
when the request says it runs threaded (wsgi.multithread), and at most MAX_HELD at once,
leaving threads free for everyone else (the README's Start Command runs 16).
"""
import threading
import time
from contextlib import contextmanager

MAX_WAIT = 25          # seconds a request may be held (the Kobo allows longer)
MAX_HELD = 10          # held requests at once, games and chat together

_cond = threading.Condition()
_seq = {}              # topic ("games", "chat:<room>") -> change counter
_held = [0]


def seq(topic):
    """The change counter for a topic. Read it BEFORE looking at the data, then wait on it."""
    with _cond:
        return _seq.get(topic, 0)


def changed(topic):
    """Something in `topic` was saved: wake everyone waiting on it."""
    with _cond:
        _seq[topic] = _seq.get(topic, 0) + 1
        _cond.notify_all()


def wait(topic, since, seconds):
    """Wait until `topic` changes from counter `since`, at most `seconds`. True if it changed."""
    end = time.monotonic() + max(0.0, min(float(seconds), MAX_WAIT))
    with _cond:
        while _seq.get(topic, 0) == since:
            left = end - time.monotonic()
            if left <= 0:
                return False
            _cond.wait(left)
        return True


@contextmanager
def slot():
    """A place to hold a request: yields True, or False when MAX_HELD are already held."""
    with _cond:
        ok = _held[0] < MAX_HELD
        if ok:
            _held[0] += 1
    try:
        yield ok
    finally:
        if ok:
            with _cond:
                _held[0] -= 1


def held():
    with _cond:
        return _held[0]


def wanted_wait(body):
    """Seconds the Kobo will wait (0 if it didn't ask)."""
    w = body.get("wait") if isinstance(body, dict) else None
    if isinstance(w, bool) or not isinstance(w, (int, float)) or w <= 0:
        return 0
    return min(float(w), MAX_WAIT)
