"""Removes what an interrupted UI test run may have left on the local test server.

    mise exec -- python test-server/uitest_cleanup.py

The UI tests restore everything themselves; this is the safety net that scripts/test-ui.sh
runs afterwards, whatever the outcome. It only touches values the tests create, each marked
with "Colophon UI Test" so nothing real can match:

- the stub publisher of the fetch-metadata test on any book;
- the bulk-edit test tag on any book;
- books uploaded by the upload test (title "Colophon UI Test Upload"), deleted as admin.

Uses the stored sessions (.cache/cookies-<user>.txt); talks only to the local test server.
"""
from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
from cwa import CWA, load_env  # noqa: E402

sys.path.insert(0, os.path.dirname(__file__))
from snapshot import basic  # noqa: E402

MARKER = "Colophon UI Test"
STUB_PUBLISHER = "Colophon UI Test Press"
BULK_TAG = "Colophon UI Test Tag"
UPLOAD_TITLE = "Colophon UI Test Upload"


def edit(c: CWA, field: str, book_id: int, value: str) -> None:
    r = c.post(f"/ajax/editbooks/{field}", data={"pk": str(book_id), "value": value},
               headers={"X-Requested-With": "XMLHttpRequest"})
    if r.status != 200:
        raise SystemExit(f"{field} on {book_id}: HTTP {r.status}")


def main() -> None:
    editor = CWA.from_env("editor")
    editor.ensure_login()
    rows = editor.get("/ajax/listbooks", params={"offset": 0, "limit": 2000}, csrf=None).json()["rows"]
    fixed = 0
    skipped = 0
    for row in rows:
        if row.get("publishers") == STUB_PUBLISHER:
            edit(editor, "publishers", row["id"], "")
            print(f"removed the stub publisher from book {row['id']}")
            fixed += 1
        if BULK_TAG in (row.get("tags") or ""):
            # The single-field route takes the whole comma-separated list, so read the exact tags
            # and leave a book alone if one of them has a comma inside it (rewriting would split it).
            details = json.loads(basic(load_env(), "CWA_EDITOR_USER", "CWA_EDITOR_PASSWORD",
                                       f"/ajax/book/{row['uuid']}") or b"{}")
            tags = details.get("tags") or []
            if BULK_TAG not in tags:
                continue
            if any("," in t for t in tags):
                print(f"book {row['id']} has a tag with a comma; remove {BULK_TAG!r} from it by hand")
                skipped += 1
                continue
            edit(editor, "tags", row["id"], ",".join(t for t in tags if t != BULK_TAG))
            print(f"removed the bulk test tag from book {row['id']}")
            fixed += 1
    uploads = [r for r in rows if r.get("title", "").startswith(UPLOAD_TITLE)]
    if uploads:
        admin = CWA.from_env("admin")
        admin.ensure_login()
        for row in uploads:
            r = admin.post(f"/ajax/delete/{row['id']}", data={}, headers={"X-Requested-With": "XMLHttpRequest"})
            if r.status != 200 or "Successfully" not in r.text:
                raise SystemExit(f"delete {row['id']}: HTTP {r.status}")
            print(f"deleted upload test book {row['id']}")
            fixed += 1
    print("UI test cleanup: nothing left behind" if fixed == 0 else f"UI test cleanup: fixed {fixed}")
    if skipped:
        raise SystemExit(f"UI test cleanup: {skipped} book(s) need a hand fix")


if __name__ == "__main__":
    main()
