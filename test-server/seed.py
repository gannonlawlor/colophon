"""Seed the local CWA v4.0.8 test server with a small public-domain library.

Re-runnable: skips books/shelves/users/columns that already exist and re-applies
metadata idempotently. To rebuild from nothing: test-server/reset.sh --yes, then
devctl start colophon-cwa-test, then test-server/seed.sh.

Talks only to the local test server (CWA_URL in .env.test must be 127.0.0.1).
Book files are downloaded into test-server/books/ (gitignored, untrusted data).
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(REPO, "spike"))
sys.path.insert(0, HERE)

from cwa import CACHE, CONTAINER, CWA, parse_form, form_payload, flash_messages  # noqa: E402
import api5  # noqa: E402
import gen  # noqa: E402

BOOKS_DIR = os.path.join(HERE, "books")
UA = "colophon-test-seed/0.1"

# key, gutenberg id, variant ("images" = with cover, "noimages" = no images), title prefix, route
BOOKS = [
    ("pride", 1342, "noimages", "Pride and Prejudice", "upload"),
    ("emma", 158, "images", "Emma", "upload"),
    ("sense", 161, "images", "Sense and Sensibility", "upload"),
    ("persuasion", 105, "images", "Persuasion", "upload"),
    ("study", 244, "images", "A Study in Scarlet", "upload"),
    ("sign", 2097, "images", "The Sign of the Four", "upload"),
    ("adventures", 1661, "images", "The Adventures of Sherlock Holmes", "upload"),
    ("memoirs", 834, "images", "The Memoirs of Sherlock Holmes", "upload"),
    ("hound", 2852, "images", "The Hound of the Baskervilles", "upload"),
    ("return", 108, "images", "The Return of Sherlock Holmes", "upload"),
    ("federalist", 1404, "images", "The Federalist Papers", "upload"),
    ("gilded", 3178, "images", "The Gilded Age", "upload"),
    ("huck", 76, "images", "Adventures of Huckleberry Finn", "upload"),
    ("tom", 74, "images", "The Adventures of Tom Sawyer", "upload"),
    ("alice", 11, "images", "Alice's Adventures in Wonderland", "upload"),
    ("looking", 12, "images", "Through the Looking-Glass", "upload"),
    ("frankenstein", 84, "images", "Frankenstein", "upload"),
    ("dracula", 345, "images", "Dracula", "upload"),
    ("moby", 2701, "images", "Moby Dick", "upload"),
    ("quijote", 2000, "images", "Don Quijote", "upload"),
    ("verwandlung", 22367, "images", "Die Verwandlung", "upload"),
    ("candide", 4650, "images", "Candide", "upload"),
    ("metamorphosis", 5200, "images", "Metamorphosis", "upload"),
    ("gatsby", 64317, "images", "The Great Gatsby", "upload"),
    ("modest", 1080, "noimages", "A Modest Proposal", "ingest"),
    ("yellow", 1952, "noimages", "The Yellow Wallpaper", "ingest"),
    ("darkness", 219, "noimages", "Heart of Darkness", "ingest"),
    ("twocities", 98, "images", "A Tale of Two Cities", "ingest"),
    ("expectations", 1400, "images", "Great Expectations", "ingest"),
    ("carol", 46, "images", "A Christmas Carol", "ingest"),
    ("worlds", 36, "images", "The war of the worlds", "ingest"),
    ("timemachine", 35, "images", "The Time Machine", "ingest"),
]
GETTYSBURG_TITLE = "The Gettysburg Address"
# Phase 7: authors whose names contain a comma. Calibre stores the comma as "|" in authors.name;
# every CWA route shows it as ","; the edit routes split authors on "&" and turn "," into "|".
# Generated EPUBs (no download), authors set through the editor so the stored form is canonical.
COMMA_AUTHOR_BOOKS = [  # key, title, authors as typed in the CWA editor, tags
    ("souls", "The Souls of Black Folk (Comma Author Test)", "Du Bois, W. E. B.", "Essays"),
    ("anthology", "Comma Author Anthology", "Martin Luther King, Jr. & Mark Twain & Du Bois, W. E. B.",
     "Essays, Anthology"),
]

SERIES = {
    "study": ("Sherlock Holmes", "1"), "sign": ("Sherlock Holmes", "2"), "adventures": ("Sherlock Holmes", "3"),
    "memoirs": ("Sherlock Holmes", "4"), "hound": ("Sherlock Holmes", "5"), "return": ("Sherlock Holmes", "6"),
    "alice": ("Alice", "1"), "looking": ("Alice", "2"),
    "timemachine": ("Wells Scientific Romances", "1"), "worlds": ("Wells Scientific Romances", "1.5"),
}
RATINGS = {"pride": "5", "hound": "4", "dracula": "4", "gatsby": "3.5", "moby": "2", "alice": "5"}
DESCRIPTIONS = {
    "pride": "<p>Elizabeth Bennet and Mr Darcy misjudge each other, at length.</p>"
             "<p><b>Test note:</b> this description has <i>inline</i> formatting and two paragraphs.</p>",
    "hound": "<p>A spectral hound, a moor, and a detective who is not where he seems to be.</p>",
    "study": "<p>The first meeting of Holmes and Watson.</p>",
    "dracula": "<p>An epistolary novel about a Transylvanian count's move to England.</p>"
               "<ul><li>Letters</li><li>Diaries</li></ul>",
    "gatsby": "<p>Long Island, 1922. Parties, a green light, and a narrator who mostly watches.</p>",
    "alice": "<p>A girl follows a rabbit down a hole.</p>",
    "frankenstein": "<p>A scientist builds a creature and then abandons it.</p>",
    "quijote": "<p>Un hidalgo lee demasiados libros de caballerías.</p>",
    "verwandlung": "<p>Gregor Samsa erwacht eines Morgens als Ungeziefer.</p>",
    "moby": "<p>Call me Ishmael. (Archived test book.)</p>",
    "candide": "<p>Tout est pour le mieux dans le meilleur des mondes possibles.</p>",
}
# Explicit tag sets (comma separates tags in every CWA edit route). "" clears tags.
TAGS = {
    "modest": "", "yellow": "",
    "hound": "Mystery, Detective, Classics",
    "gatsby": "Classics, American Literature, Jazz Age",
    "dracula": "Horror, Gothic, Classics",
}
PUBLISHERS = {
    "pride": "T. Egerton, Whitehall", "emma": "John Murray", "dracula": "Archibald Constable and Company",
    "hound": "George Newnes", "gatsby": "Charles Scribner's Sons", "alice": "Macmillan",
}
NO_COVER = ["modest", "yellow"]
LANGUAGES = {"candide": "French, English"}  # multi-language book
READ_ADMIN = ["pride", "hound", "study", "alice", "gatsby"]
READ_EDITOR = ["dracula", "frankenstein"]
ARCHIVED_ADMIN = ["moby"]
PUBDATES = {"pride": "1813-01-28", "hound": "1902-04-01", "gatsby": "1925-04-10", "dracula": "1897-05-26",
            "alice": "1865-11-26", "verwandlung": "1915-10-01"}


def isbn13(prefix12: str) -> str:
    s = sum((1 if i % 2 == 0 else 3) * int(d) for i, d in enumerate(prefix12))
    return prefix12 + str((10 - s % 10) % 10)


IDENTIFIERS = {
    "pride": {"isbn": isbn13("978014143951"), "goodreads": "1885"},
    "hound": {"isbn": isbn13("978014043786"), "amazon": "B000JQU1VS"},
    "gatsby": {"isbn": isbn13("978074327356"), "google": "iXn5U2IzVH0C"},
    "dracula": {"isbn": isbn13("978014143984")},
}

SHELVES = [  # (owner, title, public, kobo_sync, [book keys])
    ("admin", "Detective Fiction", True, False, ["study", "sign", "adventures", "memoirs", "hound", "return"]),
    ("admin", "To Read", False, False, ["dracula", "frankenstein", "moby"]),
    ("admin", "Favourites", False, False, ["pride", "gatsby", "alice"]),
    ("editor", "Editor Picks", False, False, ["alice", "timemachine", "verwandlung"]),
    # Phase 7, as on the owner's server: Kobo sync on, the user syncs selected shelves only, one
    # private Kobo shelf with one book. (Favourites was meant to sync but never did: the flag is
    # ignored while the server's Kobo sync is off, so it stays off here.)
    ("editor", "Kobo Reading", False, True, ["emma"]),
]
# Users that sync selected shelves only (the others sync the whole library, CWA's default).
KOBO_SELECTED_SHELVES_USERS = ["editor"]
MAGIC_SHELF = {
    "name": "Doyle (magic)", "icon": "🔮", "is_public": False, "kobo_sync": False,
    "rules": {"condition": "AND", "rules": [
        {"id": "author", "field": "author", "type": "string", "input": "text",
         "operator": "contains", "value": "Doyle"}]},
}
CUSTOM_COLUMNS = [  # label, display name, datatype, extra args
    ("mood", "Mood", "enumeration", ["--display", json.dumps({"enum_values": ["Happy", "Sad", "Tense"]})]),
    ("readcount", "Times Read", "int", []),
    ("genre", "Genre", "text", ["--is-multiple"]),
    # Phase 5: one column of every other type CWA can edit (series columns are hidden by CWA).
    ("finished", "Finished", "bool", []),
    ("price", "Price", "float", []),
    ("acquired", "Acquired", "datetime", []),
    ("notes", "Notes", "comments", []),
    ("myrating", "My Rating", "rating", []),
    ("source", "Source", "text", []),
]
CUSTOM_VALUES = {"dracula": {"mood": "Tense", "readcount": "2", "genre": "Horror, Epistolary",
                             "finished": "True", "price": "4.99", "acquired": "2024-10-31",
                             "notes": "<p>Read in <b>one</b> sitting.</p>", "myrating": "4.5",
                             "source": "Project Gutenberg"},
                 "pride": {"mood": "Happy", "readcount": "5", "genre": "Romance",
                           "finished": "False", "price": "12.5", "myrating": "5"},
                 "frankenstein": {"genre": "Horror, Science Fiction", "source": "Gutenberg mirror"}}


def log(msg: str) -> None:
    print(f"[seed] {msg}", flush=True)


def docker(*args: str, check: bool = True, capture: bool = True) -> str:
    r = subprocess.run(["docker", *args], capture_output=capture, text=True)
    if check and r.returncode != 0:
        raise RuntimeError(f"docker {' '.join(args)} failed: {r.stderr}")
    return r.stdout


# Stock Calibre-Web has no calibre tools and no ingest folder (test-server/matrix.sh sets this).
STOCK_TOOLS = os.environ.get("COLOPHON_CALIBRE_TOOLS", "").split()


def calibre(tool: str, *args: str) -> str:
    """Runs calibredb or calibre-debug on the library: in the server's container, or for stock
    Calibre-Web in a one-off container of the CWA image on the same volume."""
    if not STOCK_TOOLS:
        return docker("exec", "-u", "abc", CONTAINER, tool, *args)
    image, volume = STOCK_TOOLS
    return docker("run", "--rm", "--label", "com.jackabee.colophon=cwa-matrix", "--user", "1000:1000",
                  "-e", "HOME=/tmp", "-v", f"{volume}:/calibre-library", "--entrypoint", f"/app/calibre/{tool}", image, *args)


def app_sql(query: str) -> list:
    """Read-only query against the container's CWA app.db (verification only)."""
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/config/app.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1]).fetchall()))")
    return json.loads(docker("exec", CONTAINER, "python3", "-c", code, query))


def library_sql(query: str) -> list:
    """Read-only query against the container's Calibre metadata.db (verification only)."""
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/calibre-library/metadata.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1]).fetchall()))")
    return json.loads(docker("exec", CONTAINER, "python3", "-c", code, query))


# ------------------------------------------------------------------ downloads
def book_path(gid: int, variant: str) -> str:
    return os.path.join(BOOKS_DIR, f"pg{gid}.epub" if variant == "images" else f"pg{gid}-noimages.epub")


def download(url: str, dest: str) -> None:
    if os.path.exists(dest) and os.path.getsize(dest) > 2048:
        return
    log(f"download {url}")
    # curl, not urllib: on macOS mise's Python trusts /etc/ssl/cert.pem only, which lacks the root
    # of Gutenberg's certificate. curl uses the system's trust settings.
    subprocess.run(["curl", "-fsSL", "-m", "120", "-A", UA, "-o", dest + ".part", url], check=True)
    with open(dest + ".part", "rb") as fh:
        head = fh.read(4)
    if dest.endswith(".epub") and head != b"PK\x03\x04":
        os.remove(dest + ".part")
        raise RuntimeError(f"{url} did not return an EPUB")
    os.replace(dest + ".part", dest)
    time.sleep(1)


def fetch_books() -> None:
    os.makedirs(BOOKS_DIR, exist_ok=True)
    for _, gid, variant, _, _ in BOOKS:
        suffix = "epub3.images" if variant == "images" else "epub.noimages"
        download(f"https://www.gutenberg.org/ebooks/{gid}.{suffix}", book_path(gid, variant))
    download("https://www.gutenberg.org/ebooks/1342.txt.utf-8", os.path.join(BOOKS_DIR, "pg1342.txt"))


# ------------------------------------------------------------------ server helpers
def wait_ready(c: CWA, timeout: float = 600) -> None:
    t0 = time.time()
    while time.time() - t0 < timeout:
        try:
            if c.get("/login", csrf=None).status in (200, 302):
                return
        except OSError:
            pass
        time.sleep(3)
    raise RuntimeError("server not ready")


def all_rows(c: CWA) -> list[dict]:
    if c.api5:
        return api5.rows(c)
    r = c.get("/ajax/listbooks", params={"offset": 0, "limit": 1000, "sort": "id", "order": "asc"}, csrf=None)
    return r.json()["rows"]


def row_of(c: CWA, book_id: int) -> dict:
    return next(r for r in all_rows(c) if r["id"] == book_id)


def find(rows: list[dict], prefix: str) -> dict | None:
    p = prefix.lower()
    hits = [r for r in rows if r["title"].lower().startswith(p)]
    return hits[0] if hits else None


def ensure_custom_columns(c: CWA) -> bool:
    existing = {row[0] for row in library_sql("select label from custom_columns")}
    added = False
    for label, name, dtype, extra in CUSTOM_COLUMNS:
        if label in existing:
            continue
        log(f"add custom column #{label} ({dtype})")
        calibre("calibredb", "add_custom_column",
               "--library-path=/calibre-library", *extra, label, name, dtype)
        added = True
    return added


def restart_server(c: CWA) -> None:
    devctl = os.path.expanduser("~/.local/bin/devctl")
    log("restart server so CWA maps the new custom columns")
    if CONTAINER == "colophon-cwa-test" and os.path.exists(devctl):
        subprocess.run([devctl, "restart", "colophon-cwa-test"], check=False)
    else:
        docker("restart", "-t", "45", CONTAINER)
    time.sleep(5)
    wait_ready(c)


def ensure_user(admin: CWA, name: str, email: str, password: str, roles: list[str], kindle_mail: str = "") -> None:
    if admin.api5:
        if name not in [u["name"] for u in api5.users(admin)]:
            log("create non-admin user " + name)
            api5.create_user(admin, name, email, password, roles, kindle_mail)
        return
    users = admin.get("/ajax/listusers", params={"limit": 100}, csrf=None).json()
    if name in [u["name"] for u in users.get("rows", [])]:
        return
    log("create non-admin user " + name)
    form = {
        "csrf_token": admin.csrf_token(), "name": name, "email": email, "password": password,
        "kindle_mail": kindle_mail, "default_language": "all", "locale": "en",
        **{f"{role}_role": "on" for role in roles},
    }
    r = admin.post("/admin/user/new", data=form)
    users = admin.get("/ajax/listusers", params={"limit": 100}, csrf=None).json()
    if name not in [u["name"] for u in users.get("rows", [])]:
        raise RuntimeError(f"user create failed: {r.status} {flash_messages(r.text)}")


def ensure_editor(admin: CWA, env: dict) -> None:
    ensure_user(admin, env["CWA_EDITOR_USER"], env["CWA_EDITOR_EMAIL"], env["CWA_EDITOR_PASSWORD"],
                ["download", "upload", "edit", "edit_shelf", "viewer", "passwd"],
                kindle_mail="editor-reader@example.invalid")


def ensure_probe(admin: CWA, env: dict) -> None:
    """The `probe` account (download and viewer roles only), for refusal tests. The Phase 0 spike
    created it on the everyday server; a fresh server (a version-matrix run) gets it here."""
    if env.get("CWA_PROBE_USER"):
        ensure_user(admin, env["CWA_PROBE_USER"], "probe@example.invalid", env["CWA_PROBE_PASSWORD"],
                    ["download", "viewer"])


def upload_new(c: CWA, path: str, name: str | None = None, data: bytes | None = None) -> None:
    content = data if data is not None else open(path, "rb").read()
    if c.api5:
        api5.upload(c, name or os.path.basename(path), content)
        return
    r = c.post("/upload", files={"btn-upload": (name or os.path.basename(path), content, None)},
               headers={"X-Requested-With": "XMLHttpRequest"})
    if r.status != 200:
        raise RuntimeError(f"upload {name or path} failed: {r.status} {r.text[:200]}")


def upload_format(c: CWA, book_id: int, name: str, content: bytes) -> None:
    r = c.post("/upload", data={"book_id": str(book_id)},
               files={"btn-upload-format": (name, content, None)},
               headers={"X-Requested-With": "XMLHttpRequest"})
    if r.status != 200:
        raise RuntimeError(f"format upload {name} failed: {r.status} {r.text[:200]}")


def add_format(c: CWA, book_id: int, name: str, content: bytes, fmt: str) -> None:
    """Adds a format through the server's upload route. CWA 4.0.0 imports such an upload as a new
    book (titled "format_<id>_…", or the PDF's own title) instead (docs/COMPATIBILITY.md): then that book is removed and the
    format is added with calibredb, so the seed library is the same on every version."""
    newest = library_sql("select coalesce(max(id), 0) from books")[0][0]
    if c.api5:  # CWA 5 has no route for it
        calibredb_add_format(book_id, name, content, fmt)
        return
    upload_format(c, book_id, name, content)
    try:
        wait_for_format(book_id, fmt, timeout=180)
        return
    except RuntimeError:
        stray = [row[0] for row in library_sql(f"select id from books where id > {int(newest)}")]
        if not stray:
            raise
    log(f"this CWA imported the {fmt} as new book(s) {stray}: removing them, adding the format with calibredb")
    docker("exec", "-u", "abc", CONTAINER, "calibredb", "remove", "--permanent",
           "--library-path", "/calibre-library", ",".join(map(str, stray)))
    calibredb_add_format(book_id, name, content, fmt)


def calibredb_add_format(book_id: int, name: str, content: bytes, fmt: str) -> None:
    local = os.path.join(BOOKS_DIR, ".format-" + name)
    with open(local, "wb") as fh:
        fh.write(content)
    try:
        docker("cp", local, f"{CONTAINER}:/tmp/{name}")
    finally:
        os.remove(local)
    docker("exec", CONTAINER, "chown", "abc:abc", f"/tmp/{name}")
    docker("exec", "-u", "abc", CONTAINER, "calibredb", "add_format", "--library-path", "/calibre-library",
           str(book_id), f"/tmp/{name}")
    wait_for_format(book_id, fmt, timeout=60)


def ingest_copy(path: str) -> None:
    """Drops a file into the ingest folder whole. On a busy machine the server's watcher sometimes takes the
    unfinished `.part` file away first; then copy again."""
    name = os.path.basename(path)
    for attempt in range(5):
        docker("cp", path, f"{CONTAINER}:/cwa-book-ingest/{name}.part")
        try:
            docker("exec", CONTAINER, "chown", "abc:abc", f"/cwa-book-ingest/{name}.part")
            docker("exec", "-u", "abc", CONTAINER, "mv", f"/cwa-book-ingest/{name}.part", f"/cwa-book-ingest/{name}")
            return
        except RuntimeError:
            if attempt == 4:
                raise
            log(f"{name}.part was gone before it was complete: copying it again")
            time.sleep(2)


def wait_for_titles(c: CWA, prefixes: list[str], timeout: float = 1800) -> list[dict]:
    t0 = time.time()
    last = None
    while True:
        rows = all_rows(c)
        missing = [p for p in prefixes if not find(rows, p)]
        if not missing:
            return rows
        if len(missing) != last:
            log(f"waiting for ingest: {len(missing)} missing ({time.time() - t0:.0f}s)")
            last = len(missing)
        if time.time() - t0 > timeout:
            raise RuntimeError(f"timed out waiting for {missing}")
        time.sleep(5)


def formats_of(book_id: int) -> set[str]:
    return {r[0] for r in library_sql(f"select format from data where book={int(book_id)}")}


def wait_for_format(book_id: int, fmt: str, present: bool = True, timeout: float = 600) -> None:
    t0 = time.time()
    while (fmt in formats_of(book_id)) != present:
        if time.time() - t0 > timeout:
            raise RuntimeError(f"timed out waiting for {fmt} on book {book_id}")
        time.sleep(3)


def edit(c: CWA, field: str, book_id: int, value: str, extra: dict | None = None) -> None:
    if c.api5:
        api5.edit(c, field, book_id, value, extra)
        return
    if STOCK_TOOLS:  # Calibre-Web takes JSON and a list of books here
        flags = {k: v == "true" for k, v in (extra or {}).items()}
        r = c.post(f"/ajax/editbooks/{field}", json_body={"pk": [book_id], "value": value, **flags},
                   headers={"X-Requested-With": "XMLHttpRequest"})
    else:
        r = c.post(f"/ajax/editbooks/{field}", data={"pk": str(book_id), "value": value, **(extra or {})},
                   headers={"X-Requested-With": "XMLHttpRequest"})
    if r.status != 200:
        raise RuntimeError(f"edit {field} on {book_id} failed: {r.status} {r.text[:200]}")
    if r.content_type.startswith("application/json") and r.json().get("success") is False:
        raise RuntimeError(f"edit {field} on {book_id} failed: {r.text[:200]}")


def full_form_edit(c: CWA, book_id: int, changes: dict | None = None, identifiers: dict | None = None) -> None:
    """Round-trip /admin/book/<id>: load every field, apply changes, post back (multipart)."""
    if c.api5:
        api5.full_edit(c, book_id, changes, identifiers)
        return
    page = c.get(f"/admin/book/{book_id}", csrf=None)
    form = parse_form(page.text, "book_edit_frm")
    payload = form_payload(form.fields)
    payload.pop("detail_view", None)
    payload.update(changes or {})
    if identifiers is not None:
        current = {}
        for k in list(payload):
            m = re.match(r"identifier-type-(.+)", k)
            if m:
                current[payload[k].lower()] = m.group(1)
        for typ, val in identifiers.items():
            if typ in current:
                payload[f"identifier-val-{current[typ]}"] = val
            else:
                payload[f"identifier-type-new{typ}"] = typ
                payload[f"identifier-val-new{typ}"] = val
    r = c.post(f"/admin/book/{book_id}", data=payload, files={})
    # Without detail_view the server re-renders the edit page (200) with flash messages.
    if r.status != 302 and not any(m.startswith("success:") for m in flash_messages(r.text)):
        raise RuntimeError(f"full edit {book_id} failed: {r.status} {flash_messages(r.text)}")


def shelf_ids(c: CWA) -> dict[str, int]:
    """Shelf name -> id for the shelves the current user can see, from the sidebar HTML.

    Sidebar links look like: <a href="/shelf/1" title="Detective Fiction (0)">... (Public) ...</a>
    """
    if c.api5:
        return {s["name"]: s["id"] for s in api5.shelves(c)}
    if STOCK_TOOLS:  # its sidebar shortens long names
        return {name: sid for name, sid in app_sql("select name, id from shelf")}
    html = c.get("/", csrf=None).text
    out = {}
    for sid, title in re.findall(r'<a href="/shelf/(\d+)" title="([^"]*)"', html):
        name = re.sub(r"\s*\(\d+\)$", "", title).replace("&#39;", "'").replace("&amp;", "&")
        out[name] = int(sid)
    if not out:
        # CWA 3.x: no title attribute; the link text is "<name>[ (Public)] (<count>)" (English UI).
        for sid, inner in re.findall(r'<a href="/shelf/(\d+)">(.*?)</a>', html, re.S):
            text = re.sub(r"<[^>]+>", "", inner).strip()
            text = re.sub(r"\s*\(\d+\)$", "", text)
            text = re.sub(r"\s*\(Public\)$", "", text).replace("&#39;", "'").replace("&amp;", "&")
            out[text] = int(sid)
    return out


def shelf_members(c: CWA, shelf_id: int) -> set[int]:
    if c.api5:
        return api5.shelf_members(c, shelf_id)
    html = c.get(f"/shelf/{shelf_id}", csrf=None).text
    return {int(x) for x in re.findall(r'href="/book/(\d+)"', html)}


def ensure_shelves(c: CWA, owner: str, rows: list[dict], key_to_id: dict) -> None:
    for own, title, public, kobo, keys in SHELVES:
        if own != owner:
            continue
        ids = shelf_ids(c)
        if title not in ids:
            log(f"create shelf {title!r} ({owner})")
            if c.api5:
                api5.create_shelf(c, title, public, kobo)
        if title not in ids and not c.api5:
            form = {"csrf_token": c.csrf_token(), "title": title}
            if public:
                form["is_public"] = "on"
            if kobo:
                form["kobo_sync"] = "on"
            r = c.post("/shelf/create", data=form)
            if r.status != 302:
                raise RuntimeError(f"shelf create failed {r.status} {flash_messages(r.text)}")
        ids = shelf_ids(c)
        sid = ids[title]
        flag = app_sql(f"select kobo_sync from shelf where id={sid}")[0][0]
        if bool(flag) != kobo:
            log(f"set Kobo sync {kobo} on shelf {title!r}")
            form = {"csrf_token": c.csrf_token(), "title": title}
            if public:
                form["is_public"] = "on"
            if kobo:
                form["kobo_sync"] = "on"
            r = c.post(f"/shelf/edit/{sid}", data=form)
            if r.status != 302 or bool(app_sql(f"select kobo_sync from shelf where id={sid}")[0][0]) != kobo:
                raise RuntimeError(f"shelf edit failed {r.status} {flash_messages(r.text)}")
        # The shelf page hides archived books, so members are read from app.db as well.
        have = set(shelf_members(c, sid)) | {r[0] for r in app_sql(f"select book_id from book_shelf_link where shelf={sid}")}
        for k in keys:
            if key_to_id[k] not in have and c.api5:
                api5.add_to_shelf(c, sid, key_to_id[k])
            elif key_to_id[k] not in have:
                r = c.post(f"/shelf/add/{sid}/{key_to_id[k]}", headers={"X-Requested-With": "XMLHttpRequest"})
                if r.status == 400 and "already part of the shelf" in r.text:
                    continue  # e.g. archived books are hidden from the shelf HTML page
                if r.status not in (200, 204):
                    raise RuntimeError(f"shelf add failed {r.status} {r.text[:200]}")


def ensure_kobo(admin: CWA) -> None:
    """Kobo sync on server-wide (a setting that restarts the web server in-process) and
    "sync only selected shelves" for KOBO_SELECTED_SHELVES_USERS."""
    if not app_sql("select config_kobo_sync from settings")[0][0]:
        log("enable Kobo sync (the server restarts in-process)")
        if admin.api5:
            api5.patch_features(admin, {"kobo_sync": True})
    if not app_sql("select config_kobo_sync from settings")[0][0]:
        form = parse_form(admin.get("/admin/config", csrf=None).text)
        payload = form_payload(form.fields)
        for junk in ("query", "btn-upload", "btn-upload2"):
            payload.pop(junk, None)
        payload["config_kobo_sync"] = "on"
        try:
            admin.post("/admin/ajaxconfig", data=payload, headers={"X-Requested-With": "XMLHttpRequest"})
        except OSError:
            pass  # the restart can drop the connection
        t0 = time.time()
        while time.time() - t0 < 120:
            time.sleep(1)
            try:
                if admin.get("/login", csrf=None).status in (200, 302):
                    break
            except OSError:
                pass
        if not app_sql("select config_kobo_sync from settings")[0][0]:
            raise RuntimeError("Kobo sync did not turn on")
        admin.ensure_login()
    for name, uid, selected in app_sql("select name, id, kobo_only_shelves_sync from user"):
        want = name in KOBO_SELECTED_SHELVES_USERS
        if bool(selected) != want:
            log(f"Kobo: {name} syncs {'selected shelves' if want else 'the whole library'}")
            if admin.api5:
                api5.patch_user(admin, uid, {"kobo_only_shelves_sync": want})
                continue
            r = admin.post("/ajax/editlistusers/kobo_only_shelves_sync",
                           data={"pk": str(uid), "value": "true" if want else "false"},
                           headers={"X-Requested-With": "XMLHttpRequest"})
            if r.status != 200:
                raise RuntimeError(f"kobo_only_shelves_sync for {name} failed: {r.status} {r.text[:200]}")


def ensure_magic_shelf(c: CWA) -> None:
    if c.api5:
        have = api5.must(c.get("/api/v1/magic-shelves", csrf=None)).json()["items"]
        if MAGIC_SHELF["name"] not in [s["name"] for s in have]:
            log("create magic shelf")
            api5.must(c.post("/api/v1/magic-shelves", json_body=MAGIC_SHELF))
        return
    html = c.get("/", csrf=None).text
    if MAGIC_SHELF["name"] in html:
        return
    log("create magic shelf")
    r = c.post("/magicshelf", json_body=MAGIC_SHELF)
    if r.status == 404:
        log("no magic shelves on this server (CWA before 4.0): skipped")
        return
    if r.status != 200 or not r.json().get("success"):
        raise RuntimeError(f"magic shelf create failed: {r.status} {r.text[:200]}")


# ------------------------------------------------------------------ main
def main() -> None:
    from cwa import load_env
    env = load_env()
    fetch_books()
    admin = CWA.from_env("admin")
    wait_ready(admin)
    admin.ensure_login()

    if ensure_custom_columns(admin):
        restart_server(admin)
        admin.ensure_login()

    ensure_editor(admin, env)
    ensure_probe(admin, env)
    ensure_kobo(admin)
    if admin.api5:
        # One library for everybody, as on a server upgraded from CWA 4: with personal libraries (the
        # default of a fresh CWA 5 once it has two accounts) an account starts with its own books only.
        api5.must(admin.request("PATCH", "/api/v1/admin/libraries/settings", json_body={"personal": False}))

    # 1. books
    rows = all_rows(admin)
    queued = []
    for key, gid, variant, prefix, route in BOOKS:
        if find(rows, prefix):
            continue
        path = book_path(gid, variant)
        log(f"{route}: {os.path.basename(path)}")
        if route == "upload" or STOCK_TOOLS:
            upload_new(admin, path)
        else:
            ingest_copy(path)
        queued.append(prefix)
    if not find(rows, GETTYSBURG_TITLE):
        log("upload generated PDF: The Gettysburg Address")
        upload_new(admin, "", "gettysburg-address.pdf", gen.make_pdf(GETTYSBURG_TITLE, "Abraham Lincoln",
                                                                       gen.GETTYSBURG))
        queued.append(GETTYSBURG_TITLE)
    for key, title, _, _ in COMMA_AUTHOR_BOOKS:
        if not find(rows, title):
            log(f"upload generated EPUB: {title}")
            upload_new(admin, "", f"{key}.epub", gen.make_epub(
                title, "Colophon Seed", body="Generated test book: an author name contains a comma.",
                ident=f"urn:uuid:colophon-seed-{key}"))
            queued.append(title)
    rows = wait_for_titles(admin, [b[3] for b in BOOKS] + [GETTYSBURG_TITLE] + [b[1] for b in COMMA_AUTHOR_BOOKS])
    key_to_id = {k: find(rows, p)["id"] for k, _, _, p, _ in BOOKS}
    key_to_id["gettysburg"] = find(rows, GETTYSBURG_TITLE)["id"]
    for key, title, _, _ in COMMA_AUTHOR_BOOKS:
        key_to_id[key] = find(rows, title)["id"]
    log(f"library has {len(rows)} books")

    # 2. extra formats: TXT on Pride and Prejudice, PDF on Frankenstein, PDF-only Gettysburg
    pid = key_to_id["pride"]
    if "TXT" not in formats_of(pid):
        log("add TXT format to Pride and Prejudice")
        add_format(admin, pid, "pg1342.txt", open(os.path.join(BOOKS_DIR, "pg1342.txt"), "rb").read(), "TXT")
    fid = key_to_id["frankenstein"]
    if "PDF" not in formats_of(fid):
        log("add PDF format to Frankenstein")
        add_format(admin, fid, "frankenstein.pdf", gen.make_pdf(
            "Frankenstein; or, The Modern Prometheus", "Mary Wollstonecraft Shelley",
            ["Letter 1", "To Mrs. Saville, England.",
             "You will rejoice to hear that no disaster has accompanied the commencement",
             "of an enterprise which you have regarded with such evil forebodings."]), "PDF")
    gid = key_to_id["gettysburg"]
    gfmts = formats_of(gid)
    if "PDF" not in gfmts:
        log("add PDF format to Gettysburg Address")
        add_format(admin, gid, "gettysburg-address.pdf",
                   gen.make_pdf(GETTYSBURG_TITLE, "Abraham Lincoln", gen.GETTYSBURG), "PDF")
        gfmts = formats_of(gid)
    for fmt in sorted(gfmts - {"PDF"}):
        log(f"delete {fmt} from Gettysburg Address (PDF-only book)")
        if admin.api5:
            api5.delete_format(admin, gid, fmt)
            continue
        r = admin.post(f"/delete/{gid}/{fmt}", data={})
        if r.status not in (200, 302):
            raise RuntimeError(f"format delete failed {r.status}")

    # 3. single-field metadata
    for k, (series, idx) in SERIES.items():
        edit(admin, "series", key_to_id[k], series)
        edit(admin, "series_index", key_to_id[k], idx)
    for k, v in TAGS.items():
        edit(admin, "tags", key_to_id[k], v)
    for k, v in PUBLISHERS.items():
        edit(admin, "publishers", key_to_id[k], v)
    for k, v in LANGUAGES.items():
        edit(admin, "languages", key_to_id[k], v)

    # 4. full form: description, pubdate, identifiers. (Descriptions go through the full form because
    #    /ajax/editbooks/comments returns HTTP 500 on a book that has no description yet: CWA 4.0.8 bug.)
    for k in sorted(set(PUBDATES) | set(IDENTIFIERS) | set(DESCRIPTIONS)):
        changes = {"pubdate": PUBDATES[k]} if k in PUBDATES else {}
        if k in DESCRIPTIONS:
            changes["comments"] = DESCRIPTIONS[k]
        full_form_edit(admin, key_to_id[k], changes, IDENTIFIERS.get(k))

    # Ratings after the full form: the form renders whole stars only, so a form round trip
    # truncates 3.5 to 3.
    for k, v in RATINGS.items():
        try:
            edit(admin, "rating", key_to_id[k], v)
        except RuntimeError as error:
            # CWA 3.x has no single-field rating route ("400 Parameter not found"): use the edit form
            # (which may store a half star as a whole one: docs/COMPATIBILITY.md).
            if "Parameter not found" not in str(error):
                raise
            full_form_edit(admin, key_to_id[k], {"rating": v})

    # Books without covers. Gutenberg "noimages" EPUBs still carry a generated cover, so clear
    # has_cover the way the web UI does: cover_url ending in /static/generic_cover.svg.
    for k in NO_COVER:
        if row_of(admin, key_to_id[k])["has_cover"]:
            try:
                full_form_edit(admin, key_to_id[k], {"cover_url": admin.base + "/static/generic_cover.svg"})
            except RuntimeError as error:
                # CWA 3.x refuses cover URLs on localhost: clear the flag in metadata.db instead
                # (the matrix seed restarts the server afterwards, so CWA reads it again).
                if "local network" not in str(error):
                    raise
                log(f"clear has_cover on {k} in metadata.db (this CWA refuses a local cover URL)")
                docker("exec", "-u", "abc", CONTAINER, "python3", "-c",
                       "import sqlite3,sys;c=sqlite3.connect('/calibre-library/metadata.db');"
                       # calibre's update trigger names title_sort(); it only runs on a title change.
                       "c.create_function('title_sort',1,lambda t:t);"
                       "c.execute('update books set has_cover=0 where id=?',(int(sys.argv[1]),));c.commit()",
                       str(key_to_id[k]))

    # 5. custom column values
    cc = {label: cid for cid, label in library_sql("select id, label from custom_columns")}
    for k, vals in CUSTOM_VALUES.items():
        for label, v in vals.items():
            edit(admin, f"custom_column_{cc[label]}", key_to_id[k], v)

    # 6. Tags with commas. Calibre itself never stores a comma in a tag: on ingest it split the
    #    Gutenberg subject "Holmes, Sherlock (Fictitious character) -- Fiction" into two tags, and its
    #    Python API turns "," into ";" (kept below as an example). The CWA edit routes split on ",".
    #    To exercise the client's handling anyway, write one comma tag straight into metadata.db.
    hid = key_to_id["hound"]
    have = {r[0] for r in library_sql(
        f"select t.name from tags t join books_tags_link l on l.tag=t.id where l.book={hid}")}
    if "Holmes; Sherlock (Fictitious character)" not in have:
        log("add a tag through calibre's API (calibre converts ',' to ';')")
        code = ("from calibre.library import db\n"
                f"d=db('/calibre-library').new_api\nbid={hid}\n"
                "tags=list(d.field_for('tags',bid)); tags.append('Holmes, Sherlock (Fictitious character)')\n"
                "d.set_field('tags',{bid:tags})\n")
        calibre("calibre-debug", "-c", code)
    if "Holmes, Sherlock" not in have:
        log("insert comma-containing tag 'Holmes, Sherlock' directly into metadata.db (artificial)")
        sql = ("import sqlite3,sys;c=sqlite3.connect('/calibre-library/metadata.db');"
               "c.execute(\"insert or ignore into tags(name) values('Holmes, Sherlock')\");"
               "tid=c.execute(\"select id from tags where name='Holmes, Sherlock'\").fetchone()[0];"
               f"c.execute('insert or ignore into books_tags_link(book,tag) values(?,?)',({hid},tid));"
               "c.commit()")
        docker("exec", "-u", "abc", CONTAINER, "python3", "-c", sql)

    # 6b. comma authors: set through the single-field editor (idempotent; CWA stores "," as "|").
    for key, _, authors, tags in COMMA_AUTHOR_BOOKS:
        bid = key_to_id[key]
        want = [a.strip().replace(",", "|") for a in authors.split("&")]
        have = [r[0] for r in library_sql(
            f"select a.name from authors a join books_authors_link l on l.author=a.id where l.book={bid} "
            "order by l.id")]
        stale_sort = library_sql(f"select author_sort from books where id={bid}")[0][0] == "Seed, Colophon"
        if have != want or stale_sort:
            log(f"set authors on {key}: {authors}")
            # checkA=true: recompute the book's author sort, as the web UI does by default.
            edit(admin, "authors", bid, authors, {"checkA": "true"})
        edit(admin, "tags", bid, tags)

    # 7. read (admin); archived books only after the shelves (NextGen refuses to add an archived
    #    book to a shelf: 404 "not found in the visible global library")
    for k in READ_ADMIN:
        edit(admin, "read_status", key_to_id[k], "True")

    # 8. shelves
    ensure_shelves(admin, "admin", rows, key_to_id)
    for k in ARCHIVED_ADMIN:
        edit(admin, "is_archived", key_to_id[k], "True")
    if not STOCK_TOOLS:
        ensure_magic_shelf(admin)

    editor = CWA.from_env("editor")
    editor.ensure_login()
    for k in READ_EDITOR:
        edit(editor, "read_status", key_to_id[k], "True")
    ensure_shelves(editor, "editor", rows, key_to_id)

    with open(os.path.join(CACHE, "seed-book-ids.json"), "w") as fh:
        json.dump(key_to_id, fh, indent=2)
    log(f"done: {len(all_rows(admin))} books; ids in .cache/seed-book-ids.json")


if __name__ == "__main__":
    main()
