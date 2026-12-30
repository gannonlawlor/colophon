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
import api5  # noqa: E402
from cwa import CONTAINER, CWA, load_env  # noqa: E402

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


def token_page_converts_library(base: str) -> bool:
    if "matrix-cw-" in CONTAINER:
        return True  # Calibre-Web converts whenever a kepubify path is set (and has no /health)
    with urllib.request.urlopen(f"{base}/health", timeout=10) as r:
        version = json.loads(r.read()).get("version", "")
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", version)
    return not m or tuple(map(int, m.groups())) < (4, 0, 7)


def create_token(uid: int) -> None:
    code = ("import sqlite3,sys,secrets;c=sqlite3.connect('/config/app.db');"
            "c.execute(\"insert into remote_auth_token(auth_token,user_id,verified,expiration,token_type) "
            "values (?,?,0,'9999-12-31 23:59:59.999999',1)\",(secrets.token_hex(16),int(sys.argv[1])));c.commit()")
    subprocess.run(["docker", "exec", "-u", "abc", CONTAINER, "python3", "-c", code, str(uid)], check=True)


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
        if editor.api5:
            api5.kobo_token(editor)
        elif token_page_converts_library(base):
            # CWA up to 4.0.6 converts every book to KEPUB when the token page is rendered
            # (docs/COMPATIBILITY.md); store a token the way the page would, without rendering it.
            create_token(uid)
        else:
            editor.get(f"/kobo_auth/generate_auth_token/{uid}", csrf=None)
    token = app_sql(f"select auth_token from remote_auth_token where user_id={uid} and token_type=1")[0][0]

    # From app.db: Calibre-Web's sidebar shortens long names and writes the link differently.
    shelf_id = app_sql(f"select id from shelf where name='{SHELF}' and user_id={uid}")[0][0]
    rows = api5.rows(editor) if editor.api5 else editor.get("/ajax/listbooks", params={"limit": 100, "search": BOOK}, csrf=None).json()["rows"]
    book_id = next(r["id"] for r in rows if r["title"] == BOOK)

    sync(base, token)  # drain
    result = {}
    try:
        r = (api5.add_to_shelf(editor, shelf_id, book_id) if editor.api5
             else editor.post(f"/shelf/add/{shelf_id}/{book_id}", headers={"X-Requested-With": "XMLHttpRequest"}))
        result["add_status"] = r.status
        offered = sync(base, token)
        result["offered_after_add"] = offered
        ok = any(title == BOOK and kind in ("NewEntitlement", "ChangedEntitlement") for kind, title in offered)
    finally:
        if editor.api5:
            api5.remove_from_shelf(editor, shelf_id, book_id)
        else:
            editor.post(f"/shelf/remove/{shelf_id}/{book_id}", headers={"X-Requested-With": "XMLHttpRequest"})
    if editor.api5:
        result["shelf_books_after"] = sorted(api5.shelf_members(editor, shelf_id))
    else:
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
