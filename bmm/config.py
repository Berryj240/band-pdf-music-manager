"""Settings, all from environment variables (the host's settings page).

Required:
  ADMIN_PASSWORD, USER_PASSWORD   the two logins (the user password is also the Kobos'): the password
                                  itself, or better its hash (Setup → Passwords, or
                                  `python -m bmm.hashpw`), which starts "scrypt:"
  FLASK_SECRET_KEY                signs login cookies (any long random text)
  TOKEN_KEY                       encrypts the ensembles' Dropbox tokens (any long random text)
  DBX_APP_KEY, DBX_APP_SECRET     the main site's settings Dropbox app
Set after the first visit to /setup:
  DBX_REFRESH_TOKEN               the settings app's long-lived token
Optional:
  BAND_NAME                       shown at the top of every page (default "Band Music Manager")
  TIME_ZONE                       the band's time zone, e.g. Europe/London (the default): when a
                                  chat day starts, and the time Kobo clocks are set to
  PUBLIC_URL                      this site's address, e.g. https://my-band.onrender.com (worked out
                                  from each request when not set; set it if Dropbox says the return
                                  address doesn't match)
  DEPLOY_HOOK_URL                 this site's Render deploy hook (secret): the site checks for a newer
                                  version of its branch each night (02:00-05:00) and redeploys itself
                                  (bmm/selfupdate.py). Not set on John's own site, which Render deploys.
  BETA_PLUGINS                    on / off: offer test versions of the Kobo plugins. Default: on Render, only
                                  a site running `main` (John's band); off the internet (tests), on.
  UPDATE_BRANCH, UPDATE_REPO      the branch / repo the site updates from, if Render doesn't say (it
                                  normally does). Unknown branch = `stable`.
For testing only:
  BMM_LOCAL_DROPBOX               a folder on this computer used instead of Dropbox: each "app" is a
                                  subfolder. Never set it on the real site.
"""

import hmac
import os

from werkzeug.security import check_password_hash, generate_password_hash

# (15 Dec) ADMIN_PASSWORD / USER_PASSWORD may hold werkzeug hashes instead of the passwords, so a
# leaked value (a screenshot of Render's Environment page, a handover email) can't be used to log in.
# Plain text still works: a new site has to log in once before Setup can make the hashes.
HASHED = ("scrypt:", "pbkdf2:")
PASSWORD_SETTINGS = ("ADMIN_PASSWORD", "USER_PASSWORD")


def env(name, default=""):
    return (os.environ.get(name) or default).strip()


def is_hashed(value):
    return value.startswith(HASHED)


def hash_password(password):
    """The hash to paste into Render in place of a password (werkzeug's scrypt, as leads' passwords)."""
    return generate_password_hash(password)


def password_matches(stored, typed):
    """typed against a setting holding the password or its hash. Never true for an empty one."""
    if not stored or not typed:
        return False
    if is_hashed(stored):
        try:
            return check_password_hash(stored, typed)
        except (ValueError, TypeError):      # a hash that was cut short when pasted
            return False
    return hmac.compare_digest(stored.encode("utf-8"), typed.encode("utf-8"))


def hash_looks_broken(value):
    """A value that starts like a hash but isn't one werkzeug can read (pasted only in part)."""
    if not is_hashed(value):
        return False
    method, _, rest = value.partition("$")
    salt, _, digest = rest.partition("$")
    if not (method and salt and digest) or "$" in digest:
        return True
    # werkzeug writes the digest in hex: 128 characters for scrypt, 64 for pbkdf2:sha256
    return len(digest) not in (64, 128) or any(c not in "0123456789abcdef" for c in digest)


class Config:
    @property
    def admin_password(self):
        return env("ADMIN_PASSWORD")

    @property
    def user_password(self):
        return env("USER_PASSWORD")

    def admin_matches(self, typed):
        return password_matches(self.admin_password, typed)

    def user_matches(self, typed):
        return password_matches(self.user_password, typed)

    def password_states(self):
        """For Setup and Home: [{name, state "hashed" | "plain" | "broken" | "missing"}]."""
        out = []
        for name in PASSWORD_SETTINGS:
            v = env(name)
            state = ("missing" if not v else "broken" if hash_looks_broken(v)
                     else "hashed" if is_hashed(v) else "plain")
            out.append({"name": name, "state": state})
        return out

    @property
    def secret_key(self):
        return env("FLASK_SECRET_KEY")

    @property
    def token_key(self):
        return env("TOKEN_KEY")

    @property
    def app_key(self):
        return env("DBX_APP_KEY")

    @property
    def app_secret(self):
        return env("DBX_APP_SECRET")

    @property
    def refresh_token(self):
        return env("DBX_REFRESH_TOKEN")

    @property
    def band_name(self):
        return env("BAND_NAME", "Band Music Manager")

    @property
    def time_zone(self):
        return env("TIME_ZONE", "Europe/London")

    @property
    def public_url(self):
        return env("PUBLIC_URL").rstrip("/")

    @property
    def local_dropbox(self):
        return env("BMM_LOCAL_DROPBOX")

    def missing(self):
        """Required settings that aren't set (names only), for the setup page."""
        out = []
        for name in ("ADMIN_PASSWORD", "USER_PASSWORD", "FLASK_SECRET_KEY", "TOKEN_KEY"):
            if not env(name):
                out.append(name)
        if not self.local_dropbox:
            for name in ("DBX_APP_KEY", "DBX_APP_SECRET"):
                if not env(name):
                    out.append(name)
        return out


config = Config()
