"""Slowing down password guessing (login page now; the Kobo password check later).

Per address: after MAX_TRIES wrong passwords within WINDOW seconds, that address is
refused for LOCK seconds. Across all addresses: after SITE_MAX wrong passwords within
WINDOW, every password check is refused for SITE_LOCK seconds (someone guessing from
many addresses at once). While that lasts only new logins and device sign-ins wait: anyone
already logged in, and every device already signed in, carries on. Memory only: a restart
forgets it, which is fine.
"""

import threading
import time

MAX_TRIES = 5
WINDOW = 15 * 60
LOCK = 15 * 60
SITE_MAX = 100       # a band's own members don't get near this; someone guessing from many addresses does
SITE_LOCK = 10 * 60

_lock = threading.Lock()
_fails = {}            # address -> [times of wrong passwords]
_locked = {}           # address -> locked until
_site_fails = []
_site_locked = [0.0]


def _trim(times, now):
    return [t for t in times if now - t < WINDOW]


def wait_left(address):
    """Seconds until this address may try again (0 = may try now)."""
    now = time.time()
    with _lock:
        left = max(_locked.get(address, 0) - now, _site_locked[0] - now, 0)
    return int(left + 0.999)


def failed(address):
    now = time.time()
    with _lock:
        times = _trim(_fails.get(address, []), now) + [now]
        _fails[address] = times
        if len(times) >= MAX_TRIES:
            _locked[address] = now + LOCK
            _fails[address] = []
        _site_fails[:] = _trim(_site_fails, now) + [now]
        if len(_site_fails) >= SITE_MAX:
            _site_locked[0] = now + SITE_LOCK
            _site_fails.clear()
        # Keep memory small
        for a in [a for a, t in _locked.items() if t < now]:
            _locked.pop(a, None)
        if len(_fails) > 5000:
            for a in [a for a, ts in _fails.items() if not _trim(ts, now)]:
                _fails.pop(a, None)


def succeeded(address):
    with _lock:
        _fails.pop(address, None)


def message(seconds):
    minutes = max(1, (seconds + 59) // 60)
    return (f"Too many wrong passwords. Please wait {minutes} minute{'s' if minutes != 1 else ''} "
            "and try again.")
