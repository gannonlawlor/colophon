"""What the test tooling needs from Calibre-Web-Automated 5.x, whose old web routes are gone
(docs/API_NOTES.md §18): the same helpers the scripts have for 4.x, on its JSON API (/api/v1).

Used by seed.py, snapshot.py and the check scripts when `CWA.api5` says the server is 5.x or later.
Rows come back with the names CWA 4's /ajax/listbooks uses, so the callers read both alike.
Talks only to the local test server (spike/cwa.py refuses other hosts).
"""
from __future__ import annotations

import json
import subprocess
import time

from cwa import CONTAINER, CWA, Resp

API = "/api/v1"


def must(r: Resp, *ok: int) -> Resp:
    if r.status not in (ok or (200, 201, 202, 204)):
        raise RuntimeError(f"{r.url}: {r.status} {r.text[:300]}")
    return r


def library_sql(query: str) -> list:
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/calibre-library/metadata.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1]).fetchall()))")
    return json.loads(subprocess.run(["docker", "exec", CONTAINER, "python3", "-c", code, query],
                                     check=True, capture_output=True, text=True).stdout)


def pages(c: CWA, path: str, params: dict | None = None) -> list[dict]:
    out: list[dict] = []
    page = 1
    while True:
        body = must(c.get(API + path, params={**(params or {}), "page": page, "per_page": 200}, csrf=None)).json()
        out += body["items"]
        if page >= body.get("pages", 1) or not body["items"]:
            return out
        page += 1


def rows(c: CWA) -> list[dict]:
    """Every book as a listbooks-like row (editors and administrators only: /table refuses others)."""
    extra = {b[0]: b[1:] for b in library_sql("select id, uuid, has_cover from books")}
    archived = {b["id"]: b for b in pages(c, "/lists/archived")}
    state = {b["id"]: b for b in pages(c, "/books", {"sort": "new"})} | archived
    out = []
    for r in pages(c, "/table", {"sort": "id", "order": "asc"}):
        uuid, has_cover = extra[r["id"]]
        out.append({**r, "uuid": uuid, "has_cover": has_cover, "isbn": "",
                    "authors": " & ".join(r["authors"]), "tags": ", ".join(r["tags"]),
                    "languages": ", ".join(r["languages"]), "atom_timestamp": r["timestamp"],
                    "read_status": bool(state.get(r["id"], {}).get("read")), "is_archived": r["id"] in archived})
    return out


def detail(c: CWA, book_id: int) -> dict:
    return must(c.get(f"{API}/books/{book_id}", csrf=None)).json()


def identifiers(c: CWA, book_id: int) -> dict:
    return {i["type"].lower(): i["val"] for i in detail(c, book_id)["identifiers"]}


def _custom_value(column: dict, value: str):
    if column["is_multiple"]:
        return [v.strip() for v in value.split(",") if v.strip()]
    kind = column["datatype"]
    if value == "" and kind != "comments":
        return None
    return {"bool": lambda v: v == "True", "int": int, "float": float,
            "rating": lambda v: round(float(v) * 2)}.get(kind, str)(value)


def edit(c: CWA, field: str, book_id: int, value: str, extra: dict | None = None) -> None:
    """One field, with the text a person would type into CWA 4's table editor."""
    if field == "read_status":
        set_read(c, book_id, value == "True")
        return
    if field == "is_archived":
        set_archived(c, book_id, value == "True")
        return
    if field.startswith("custom_column_"):
        column = next(x for x in detail(c, book_id)["editable_columns"] if x["key"] == field)
        body: object = _custom_value(column, value)
    elif field == "authors":
        body = [a.strip() for a in value.split("&")]
    elif field == "tags":
        body = [t.strip() for t in value.split(",") if t.strip()]
    elif field == "languages":
        codes = {"french": "fra", "english": "eng", "german": "deu", "spanish": "spa"}
        body = [codes.get(v.strip().lower(), v.strip()) for v in value.split(",") if v.strip()]
    elif field == "rating":
        body = round(float(value) * 2) if value else None
    elif field == "series_index":
        body = float(value)
    else:
        body = value
    must(c.request("PATCH", f"{API}/table/{book_id}", json_body={field: body}))


def full_edit(c: CWA, book_id: int, changes: dict | None = None, ids: dict | None = None) -> None:
    names = {"comments": "description"}
    body = {names.get(k, k): v for k, v in (changes or {}).items()}
    if "cover_url" in body:
        must(c.post(f"{API}/books/{book_id}/cover", json_body={"url": body.pop("cover_url")}))
    if ids is not None:
        body["identifiers"] = {**identifiers(c, book_id), **ids}
    if body:
        must(c.request("PATCH", f"{API}/books/{book_id}", json_body=body))


def set_read(c: CWA, book_id: int, read: bool) -> None:
    must(c.post(f"{API}/books/{book_id}/read", json_body={"status": "finished" if read else "unread"}))


def set_archived(c: CWA, book_id: int, archived: bool) -> None:
    must(c.post(f"{API}/books/{book_id}/archive", json_body={"archived": archived}))


def upload(c: CWA, name: str, content: bytes) -> None:
    must(c.post(f"{API}/upload", files={"file": (name, content, None)}))


def delete_book(c: CWA, book_id: int) -> None:
    must(c.request("DELETE", f"{API}/books/{book_id}"))


def delete_format(c: CWA, book_id: int, fmt: str) -> None:
    must(c.request("DELETE", f"{API}/books/{book_id}/formats/{fmt}"))


def shelves(c: CWA) -> list[dict]:
    return must(c.get(f"{API}/shelves", csrf=None)).json()["items"]


def shelf_members(c: CWA, shelf_id: int) -> set[int]:
    body = must(c.get(f"{API}/shelves/{shelf_id}", params={"per_page": 200}, csrf=None)).json()
    return {b["id"] for b in body["books"]["items"]}


def create_shelf(c: CWA, name: str, public: bool, kobo: bool) -> None:
    must(c.post(f"{API}/shelves", json_body={"name": name, "is_public": public, "kobo_sync": kobo}))


def add_to_shelf(c: CWA, shelf_id: int, book_id: int) -> Resp:
    return must(c.post(f"{API}/shelves/{shelf_id}/books", json_body={"book_ids": [book_id]}))


def remove_from_shelf(c: CWA, shelf_id: int, book_id: int) -> Resp:
    return must(c.request("DELETE", f"{API}/shelves/{shelf_id}/books/{book_id}"), 204, 404)


def users(admin: CWA) -> list[dict]:
    return must(admin.get(f"{API}/admin/users", params={"per_page": 200}, csrf=None)).json()["items"]


def create_user(admin: CWA, name: str, email: str, password: str, roles: list[str], kindle_mail: str = "") -> None:
    names = {"edit_shelf": "edit_shelfs"}
    wanted = {names.get(r, r) for r in roles}
    known = ["admin", "download", "upload", "edit", "passwd", "edit_shelfs", "delete_books", "viewer"]
    must(admin.post(f"{API}/admin/users", json_body={
        "name": name, "email": email, "password": password, "kindle_mail": kindle_mail,
        "default_language": "all", "locale": "en", "roles": {r: r in wanted for r in known}}))


def patch_user(admin: CWA, user_id: int, changes: dict) -> None:
    must(admin.request("PATCH", f"{API}/admin/users/{user_id}", json_body=changes))


def patch_features(admin: CWA, changes: dict) -> None:
    """Server settings; some of them restart the web server in-process, which can drop the answer."""
    try:
        must(admin.request("PATCH", f"{API}/admin/config", json_body={"features": changes}))
    except OSError:
        pass
    deadline = time.time() + 120
    while time.time() < deadline:
        time.sleep(1)
        try:
            if admin.get("/health", csrf=None).status == 200:
                return
        except OSError:
            pass
    raise RuntimeError("the server did not come back after a settings change")


def kobo_token(c: CWA) -> str:
    return must(c.post(f"{API}/auth/me/kobo-token", json_body={})).json()["token"]
