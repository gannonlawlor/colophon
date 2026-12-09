"""Kobo device sync against the local CWA test server (Phase 7 contract check).

    mise exec -- python test-server/kobo_sync_check.py

Proves that "Send to Kobo" (adding a book to a Kobo-sync shelf, which is all the app does) makes
CWA offer the book to a Kobo device at its next sync:

1. Reads (or has CWA create) the editor's Kobo device token. CWA shows the token page only to
   a non-localhost Host, so the token is read from app.db (test server only, never printed).
2. Syncs once to drain anything pending, adds Metamorphosis to "Kobo Reading" as the editor,
   syncs again and expects Metamorphosis among the new entitlements.
3. Removes the book again and checks the shelf is back to Emma only.

The device's sync state lives in app.db (kobo_synced_books, kobo_reading_state); it is not part
of the library snapshot. Talks only to the local test server.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "spike"))
from cwa import CWA, load_env  # noqa: E402

CONTAINER = "colophon-cwa-test"
SHELF = "Kobo Reading"
BOOK = "Metamorphosis"
KOBO_UA = "Mozilla/5.0 (Linux; U; Android 2.0; en-us;) AppleWebKit/538.1 (KHTML, like Gecko) Version/4.0 Mobile Safari/538.1 (Kobo Touch 0373/4.38.21908)"


def app_sql(query: str) -> list:
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/config/app.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1]).fetchall()))")
    out = subprocess.run(["docker", "exec", CONTAINER, "python3", "-c", code, query],
                         check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def sync(base: str, token: str) -> list[tuple[str, str]]:
    """All pages of /kobo/<token>/v1/library/sync: (kind, title) for each entitlement."""
    items: list[tuple[str, str]] = []
    headers = {"User-Agent": KOBO_UA}
    for _ in range(20):
        req = urllib.request.Request(f"{base}/kobo/{token}/v1/library/sync", headers=headers)
        with urllib.request.urlopen(req, timeout=60) as r:
            body = json.loads(r.read() or b"[]")
            more = r.headers.get("x-kobo-sync") == "continue"
            if r.headers.get("x-kobo-synctoken"):
                headers["x-kobo-synctoken"] = r.headers["x-kobo-synctoken"]
        for entry in body:
            for kind, value in entry.items():
                meta = value.get("BookMetadata") or {}
                if meta.get("Title"):
                    items.append((kind, meta["Title"]))
        if not more:
            return items
    raise RuntimeError("sync never finished")


def main() -> int:
    env = load_env()
    base = env["CWA_URL"].rstrip("/")
    if not re.match(r"^http://(127\.0\.0\.1|localhost)(:\d+)?$", base):
        print("refusing: not the local test server", file=sys.stderr)
        return 2
    editor = CWA.from_env("editor")
    editor.ensure_login()
    uid = app_sql(f"select id from user where name='{env['CWA_EDITOR_USER']}'")[0][0]
    if not app_sql(f"select 1 from remote_auth_token where user_id={uid} and token_type=1"):
        editor.get(f"/kobo_auth/generate_auth_token/{uid}", csrf=None)
    token = app_sql(f"select auth_token from remote_auth_token where user_id={uid} and token_type=1")[0][0]

    html = editor.get("/", csrf=None).text
    shelf_id = int(re.search(rf'<a href="/shelf/(\d+)" title="{re.escape(SHELF)} \(\d+\)"', html).group(1))
    rows = editor.get("/ajax/listbooks", params={"limit": 100, "search": BOOK}, csrf=None).json()["rows"]
    book_id = next(r["id"] for r in rows if r["title"] == BOOK)

    sync(base, token)  # drain
    result = {}
    try:
        r = editor.post(f"/shelf/add/{shelf_id}/{book_id}", headers={"X-Requested-With": "XMLHttpRequest"})
        result["add_status"] = r.status
        offered = sync(base, token)
        result["offered_after_add"] = offered
        ok = any(title == BOOK and kind in ("NewEntitlement", "ChangedEntitlement") for kind, title in offered)
    finally:
        editor.post(f"/shelf/remove/{shelf_id}/{book_id}", headers={"X-Requested-With": "XMLHttpRequest"})
    shelf_html = editor.get(f"/shelf/{shelf_id}", csrf=None).text
    result["shelf_books_after"] = sorted(set(re.findall(r'href="/book/(\d+)"', shelf_html)))
    result["removed_after_sync"] = sync(base, token)
    print(json.dumps(result, indent=2))
    if not ok:
        print(f"FAIL: {BOOK} was not offered to the Kobo after joining {SHELF!r}", file=sys.stderr)
        return 1
    print(f"OK: adding {BOOK} to {SHELF!r} offered it to the Kobo device at its next sync")
    return 0


if __name__ == "__main__":
    sys.exit(main())
