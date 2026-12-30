"""Removes what an interrupted UI test run may have left on the local test server.

    mise exec -- python test-server/uitest_cleanup.py

The UI tests restore everything themselves; this is the safety net that scripts/test-ui.sh
runs afterwards, whatever the outcome. It only touches values the tests create, each marked
with "Colophon UI Test" so nothing real can match:

- the stub publisher of the fetch-metadata test on any book;
- the bulk-edit test tag on any book;
- books uploaded by the upload test (title "Colophon UI Test Upload"), deleted as admin;
- books the Send To test added to the editor's "Kobo Reading" shelf (the seed puts only Emma
  there; Phase 7);
- the KEPUB format CWA stores when the reader test downloads Emma's Kobo edition (the seed has
  none; removed as admin). The reader test puts Emma's Kobo reading position back itself;
- the write self-check's series number (`EditingAccessTests` turns editing on, which runs the
  check): every seeded book without a series has series number 1, so any other number on such a
  book is put back to 1;
- "The war of the worlds" left read for the editor (`EditingAccessTests` and `EditingTourTests`
  mark it read and unread again; the seed has it unread).

Uses the stored sessions (.cache/cookies-<user>.txt); talks only to the local test server.
"""
from __future__ import annotations

import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
import api5  # noqa: E402
from cwa import CWA, load_env  # noqa: E402

sys.path.insert(0, os.path.dirname(__file__))
from snapshot import basic  # noqa: E402

MARKER = "Colophon UI Test"
STUB_PUBLISHER = "Colophon UI Test Press"
BULK_TAG = "Colophon UI Test Tag"
UPLOAD_TITLE = "Colophon UI Test Upload"
# Seeded books without a series all have series number 1 (the write self-check raises it by one).
SEED_SERIES_INDEX = 1.0
UNREAD_BOOK = "The war of the worlds"


def edit(c: CWA, field: str, book_id: int, value: str) -> None:
    if c.api5:
        api5.edit(c, field, book_id, value)
        return
    r = c.post(f"/ajax/editbooks/{field}", data={"pk": str(book_id), "value": value},
               headers={"X-Requested-With": "XMLHttpRequest"})
    if r.status != 200:
        raise SystemExit(f"{field} on {book_id}: HTTP {r.status}")


def main() -> None:
    editor = CWA.from_env("editor")
    editor.ensure_login()
    rows = api5.rows(editor) if editor.api5 else editor.get("/ajax/listbooks", params={"offset": 0, "limit": 2000}, csrf=None).json()["rows"]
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
    for row in rows:
        if not (row.get("series") or "").strip() and row.get("series_index") not in (None, SEED_SERIES_INDEX):
            edit(editor, "series_index", row["id"], "1")
            print(f"put the series number of book {row['id']} back to 1 (was {row['series_index']})")
            fixed += 1
        if row.get("title") == UNREAD_BOOK and row.get("read_status"):
            if editor.api5:
                api5.set_read(editor, row["id"], False)
            else:
                r = editor.post(f"/ajax/toggleread/{row['id']}", headers={"X-Requested-With": "XMLHttpRequest"})
                if r.status != 200:
                    raise SystemExit(f"toggleread {row['id']}: HTTP {r.status}")
            print(f"marked book {row['id']} unread again for the editor")
            fixed += 1
    # The Kobo shelf holds exactly the seeded book.
    if editor.api5:
        emma = next((r["id"] for r in rows if r["title"] == "Emma"), None)
        for sid in [s["id"] for s in api5.shelves(editor) if s["name"] == "Kobo Reading" and s["is_owner"]]:
            for book_id in sorted(api5.shelf_members(editor, sid) - {emma}):
                api5.remove_from_shelf(editor, sid, book_id)
                print(f"took book {book_id} off the Kobo shelf")
                fixed += 1
    html = "" if editor.api5 else editor.get("/", csrf=None).text
    m = re.search(r'<a href="/shelf/(\d+)" title="Kobo Reading \(\d+\)"', html)
    if m:
        sid = int(m.group(1))
        emma = next((r["id"] for r in rows if r["title"] == "Emma"), None)
        on_shelf = {int(x) for x in re.findall(r'href="/book/(\d+)"', editor.get(f"/shelf/{sid}", csrf=None).text)}
        for book_id in sorted(on_shelf - {emma}):
            editor.post(f"/shelf/remove/{sid}/{book_id}", headers={"X-Requested-With": "XMLHttpRequest"})
            print(f"took book {book_id} off the Kobo shelf")
            fixed += 1
    emma_row = next((r for r in rows if r["title"] == "Emma"), None)
    admin = None
    if emma_row:
        details = json.loads(basic(load_env(), "CWA_EDITOR_USER", "CWA_EDITOR_PASSWORD",
                                   f"/ajax/book/{emma_row['uuid']}") or b"{}")
        if "KEPUB" in [f.upper() for f in details.get("formats") or []]:
            admin = CWA.from_env("admin")
            admin.ensure_login()
            if admin.api5:
                api5.delete_format(admin, emma_row["id"], "KEPUB")
            else:
                r = admin.post(f"/delete/{emma_row['id']}/KEPUB", data={})
                if r.status not in (200, 302):
                    raise SystemExit(f"delete KEPUB of {emma_row['id']}: HTTP {r.status}")
            print(f"removed the KEPUB format the reader test created on book {emma_row['id']}")
            fixed += 1
    uploads = [r for r in rows if r.get("title", "").startswith(UPLOAD_TITLE)]
    if uploads:
        if admin is None:
            admin = CWA.from_env("admin")
            admin.ensure_login()
        for row in uploads:
            if admin.api5:
                api5.delete_book(admin, row["id"])
            else:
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
