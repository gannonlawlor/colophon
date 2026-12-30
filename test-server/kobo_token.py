"""Prints the editor's Kobo sync token (read from CWA's "Create/View" page; never regenerated).

    mise exec -- python test-server/kobo_token.py

Used by scripts/test-ui.sh so ReaderTests can play the part of a Kobo (GET/PUT the reading
state). Uses the stored editor session (.cache/cookies-editor.txt); talks only to the local
test server.
"""
from __future__ import annotations

import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
import api5  # noqa: E402
from cwa import CWA  # noqa: E402


def main() -> None:
    editor = CWA.from_env("editor")
    editor.ensure_login()
    if editor.api5:
        print(api5.kobo_token(editor))
        return
    me = editor.get("/me", csrf=None).text
    link = re.search(r"/kobo_auth/generate_auth_token/\d+", me)
    if not link:
        raise SystemExit("Kobo sync is off on the test server")
    page = editor.get(link.group(0), csrf=None).text
    token = re.search(r"(?:/kobo/|Kobo Token:\s*)([0-9A-Za-z]{16,64})", page)
    if not token:
        raise SystemExit("no Kobo token on the token page")
    editor.save_jar()
    print(token.group(1))


if __name__ == "__main__":
    main()
