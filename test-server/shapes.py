"""Library shapes (release plan 1.5): the unusual libraries other people have, seeded on a
disposable matrix server so each case is reproducible. Results: docs/COMPATIBILITY.md
"Library shapes".

    eval "$(MATRIX_INSTANCE=shapes MATRIX_PORT=18143 test-server/matrix.sh env v4.0.8)"
    test-server/matrix.sh up v4.0.8 && test-server/matrix.sh seed v4.0.8    # the usual seed first
    mise exec -- python test-server/shapes.py seed        # adds the shapes below, restarts CWA
    mise exec -- python test-server/shapes.py anon on     # anonymous browsing on (restarts CWA)
    mise exec -- python test-server/shapes.py anon off
    mise exec -- python test-server/shapes.py accounts    # prints the restricted account's env lines

What it adds (every book's uuid starts with "colophon-shape-", so the cases can be found):

- 300 books whose tags contain commas ("Fiction, Historical"), next to plain tags that equal a
  fragment of them ("Fiction");
- authors and series with unusual punctuation (apostrophes, a comma inside a name, particles,
  a one-word name, quotes, slashes, colons, a leading ellipsis or inverted question mark);
- the two custom column types the usual seed lacks: series-like (`#shelfseries`) and composite
  (`#summary`, a template), with values; the usual seed has the other nine types;
- comics: a CBZ-only book (a real ZIP of PNG pages with ComicInfo.xml) and a CBR-only book (a
  ZIP named .cbr, as many CBR files in the wild are; no RAR tool in the container);
- non-Latin titles and authors: Japanese, Chinese, Korean, Russian, Greek, Arabic and Hebrew
  (right to left), and the same accented title composed (NFC) and decomposed (NFD);
- a restricted account ("restricted"): viewer role only (no download, edit, upload or delete),
  and the tag "Shape Restricted" denied, on two books;
- a book with no cover, a book with no author, a 593-character title, a book with ten
  formats, and a book with a 300 KB description.

Refuses the everyday test server: acts only on the container in COLOPHON_CWA_CONTAINER, which
must carry the matrix label. The restricted account's password is generated here and kept in
the server's cache directory (untracked), never in the repository.
"""
from __future__ import annotations

import argparse
import io
import json
import os
import secrets
import subprocess
import sys
import tarfile
import time
import unicodedata
import zipfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
sys.path.insert(0, os.path.dirname(__file__))
import gen  # noqa: E402
from biglib import require_matrix_container  # noqa: E402
from cwa import CACHE, CONTAINER, CWA  # noqa: E402

STAGING = "/tmp/colophon-shapes"
RESTRICTED_TAG = "Shape Restricted"
ACCOUNTS = os.path.join(CACHE, "shapes-accounts.json")

COMMA_TAGS = ["Fiction, Historical", "Science fiction, Hard", "History, Modern", "Art, Design, Architecture",
              "Cookery, French", "Fiction", "Historical"]

PUNCTUATION = [  # title, authors, series, series index
    ("...And Then the Rain", ["O'Brien, Flann"], "The Wheel / Time: Part (One)", 1.5),
    ("¿Quién Soy?", ["Saint-Exupéry, Antoine de"], "Ännchen's \"Quoted\" Series", 0),
    ("'Salem Revisited", ["J. R. R. Tolkien", "bell hooks"], "#1 Ladies' Series", 100),
    ("1984 & After", ["Ngũgĩ wa Thiong'o"], None, None),
    ("Prince: A Life", ["Prince"], None, None),
]

NON_LATIN = [  # key, title, author, language
    ("ja", "吾輩は猫である", "夏目漱石", "jpn"),
    ("zh", "红楼梦", "曹雪芹", "zho"),
    ("ko", "채식주의자", "한강", "kor"),
    ("ru", "Война и мир", "Лев Толстой", "rus"),
    ("el", "Ιλιάδα", "Όμηρος", "ell"),
    ("ar", "ألف ليلة وليلة", "نجيب محفوظ", "ara"),
    ("he", "סיפור פשוט", "ש״י עגנון", "heb"),
    ("nfc", "Café Zoë", "Zoë Ünal", "fra"),
    ("nfd", "Café Zoë Decomposed", "Zoë Ünal", "fra"),
]

LONG_TITLE = ("The Extraordinarily Long and Winding Title of a Book That Goes On " * 9).strip()[:600]
HUGE_DESCRIPTION = "<p>" + "</p><p>".join(f"Paragraph {i}: " + "A long description of nothing in particular. " * 10
                                           for i in range(640)) + "</p>"
MANY_FORMATS = ["EPUB", "PDF", "TXT", "HTML", "RTF", "FB2", "DOCX", "CBZ", "MOBI", "AZW3"]


def cbz(title: str, pages: int = 3) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr("ComicInfo.xml", f'<?xml version="1.0"?><ComicInfo><Title>{title}</Title><Writer>Shape Artist</Writer>'
                                    f"<PageCount>{pages}</PageCount></ComicInfo>")
        for p in range(pages):
            z.writestr(f"page{p + 1:03d}.png", gen.make_png(200, 300, (40 * p % 256, 90, 160)), compress_type=zipfile.ZIP_STORED)
    return buf.getvalue()


def format_bytes(fmt: str, title: str) -> bytes:
    if fmt == "EPUB":
        return gen.make_epub(title, "Shape Author", body="A book with many formats.")
    if fmt == "PDF":
        return gen.make_pdf(title, "Shape Author", ["A book with many formats."])
    if fmt in ("CBZ", "CBR", "DOCX"):
        return cbz(title, 1)
    if fmt == "HTML":
        return f"<html><body><h1>{title}</h1></body></html>".encode()
    if fmt == "RTF":
        return b"{\\rtf1\\ansi " + title.encode("ascii", "replace") + b"}"
    if fmt == "FB2":
        return (f'<?xml version="1.0" encoding="utf-8"?><FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">'
                f"<description><title-info><book-title>{title}</book-title></title-info></description>"
                "<body><section><p>Text.</p></section></body></FictionBook>").encode()
    return f"{title} ({fmt} placeholder bytes)".encode()


def books() -> list[dict]:
    """Every shape book: metadata plus the files to add (format → staged file name)."""
    out: list[dict] = []

    def book(key: str, title: str, authors: list[str], formats: dict[str, bytes] | None = None, **meta) -> None:
        files = formats if formats is not None else {"EPUB": gen.make_epub(title, authors[0] if authors else "", body=key)}
        out.append({"key": key, "title": title, "authors": authors, "files": files,
                    "uuid": f"colophon-shape-{key}", **meta})

    for n in range(300):
        tags = [COMMA_TAGS[n % 5], COMMA_TAGS[(n * 7 + 2) % len(COMMA_TAGS)]]
        book(f"comma-{n:03d}", f"Comma Tag Book {n:03d}", ["Shape Author"], tags=sorted(set(tags)))
    for i, (title, authors, series, index) in enumerate(PUNCTUATION):
        book(f"punct-{i}", title, authors, series=series, series_index=index, tags=["Shape Punctuation"])
    for key, title, author, lang in NON_LATIN:
        book(f"script-{key}", title, [author], lang=lang, tags=["Shape Script"])
    book("comic-cbz", "Shape Comic CBZ", ["Shape Artist"], {"CBZ": cbz("Shape Comic CBZ")}, tags=["Comics"], cover=True)
    book("comic-cbr", "Shape Comic CBR", ["Shape Artist"], {"CBR": cbz("Shape Comic CBR")}, tags=["Comics"])
    book("pdf-only", "Shape PDF Only", ["Shape Author"], {"PDF": gen.make_pdf("Shape PDF Only", "Shape Author", ["Page."])})
    book("no-cover", "Shape No Cover", ["Shape Author"])
    book("no-author", "Shape No Author", [])
    book("long-title", LONG_TITLE, ["Shape Author"])
    book("many-formats", "Shape Many Formats", ["Shape Author"],
         {fmt: format_bytes(fmt, "Shape Many Formats") for fmt in MANY_FORMATS})
    book("huge-description", "Shape Huge Description", ["Shape Author"], description=HUGE_DESCRIPTION)
    book("restricted-1", "Shape Hidden From Restricted 1", ["Shape Author"], tags=[RESTRICTED_TAG])
    book("restricted-2", "Shape Hidden From Restricted 2", ["Shape Author"], tags=[RESTRICTED_TAG, "Fiction"])
    book("custom", "Shape Custom Columns", ["Shape Author"], custom={"#shelfseries": ("Side Stories", 2.5)})
    return out


# Runs inside the container under calibre-debug: adds the staged books through calibre's API.
API_ADD = r"""
import json, os, sys
from calibre.library import db as open_db
from calibre.ebooks.metadata.book.base import Metadata
folder = sys.argv[-1]
cache = open_db('/calibre-library').new_api
rows = [json.loads(l) for l in open(os.path.join(folder, 'manifest.jsonl'))]
have = {cache.field_for('uuid', i): i for i in cache.all_book_ids()}
fields = cache.field_metadata
for label, name, dtype, display in [('shelfseries', 'Shelf Series', 'series', {}),
                                    ('summary', 'Summary', 'composite', {'composite_template': '{title} by {authors}',
                                                                          'composite_sort': 'text', 'make_category': False,
                                                                          'contains_html': False, 'use_decorations': False})]:
    if '#' + label not in fields.custom_field_keys():
        cache.create_custom_column(label, name, dtype, False, display=display)
        print('added column #' + label, flush=True)
        created = True
if 'created' in dir():
    cache.close()  # a new custom column is usable only after the library is opened again
    cache = open_db('/calibre-library').new_api
added = 0
for m in rows:
    if m['uuid'] in have:
        continue
    mi = Metadata(m['title'], m['authors'] or [])
    mi.uuid = m['uuid']
    mi.languages = [m.get('lang', 'eng')]
    mi.tags = m.get('tags', [])
    if m.get('series'):
        mi.series = m['series']; mi.series_index = float(m['series_index'])
    if m.get('description'):
        mi.comments = m['description']
    files = {fmt: os.path.join(folder, name) for fmt, name in m['files'].items()}
    ids, _ = cache.add_books([(mi, files)], add_duplicates=True, run_hooks=False)
    book_id = ids[0]
    cache.set_field('uuid', {book_id: m['uuid']})
    if not m['authors']:
        cache.set_field('authors', {book_id: []})
    if m.get('cover_file'):
        cache.set_cover({book_id: open(os.path.join(folder, m['cover_file']), 'rb').read()})
    for key, value in (m.get('custom') or {}).items():
        if isinstance(value, list):
            cache.set_field(key, {book_id: value[0]})
            cache.set_field(key + '_index', {book_id: value[1]})
        else:
            cache.set_field(key, {book_id: value})
    added += 1
print('added %d shape books' % added, flush=True)
"""


def docker(*args: str, stdin: bytes | None = None) -> str:
    r = subprocess.run(["docker", *args], input=stdin, capture_output=True)
    if r.returncode != 0:
        raise SystemExit(f"docker {' '.join(args[:3])} failed: {r.stdout.decode()[-800:]} {r.stderr.decode()[-1500:]}")
    return r.stdout.decode()


def restart() -> None:
    docker("restart", "-t", "45", CONTAINER)
    admin = CWA.from_env("admin")
    from seed import wait_ready
    wait_ready(admin)


def stage_and_add(items: list[dict]) -> None:
    folder = f"{STAGING}/{int(time.time())}"
    buf = io.BytesIO()
    manifest = []
    with tarfile.open(fileobj=buf, mode="w") as tar:
        def add(name: str, data: bytes) -> None:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mtime = int(time.time()) - 3600
            tar.addfile(info, io.BytesIO(data))
        for b in items:
            names = {}
            for fmt, data in b["files"].items():
                name = f"{b['key']}.{fmt.lower()}"
                add(name, data)
                names[fmt] = name
            row = {k: v for k, v in b.items() if k not in ("files", "cover")}
            row["files"] = names
            if b.get("cover"):
                row["cover_file"] = f"{b['key']}-cover.png"
                add(row["cover_file"], gen.make_png(300, 450, (200, 60, 40)))
            manifest.append(json.dumps(row, ensure_ascii=False))
        add("manifest.jsonl", ("\n".join(manifest) + "\n").encode())
        add("add.py", API_ADD.encode())
    docker("exec", "-i", "-u", "abc", CONTAINER, "sh", "-c", f"mkdir -p {folder} && tar -x -C {folder}", stdin=buf.getvalue())
    print(docker("exec", "-u", "abc", "-e", "CALIBRE_CONFIG_DIRECTORY=/tmp/calibre-config", CONTAINER,
                 "calibre-debug", f"{folder}/add.py", "--", folder).strip())
    docker("exec", "-u", "abc", CONTAINER, "rm", "-rf", folder)


def app_db(sql: str, *params: str) -> None:
    code = ("import sqlite3,sys;c=sqlite3.connect('/config/app.db');c.execute(sys.argv[1],sys.argv[2:]);c.commit()")
    docker("exec", "-u", "abc", CONTAINER, "python3", "-c", code, sql, *params)


def ensure_restricted() -> dict:
    accounts = {}
    if os.path.exists(ACCOUNTS):
        accounts = json.load(open(ACCOUNTS))
    if "restricted" not in accounts:
        accounts["restricted"] = {"user": "restricted", "password": "Sh4pe-" + secrets.token_urlsafe(12)}
        os.makedirs(CACHE, exist_ok=True)
        with open(ACCOUNTS, "w") as fh:
            json.dump(accounts, fh)
        os.chmod(ACCOUNTS, 0o600)
    from seed import ensure_user
    admin = CWA.from_env("admin")
    admin.ensure_login()
    ensure_user(admin, "restricted", "restricted@example.invalid", accounts["restricted"]["password"], [])
    # Viewer only (no download, upload, edit, delete, shelf edit), the shapes tag denied, and the
    # sidebar sections CWA gives a new account by default (the form above leaves them all off).
    app_db("update user set role = 256, denied_tags = ?, sidebar_view = (select config_default_show from settings) "
           "where name = 'restricted'", RESTRICTED_TAG)
    return accounts


def comma_tags() -> None:
    """Calibre's own API stores a comma in a tag name as a semicolon ("Fiction; Historical");
    commas get into tag names through CWA's web editor, which does not. Rename them the way the
    web editor would have stored them."""
    pairs = [(t.replace(", ", "; "), t) for t in COMMA_TAGS if "," in t]
    code = ("import sqlite3,sys,json;c=sqlite3.connect('/calibre-library/metadata.db');"
            "[c.execute('update tags set name=? where name=?',(new,old)) for old,new in json.loads(sys.argv[1])];c.commit()")
    docker("exec", "-u", "abc", CONTAINER, "python3", "-c", code, json.dumps(pairs))
    print(f"[shapes] comma tags: {', '.join(t for _, t in pairs)}", flush=True)


def seed() -> None:
    require_matrix_container()
    items = books()
    stage_and_add(items)
    comma_tags()
    ensure_restricted()
    restart()
    print("[shapes] seeded; CWA restarted", flush=True)


def anon(on: bool) -> None:
    require_matrix_container()
    app_db("update settings set config_anonbrowse = ?", "1" if on else "0")
    restart()
    print(f"[shapes] anonymous browsing {'on' if on else 'off'}", flush=True)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("seed")
    ap = sub.add_parser("anon")
    ap.add_argument("state", choices=["on", "off"])
    sub.add_parser("accounts")
    a = p.parse_args()
    if a.cmd == "seed":
        seed()
    elif a.cmd == "anon":
        anon(a.state == "on")
    elif a.cmd == "accounts":
        accounts = json.load(open(ACCOUNTS))
        print(f"export CWA_CONTRACT_RESTRICTED_USER={accounts['restricted']['user']}")
        print(f"export CWA_CONTRACT_RESTRICTED_PASSWORD={accounts['restricted']['password']}")


if __name__ == "__main__":
    main()
