"""A large generated library on a disposable matrix server, for sync measurements (release plan 1.4).

    eval "$(MATRIX_INSTANCE=bench test-server/matrix.sh env v4.0.8)"
    mise exec -- python test-server/biglib.py load --count 20000        # adds books 0..19999
    mise exec -- python test-server/biglib.py load --start 20000 --count 30000   # grows it to 50,000
    mise exec -- python test-server/biglib.py users                     # the editor account (one admin login)

Books are minimal valid EPUB 2 files generated here (no downloads), deterministic from their
number, with varied metadata in the OPF so calibre stores it on import: title (some with a
leading article), one to three authors from a pool of about count/4, series with whole, decimal
and zero indexes, zero to six tags, publisher, language (mostly English), publication date,
rating (whole and half stars), ISBN, a short description, and a small PNG cover on most books.

The fastest legitimate route into a CWA library is calibre's own `calibredb add` inside the
container, run once over a folder: the files are streamed into the container as a tar (nothing is
written on the host), then added in one call with duplicate checks off, then CWA is restarted so
it rereads the library. The ingest folder would run CWA's per-book pipeline (one book at a time,
with conversions and metadata fetches); uploading through the web UI costs one request per book.

Refuses the everyday test server: it acts only on the container named by COLOPHON_CWA_CONTAINER,
which must carry the matrix label.
"""
from __future__ import annotations

import argparse
import io
import json
import os
import random
import subprocess
import sys
import tarfile
import time
import zipfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
sys.path.insert(0, os.path.dirname(__file__))
import gen  # noqa: E402

CONTAINER = os.environ.get("COLOPHON_CWA_CONTAINER", "")
STAGING = "/tmp/colophon-biglib"

ADJECTIVES = ["Silent", "Hidden", "Last", "Burning", "Broken", "Golden", "Northern", "Quiet", "Crimson",
              "Forgotten", "Distant", "Iron", "Glass", "Winter", "Summer", "Secret", "Wild", "Bright",
              "Lost", "Hollow", "Endless", "Pale", "Shattered", "Sleeping", "Wandering", "Bitter", "Sacred"]
NOUNS = ["River", "Garden", "Kingdom", "Harbor", "Mountain", "Library", "Station", "Orchard", "Empire",
         "Lighthouse", "Forest", "City", "Island", "Engine", "Mirror", "Archive", "Bridge", "Tower",
         "Desert", "Voyage", "Letter", "Promise", "Shadow", "Storm", "Machine", "Song", "Map", "Star"]
ARTICLES = ["The ", "A ", "An ", ""]
FIRST = ["Ada", "Ben", "Clara", "Dmitri", "Elena", "Farid", "Grace", "Hiro", "Ines", "Jonas", "Kara", "Liam",
         "Mira", "Noah", "Olga", "Pablo", "Quinn", "Rosa", "Sven", "Tara", "Umar", "Vera", "Wen", "Ximena",
         "Yusuf", "Zoe", "Amara", "Bruno", "Chloe", "Diego", "Esther", "Felix", "Greta", "Hugo", "Ivy", "Jun"]
LAST = ["Abbott", "Brennan", "Castillo", "Dahl", "Eriksen", "Fontaine", "Garcia", "Haddad", "Ivanova",
        "Jensen", "Kowalski", "Lindqvist", "Moreau", "Nakamura", "Okafor", "Petrov", "Quintero", "Rossi",
        "Schmidt", "Takahashi", "Underwood", "Varga", "Whitfield", "Xu", "Yilmaz", "Zimmerman", "Novak",
        "Oduya", "Park", "Reyes", "Silva", "Tanaka", "Weber", "Young", "Becker", "Carter", "Diaz"]
GENRES = ["Fiction", "Science fiction", "Fantasy", "Mystery", "Thriller", "Romance", "History", "Biography",
          "Poetry", "Drama", "Horror", "Travel", "Philosophy", "Adventure", "Humor", "Essays", "Children",
          "Young adult", "Short stories", "Classics", "War stories", "Detective and mystery stories"]
PLACES = ["England", "France", "Japan", "Mars (Planet)", "Africa", "London (England)", "New York (N.Y.)",
          "Russia", "Ocean", "Arctic regions", "Italy", "Germany", "Mexico", "India", "China", "Egypt"]
LANGUAGES = ["eng"] * 34 + ["fra", "fra", "deu", "deu", "spa", "spa", "ita", "jpn", "rus", "por", "nld"]
PUBLISHERS = [f"{a} {b}" for a in ["Harbor", "Lantern", "Meridian", "Northgate", "Owl", "Pillar", "Quill",
                                   "Riverside", "Stone", "Thistle", "Union", "Vale", "Willow", "Yarrow"]
              for b in ["Press", "Books", "House", "Editions", "Publishing", "& Sons"]]


def tag_pool() -> list[str]:
    tags = list(GENRES)
    tags += [f"{p} -- Fiction" for p in PLACES]
    tags += [f"{g} -- {p}" for g in GENRES[:10] for p in PLACES[:12]]
    tags += [f"Topic {i:03d}" for i in range(400)]
    return tags


TAGS = tag_pool()


def xml(s: str) -> str:
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;").replace('"', "&quot;")


def book_metadata(n: int, total_hint: int) -> dict:
    """Deterministic metadata for book number n."""
    r = random.Random(n * 7919 + 17)
    authors_pool = max(50, total_hint // 4)

    def author(k: int) -> str:
        return f"{FIRST[k % len(FIRST)]} {LAST[(k // len(FIRST)) % len(LAST)]}" + (
            f" {chr(65 + (k // (len(FIRST) * len(LAST))) % 26)}." if k >= len(FIRST) * len(LAST) else "")

    a0 = int(authors_pool * r.random() ** 2)  # some prolific authors, a long tail
    authors = [author(a0)]
    if r.random() < 0.06:
        authors.append(author(r.randrange(authors_pool)))
    if r.random() < 0.01:
        authors.append(author(r.randrange(authors_pool)))
    title = f"{r.choice(ARTICLES)}{r.choice(ADJECTIVES)} {r.choice(NOUNS)} {n:05d}"
    meta = {"title": title, "authors": authors, "lang": r.choice(LANGUAGES),
            "uuid": f"colophon-biglib-{n:06d}"}
    if r.random() < 0.25:
        s = r.randrange(max(10, total_hint // 12))
        meta["series"] = f"{ADJECTIVES[s % len(ADJECTIVES)]} {NOUNS[(s // len(ADJECTIVES)) % len(NOUNS)]} Saga {s}"
        idx = r.choice([0, 1, 2, 3, 4, 5, 6, 7, 1.5, 2.5, 10, 12])
        meta["series_index"] = idx
    meta["tags"] = r.sample(TAGS, r.choice([0, 1, 1, 2, 2, 3, 3, 4, 5, 6]))
    if r.random() < 0.7:
        meta["publisher"] = r.choice(PUBLISHERS)
    meta["pubdate"] = f"{r.randint(1800, 2025):04d}-{r.randint(1, 12):02d}-{r.randint(1, 28):02d}"
    if r.random() < 0.5:
        meta["rating"] = r.choice([2, 4, 6, 8, 10, 10, 8, 7, 9, 5, 3])
    if r.random() < 0.6:
        body = f"978{n:09d}"
        check = (10 - sum((1 if i % 2 == 0 else 3) * int(d) for i, d in enumerate(body)) % 10) % 10
        meta["isbn"] = body + str(check)
    if r.random() < 0.4:
        meta["description"] = f"<p>Generated book {n}. A {r.choice(ADJECTIVES).lower()} story about a " \
                              f"{r.choice(NOUNS).lower()}.</p>"
    meta["cover"] = r.random() < 0.9
    meta["cover_rgb"] = (r.randrange(256), r.randrange(256), r.randrange(256))
    return meta


def make_book(n: int, total_hint: int) -> bytes:
    m = book_metadata(n, total_hint)
    md = [f"<dc:title>{xml(m['title'])}</dc:title>"]
    md += [f'<dc:creator opf:role="aut">{xml(a)}</dc:creator>' for a in m["authors"]]
    md.append(f"<dc:language>{m['lang']}</dc:language>")
    md.append(f'<dc:identifier id="bookid">urn:uuid:{m["uuid"]}</dc:identifier>')
    if "isbn" in m:
        md.append(f'<dc:identifier opf:scheme="ISBN">{m["isbn"]}</dc:identifier>')
    md += [f"<dc:subject>{xml(t)}</dc:subject>" for t in m["tags"]]
    if "publisher" in m:
        md.append(f"<dc:publisher>{xml(m['publisher'])}</dc:publisher>")
    md.append(f"<dc:date>{m['pubdate']}</dc:date>")
    if "description" in m:
        md.append(f"<dc:description>{xml(m['description'])}</dc:description>")
    if "series" in m:
        md.append(f'<meta name="calibre:series" content="{xml(m["series"])}"/>')
        md.append(f'<meta name="calibre:series_index" content="{m["series_index"]}"/>')
    if "rating" in m:
        md.append(f'<meta name="calibre:rating" content="{m["rating"]}"/>')
    manifest = ['<item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>',
                '<item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>']
    if m["cover"]:
        md.append('<meta name="cover" content="cover"/>')
        manifest.append('<item id="cover" href="cover.png" media-type="image/png"/>')
    opf = ('<?xml version="1.0" encoding="utf-8"?>\n'
           '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">\n'
           '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">\n'
           + "\n".join(md) + "\n</metadata>\n<manifest>" + "".join(manifest) + "</manifest>\n"
           '<spine toc="ncx"><itemref idref="c1"/></spine>\n</package>')
    ncx = ('<?xml version="1.0" encoding="utf-8"?>\n<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
           f'<head><meta name="dtb:uid" content="urn:uuid:{m["uuid"]}"/></head><docTitle><text>{xml(m["title"])}</text>'
           '</docTitle><navMap><navPoint id="n1" playOrder="1"><navLabel><text>Start</text></navLabel>'
           '<content src="c1.xhtml"/></navPoint></navMap></ncx>')
    xhtml = ('<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head>'
             f'<title>{xml(m["title"])}</title></head><body><h1>{xml(m["title"])}</h1><p>Book {n}.</p></body></html>')
    container = ('<?xml version="1.0"?>\n<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
                 '<rootfiles><rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles>'
                 '</container>')
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", compress_type=zipfile.ZIP_STORED)
        z.writestr("META-INF/container.xml", container, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("content.opf", opf, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("toc.ncx", ncx, compress_type=zipfile.ZIP_DEFLATED)
        z.writestr("c1.xhtml", xhtml, compress_type=zipfile.ZIP_DEFLATED)
        if m["cover"]:
            z.writestr("cover.png", gen.make_png(60, 90, m["cover_rgb"]), compress_type=zipfile.ZIP_STORED)
    return buf.getvalue()


# Runs inside the container under calibre-debug: adds the staged books through calibre's library
# API in batches (one transaction each), with the metadata given directly instead of being read
# back out of every file. argv: folder with manifest.jsonl and the EPUB files.
API_ADD = r"""
import json, os, sys, time
from calibre.library import db as open_db
from calibre.ebooks.metadata.book.base import Metadata
from calibre.utils.date import parse_date
folder = sys.argv[-1]
cache = open_db('/calibre-library').new_api
rows = [json.loads(l) for l in open(os.path.join(folder, 'manifest.jsonl'))]
t0 = time.time()
for start in range(0, len(rows), 500):
    batch = []
    covers = {}
    for m in rows[start:start + 500]:
        mi = Metadata(m['title'], m['authors'])
        mi.languages = [m['lang']]
        mi.tags = m['tags']
        mi.publisher = m.get('publisher')
        mi.pubdate = parse_date(m['pubdate'])
        if 'series' in m:
            mi.series = m['series']; mi.series_index = float(m['series_index'])
        if 'rating' in m:
            mi.rating = m['rating']
        if 'isbn' in m:
            mi.isbn = m['isbn']
        if 'description' in m:
            mi.comments = m['description']
        batch.append((mi, {'EPUB': os.path.join(folder, m['file'])}))
    ids, dups = cache.add_books(batch, add_duplicates=True, run_hooks=False)
    for book_id, m in zip(ids, rows[start:start + 500]):
        if m.get('cover_file'):
            covers[book_id] = open(os.path.join(folder, m['cover_file']), 'rb').read()
    if covers:
        cache.set_cover(covers)
    print('added %d (%.0f s)' % (start + len(batch), time.time() - t0), flush=True)
# calibre 8's background page counter can still be reading a deleted temporary copy when the
# interpreter shuts down, which crashes calibre-debug after every book was committed. Close the
# library and leave without the interpreter's shutdown.
cache.close()
print('[all added]', flush=True)
os._exit(0)
"""


def require_matrix_container() -> None:
    if not CONTAINER or CONTAINER == "colophon-cwa-test":
        raise SystemExit("Set COLOPHON_CWA_CONTAINER to a matrix server (eval \"$(test-server/matrix.sh env <tag>)\").")
    label = subprocess.run(["docker", "inspect", "--format", '{{index .Config.Labels "com.jackabee.colophon"}}',
                            CONTAINER], capture_output=True, text=True).stdout.strip()
    if label != "cwa-matrix":
        raise SystemExit(f"Refusing: {CONTAINER} is not labelled com.jackabee.colophon=cwa-matrix.")


def load(start: int, count: int, total_hint: int, chunk: int, method: str = "api") -> None:
    require_matrix_container()
    t0 = time.time()
    done = 0
    while done < count:
        n0 = start + done
        k = min(chunk, count - done)
        folder = f"{STAGING}/{n0:06d}"
        tg = time.time()
        proc = subprocess.Popen(["docker", "exec", "-i", "-u", "abc", CONTAINER, "sh", "-c",
                                 f"mkdir -p {folder} && tar -x -C {folder}"], stdin=subprocess.PIPE)
        def add(tar: tarfile.TarFile, name: str, data: bytes) -> None:
            info = tarfile.TarInfo(name)
            info.size = len(data)
            info.mtime = int(time.time()) - 3600  # in the past: tar warns about future times
            tar.addfile(info, io.BytesIO(data))

        with tarfile.open(fileobj=proc.stdin, mode="w|") as tar:
            manifest = []
            for n in range(n0, n0 + k):
                add(tar, f"book-{n:06d}.epub", make_book(n, total_hint))
                if method == "api":
                    m = book_metadata(n, total_hint)
                    m["file"] = f"book-{n:06d}.epub"
                    if m.pop("cover"):
                        m["cover_file"] = f"cover-{n:06d}.png"
                        add(tar, m["cover_file"], gen.make_png(60, 90, m["cover_rgb"]))
                    m.pop("cover_rgb")
                    manifest.append(json.dumps(m))
            if method == "api":
                add(tar, "manifest.jsonl", ("\n".join(manifest) + "\n").encode())
                add(tar, "add.py", API_ADD.encode())
        proc.stdin.close()
        if proc.wait() != 0:
            raise SystemExit("copying books into the container failed")
        ta = time.time()
        if method == "api":
            r = subprocess.run(["docker", "exec", "-u", "abc", "-e", "CALIBRE_CONFIG_DIRECTORY=/tmp/calibre-config", CONTAINER, "calibre-debug", f"{folder}/add.py", "--", folder],
                               capture_output=True, text=True)
        else:
            r = subprocess.run(["docker", "exec", "-u", "abc", CONTAINER, "calibredb", "add", "--library-path=/calibre-library",
                                "-d", "-r", folder], capture_output=True, text=True)
        if r.returncode != 0 and not (method == "api" and "[all added]" in r.stdout):
            raise SystemExit(f"adding books failed: {r.stdout[-1000:]} {r.stderr[-2000:]}")
        subprocess.run(["docker", "exec", "-u", "abc", CONTAINER, "rm", "-rf", folder], check=True)
        done += k
        print(f"[biglib] books {n0}..{n0 + k - 1}: generate+copy {ta - tg:.1f} s, {method} add {time.time() - ta:.1f} s "
              f"({done}/{count}, {time.time() - t0:.0f} s so far)", flush=True)
    print(f"[biglib] added {count} books in {time.time() - t0:.0f} s; restarting {CONTAINER} so CWA rereads the library",
          flush=True)
    subprocess.run(["docker", "restart", "-t", "45", CONTAINER], check=True, capture_output=True)


def users() -> None:
    from cwa import CWA, load_env
    from seed import ensure_editor, ensure_probe, wait_ready
    env = load_env()
    admin = CWA.from_env("admin")
    wait_ready(admin)
    admin.ensure_login()
    ensure_editor(admin, env)
    ensure_probe(admin, env)


def change(add: int, edit_count: int) -> None:
    """A handful of server-side changes between two syncs, made the way a user would (through
    CWA, no restart): `add` new books uploaded, and the titles of `edit_count` old books edited."""
    require_matrix_container()
    from cwa import CWA
    from seed import all_rows, edit, upload_new, wait_for_titles
    admin = CWA.from_env("admin")
    admin.ensure_login()
    stamp = time.strftime("%H%M%S")
    titles = []
    for k in range(add):
        title = f"Bench Change {stamp} {k}"
        upload_new(admin, "", f"bench-change-{stamp}-{k}.epub",
                   gen.make_epub(title, "Bench Changer", ident=f"urn:uuid:colophon-bench-{stamp}-{k}"))
        titles.append(title)
    if titles:
        wait_for_titles(admin, titles, timeout=600)
    rows = all_rows(admin)
    old = sorted((r for r in rows if not r["title"].startswith("Bench Change")), key=lambda r: r["id"])[:edit_count]
    for r in old:
        edit(admin, "title", r["id"], r["title"] + " (edited)")
    print(f"[biglib] added {len(titles)} books, edited the titles of books {[r['id'] for r in old]}", flush=True)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    lp = sub.add_parser("load")
    lp.add_argument("--start", type=int, default=0)
    lp.add_argument("--count", type=int, required=True)
    lp.add_argument("--total-hint", type=int, default=50000, help="library size the pools are scaled for")
    lp.add_argument("--chunk", type=int, default=5000, help="books per add call")
    lp.add_argument("--method", choices=["api", "calibredb"], default="api",
                    help="api: calibre's library API in batches (fast); calibredb: `calibredb add -r` (reads each file)")
    sub.add_parser("users")
    cp = sub.add_parser("change", help="upload a few books and edit a few titles (between two syncs)")
    cp.add_argument("--add", type=int, default=5)
    cp.add_argument("--edit", type=int, default=3)
    sp = sub.add_parser("sample")
    sp.add_argument("n", type=int)
    a = p.parse_args()
    if a.cmd == "load":
        load(a.start, a.count, a.total_hint, a.chunk, a.method)
    elif a.cmd == "users":
        users()
    elif a.cmd == "change":
        change(a.add, a.edit)
    elif a.cmd == "sample":
        print(book_metadata(a.n, 50000))


if __name__ == "__main__":
    main()
