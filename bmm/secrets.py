"""Encrypting the ensembles' Dropbox keys and tokens before they're stored.

TOKEN_KEY can be any text: it's turned into a proper key with SHA-256. Changing TOKEN_KEY
makes stored tokens unreadable, so every ensemble would need connecting again.
"""

import base64
import hashlib

from cryptography.fernet import Fernet, InvalidToken

from .config import config


def _fernet():
    if not config.token_key:
        raise RuntimeError("TOKEN_KEY isn't set")
    key = base64.urlsafe_b64encode(hashlib.sha256(config.token_key.encode("utf-8")).digest())
    return Fernet(key)


def seal(text):
    return _fernet().encrypt(text.encode("utf-8")).decode("ascii")


def unseal(token):
    try:
        return _fernet().decrypt(token.encode("ascii")).decode("utf-8")
    except (InvalidToken, ValueError):
        raise RuntimeError("A stored Dropbox token can't be read (was TOKEN_KEY changed?)")
