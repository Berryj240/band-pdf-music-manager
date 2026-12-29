"""Slowing down password guessing (login page now; the Kobo password check later).

Per address: after MAX_TRIES wrong passwords within WINDOW seconds, that address is
refused for LOCK seconds. A right password starts that count again, so (29 Dec) there's a second one it doesn't
touch: LONG_TRIES wrong within LONG_WINDOW also locks the address, or someone who knows the band password could
type it after every few guesses at the admin's and never be stopped. Only the admin's own login clears it. Across all addresses: after SITE_MAX wrong passwords within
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
LONG_TRIES = 20      # a whole band signing devices in on one Wi-Fi mistypes less than this in an hour
LONG_WINDOW = 60 * 60
SITE_MAX = 100       # a band's own members don't get near this; someone guessing from many addresses does
SITE_LOCK = 10 * 60

_lock = threading.Lock()
_fails = {}            # address -> [times of wrong passwords]
_long = {}             # address -> [times of wrong passwords], not forgotten after a right one
_locked = {}           # address -> locked until
_site_fails = []
_site_locked = [0.0]


def _trim(times, now, window=WINDOW):
    return [t for t in times if now - t < window]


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
        _long[address] = _trim(_long.get(address, []), now, LONG_WINDOW) + [now]
        if len(times) >= MAX_TRIES or len(_long[address]) >= LONG_TRIES:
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
        if len(_long) > 5000:
            for a in [a for a, ts in _long.items() if not _trim(ts, now, LONG_WINDOW)]:
                _long.pop(a, None)


def succeeded(address, admin=False):
    with _lock:
        _fails.pop(address, None)
        if admin:
            _long.pop(address, None)


def message(seconds):
    minutes = max(1, (seconds + 59) // 60)
    return (f"Too many wrong passwords. Please wait {minutes} minute{'s' if minutes != 1 else ''} "
            "and try again.")
