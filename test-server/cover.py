"""Saves and restores one book's cover on the local test server, around UI tests that replace it.

    mise exec -- python test-server/cover.py save <book-id> <file>
    mise exec -- python test-server/cover.py restore <book-id> <file>

`save` stores the original cover bytes (/cover/<id>/og). `restore` posts them back through the
full edit form, sending every other field exactly as the form presents it. The full form
mangles comma tags and half-star ratings (docs/API_NOTES.md), so `restore` refuses books with
either, puts back a custom author sort (the form recomputes it) and fails if anything else
changed. The form also drops a time-zone suffix from a stored pubdate (same date; invisible to
the API), so use it only on books whose pubdate has none. Uses the editor account's stored
session (.cache/cookies-<user>.txt); talks only to the local test server.
"""
from __future__ import annotations

import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
sys.path.insert(0, os.path.dirname(__file__))
import api5  # noqa: E402
from cwa import CWA, flash_messages, form_payload, load_env, parse_form  # noqa: E402
from snapshot import basic  # noqa: E402


def client() -> CWA:
    c = CWA.from_env("editor")
    c.ensure_login()
    return c


def save(book_id: int, path: str) -> None:
    c = client()
    r = c.get(f"/cover/{book_id}/og", csrf=None)
    if r.status != 200 or not r.body:
        raise SystemExit(f"cover {book_id}: HTTP {r.status}")
    with open(path, "wb") as f:
        f.write(r.body)
    print(f"saved cover of book {book_id} ({len(r.body)} bytes)")


def restore(book_id: int, path: str) -> None:
    with open(path, "rb") as f:
        data = f.read()
    c = client()
    current = c.get(f"/cover/{book_id}/og", csrf=None)
    if current.status == 200 and current.body == data:
        print(f"cover of book {book_id} already original")
        return
    if c.api5:  # a route of its own: nothing else can change
        api5.must(c.post(f"/api/v1/books/{book_id}/cover", files={"cover": ("cover.jpg", data, "image/jpeg")}))
        after = c.get(f"/cover/{book_id}/og", csrf=None)
        if after.body != data:
            raise SystemExit(f"cover of book {book_id} differs after restore ({len(after.body)} bytes)")
        print(f"restored cover of book {book_id}")
        return
    book = details(c, book_id)
    tags = [t if isinstance(t, str) else t.get("name", "") for t in book.get("tags", [])]
    rating = book.get("rating") or 0  # 0-10: odd values are half stars
    if any("," in t for t in tags) or int(float(rating)) % 2:
        raise SystemExit(f"book {book_id} has a comma tag or half-star rating: the full form would change it")
    page = c.get(f"/admin/book/{book_id}", csrf=None)
    payload = form_payload(parse_form(page.text, "book_edit_frm").fields)
    payload.pop("detail_view", None)
    r = c.post(f"/admin/book/{book_id}", data=payload,
               files={"btn-upload-cover": ("cover.jpg", data, "image/jpeg")})
    if r.status != 302 and not any(m.startswith("success:") for m in flash_messages(r.text)):
        raise SystemExit(f"restore {book_id} failed: HTTP {r.status} {flash_messages(r.text)}")
    after = c.get(f"/cover/{book_id}/og", csrf=None)
    if after.body != data:
        raise SystemExit(f"cover of book {book_id} differs after restore ({len(after.body)} bytes)")
    # The full form recomputes the author sort: put a custom one back.
    now = details(c, book_id)
    if now.get("author_sort") != book.get("author_sort"):
        r = c.post("/ajax/editbooks/author_sort", data={"pk": str(book_id), "value": book["author_sort"]},
                   headers={"X-Requested-With": "XMLHttpRequest"})
        if r.status != 200:
            raise SystemExit(f"author sort repair on {book_id} failed: HTTP {r.status}")
        now = details(c, book_id)
    changed = sorted(k for k in set(book) | set(now)
                     if k not in VOLATILE and book.get(k) != now.get(k))
    if changed:
        raise SystemExit(f"book {book_id} changed besides its cover: {changed}")
    print(f"restored cover of book {book_id}")


# Change with every write (or carry the cover's modification time).
VOLATILE = {"last_modified", "format_metadata", "cover", "thumbnail", "main_format", "other_formats"}


def details(c: CWA, book_id: int) -> dict:
    """/ajax/book for one book (Basic auth; the endpoint takes the uuid)."""
    rows = c.get("/ajax/listbooks", params={"offset": 0, "limit": 1000}, csrf=None).json()["rows"]
    row = next(r for r in rows if r["id"] == book_id)
    book = json.loads(basic(load_env(), "CWA_EDITOR_USER", "CWA_EDITOR_PASSWORD", f"/ajax/book/{row['uuid']}"))
    return book.get("json", book)


if __name__ == "__main__":
    if len(sys.argv) != 4 or sys.argv[1] not in ("save", "restore"):
        raise SystemExit(__doc__)
    {"save": save, "restore": restore}[sys.argv[1]](int(sys.argv[2]), sys.argv[3])
