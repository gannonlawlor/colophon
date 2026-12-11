"""Records the library-shapes answers (test-server/shapes.py) into Fixtures/cwa-4.0.8/shapes/,
for the parser tests (Packages/CWAClient/Tests/CWAClientTests/LibraryShapesTests.swift).

    eval "$(MATRIX_INSTANCE=shapes MATRIX_PORT=18143 test-server/matrix.sh env v4.0.8)"
    mise exec -- python test-server/record_shapes_fixtures.py

Run it after `shapes.py seed`, with anonymous browsing off; then `shapes.py anon on` and
`record_shapes_fixtures.py anon`, which records what requests without a session get. Uses the editor's stored session (one
login at most) and the restricted account's (one login at most). Nothing is written to the
server. Book ids differ from server to server; the tests find books by uuid.
"""
from __future__ import annotations

import base64
import json
import os
import sys
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
sys.path.insert(0, os.path.dirname(__file__))
from biglib import require_matrix_container  # noqa: E402
from cwa import CWA, REPO, load_env  # noqa: E402
from shapes import ACCOUNTS  # noqa: E402

OUT = os.path.join(REPO, "Fixtures", "cwa-4.0.8", "shapes")
DETAIL_KEYS = ["punct-0", "punct-2", "script-ja", "script-ar", "script-nfd", "comic-cbz", "comic-cbr", "pdf-only",
               "no-author", "long-title", "many-formats", "comma-000"]
DOWNLOADS = [("script-ja", "epub"), ("script-ar", "epub"), ("long-title", "epub"), ("comic-cbz", "cbz"),
             ("comic-cbr", "cbr"), ("punct-0", "epub")]


def write(name: str, data: bytes | str) -> None:
    os.makedirs(OUT, exist_ok=True)
    with open(os.path.join(OUT, name), "wb") as fh:
        fh.write(data.encode() if isinstance(data, str) else data)
    print(f"[record] {name}")


def basic(path: str, user: str, password: str) -> tuple[int, dict, bytes]:
    env = load_env()
    req = urllib.request.Request(env["CWA_URL"].rstrip("/") + path, headers={
        "Authorization": "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.status, {k.lower(): v for k, v in r.headers.items()}, r.read()
    except urllib.error.HTTPError as e:
        return e.code, {k.lower(): v for k, v in e.headers.items()}, e.read()


def main() -> None:
    require_matrix_container()
    env = load_env()
    editor = CWA.from_env("editor")
    editor.ensure_login()
    rows = editor.get("/ajax/listbooks", params={"offset": 0, "limit": 500}).json()["rows"]
    shape_rows = [r for r in rows if r["uuid"].startswith("colophon-shape-")
                  and not (r["uuid"].startswith("colophon-shape-comma-") and r["uuid"] > "colophon-shape-comma-004")]
    by_uuid = {r["uuid"]: r for r in shape_rows}
    write("listbooks.json", json.dumps({"total": len(shape_rows), "totalNotFiltered": len(shape_rows), "rows": shape_rows},
                                       ensure_ascii=False, indent=1))
    status, _, body = basic("/opds/new", env["CWA_EDITOR_USER"], env["CWA_EDITOR_PASSWORD"])
    assert status == 200, status
    write("opds_new.xml", body)
    details = {}
    for key in DETAIL_KEYS:
        status, _, body = basic(f"/ajax/book/colophon-shape-{key}", env["CWA_EDITOR_USER"], env["CWA_EDITOR_PASSWORD"])
        details[key] = json.loads(body) if status == 200 else {"status": status}
    write("ajax_book.json", json.dumps(details, ensure_ascii=False, indent=1))
    names = {}
    for key, fmt in DOWNLOADS:
        book = by_uuid[f"colophon-shape-{key}"]
        r = editor.get(f"/download/{book['id']}/{fmt}")
        names[key] = {"status": r.status, "content-type": r.headers.get("content-type"),
                      "content-disposition": r.headers.get("content-disposition"), "bytes": len(r.body)}
    write("download_headers.json", json.dumps(names, ensure_ascii=False, indent=1))
    custom = by_uuid["colophon-shape-custom"]
    form = editor.get(f"/admin/book/{custom['id']}")
    assert form.status == 200, form.status
    write("editform_custom.html", form.body)
    editor.save_jar()

    accounts = json.load(open(ACCOUNTS))
    restricted = CWA(env["CWA_URL"], accounts["restricted"]["user"], accounts["restricted"]["password"])
    restricted.ensure_login()
    seen = restricted.get("/ajax/listbooks", params={"offset": 0, "limit": 500}).json()
    hidden = [r["uuid"] for r in seen["rows"] if r["uuid"].startswith("colophon-shape-restricted")]
    probe = by_uuid["colophon-shape-pdf-only"]
    download = restricted.get(f"/download/{probe['id']}/pdf")
    status, _, body = basic("/ajax/book/colophon-shape-restricted-1", accounts["restricted"]["user"],
                            accounts["restricted"]["password"])
    me = restricted.get("/me")
    book_page = restricted.get(f"/book/{probe['id']}")
    write("restricted_book.html", book_page.body)
    write("restricted.json", json.dumps({
        "listbooksTotal": seen["total"], "editorTotal": len(rows), "hiddenBooksListed": hidden,
        "downloadStatus": download.status, "downloadLocation": download.location,
        "hiddenBookDetailsStatus": status, "hiddenBookDetailsBody": body.decode(errors="replace")[:200],
    }, indent=1))
    write("restricted_me.html", me.body)
    restricted.save_jar()


def anon() -> None:
    """With anonymous browsing on: what each sync route answers without a session, with a stale
    session cookie and with a wrong Basic password, and the sign-in page."""
    require_matrix_container()
    env = load_env()
    base = env["CWA_URL"].rstrip("/")

    def status(path: str, headers: dict) -> int:
        req = urllib.request.Request(base + path, headers=headers)
        opener = urllib.request.build_opener(NoRedirect())
        try:
            with opener.open(req, timeout=60) as r:
                return r.status
        except urllib.error.HTTPError as e:
            return e.code

    wrong = "Basic " + base64.b64encode(f"{env['CWA_EDITOR_USER']}:wrong".encode()).decode()
    table = {}
    for path in ["/ajax/listbooks?limit=1", "/opds/new", "/ajax/book/colophon-shape-pdf-only", "/me",
                 "/download/1/epub", "/"]:
        table[path] = {"none": status(path, {}), "staleCookie": status(path, {"Cookie": "session=stale"}),
                       "wrongBasic": status(path, {"Authorization": wrong})}
    write("anon_on_status.json", json.dumps(table, indent=1))
    req = urllib.request.Request(base + "/login")
    with urllib.request.urlopen(req, timeout=60) as r:
        write("login_anon_on.html", r.read())


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


if __name__ == "__main__":
    anon() if sys.argv[1:] == ["anon"] else main()
