"""Make the hash of a password, to put in the host's ADMIN_PASSWORD or USER_PASSWORD in place of it.

    python -m bmm.hashpw

Asks for the password twice (nothing is shown as you type) and prints its hash. Nothing is saved or
sent anywhere. The website's Setup page → Passwords does the same for anyone without Python.
"""

import getpass
import sys

from .config import hash_password


def main():
    first = getpass.getpass("Password: ")
    if not first:
        sys.exit("No password typed.")
    if getpass.getpass("Type it again: ") != first:
        sys.exit("They don't match: nothing made.")
    print(hash_password(first))


if __name__ == "__main__":
    main()
