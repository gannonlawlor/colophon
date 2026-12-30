"""Snapshot of the test library's state, to prove that tests which write restore what they change.

    mise exec -- python test-server/snapshot.py > before.json
    ... run tests ...
    mise exec -- python test-server/snapshot.py > after.json
    mise exec -- python test-server/snapshot.py --compare before.json after.json

Records, per book: every listbooks field the app tracks (custom column values included), the exact tag list, rating, publication
date and languages from /ajax/book, identifiers from the edit form, and a hash of the original
cover; per user (editor and admin): read and archived state; every shelf with its books; and each
account's interface language.
Volatile fields (file sizes, modification times, the file path) are left out: CWA rewrites the
EPUB after every metadata edit (docs/API_NOTES.md §4.3).

Reuses the spike's cookie jars (.cache/cookies-<user>.txt): normally no login happens.
Talks only to the local test server (the helper refuses other hosts).
"""
from __future__ import annotations

import base64
import hashlib
import json
import os
import re
import sys
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
from cwa import CONTAINER, CWA, load_env  # noqa: E402
import api5  # noqa: E402

TRACKED = ["title", "sort", "authors", "author_sort", "series", "series_index", "tags", "publishers",
           "languages", "comments", "has_cover", "isbn", "atom_timestamp"]


def basic(env: dict, user_key: str, pw_key: str, path: str) -> bytes:
    req = urllib.request.Request(env["CWA_URL"] + path)
    token = base64.b64encode(f"{env[user_key]}:{env[pw_key]}".encode()).decode()
    req.add_header("Authorization", "Basic " + token)
    req.add_header("User-Agent", "Colophon-Snapshot/1")
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def identifiers(client: CWA, book_id: int) -> dict:
    if client.api5:
        return api5.identifiers(client, book_id)
    html = client.get(f"/admin/book/{book_id}", csrf=None).text
    types = dict(re.findall(r'name="identifier-type-([^"]+)"[^>]*value="([^"]*)"', html))
    vals = dict(re.findall(r'name="identifier-val-([^"]+)"[^>]*value="([^"]*)"', html))
    return {types[k].lower(): vals.get(k, "") for k in types}


def shelves(env: dict) -> dict:
    out = {}
    for user, pw in (("CWA_EDITOR_USER", "CWA_EDITOR_PASSWORD"), ("CWA_ADMIN_USER", "CWA_ADMIN_PASSWORD")):
        index = basic(env, user, pw, "/opds/shelfindex").decode()
        for title, shelf_id in re.findall(r"<entry>.*?<title>(.*?)</title>.*?<id>/opds/shelf/(\d+)</id>", index, re.S):
            books = []
            offset = 0
            while True:
                feed = basic(env, user, pw, f"/opds/shelf/{shelf_id}?offset={offset}").decode()
                ids = re.findall(r"<entry>.*?<id>urn:uuid:([0-9a-f-]+)</id>", feed, re.S)
                # CWA computes the page from the offset in floating point, so an offset can return
                # the previous page again (API_NOTES §8): stop when a page adds nothing new.
                new = [i for i in ids if i not in books]
                if not new:
                    break
                books += new
                offset += len(ids)
            out[f"{env[user]}:{shelf_id}:{title}"] = sorted(books)
    return out


def kobo(clients: dict) -> dict:
    """Phase 7: each user's Kobo mode (from /me) and each own shelf's Kobo flag (edit form)."""
    out = {}
    for user, client in clients.items():
        if client.api5:
            profile = api5.must(client.get("/api/v1/auth/me/profile", csrf=None)).json()["profile"]
            out[f"{user}:mode"] = "selected shelves" if profile.get("kobo_only_shelves_sync") else "whole library"
            for shelf in api5.shelves(client):
                if shelf.get("is_owner"):
                    out[f"{user}:shelf {shelf['id']}"] = bool(shelf.get("kobo_sync"))
            continue
        me = client.get("/me", csrf=None).text
        box = re.search(r'<input[^>]*name="kobo_only_shelves_sync"[^>]*>', me)
        out[f"{user}:mode"] = "off" if not box else ("selected shelves" if "checked" in box.group(0) else "whole library")
        sidebar = client.get("/", csrf=None).text
        for sid in sorted(set(re.findall(r'<a href="/shelf/(\d+)"', sidebar)), key=int):
            form = client.get(f"/shelf/edit/{sid}", csrf=None)
            if form.status != 200:
                continue
            box = re.search(r'<input[^>]*name="kobo_sync"[^>]*>', form.text)
            if box:
                out[f"{user}:shelf {sid}"] = "checked" in box.group(0)
    return out


def locales(admin: CWA) -> dict:
    """Each account's interface language (test-server/account_locale.py switches the editor's)."""
    if admin.api5:
        return {user["name"]: user.get("locale") for user in api5.users(admin) if user.get("name") != "Guest"}
    users = admin.get("/ajax/listusers", params={"offset": 0, "limit": 1000}, csrf=None).json()
    return {user["name"]: user.get("locale") for user in users.get("rows", []) if user.get("name") != "Guest"}


def snapshot() -> dict:
    env = load_env()
    editor = CWA.from_env("editor")
    admin = CWA.from_env("admin")
    editor.ensure_login()
    admin.ensure_login()
    rows, admin_list = (api5.rows(c) if c.api5 else c.get("/ajax/listbooks", params={"offset": 0, "limit": 100000}, csrf=None).json()["rows"]
                        for c in (editor, admin))
    admin_rows = {r["id"]: r for r in admin_list}
    books = {}
    for row in sorted(rows, key=lambda r: r["id"]):
        details = json.loads(basic(env, "CWA_EDITOR_USER", "CWA_EDITOR_PASSWORD", f"/ajax/book/{row['uuid']}") or b"{}")
        entry = {key: row.get(key) for key in TRACKED}
        # NextGen's and Calibre-Web's atom_timestamp is the last modification.
        if "internal_identifiers" in row or "matrix-cw-" in CONTAINER:
            entry["atom_timestamp"] = details.get("timestamp")
        entry["exact_tags"] = details.get("tags")
        entry["rating"] = details.get("rating")
        entry["pubdate"] = details.get("pubdate")
        entry["language_codes"] = details.get("languages")
        entry["identifiers"] = identifiers(editor, row["id"])
        entry["custom_columns"] = {k: v for k, v in sorted(row.items()) if k.startswith("custom_column_") and v not in ("", None)}
        entry["editor_state"] = {"read": row.get("read_status"), "archived": row.get("is_archived")}
        admin_row = admin_rows.get(row["id"], {})
        entry["admin_state"] = {"read": admin_row.get("read_status"), "archived": admin_row.get("is_archived")}
        if row.get("has_cover"):
            cover = editor.get(f"/cover/{row['id']}/og", csrf=None)
            entry["cover_sha256"] = hashlib.sha256(cover.body).hexdigest()
            entry["cover_bytes"] = len(cover.body)
        books[f"{row['id']} {row['title']}"] = entry
    return {"book_count": len(rows), "books": books, "shelves": shelves(env),
            "kobo": kobo({"editor": editor, "admin": admin}), "locales": locales(admin)}


def compare(before_path: str, after_path: str) -> int:
    with open(before_path) as f:
        before = json.load(f)
    with open(after_path) as f:
        after = json.load(f)
    differences = []

    def walk(a, b, path):
        if isinstance(a, dict) and isinstance(b, dict):
            for key in sorted(set(a) | set(b)):
                walk(a.get(key, "<missing>"), b.get(key, "<missing>"), f"{path}/{key}")
        elif a != b:
            differences.append(f"{path}: {a!r} -> {b!r}")

    walk(before, after, "")
    for line in differences:
        print(line)
    print(f"{len(differences)} difference(s)")
    return 1 if differences else 0


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "--compare":
        sys.exit(compare(sys.argv[2], sys.argv[3]))
    json.dump(snapshot(), sys.stdout, indent=1, sort_keys=True, ensure_ascii=False)
    print()
