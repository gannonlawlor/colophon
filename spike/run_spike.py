"""Phase 0 API spike against the local CWA v4.0.8 test server.

Usage:  mise exec -- python spike/run_spike.py [section ...]
        (no sections = all; see SECTIONS at the bottom)

Writes redacted recordings under Fixtures/cwa-4.0.8/<section>/ and a per-section
summary.json with the observations the API notes are based on.

Login budget per full run: admin <= 1 (only if the stored session expired),
editor <= 1, probe user: 2 successful + 1 failed, plus up to 4 failed attempts
against a non-existent username to observe the rate limiter.
"""
from __future__ import annotations

import http.cookiejar
import json
import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(REPO, "test-server"))

from cwa import (CWA, CSRF_INPUT_RE, USER_AGENT, flash_messages, form_payload, load_env,  # noqa: E402
                 parse_form, resp_summary, save_fixture, redact)
import gen  # noqa: E402

ENV = load_env()
BASE = ENV["CWA_URL"]
PROBE_USER, PROBE_PASS = ENV.get("CWA_PROBE_USER", "probe"), ENV["CWA_PROBE_PASSWORD"]
XHR = {"X-Requested-With": "XMLHttpRequest"}


def ids() -> dict:
    with open(os.path.join(REPO, ".cache", "seed-book-ids.json")) as fh:
        return json.load(fh)


def say(msg: str) -> None:
    print(f"[spike] {msg}", flush=True)


def admin() -> CWA:
    c = CWA.from_env("admin")
    c.ensure_login()
    return c


_ADMIN: CWA | None = None
_EDITOR: CWA | None = None


def A() -> CWA:
    global _ADMIN
    if _ADMIN is None:
        _ADMIN = admin()
    return _ADMIN


def E() -> CWA:
    global _EDITOR
    if _EDITOR is None:
        _EDITOR = CWA.from_env("editor")
        _EDITOR.ensure_login()
    return _EDITOR


def row(c: CWA, book_id: int) -> dict:
    rows = c.get("/ajax/listbooks", params={"limit": 1000, "sort": "id", "order": "asc"}, csrf=None).json()["rows"]
    return next(r for r in rows if r["id"] == book_id)


def form_names(html: str, form_id: str | None = None) -> list[dict]:
    p = parse_form(html, form_id)
    out = []
    for f in p.fields:
        d = {"name": f["name"], "control": f["tag"], "type": f["type"]}
        if f["tag"] == "select":
            d["options"] = [o["value"] for o in f.get("options", [])][:20]
        out.append(d)
    return out


def ensure_probe_user() -> None:
    c = A()
    users = c.get("/ajax/listusers", params={"limit": 100}, csrf=None).json()
    if PROBE_USER in [u["name"] for u in users["rows"]]:
        return
    say("create probe user (viewer + download only)")
    c.post("/admin/user/new", data={
        "csrf_token": c.csrf_token(), "name": PROBE_USER, "email": "probe@example.invalid",
        "password": PROBE_PASS, "default_language": "all", "locale": "en",
        "download_role": "on", "viewer_role": "on"})


# =========================================================================== 1-3 auth
def section_auth() -> None:
    out: dict = {}
    ensure_probe_user()
    # --- GET /login with no cookies
    anon = CWA(BASE, "anon", "", jar_name="anon")
    anon.jar.clear()
    r = anon.get("/login", csrf=None)
    save_fixture("auth/login_get.html", r.text)
    forms = parse_form(r.text)
    out["login_get"] = {
        **resp_summary(r, body=None),
        "csrf_inputs_in_page": len(CSRF_INPUT_RE.findall(r.text)),
        "login_form_fields": [(f["name"], f["type"], f["value"] if f["name"] != "csrf_token" else "<token>")
                              for f in parse_form(r.text.split('class="cwa-login-form"', 1)[1]
                                                  .split("</form>", 1)[0]).fields],
        "all_form_fields": sorted({f["name"] for f in forms.fields}),
    }
    token = CSRF_INPUT_RE.search(r.text).group(1)

    # --- POST /login: wrong password (probe user)
    r = anon.post("/login", data={"next": "/", "csrf_token": token, "username": PROBE_USER,
                                  "password": "wrong-password", "remember_me": "on"}, csrf=None)
    out["login_post_wrong_password"] = {**resp_summary(r, body=None), "flash": flash_messages(r.text)}

    # --- POST /login: missing CSRF token
    r = anon.post("/login", data={"next": "/", "username": PROBE_USER, "password": PROBE_PASS}, csrf=None)
    out["login_post_no_csrf"] = {**resp_summary(r, body=None), "body_excerpt": re.sub(r"\s+", " ", re.sub(
        r"<[^>]+>", " ", r.text))[:300]}
    save_fixture("auth/login_post_no_csrf.html", r.text)

    # --- POST /login: success with remember_me (fresh jar)
    probe = CWA(BASE, PROBE_USER, PROBE_PASS, jar_name="probe-logintest")
    probe.jar.clear()
    page = probe.get("/login", csrf=None)
    tok = CSRF_INPUT_RE.search(page.text).group(1)
    r = probe.post("/login", data={"next": "/", "csrf_token": tok, "username": PROBE_USER,
                                   "password": PROBE_PASS, "remember_me": "on"}, csrf=None)
    cookies = {c.name: {"expires": c.expires, "lifetime_days": round((c.expires - time.time()) / 86400, 1)
                        if c.expires else None, "httponly": c.has_nonstandard_attr("HttpOnly"),
                        "path": c.path} for c in probe.jar}
    out["login_post_success"] = {**resp_summary(r, body=None), "cookies_in_jar": cookies}
    # what is in the (client-side, signed) Flask session cookie: base64 JSON before the first '.'
    sess = next(c.value for c in probe.jar if c.name == "session")
    import base64
    payload = sess.split(".")[0] if not sess.startswith(".") else sess.split(".")[1]
    try:
        raw = base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4))
        if sess.startswith("."):
            import zlib
            raw = zlib.decompress(raw)
        keys = sorted(json.loads(raw).keys())
    except Exception as e:  # noqa: BLE001
        keys = [f"<undecodable: {e}>"]
    out["session_cookie_keys"] = keys

    # --- session works; CSRF token from an authenticated page
    r = probe.get("/ajax/listbooks", params={"limit": 1}, csrf=None)
    out["after_login_listbooks"] = resp_summary(r, body=None)

    # --- remember-me: drop the session cookie, keep remember_token
    for ck in list(probe.jar):
        if ck.name == "session":
            probe.jar.clear(ck.domain, ck.path, ck.name)
    r = probe.get("/ajax/listbooks", params={"limit": 1}, csrf=None)
    out["remember_token_only"] = {**resp_summary(r, body=None),
                                  "note": "session cookie removed, remember_token kept"}

    # --- session protection: same cookies, different User-Agent
    probe.user_agent = "colophon-spike-different-UA/9.9"
    r = probe.get("/ajax/listbooks", params={"limit": 1}, csrf=None)
    out["different_user_agent"] = {**resp_summary(r, body=None),
                                   "cookies_after": sorted(c.name for c in probe.jar)}
    probe.user_agent = USER_AGENT
    r = probe.get("/ajax/listbooks", params={"limit": 1}, csrf=None)
    out["back_to_original_user_agent"] = {**resp_summary(r, body=None),
                                          "cookies_after": sorted(c.name for c in probe.jar)}

    # --- session protection by client IP: ProxyFix trusts one X-Forwarded-For hop, so a changed
    #     X-Forwarded-For simulates the phone moving between networks.
    probe2 = CWA(BASE, PROBE_USER, PROBE_PASS, jar_name="probe-iptest")
    probe2.jar.clear()
    pg = probe2.get("/login", csrf=None, headers={"X-Forwarded-For": "198.51.100.10"})
    t = CSRF_INPUT_RE.search(pg.text).group(1)
    r = probe2.post("/login", data={"next": "/", "csrf_token": t, "username": PROBE_USER, "password": PROBE_PASS,
                                    "remember_me": "on"}, csrf=None, headers={"X-Forwarded-For": "198.51.100.10"})
    same = probe2.get("/ajax/listbooks", params={"limit": 1}, csrf=None, headers={"X-Forwarded-For": "198.51.100.10"})
    moved = probe2.get("/ajax/listbooks", params={"limit": 1}, csrf=None, headers={"X-Forwarded-For": "203.0.113.20"})
    back = probe2.get("/ajax/listbooks", params={"limit": 1}, csrf=None, headers={"X-Forwarded-For": "198.51.100.10"})
    out["client_ip_change"] = {"login": r.status, "same_ip": resp_summary(same, body=None),
                               "different_ip": resp_summary(moved, body=None),
                               "back_to_first_ip": resp_summary(back, body=None),
                               "cookies_after": sorted(c.name for c in probe2.jar)}

    # --- missing session, JSON + HTML routes, GET and POST
    anon.jar.clear()
    b = ids()["emma"]
    out["no_session"] = {
        "GET /ajax/listbooks": resp_summary(anon.get("/ajax/listbooks", params={"limit": 1}, csrf=None),
                                            body=None),
        "GET /ajax/listbooks (X-Requested-With)": resp_summary(anon.get(
            "/ajax/listbooks", params={"limit": 1}, csrf=None, headers=XHR), body=None),
        "GET /admin/book/<id>": resp_summary(anon.get(f"/admin/book/{b}", csrf=None), body=None),
        "GET /book/<id>": resp_summary(anon.get(f"/book/{b}", csrf=None), body=None),
        "GET /ajax/emailstat": resp_summary(anon.get("/ajax/emailstat", csrf=None), body=None),
        "POST /ajax/editbooks/title (no csrf)": resp_summary(anon.post(
            "/ajax/editbooks/title", data={"pk": b, "value": "x"}, csrf=None, headers=XHR)),
        "GET /opds (no basic auth)": resp_summary(anon.get("/opds", csrf=None), body=None),
        "GET /cover/<id>": resp_summary(anon.get(f"/cover/{b}", csrf=None), body=None),
    }
    # POST with a CSRF token from an anonymous session (token valid, no login)
    lp = anon.get("/login", csrf=None)
    atok = CSRF_INPUT_RE.search(lp.text).group(1)
    out["no_session"]["POST /ajax/editbooks/title (anon csrf)"] = resp_summary(anon.post(
        "/ajax/editbooks/title", data={"pk": b, "value": "x"}, csrf=atok, headers=XHR))
    out["no_session"]["POST /ajax/editselectedbooks JSON (anon csrf)"] = resp_summary(anon.post(
        "/ajax/editselectedbooks", json_body={"selections": [b]}, csrf=atok))

    # --- logout
    r = probe.get("/logout", csrf=None)
    out["logout"] = {**resp_summary(r, body=None), "cookies_after": sorted(c.name for c in probe.jar)}
    r = probe.get("/ajax/listbooks", params={"limit": 1}, csrf=None)
    out["after_logout_listbooks"] = resp_summary(r, body=None)

    # --- rate limiter: failed logins for a username that does not exist
    rl = CWA(BASE, "rl", "", jar_name="ratelimit")
    rl.jar.clear()
    uname = f"ratelimit-probe-{int(time.time())}"
    attempts = []
    for i in range(4):
        pg = rl.get("/login", csrf=None)
        t = CSRF_INPUT_RE.search(pg.text).group(1)
        r = rl.post("/login", data={"next": "/", "csrf_token": t, "username": uname, "password": "nope"},
                    csrf=None)
        attempts.append({"attempt": i + 1, "status": r.status, "flash": flash_messages(r.text),
                         "ratelimit_headers": {k: v for k, v in r.headers.items() if "ratelimit" in k or
                                               k == "retry-after"}})
    out["rate_limit_failed_logins"] = attempts
    save_fixture("auth/summary.json", out)
    say("auth done")


def section_csrf() -> None:
    c = A()
    out: dict = {}
    b = ids()["emma"]
    cur = row(c, b)["series_index"]
    tok = c.csrf_token()
    val = str(cur)

    def post(label, data, headers=None, csrf=None, json_body=None, path=None):
        r = c.post(path or "/ajax/editbooks/series_index", data=data, json_body=json_body, csrf=csrf,
                   headers={**XHR, **(headers or {})})
        out[label] = resp_summary(r)
        return r

    post("form: X-CSRFToken header only", {"pk": b, "value": val}, csrf=tok)
    post("form: csrf_token field only", {"pk": b, "value": val, "csrf_token": tok})
    post("form: X-CSRF-Token header only", {"pk": b, "value": val}, headers={"X-CSRF-Token": tok})
    post("form: no token", {"pk": b, "value": val})
    post("form: invalid token", {"pk": b, "value": val}, csrf="not-a-valid-token")
    # token minted for another (anonymous) session
    anon = CWA(BASE, "anon", "", jar_name="anon")
    anon.jar.clear()
    other = CSRF_INPUT_RE.search(anon.get("/login", csrf=None).text).group(1)
    post("form: token from another session", {"pk": b, "value": val}, csrf=other)
    # JSON route (/ajax/view stores harmless view settings)
    post("json: X-CSRFToken header", None, csrf=tok, json_body={}, path="/ajax/view")
    post("json: csrf_token inside JSON body", None, json_body={"csrf_token": tok}, path="/ajax/view")
    post("json: no token", None, json_body={}, path="/ajax/view")
    # Is the same token reusable, and does a fresh page give a new one?
    t2 = c.csrf_token(refresh=True)
    out["token_changes_between_pages"] = t2 != tok
    post("form: old token after fetching a new page", {"pk": b, "value": val}, csrf=tok)
    save_fixture("csrf/summary.json", out)
    say("csrf done")


# =========================================================================== 4-5 listbooks
def section_listbooks() -> None:
    c = A()
    out: dict = {}
    k = ids()
    r = c.get("/ajax/listbooks", params={"offset": 0, "limit": 1000, "sort": "id", "order": "asc"}, csrf=None)
    data = r.json()
    save_fixture("listbooks/all_rows.json", data)
    out["keys"] = sorted(data.keys())
    out["row_keys"] = sorted(data["rows"][0].keys())
    out["types"] = {kk: type(v).__name__ for kk, v in data["rows"][0].items()}
    pick = {name: next(x for x in data["rows"] if x["id"] == k[name]) for name in
            ["pride", "hound", "federalist", "candide", "frankenstein", "gettysburg", "moby", "dracula",
             "modest", "worlds", "gatsby"]}
    save_fixture("listbooks/interesting_rows.json", pick)
    # paging
    sizes = {}
    for lim in (1, 10, 100, 500, 1000, 5000, 100000):
        rr = c.get("/ajax/listbooks", params={"offset": 0, "limit": lim}, csrf=None)
        sizes[str(lim)] = {"status": rr.status, "rows": len(rr.json()["rows"]) if rr.status == 200 else None,
                           "elapsed_s": round(rr.elapsed, 3), "bytes": len(rr.body)}
    out["limits"] = sizes
    for params in ({"offset": 5, "limit": 10}, {"offset": 7, "limit": 3}, {"offset": 30, "limit": 10},
                   {"offset": 1000, "limit": 10}, {"limit": 0}, {}, {"offset": -1, "limit": 5}):
        rr = c.get("/ajax/listbooks", params=params, csrf=None)
        key = "&".join(f"{a}={b}" for a, b in params.items()) or "(no params)"
        try:
            j = rr.json()
            out.setdefault("paging", {})[key] = {"status": rr.status, "total": j["total"],
                                                 "ids": [x["id"] for x in j["rows"]]}
        except ValueError:
            out.setdefault("paging", {})[key] = {"status": rr.status, "body": rr.text[:200]}
    # default order
    rr = c.get("/ajax/listbooks", params={"limit": 5}, csrf=None).json()
    out["default_order_first5"] = [(x["id"], x["timestamp"]) for x in rr["rows"]]
    # sorts
    sorts = {}
    for s in ["id", "timestamp", "title", "sort", "authors", "author_sort", "authors_sort", "series",
              "series_index", "tags", "publishers", "languages", "pubdate", "last_modified", "rating",
              "has_cover", "state", "bogus"]:
        for order in ("asc", "desc", ""):
            params = {"limit": 6, "sort": s}
            if order:
                params["order"] = order
            rr = c.get("/ajax/listbooks", params=params, csrf=None)
            try:
                j = rr.json()
                sorts[f"{s}/{order or '-'}"] = {"status": rr.status, "first": [
                    (x["id"], x["title"][:28]) for x in j["rows"]], "returned": len(j["rows"])}
            except ValueError:
                sorts[f"{s}/{order or '-'}"] = {"status": rr.status, "body": rr.text[:120]}
    out["sorts"] = sorts
    # sort=authors duplicates? count rows for multi-author / multi-tag joins
    for s in ("authors", "tags", "series", "languages", "publishers"):
        rr = c.get("/ajax/listbooks", params={"limit": 1000, "sort": s, "order": "asc"}, csrf=None).json()
        idl = [x["id"] for x in rr["rows"]]
        out.setdefault("join_sort_duplicates", {})[s] = {"rows": len(idl), "unique": len(set(idl)),
                                                         "total": rr["total"]}
    # search
    searches = {}
    for q in ["holmes", "Doyle", "Sherlock Holmes", "Mystery", "Holmes, Sherlock", "quijote", "ñ", "Gatsby",
              "zzzz-none", "9780141439518", "Smith"]:
        rr = c.get("/ajax/listbooks", params={"limit": 50, "search": q}, csrf=None).json()
        searches[q] = {"total": rr["total"], "totalNotFiltered": rr["totalNotFiltered"],
                       "ids": [x["id"] for x in rr["rows"]]}
    rr = c.get("/ajax/listbooks", params={"limit": 2, "offset": 2, "search": "holmes"}, csrf=None).json()
    searches["holmes offset=2 limit=2"] = {"total": rr["total"], "ids": [x["id"] for x in rr["rows"]]}
    out["search"] = searches
    # editor sees per-user read_status
    er = E().get("/ajax/listbooks", params={"limit": 1000}, csrf=None).json()["rows"]
    out["read_status_admin_vs_editor"] = {
        n: {"admin": pick_row(data["rows"], k[n])["read_status"], "editor": pick_row(er, k[n])["read_status"]}
        for n in ["pride", "dracula", "frankenstein"]}
    out["archived_admin_vs_editor"] = {
        "moby": {"admin": pick_row(data["rows"], k["moby"])["is_archived"],
                 "editor": pick_row(er, k["moby"])["is_archived"]}}
    save_fixture("listbooks/summary.json", out)
    say("listbooks done")


def pick_row(rows, bid):
    return next(x for x in rows if x["id"] == bid)


def section_bookdata() -> None:
    """Alternative sources for formats/sizes/identifiers (item 5)."""
    c = A()
    k = ids()
    b = k["pride"]
    rw = row(c, b)
    out: dict = {}
    # /ajax/book/<uuid> (Calibre Companion JSON, Basic auth)
    r = c.get(f"/ajax/book/{rw['uuid']}", csrf=None)
    out["ajax_book_with_session_cookie_only"] = resp_summary(r, body=None)
    basic = basic_client("admin")
    r = basic.get(f"/ajax/book/{rw['uuid']}", csrf=None)
    save_fixture("bookdata/ajax_book_uuid.json", resp_summary(r))
    out["ajax_book_basic"] = {"status": r.status, "ct": r.content_type}
    for name in ("frankenstein", "gettysburg", "hound"):
        rr = basic.get(f"/ajax/book/{row(c, k[name])['uuid']}", csrf=None)
        save_fixture(f"bookdata/ajax_book_uuid_{name}.json", resp_summary(rr))
    rr = basic.get("/ajax/book/00000000-0000-0000-0000-000000000000", csrf=None)
    out["ajax_book_unknown_uuid"] = resp_summary(rr)
    rr = basic.get("/ajax/book/" + rw["uuid"][:8], csrf=None)
    out["ajax_book_partial_uuid_prefix"] = {"status": rr.status, "matched_title": (
        rr.json().get("title") if rr.content_type.startswith("application/json") and rr.body.strip() else None)}
    # /book/<id> detail HTML
    r = c.get(f"/book/{b}", csrf=None)
    save_fixture("bookdata/book_detail_pride.html", r.text)
    out["book_detail"] = {"status": r.status,
                          "download_links": re.findall(r'href="(/download/\d+/[a-z0-9]+/[^"]*)"', r.text),
                          "identifier_links": re.findall(r'<a href="([^"]+)" target="_blank"[^>]*>([^<]+)</a>',
                                                         r.text)[:10],
                          "has_size_text": bool(re.search(r"\d+(\.\d+)? ?(MB|KB|kB|Bytes)", r.text))}
    # OPDS entry for the book: via search feed
    r = basic.get("/opds/search", params={"query": "Pride and Prejudice"}, csrf=None)
    save_fixture("bookdata/opds_search_pride.xml", r.text)
    out["opds_entry"] = {"status": r.status, "ct": r.content_type,
                         "links": re.findall(r'<link[^>]+>', r.text)[:12],
                         "identifiers": re.findall(r"<dc:identifier>([^<]+)</dc:identifier>", r.text) +
                         re.findall(r"<id>([^<]+)</id>", r.text)[:6]}
    # edit form (identifiers)
    r = c.get(f"/admin/book/{b}", csrf=None)
    p = parse_form(r.text, "book_edit_frm")
    out["edit_form_identifiers"] = {f["name"]: f["value"] for f in p.fields if f["name"].startswith("identifier-")}
    save_fixture("bookdata/summary.json", out)
    say("bookdata done")


def basic_client(role: str) -> CWA:
    """A client that sends HTTP Basic auth and keeps no cookies (OPDS-style)."""
    import base64
    user = ENV["CWA_ADMIN_USER"] if role == "admin" else ENV["CWA_EDITOR_USER"]
    pw = ENV["CWA_ADMIN_PASSWORD"] if role == "admin" else ENV["CWA_EDITOR_PASSWORD"]
    c = CWA(BASE, user, pw, jar_name=f"basic-{role}")
    c.jar.clear()
    auth = "Basic " + base64.b64encode(f"{user}:{pw}".encode()).decode()
    orig = c.request

    def req(method, path, **kw):
        kw.setdefault("headers", {})
        kw["headers"] = {**kw["headers"], "Authorization": auth}
        c.jar.clear()
        return orig(method, path, **kw)

    c.request = req  # type: ignore[method-assign]
    return c


# =========================================================================== 6 single-field edits
def companion(bid: int) -> dict:
    """Book JSON from /ajax/book/<uuid> (Basic auth) - has rating, dates, formats."""
    c = A()
    uuid = row(c, bid)["uuid"]
    r = basic_client("admin").get(f"/ajax/book/{uuid}", csrf=None)
    return r.json()


def edit_field(c: CWA, field: str, bid, value, extra: dict | None = None):
    data = {"pk": str(bid), "value": value, **(extra or {})}
    return c.post(f"/ajax/editbooks/{field}", data=data, headers=XHR)


def section_editbooks() -> None:
    c = A()
    k = ids()
    b = k["emma"]
    out: dict = {"book": "Emma", "id": b}
    before = row(c, b)
    before_c = companion(b)
    save_fixture("editbooks/before_row.json", before)
    plan = [  # field, new value, listbooks key to check, restore value
        ("title", "Emma (spike edit)", "title", before["title"]),
        ("sort", "Emma, spike sort", "sort", before["sort"]),
        ("authors", "Jane Austen & Spike Coauthor", "authors", before["authors"]),
        ("author_sort", "Austen, Jane & Coauthor, Spike", "author_sort", before["author_sort"]),
        ("series", "Spike Series", "series", before["series"]),
        ("series_index", "2.5", "series_index", str(before["series_index"])),
        ("tags", "Spike Tag A, Spike Tag B", "tags", ", ".join(before["tags"].split(",")) if before["tags"] else ""),
        ("publishers", "Spike House", "publishers", before["publishers"]),
        ("languages", "French", "languages", before["languages"]),
        ("rating", "4.5", None, str(int(float(before_c["rating"])) / 2) if float(before_c["rating"]) else ""),
        ("is_archived", "True", "is_archived", "False"),
        ("read_status", "True", "read_status", "False"),
        ("custom_column_1", "Sad", "custom_column_1", before["custom_column_1"]),
        ("custom_column_2", "7", "custom_column_2", before["custom_column_2"] or ""),
        ("custom_column_3", "Spike, Genre", "custom_column_3", before["custom_column_3"]),
    ]
    results = {}
    for field, val, key, restore in plan:
        r = edit_field(c, field, b, val)
        after = row(c, b)
        res = {"request": {"pk": b, "value": val}, "response": resp_summary(r),
               "listbooks_value_after": after.get(key) if key else None}
        if field == "rating":
            res["companion_rating_after"] = companion(b)["rating"]
        rr = edit_field(c, field, b, restore)
        res["restore"] = {"value": restore, "status": rr.status, "body": rr.text[:200]}
        res["listbooks_value_restored"] = row(c, b).get(key) if key else companion(b)["rating"]
        results[field] = res
    # title with checkT=false keeps the old sort; authors with checkA=true updates author_sort
    r = edit_field(c, "title", b, "Emma (checkT false)", {"checkT": "false"})
    results["title checkT=false"] = {"response": resp_summary(r), "sort_after": row(c, b)["sort"]}
    edit_field(c, "title", b, before["title"])
    edit_field(c, "sort", b, before["sort"])
    r = edit_field(c, "authors", b, "Jane Austen & Spike Coauthor", {"checkA": "true"})
    results["authors checkA=true"] = {"response": resp_summary(r), "author_sort_after": row(c, b)["author_sort"]}
    edit_field(c, "authors", b, before["authors"], {"checkA": "true"})
    edit_field(c, "author_sort", b, before["author_sort"])
    out["fields"] = results

    # comments: the book has no description -> CWA 4.0.8 raises IndexError (HTTP 500)
    r = edit_field(c, "comments", b, "<p>Spike description</p>")
    comments = {"no_existing_description": {"response": resp_summary(r, max_body=300),
                                            "stored_after": row(c, b)["comments"]}}
    # create one through the full form, then the single-field route works
    full_form(c, b, {"comments": "<p>Seeded via full form</p>"})
    r = edit_field(c, "comments", b, '<p onclick="x()">Hi <script>alert(1)</script><b>bold</b> '
                                     '<a href="javascript:alert(1)">js</a> <a href="https://e.org">ok</a>'
                                     '<img src="x" onerror="y()"><span style="color:red">red</span></p>')
    comments["existing_description_with_html"] = {"response": resp_summary(r),
                                                  "stored_after": row(c, b)["comments"]}
    r = edit_field(c, "comments", b, "")
    comments["set_empty"] = {"response": resp_summary(r), "stored_after": row(c, b)["comments"]}
    out["comments"] = comments

    # invalid input / error shapes
    bad = {}
    for field, val in [("series_index", "abc"), ("series_index", "-1"), ("languages", "Klingonese"),
                       ("languages", "fra"), ("languages", "fr"), ("rating", "7"), ("rating", "abc"),
                       ("title", ""), ("authors", ""), ("is_archived", "maybe"), ("nonexistent_field", "x"),
                       ("custom_column_1", "NotAnEnumValue"), ("custom_column_2", "abc"),
                       ("custom_column_99", "x")]:
        r = edit_field(c, field, b, val)
        bad[f"{field}={val!r}"] = {"response": resp_summary(r, max_body=300), "row_after": {
            kk: row(c, b).get(kk) for kk in ("title", "authors", "series_index", "languages", "is_archived",
                                            "custom_column_1", "custom_column_2")}}
        # restore anything an invalid value managed to change
        now = row(c, b)
        if now["title"] != before["title"]:
            edit_field(c, "title", b, before["title"]); edit_field(c, "sort", b, before["sort"])
        if now["authors"] != before["authors"]:
            edit_field(c, "authors", b, before["authors"], {"checkA": "true"})
        if now["languages"] != before["languages"]:
            edit_field(c, "languages", b, before["languages"])
        if now["series_index"] != before["series_index"]:
            edit_field(c, "series_index", b, str(before["series_index"]))
        if now["custom_column_1"] != before["custom_column_1"]:
            edit_field(c, "custom_column_1", b, before["custom_column_1"])
        if now["custom_column_2"] != before["custom_column_2"]:
            edit_field(c, "custom_column_2", b, before["custom_column_2"] or "")
        if now["is_archived"] != before["is_archived"]:
            edit_field(c, "is_archived", b, "False")
    r = c.post("/ajax/editbooks/title", data={"pk": "999999", "value": "x"}, headers=XHR)
    bad["title on nonexistent pk"] = resp_summary(r, max_body=300)
    r = c.post("/ajax/editbooks/title", data={"value": "x"}, headers=XHR)
    bad["title without pk"] = resp_summary(r, max_body=300)
    r = E().post("/ajax/editbooks/title", data={"pk": str(b), "value": before["title"]}, headers=XHR)
    bad["editor (edit role) same title"] = resp_summary(r, max_body=300)
    probe = probe_client()
    r = probe.post("/ajax/editbooks/title", data={"pk": str(b), "value": "x"}, headers=XHR)
    bad["probe user (no edit role)"] = resp_summary(r, max_body=300)
    out["invalid"] = bad

    # read_status=False on a book the user never touched (bug check)
    t = k["persuasion"]
    st0 = row(c, t)["read_status"]
    r = edit_field(c, "read_status", t, "False")
    out["read_status_false_on_untouched_book"] = {"before": st0, "response": resp_summary(r),
                                                  "after": row(c, t)["read_status"]}
    if row(c, t)["read_status"]:
        edit_field(c, "read_status", t, "False")
    out["read_status_false_second_call"] = row(c, t)["read_status"]

    after = row(c, b)
    diffs = {kk: (before[kk], after[kk]) for kk in before if before[kk] != after[kk] and kk not in ("last_modified",)}
    out["emma_final_diff_vs_before"] = diffs
    save_fixture("editbooks/summary.json", out)
    say("editbooks done")


_PROBE: CWA | None = None


def probe_client() -> CWA:
    global _PROBE
    if _PROBE is None:
        _PROBE = CWA(BASE, PROBE_USER, PROBE_PASS, jar_name="probe")
        _PROBE.ensure_login()
    return _PROBE


def full_form(c: CWA, bid: int, changes: dict | None = None, files: dict | None = None,
              drop: list[str] | None = None, raw_payload: dict | None = None):
    page = c.get(f"/admin/book/{bid}", csrf=None)
    form = parse_form(page.text, "book_edit_frm")
    payload = form_payload(form.fields)
    payload.pop("detail_view", None)
    payload.update(changes or {})
    for d in drop or []:
        payload.pop(d, None)
    if raw_payload is not None:
        payload = raw_payload
    return c.post(f"/admin/book/{bid}", data=payload, files=files or {}), payload


# =========================================================================== 7 full edit form
THROWAWAY_TITLE = "Colophon Spike Throwaway"


def ensure_throwaway(c: CWA, title: str = THROWAWAY_TITLE) -> int:
    rows = c.get("/ajax/listbooks", params={"limit": 1000}, csrf=None).json()["rows"]
    hit = [r for r in rows if r["title"] == title]
    if hit:
        return hit[0]["id"]
    data = gen.make_epub(title, "Spike Author", body="Throwaway book for the Colophon spike.")
    c.post("/upload", files={"btn-upload": (title.lower().replace(" ", "-") + ".epub", data, None)}, headers=XHR)
    for _ in range(120):
        time.sleep(2)
        rows = c.get("/ajax/listbooks", params={"limit": 1000}, csrf=None).json()["rows"]
        hit = [r for r in rows if r["title"] == title]
        if hit:
            return hit[0]["id"]
    raise RuntimeError("throwaway book never appeared")


def form_state(c: CWA, bid: int) -> dict:
    page = c.get(f"/admin/book/{bid}", csrf=None)
    p = parse_form(page.text, "book_edit_frm")
    return form_payload(p.fields)


def snapshot(c: CWA, bid: int) -> dict:
    r = dict(row(c, bid))
    for volatile in ("last_modified", "atom_timestamp"):
        r.pop(volatile, None)
    comp = companion(bid)
    comp.pop("last_modified", None)
    for f in comp.get("format_metadata", {}).values():
        f.pop("mtime", None)
        f.pop("size", None)   # CWA's metadata enforcer rewrites the EPUB after every edit
    fs = {k: v for k, v in form_state(c, bid).items() if k != "csrf_token"}
    return {"listbooks": r, "companion": comp, "form": fs}


def diff(a, b, path=""):
    out = []
    if isinstance(a, dict) and isinstance(b, dict):
        for k in sorted(set(a) | set(b)):
            out += diff(a.get(k), b.get(k), f"{path}.{k}")
    elif a != b:
        out.append({"field": path.lstrip("."), "before": a, "after": b})
    return out


def section_editform() -> None:
    c = A()
    k = ids()
    out: dict = {}
    # field inventory
    b = k["pride"]
    page = c.get(f"/admin/book/{b}", csrf=None)
    save_fixture("editform/admin_book_pride.html", page.text)
    out["forms_on_page"] = re.findall(r'<form[^>]*>', page.text)
    out["book_edit_frm_fields"] = form_names(page.text, "book_edit_frm")
    out["upload_format_form_fields"] = form_names(page.text, "form-upload-format")
    out["convert_form_fields"] = form_names(page.text, "book_convert_frm")
    out["custom_column_labels"] = re.findall(
        r'<label for="(custom_column_\d+)">([^<]*)</label>', page.text)
    # no-op round trips
    noop = {}
    for name in ("pride", "hound", "gatsby", "federalist", "candide", "worlds"):
        bid = k[name]
        before = snapshot(c, bid)
        r, payload = full_form(c, bid)
        after = snapshot(c, bid)
        noop[name] = {"status": r.status, "location": r.location, "flash": flash_messages(r.text),
                      "posted_fields": sorted(payload), "changes": diff(before, after)}
    out["noop_roundtrip"] = noop
    # repair what a no-op round trip broke (seed values), so later sections see the seeded library
    repair = {}
    for name in ("hound",):
        bid = k[name]
        t = [x for x in row(c, bid)["tags"].split(",")]
        repair[name] = t
    out["after_noop_hound_tags"] = repair

    # changes via the form on the throwaway book
    t = ensure_throwaway(c)
    out["throwaway_id"] = t
    changes = {}
    before = snapshot(c, t)
    r, _ = full_form(c, t, {"pubdate": "1901-02-03"})
    changes["pubdate"] = {"status": r.status, "flash": flash_messages(r.text),
                          "diff": diff(before, snapshot(c, t))}
    before = snapshot(c, t)
    r, _ = full_form(c, t, {"identifier-type-new1": "isbn", "identifier-val-new1": "9780000000002",
                            "identifier-type-new2": "goodreads", "identifier-val-new2": "12345"})
    changes["add_two_identifiers"] = {"status": r.status, "flash": flash_messages(r.text),
                                      "diff": diff(before, snapshot(c, t))}
    fs = form_state(c, t)
    gr_key = next(kk for kk, v in fs.items() if kk.startswith("identifier-type-") and v == "goodreads")
    isbn_key = next(kk for kk, v in fs.items() if kk.startswith("identifier-type-") and v == "isbn")
    before = snapshot(c, t)
    r, _ = full_form(c, t, {isbn_key.replace("type", "val"): "9781111111113"},
                     drop=[gr_key, gr_key.replace("type", "val")])
    changes["change_isbn_remove_goodreads"] = {"status": r.status, "flash": flash_messages(r.text),
                                               "diff": diff(before, snapshot(c, t))}
    before = snapshot(c, t)
    r, _ = full_form(c, t, {"identifier-type-x": "ISBN", "identifier-val-x": "9782222222224"})
    changes["add_identifier_same_type_different_case"] = {"status": r.status, "flash": flash_messages(r.text),
                                                          "diff": diff(before, snapshot(c, t))}
    # omitted fields
    before = snapshot(c, t)
    r, _ = full_form(c, t, drop=["pubdate", "rating", "comments"])
    changes["omit_pubdate_rating_comments"] = {"status": r.status, "flash": flash_messages(r.text),
                                               "diff": diff(before, snapshot(c, t))}
    before = snapshot(c, t)
    r, _ = full_form(c, t, drop=["tags", "series", "publisher", "languages", "series_index"])
    changes["omit_tags_series_publisher_languages_index"] = {
        "status": r.status, "flash": flash_messages(r.text), "diff": diff(before, snapshot(c, t))}
    before = snapshot(c, t)
    r, _ = full_form(c, t, drop=["authors"])
    changes["omit_authors"] = {"status": r.status, "flash": flash_messages(r.text)[:2],
                               "diff": diff(before, snapshot(c, t))}
    before = snapshot(c, t)
    r, _ = full_form(c, t, {"pubdate": "03/02/1901"})
    changes["bad_pubdate_format"] = {"status": r.status, "flash": flash_messages(r.text),
                                     "diff": diff(before, snapshot(c, t))}
    r, _ = full_form(c, t, {"pubdate": "1901-02-03", "rating": "3.5", "comments": "<p>Throwaway</p>"})
    before = snapshot(c, t)
    r, _ = full_form(c, t, {"detail_view": "on"})
    changes["detail_view_on"] = {"status": r.status, "location": r.location, "diff": diff(before, snapshot(c, t))}
    r = c.post(f"/admin/book/{t}", data={"csrf_token": c.csrf_token()}, files={})
    changes["post_with_only_csrf_token"] = {"status": r.status, "body": r.text[:200] if r.status >= 500 else None}
    # description sanitising through the form
    html_in = ('<p onclick="x()">Hi <script>alert(1)</script><b>bold</b> <i>it</i> <u>u</u> <h2>h2</h2> '
               '<ul><li>li</li></ul> <blockquote>q</blockquote> <a href="javascript:alert(1)">js</a> '
               '<a href="https://e.org" target="_blank">ok</a> <img src="x" onerror="y()"> '
               '<span style="color:red">red</span> <table><tr><td>td</td></tr></table> &amp; &lt;x&gt;</p>')
    r, _ = full_form(c, t, {"comments": html_in})
    changes["description_sanitising"] = {"in": html_in, "stored": row(c, t)["comments"]}
    out["changes"] = changes

    # covers
    covers = {}
    png = gen.make_png(400, 600)
    before = c.get(f"/cover/{t}", csrf=None)
    r, _ = full_form(c, t, files={"btn-upload-cover": ("cover.png", png, "image/png")})
    after = c.get(f"/cover/{t}", csrf=None)
    covers["file_upload"] = {"status": r.status, "flash": flash_messages(r.text), "has_cover": row(c, t)["has_cover"],
                             "cover_bytes_before": len(before.body), "cover_bytes_after": len(after.body),
                             "content_type_after": after.content_type}
    r, _ = full_form(c, t, files={"btn-upload-cover": ("cover.txt", b"not an image", "text/plain")})
    covers["file_upload_not_an_image"] = {"status": r.status, "flash": flash_messages(r.text)}
    url = "https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg"
    r, _ = full_form(c, t, {"cover_url": url})
    covers["cover_url_public"] = {"url": url, "status": r.status, "flash": flash_messages(r.text),
                                  "cover_bytes_after": len(c.get(f"/cover/{t}", csrf=None).body)}
    r, _ = full_form(c, t, {"cover_url": "http://127.0.0.1:8083/static/favicon.ico"})
    covers["cover_url_localhost"] = {"status": r.status, "flash": flash_messages(r.text)}
    r, _ = full_form(c, t, {"cover_url": "https://example.invalid/nope.jpg"})
    covers["cover_url_unresolvable"] = {"status": r.status, "flash": flash_messages(r.text)}
    r, _ = full_form(c, t, {"cover_url": BASE + "/static/generic_cover.svg"})
    nc = c.get(f"/cover/{t}", csrf=None)
    covers["cover_url_generic_cover_svg"] = {"status": r.status, "flash": flash_messages(r.text),
                                             "has_cover_after": row(c, t)["has_cover"],
                                             "cover_route_after": resp_summary(nc, body=None)}
    out["covers"] = covers
    # editor (edit role, not admin) can load the form; probe cannot
    out["editor_get_form"] = resp_summary(E().get(f"/admin/book/{b}", csrf=None), body=None)
    out["probe_get_form"] = resp_summary(probe_client().get(f"/admin/book/{b}", csrf=None), body=None)
    save_fixture("editform/summary.json", out)
    say("editform done")


# =========================================================================== 8 toggles
def section_toggles() -> None:
    c = A()
    b = ids()["sense"]
    out = {}
    s0 = row(c, b)
    for route, key in (("toggleread", "read_status"), ("togglearchived", "is_archived")):
        r1 = c.post(f"/ajax/{route}/{b}", headers=XHR)
        v1 = row(c, b)[key]
        r2 = c.post(f"/ajax/{route}/{b}", headers=XHR)
        v2 = row(c, b)[key]
        out[route] = {"initial": s0[key], "first": resp_summary(r1), "after_first": v1,
                      "second": resp_summary(r2), "after_second": v2}
    r = c.post("/ajax/toggleread/999999", headers=XHR)
    out["toggleread_nonexistent_book"] = resp_summary(r, max_body=200)
    r = c.post("/ajax/togglearchived/999999", headers=XHR)
    out["togglearchived_nonexistent_book"] = resp_summary(r, max_body=200)
    # explicit values through /ajax/editbooks (is_archived=False is a toggle in 4.0.8)
    r = edit_field(c, "is_archived", b, "False")
    out["editbooks_is_archived_False_on_unarchived_book"] = {"response": resp_summary(r),
                                                             "after": row(c, b)["is_archived"]}
    if row(c, b)["is_archived"]:
        c.post(f"/ajax/togglearchived/{b}", headers=XHR)
    r = edit_field(c, "is_archived", b, "True")
    r2 = edit_field(c, "is_archived", b, "True")
    out["editbooks_is_archived_True_twice"] = {"after": row(c, b)["is_archived"], "second": resp_summary(r2)}
    edit_field(c, "is_archived", b, "False")
    out["final_state"] = {"read_status": row(c, b)["read_status"], "is_archived": row(c, b)["is_archived"]}
    save_fixture("toggles/summary.json", out)
    say("toggles done")


# =========================================================================== 9 bulk
def section_bulk() -> None:
    c = A()
    k = ids()
    sel = [k["tom"], k["huck"]]
    out: dict = {}
    before = {b: row(c, b) for b in sel}
    save_fixture("bulk/before_rows.json", before)
    tests = [
        ("categories", {"categories": "Bulk Tag"}),
        ("categories_two", {"categories": "Bulk Tag, Second Bulk Tag"}),
        ("series", {"series": "Bulk Series"}),
        ("publishers", {"publishers": "Bulk Publisher"}),
        ("languages", {"languages": "German"}),
        ("comments", {"comments": "<p>Bulk description</p>"}),
        ("author_sort", {"author_sort": "Twain, Bulk"}),
        ("title_sort", {"title_sort": "Bulk title sort"}),
        ("authors", {"authors": "Mark Twain & Bulk Coauthor"}),
        ("title", {"title": "Bulk Title"}),
    ]
    res = {}
    for name, body in tests:
        r = c.post("/ajax/editselectedbooks", json_body={"selections": sel, **body})
        res[name] = {"request": {"selections": sel, **body}, "response": resp_summary(r),
                     "after": {b: {kk: row(c, b)[kk] for kk in ("title", "sort", "authors", "author_sort", "tags",
                                                                "series", "publishers", "languages", "comments")}
                               for b in sel}}
    r = c.post("/ajax/editselectedbooks", json_body={"selections": sel, "categories": ""})
    res["categories_empty_string"] = {"response": resp_summary(r), "tags_after": [row(c, b)["tags"] for b in sel]}
    r = c.post("/ajax/editselectedbooks", json_body={"selections": [999999], "title": "x"})
    res["unknown_book_id"] = resp_summary(r, max_body=200)
    r = c.post("/ajax/editselectedbooks", json_body={"selections": []})
    res["empty_selection"] = resp_summary(r, max_body=200)
    r = c.post("/ajax/editselectedbooks", data={"selections": str(sel[0])})
    res["form_encoded_instead_of_json"] = resp_summary(r, max_body=200)
    out["editselectedbooks"] = res
    # restore with single-field edits
    for b in sel:
        o = before[b]
        edit_field(c, "title", b, o["title"])
        edit_field(c, "sort", b, o["sort"])
        edit_field(c, "authors", b, o["authors"], {"checkA": "true"})
        edit_field(c, "author_sort", b, o["author_sort"])
        edit_field(c, "tags", b, o["tags"])
        edit_field(c, "series", b, o["series"])
        edit_field(c, "publishers", b, o["publishers"])
        edit_field(c, "languages", b, o["languages"])
        edit_field(c, "comments", b, o["comments"])
    out["restored_diff"] = {b: diff({kk: v for kk, v in before[b].items() if kk not in ("last_modified", "atom_timestamp", "data", "path")},
                                    {kk: v for kk, v in row(c, b).items() if kk not in ("last_modified", "atom_timestamp", "data", "path")})
                            for b in sel}
    # read / archive selected
    rs = {}
    for route, key in (("readselectedbooks", "read_status"), ("archiveselectedbooks", "is_archived")):
        for body in ({"selections": sel, "markAsRead": True} if route == "readselectedbooks" else {"selections": sel, "archive": True},
                     {"selections": sel, "markAsRead": False} if route == "readselectedbooks" else {"selections": sel, "archive": False}):
            r = c.post(f"/ajax/{route}", json_body=body)
            rs[f"{route} {json.dumps({kk: v for kk, v in body.items() if kk != 'selections'})}"] = {
                "response": resp_summary(r), "after": [row(c, b)[key] for b in sel]}
    out["state_routes"] = rs
    # delete: shape only via one throwaway book
    t = ensure_throwaway(c, "Colophon Spike Delete Me")
    r = c.post(f"/ajax/delete/{t}", headers=XHR)
    gone = not [x for x in c.get("/ajax/listbooks", params={"limit": 1000}, csrf=None).json()["rows"] if x["id"] == t]
    out["ajax_delete"] = {"book_id": t, "response": resp_summary(r), "gone_from_listbooks": gone}
    r = c.post("/ajax/delete/999999", headers=XHR)
    out["ajax_delete_nonexistent"] = resp_summary(r)
    r = E().post(f"/ajax/delete/{k['emma']}", headers=XHR)
    out["ajax_delete_by_editor_without_delete_role"] = {"response": resp_summary(r),
                                                        "emma_still_there": bool(row(c, k["emma"]))}
    t2 = ensure_throwaway(c, "Colophon Spike Bulk Delete Me")
    r = c.post("/ajax/deleteselectedbooks", json_body={"selections": [t2]})
    out["deleteselectedbooks"] = {"book_id": t2, "response": resp_summary(r)}
    save_fixture("bulk/summary.json", out)
    say("bulk done")


# =========================================================================== 10 shelves
def opds_entries(xml: str) -> list[dict]:
    out = []
    for e in re.findall(r"<entry>(.*?)</entry>", xml, re.S):
        title = re.search(r"<title>(.*?)</title>", e, re.S)
        out.append({"title": title.group(1).strip() if title else None,
                    "id": (re.search(r"<id>(.*?)</id>", e) or [None, None])[1],
                    "links": re.findall(r'<link [^>]*href="([^"]+)"', e)[:3],
                    "content": (re.search(r"<content[^>]*>(.*?)</content>", e, re.S) or [None, None])[1]})
    return out


def sidebar_shelves(c: CWA) -> list[dict]:
    html = c.get("/", csrf=None).text
    out = []
    for sid, title, inner in re.findall(r'<a href="/shelf/(\d+)" title="([^"]*)">(.*?)</a>', html, re.S):
        out.append({"id": int(sid), "title_attr": title,
                    "text": re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", inner)).strip()})
    magic = re.findall(r'<a href="/magicshelf/(\d+)"[^>]*>(.*?)</a>', html, re.S)
    return out + [{"magic_id": int(i), "text": re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", t)).strip()}
                  for i, t in magic]


def section_shelves() -> None:
    c = A()
    k = ids()
    out: dict = {}
    basic = basic_client("admin")
    r = basic.get("/opds/shelfindex", csrf=None)
    save_fixture("shelves/opds_shelfindex_admin.xml", r.text)
    out["opds_shelfindex_admin"] = {"status": r.status, "ct": r.content_type, "entries": opds_entries(r.text)}
    r = basic_client("editor").get("/opds/shelfindex", csrf=None)
    save_fixture("shelves/opds_shelfindex_editor.xml", r.text)
    out["opds_shelfindex_editor"] = {"status": r.status, "entries": opds_entries(r.text)}
    side = sidebar_shelves(c)
    out["sidebar_admin"] = side
    out["sidebar_editor"] = sidebar_shelves(E())
    shelves = {s["title_attr"].rsplit(" (", 1)[0]: s["id"] for s in side if "id" in s}
    for name, sid in shelves.items():
        r = basic.get(f"/opds/shelf/{sid}", csrf=None)
        save_fixture(f"shelves/opds_shelf_{sid}.xml", r.text)
        out.setdefault("opds_shelf", {})[name] = {"id": sid, "status": r.status,
                                                  "titles": [e["title"] for e in opds_entries(r.text)]}
        h = c.get(f"/shelf/{sid}", csrf=None)
        out.setdefault("shelf_html_book_ids", {})[name] = sorted({int(x) for x in re.findall(r'href="/book/(\d+)"', h.text)})
        if name == "To Read":
            save_fixture(f"shelves/shelf_{sid}.html", h.text)
        ef = c.get(f"/shelf/edit/{sid}", csrf=None)
        p = parse_form(ef.text)
        out.setdefault("shelf_edit_form", {})[name] = {f["name"]: (f["value"], f.get("checked")) for f in p.fields
                                                       if f["name"] != "csrf_token"}
    r = basic.get("/opds/shelf/999999", csrf=None)
    out["opds_shelf_nonexistent"] = {"status": r.status, "entries": len(opds_entries(r.text))}
    # editor cannot see admin's private shelf
    priv = shelves.get("To Read")
    r = basic_client("editor").get(f"/opds/shelf/{priv}", csrf=None)
    out["opds_private_shelf_as_other_user"] = {"status": r.status, "entries": len(opds_entries(r.text))}
    # magic shelves
    r = basic.get("/opds/magicshelfindex", csrf=None)
    save_fixture("shelves/opds_magicshelfindex.xml", r.text)
    out["opds_magicshelfindex"] = {"status": r.status, "entries": opds_entries(r.text)}
    for e in opds_entries(r.text):
        m = re.search(r"/opds/magicshelf/(\d+)", " ".join(e["links"]) + (e["id"] or ""))
        if m:
            rr = basic.get(f"/opds/magicshelf/{m.group(1)}", csrf=None)
            save_fixture(f"shelves/opds_magicshelf_{m.group(1)}.xml", rr.text)
            out.setdefault("opds_magicshelf", {})[e["title"]] = {"status": rr.status,
                                                                 "titles": [x["title"] for x in opds_entries(rr.text)]}
            h = c.get(f"/magicshelf/{m.group(1)}", csrf=None)
            out.setdefault("magicshelf_html", {})[e["title"]] = {
                "status": h.status, "book_ids": sorted({int(x) for x in re.findall(r'href="/book/(\d+)"', h.text)})}
            g = c.get(f"/magicshelf/{m.group(1)}/edit", csrf=None)
            out.setdefault("magicshelf_edit_page_has_rules_json", {})[e["title"]] = bool(re.search(r'"condition"', g.text))
    # write operations on a scratch shelf
    w: dict = {}
    r = c.post("/shelf/create", data={"csrf_token": c.csrf_token(), "title": "Spike Shelf", "is_public": "on"})
    w["create"] = resp_summary(r, body=None)
    sid = int(re.search(r"/shelf/(\d+)", r.location or "").group(1)) if r.location else None
    w["created_id_from_location"] = sid
    r = c.post("/shelf/create", data={"csrf_token": c.csrf_token(), "title": "Spike Shelf", "is_public": "on"})
    w["create_duplicate_public_name"] = {"status": r.status, "flash": flash_messages(r.text)}
    b1, b2, b3 = k["emma"], k["sense"], k["persuasion"]
    w["add_xhr"] = resp_summary(c.post(f"/shelf/add/{sid}/{b1}", headers=XHR))
    w["add_xhr_again"] = resp_summary(c.post(f"/shelf/add/{sid}/{b1}", headers=XHR))
    w["add_non_xhr"] = resp_summary(c.post(f"/shelf/add/{sid}/{b2}", data={}), body=None)
    w["add_bad_book_xhr"] = resp_summary(c.post(f"/shelf/add/{sid}/999999", headers=XHR))
    w["add_bad_shelf_xhr"] = resp_summary(c.post(f"/shelf/add/999999/{b1}", headers=XHR))
    w["add_selected"] = resp_summary(c.post("/shelf/add_selected_to_shelf",
                                            json_body={"shelf_id": sid, "book_ids": [b1, b3, 999999]}))
    w["add_selected_all_new"] = resp_summary(c.post("/shelf/add_selected_to_shelf",
                                                    json_body={"shelf_id": sid, "book_ids": [k["huck"]]}))
    w["add_selected_empty"] = resp_summary(c.post("/shelf/add_selected_to_shelf",
                                                  json_body={"shelf_id": sid, "book_ids": []}))
    w["opds_after_adds"] = [e["title"] for e in opds_entries(basic.get(f"/opds/shelf/{sid}", csrf=None).text)]
    w["remove_xhr"] = resp_summary(c.post(f"/shelf/remove/{sid}/{b1}", headers=XHR))
    w["remove_xhr_again"] = resp_summary(c.post(f"/shelf/remove/{sid}/{b1}", headers=XHR))
    w["editor_add_to_admin_public_shelf"] = resp_summary(E().post(f"/shelf/add/{sid}/{b1}", headers=XHR))
    w["editor_add_to_admin_private_shelf"] = resp_summary(E().post(f"/shelf/add/{priv}/{b1}", headers=XHR))
    w["probe_add_to_admin_public_shelf"] = resp_summary(probe_client().post(f"/shelf/add/{sid}/{b2}", headers=XHR))
    r = c.post(f"/shelf/edit/{sid}", data={"csrf_token": c.csrf_token(), "title": "Spike Shelf Renamed"})
    w["edit_rename_make_private"] = {**resp_summary(r, body=None),
                                     "form_after": {f["name"]: (f["value"], f.get("checked")) for f in
                                                    parse_form(c.get(f"/shelf/edit/{sid}", csrf=None).text).fields
                                                    if f["name"] != "csrf_token"}}
    r = c.post(f"/shelf/edit/{sid}", data={"csrf_token": c.csrf_token(), "title": "Spike Shelf Renamed",
                                           "kobo_sync": "on"})
    w["edit_kobo_sync_on_when_kobo_disabled"] = {"status": r.status, "form_after": {
        f["name"]: (f["value"], f.get("checked")) for f in parse_form(c.get(f"/shelf/edit/{sid}", csrf=None).text).fields
        if f["name"] != "csrf_token"}}
    w["shelf_order_page"] = resp_summary(c.get(f"/shelf/order/{sid}", csrf=None), body=None)
    w["delete"] = resp_summary(c.post(f"/shelf/delete/{sid}", data={}), body=None)
    w["delete_again"] = resp_summary(c.post(f"/shelf/delete/{sid}", data={}), body=None)
    w["sidebar_after_delete"] = [s.get("title_attr") for s in sidebar_shelves(c) if "id" in s]
    out["writes"] = w
    # magic shelf JSON create/delete
    m: dict = {}
    r = c.post("/magicshelf", json_body={"name": "Spike Magic", "icon": "📚", "rules": {
        "condition": "AND", "rules": [{"id": "rating", "field": "rating", "type": "integer", "input": "select",
                                       "operator": "greater_or_equal", "value": 8}]}})
    m["create"] = resp_summary(r)
    msid = r.json().get("shelf_id") if r.status == 200 else None
    if msid:
        m["opds_feed"] = [e["title"] for e in opds_entries(basic.get(f"/opds/magicshelf/{msid}", csrf=None).text)]
        m["delete"] = resp_summary(c.post(f"/magicshelf/{msid}/delete", json_body={}))
    m["create_missing_rules"] = resp_summary(c.post("/magicshelf", json_body={"name": "x"}))
    out["magic_writes"] = m
    save_fixture("shelves/summary.json", out)
    say("shelves done")


# =========================================================================== 11 metadata providers
def section_metadata() -> None:
    c = A()
    out: dict = {}
    r = c.get("/metadata/provider", csrf=None)
    out["providers"] = resp_summary(r)
    t0 = time.time()
    r = c.post("/metadata/search", data={"query": "Hound of the Baskervilles Doyle"}, timeout=180)
    out["search_elapsed_s"] = round(time.time() - t0, 1)
    out["search_status"] = r.status
    try:
        res = r.json()
    except ValueError:
        res = None
    out["search_result_count"] = len(res) if isinstance(res, list) else None
    if isinstance(res, list):
        out["by_source"] = {}
        for x in res:
            src = (x.get("source") or {}).get("id") if isinstance(x.get("source"), dict) else str(x.get("source"))
            out["by_source"][src] = out["by_source"].get(src, 0) + 1
        out["result_keys"] = sorted({kk for x in res for kk in x})
        out["example_per_source"] = {}
        for x in res:
            src = (x.get("source") or {}).get("id")
            out["example_per_source"].setdefault(src, x)
        save_fixture("metadata/search_hound.json", res)
    r = c.post("/metadata/search", data={"query": ""})
    out["empty_query"] = resp_summary(r)
    r = c.post("/metadata/search", data={"query": "9780141439518"}, timeout=180)
    try:
        out["isbn_query_count"] = len(r.json())
        out["isbn_query_sources"] = sorted({(x.get("source") or {}).get("id") for x in r.json()})
    except ValueError:
        out["isbn_query"] = r.status
    save_fixture("metadata/summary.json", out)
    say("metadata done")


# =========================================================================== 12 upload
def section_upload() -> None:
    c = A()
    out: dict = {}
    title = f"Colophon Upload Probe {int(time.time())}"
    data = gen.make_epub(title, "Upload Probe Author", body="Upload timing probe.")
    t0 = time.time()
    r = c.post("/upload", files={"btn-upload": ("upload-probe.epub", data, "application/epub+zip")}, headers=XHR)
    out["new_book_response"] = resp_summary(r)
    appeared = None
    for _ in range(300):
        rows = c.get("/ajax/listbooks", params={"limit": 50}, csrf=None).json()["rows"]
        hit = [x for x in rows if x["title"] == title]
        if hit:
            appeared = hit[0]
            break
        time.sleep(0.5)
    out["seconds_until_in_listbooks"] = round(time.time() - t0, 1)
    out["new_row"] = appeared
    r = c.get("/ajax/emailstat", csrf=None)
    out["emailstat_after_upload"] = resp_summary(r)
    if appeared:
        bid = appeared["id"]
        t0 = time.time()
        r = c.post("/upload", data={"book_id": str(bid)},
                   files={"btn-upload-format": ("probe.pdf", gen.make_pdf(title, "Upload Probe Author", ["PDF format"]),
                                                "application/pdf")}, headers=XHR)
        out["add_format_response"] = resp_summary(r)
        fmts = None
        basic = basic_client("admin")
        for _ in range(240):
            fmts = basic.get(f"/ajax/book/{appeared['uuid']}", csrf=None).json()["formats"]
            if "PDF" in fmts:
                break
            time.sleep(0.5)
        out["seconds_until_format_visible"] = round(time.time() - t0, 1)
        out["formats_after"] = fmts
        r = c.post("/upload", data={"book_id": str(bid)},
                   files={"btn-upload-format": ("probe.epub", gen.make_epub(title, "X"), None)}, headers=XHR)
        out["add_existing_format_again_response"] = resp_summary(r)
        time.sleep(8)
        out["formats_after_duplicate_format"] = basic.get(f"/ajax/book/{appeared['uuid']}", csrf=None).json()["formats_metadata"] \
            if False else basic.get(f"/ajax/book/{appeared['uuid']}", csrf=None).json()["format_metadata"]
        out["delete_format_pdf"] = resp_summary(c.post(f"/delete/{bid}/PDF", data={}), body=None)
        out["delete_format_ajax_style"] = resp_summary(c.post(f"/delete/{bid}/EPUB", data={}, headers=XHR))
        out["delete_book"] = resp_summary(c.post(f"/ajax/delete/{bid}", headers=XHR))
    # multiple files in one request + disallowed extension + bad book id
    r = c.post("/upload", files={"btn-upload": ("evil.exe", b"MZ", None)}, headers=XHR)
    out["disallowed_extension"] = {**resp_summary(r), "flash_on_next_page": flash_messages(c.get("/", csrf=None).text)}
    r = c.post("/upload", data={"book_id": "999999"}, files={"btn-upload-format": ("x.pdf", b"%PDF-1.4", None)}, headers=XHR)
    out["format_for_missing_book"] = {**resp_summary(r), "flash_on_next_page": flash_messages(c.get("/", csrf=None).text)}
    r = c.post("/upload", data={}, files={}, headers=XHR)
    out["no_file_field"] = resp_summary(r, max_body=200)
    r = probe_client().post("/upload", files={"btn-upload": ("x.epub", b"PK", None)}, headers=XHR)
    out["probe_without_upload_role"] = resp_summary(r, max_body=200)
    pdf_title = f"Colophon PDF Probe {int(time.time())}"
    t0 = time.time()
    c.post("/upload", files={"btn-upload": ("pdf-probe.pdf", gen.make_pdf(pdf_title, "PDF Probe", ["x"]), None)},
           headers=XHR)
    hit = None
    for _ in range(240):
        rows = c.get("/ajax/listbooks", params={"limit": 50}, csrf=None).json()["rows"]
        hit = [x for x in rows if x["title"] == pdf_title]
        if hit:
            break
        time.sleep(0.5)
    if hit:
        out["new_pdf_upload"] = {"seconds": round(time.time() - t0, 1),
                                 "formats": basic_client("admin").get(f"/ajax/book/{hit[0]['uuid']}", csrf=None).json()["formats"]}
        c.post(f"/ajax/delete/{hit[0]['id']}", headers=XHR)
    else:
        out["new_pdf_upload"] = "did not appear within 120s"
    save_fixture("upload/summary.json", out)
    say("upload done")


# =========================================================================== 13 covers + downloads
def image_size(b: bytes):
    import struct
    if b[:8] == b"\x89PNG\r\n\x1a\n":
        return struct.unpack(">II", b[16:24])
    if b[:2] == b"\xff\xd8":
        i = 2
        while i < len(b):
            if b[i] != 0xFF:
                i += 1
                continue
            marker = b[i + 1]
            if marker in (0xC0, 0xC1, 0xC2):
                h, w = struct.unpack(">HH", b[i + 5:i + 9])
                return (w, h)
            seg = struct.unpack(">H", b[i + 2:i + 4])[0]
            i += 2 + seg
    if b[:4] == b"RIFF" and b[8:12] == b"WEBP":
        if b[12:16] == b"VP8 ":
            w, h = struct.unpack("<HH", b[26:30])
            return (w & 0x3FFF, h & 0x3FFF)
        if b[12:16] == b"VP8L":
            bits = int.from_bytes(b[21:25], "little")
            return ((bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
        if b[12:16] == b"VP8X":
            return (int.from_bytes(b[24:27], "little") + 1, int.from_bytes(b[27:30], "little") + 1)
    return None


def section_covers() -> None:
    c = A()
    k = ids()
    out: dict = {}
    for name in ("hound", "modest"):
        bid = k[name]
        for res in (None, "og", "sm", "md", "lg", "xl", "thumb"):
            path = f"/cover/{bid}" + (f"/{res}" if res else "")
            r = c.get(path, csrf=None)
            if r.status == 200 and r.content_type.startswith("image/"):
                save_fixture(f"covers/{name}_{res or 'default'}.{r.content_type.split('/')[1].split(';')[0].replace('svg+xml', 'svg')}", r.body)
            out.setdefault(name, {})[res or "(none)"] = {
                "status": r.status, "ct": r.content_type, "bytes": len(r.body), "size": image_size(r.body),
                "cache_control": r.headers.get("cache-control"), "etag": r.headers.get("etag"),
                "last_modified": r.headers.get("last-modified")}
        # second request: thumbnails generated on demand?
        r = c.get(f"/cover/{bid}/sm", csrf=None)
        out[name]["sm (second request)"] = {"ct": r.content_type, "size": image_size(r.body)}
    r = c.get(f"/cover/{k['hound']}/md", csrf=None, headers={"Accept": "image/webp,image/*"})
    out["accept_webp_md"] = {"ct": r.content_type, "size": image_size(r.body)}
    r = c.get("/cover/999999", csrf=None)
    out["nonexistent_book"] = resp_summary(r, body=None)
    basic = basic_client("admin")
    for path in (f"/opds/cover/{k['hound']}", f"/opds/cover_240_240/{k['hound']}", f"/opds/cover_90_90/{k['hound']}",
                 f"/opds/thumb_240_240/{k['hound']}", f"/opds/cover/{k['modest']}"):
        r = basic.get(path, csrf=None)
        out.setdefault("opds_covers", {})[path] = {"status": r.status, "ct": r.content_type, "size": image_size(r.body)}
    r = c.get(f"/series_cover/1/md", csrf=None)
    out["series_cover"] = {"status": r.status, "ct": r.content_type}
    # downloads
    d = {}
    for path in (f"/download/{k['pride']}/epub", f"/download/{k['pride']}/txt", f"/download/{k['pride']}/EPUB",
                 f"/download/{k['pride']}/pdf", f"/download/{k['pride']}/epub/anyname.epub",
                 f"/download/{k['gettysburg']}/pdf", f"/download/999999/epub"):
        r = c.get(path, csrf=None)
        d[path] = {"status": r.status, "ct": r.content_type, "bytes": len(r.body),
                   "content_disposition": r.headers.get("content-disposition"), "location": r.location}
    r = basic.get(f"/opds/download/{k['pride']}/epub/", csrf=None)
    d["/opds/download/<id>/epub/ (basic)"] = {"status": r.status, "ct": r.content_type, "bytes": len(r.body),
                                              "content_disposition": r.headers.get("content-disposition")}
    r = probe_client().get(f"/download/{k['pride']}/epub", csrf=None)
    d["probe (download role)"] = {"status": r.status, "bytes": len(r.body)}
    r = c.get(f"/download/{k['pride']}/epub", csrf=None, headers={"Range": "bytes=0-99"})
    d["range_request"] = {"status": r.status, "bytes": len(r.body), "accept_ranges": r.headers.get("accept-ranges"),
                          "content_range": r.headers.get("content-range")}
    out["downloads"] = d
    save_fixture("covers/summary.json", out)
    say("covers done")


# =========================================================================== 14 send
def section_send() -> None:
    c = A()
    k = ids()
    b = k["pride"]
    out: dict = {}
    me = E().get("/me", csrf=None)
    save_fixture("send/me_editor.html", me.text)
    p = parse_form(me.text)
    out["me_form_fields_editor"] = {f["name"]: f["value"] for f in p.fields
                                    if f["name"] in ("kindle_mail", "kindle_mail_subject", "email", "name",
                                                     "allow_additional_ereader_emails", "auto_send_enabled")}
    out["primaryEmail_js_editor"] = re.findall(r"window\.cwaUserData\.primaryEmail = ([^;]+);", E().get("/", csrf=None).text)
    out["book_detail_send_markup"] = re.findall(r'<[^>]+(?:send_selected|data-email|sendbtn|send-to)[^>]*>',
                                                E().get(f"/book/{b}", csrf=None).text)[:12]
    save_fixture("send/book_detail_editor.html", E().get(f"/book/{b}", csrf=None).text)
    out["send_smtp_unconfigured"] = resp_summary(E().post(f"/send/{b}/epub/0", headers=XHR))
    out["send_selected_smtp_unconfigured"] = resp_summary(E().post(
        f"/send_selected/{b}", data={"selected_emails": "a@example.invalid", "book_format": "epub", "convert": "0"},
        headers=XHR))
    out["emailstat_before"] = resp_summary(c.get("/ajax/emailstat", csrf=None))
    # configure an SMTP server that does not exist (inside the container nothing listens on 2525)
    mp = c.get("/admin/mailsettings", csrf=None)
    mform = parse_form(mp.text)
    out["mailsettings_fields"] = form_names(mp.text)
    orig = form_payload(mform.fields)
    payload = dict(orig)
    payload.update({"mail_server_type": "0", "mail_server": "127.0.0.1", "mail_port": "2525", "mail_use_ssl": "0",
                    "mail_login": "", "mail_from": "colophon-test <cwa@example.invalid>", "mail_size": "25"})
    payload.pop("test", None)
    payload.pop("gmail", None)
    payload.pop("invalidate", None)
    r = c.post("/admin/mailsettings", data=payload)
    out["configure_fake_smtp"] = {"status": r.status, "flash": flash_messages(r.text)}
    out["send_with_fake_smtp"] = resp_summary(E().post(f"/send/{b}/epub/0", headers=XHR))
    out["send_selected_with_fake_smtp"] = resp_summary(E().post(
        f"/send_selected/{b}", data={"selected_emails": "editor-reader@example.invalid, other@example.invalid",
                                     "book_format": "epub", "convert": "0"}, headers=XHR))
    out["send_selected_invalid_email"] = resp_summary(E().post(
        f"/send_selected/{b}", data={"selected_emails": "not-an-email", "book_format": "epub", "convert": "0"},
        headers=XHR))
    out["send_convert_1"] = resp_summary(E().post(f"/send/{k['frankenstein']}/pdf/1", headers=XHR))
    out["send_probe_without_ereader_address"] = resp_summary(probe_client().post(f"/send/{b}/epub/0", headers=XHR))
    time.sleep(8)
    out["emailstat_editor_after"] = resp_summary(E().get("/ajax/emailstat", csrf=None))
    out["emailstat_admin_after"] = resp_summary(c.get("/ajax/emailstat", csrf=None))
    # restore: back to the unconfigured default server name
    payload["mail_server"] = "mail.example.org"
    payload["mail_port"] = "25"
    r = c.post("/admin/mailsettings", data=payload)
    out["restore_mail_settings"] = {"status": r.status, "flash": flash_messages(r.text)}
    out["send_after_restore"] = resp_summary(E().post(f"/send/{b}/epub/0", headers=XHR))
    save_fixture("send/summary.json", out)
    say("send done")


# =========================================================================== 15 autocomplete
def section_autocomplete() -> None:
    c = A()
    out = {}
    for route, qs in (("get_authors_json", ["", "a", "doyle", "Twain", "zzz"]),
                      ("get_tags_json", ["", "fic", "Holmes", "zzz"]),
                      ("get_series_json", ["", "s", "holmes"]),
                      ("get_publishers_json", ["", "o", "Smith"]),
                      ("get_languages_json", ["", "en", "fr", "Fre", "deu"])):
        for q in qs:
            r = c.get(f"/{route}", params={"q": q} if q is not None else None, csrf=None)
            try:
                j = json.loads(r.text)
            except ValueError:
                j = r.text[:200]
            out.setdefault(route, {})[q or "(empty)"] = {"status": r.status, "ct": r.content_type,
                                                         "count": len(j) if isinstance(j, list) else None,
                                                         "result": j[:8] if isinstance(j, list) else j}
    r = c.get("/get_matching_tags", params={"title": "", "authors": "", "include_tag": "", "exclude_tag": ""}, csrf=None)
    out["get_matching_tags"] = resp_summary(r)
    save_fixture("autocomplete/summary.json", out)
    say("autocomplete done")


# =========================================================================== 16 version + roles
def section_identity() -> None:
    out: dict = {}
    for label, cl in (("admin", A()), ("editor", E()), ("probe", probe_client())):
        h = cl.get("/", csrf=None).text
        bd = cl.get(f"/book/{ids()['pride']}", csrf=None).text
        out[label] = {
            "nav_admin_link(top_admin)": 'id="top_admin"' in h,
            "nav_upload_input(btn-upload)": 'id="btn-upload"' in h,
            "canEditBooks_js": (re.search(r"canEditBooks = (\w+)", h) or [None, None])[1],
            "book_detail_edit_link": f'/admin/book/{ids()["pride"]}' in bd,
            "book_detail_download_links": len(re.findall(r'href="/download/', bd)),
            "book_detail_delete_button": "delete_confirm" in bd or 'id="delete_confirm"' in bd,
            "book_detail_send_button": "send_selected" in bd or "/send/" in bd,
            "create_shelf_link": "/shelf/create" in h,
            "admin_book_form_status": cl.get(f"/admin/book/{ids()['pride']}", csrf=None).status,
            "listusers_status": cl.get("/ajax/listusers", params={"limit": 5}, csrf=None).status,
            "me_status": cl.get("/me", csrf=None).status,
        }
    r = A().get("/package-versions", csrf=None)
    save_fixture("identity/package_versions.html", r.text)
    rows = re.findall(r"<tr>\s*<th[^>]*>(.*?)</th>\s*<td[^>]*>(.*?)</td>", r.text, re.S) or \
        re.findall(r"<td[^>]*>([^<]+)</td>\s*<td[^>]*>([^<]+)</td>", r.text)
    out["package_versions_status"] = r.status
    out["package_versions_rows"] = [(a.strip(), b.strip()) for a, b in rows][:12]
    r = probe_client().get("/package-versions", csrf=None)
    out["package_versions_probe"] = {"status": r.status, "has_cwa_version": "v4.0.8" in r.text}
    h = A().get("/", csrf=None).text
    out["version_strings_in_index_html"] = sorted(set(re.findall(r"v\d+\.\d+\.\d+", h)))[:10]
    out["login_page_version_strings"] = sorted(set(re.findall(r"v\d+\.\d+\.\d+",
                                                          CWA(BASE, "x", "", jar_name="anon").get("/login", csrf=None).text)))
    r = A().get("/ajax/listusers", params={"limit": 10}, csrf=None)
    lu = r.json()
    out["listusers_keys"] = sorted(lu.keys())
    out["listusers_row_keys"] = sorted(lu["rows"][0].keys()) if lu.get("rows") else []
    out["listusers_roles"] = {u["name"]: {"role": u.get("role"), "kindle_mail": u.get("kindle_mail")} for u in lu["rows"]}
    out["health"] = resp_summary(CWA(BASE, "x", "", jar_name="anon").get("/health", csrf=None))
    out["opds_root_basic"] = {"status": basic_client("editor").get("/opds", csrf=None).status}
    out["opds_stats"] = resp_summary(basic_client("admin").get("/opds/stats", csrf=None))
    save_fixture("identity/summary.json", out)
    say("identity done")


# =========================================================================== 17 custom columns
def section_customcols() -> None:
    c = A()
    k = ids()
    out: dict = {}
    out["definitions_from_db"] = docker_sql("select id,label,name,datatype,is_multiple,display from custom_columns")
    for cid in (1, 2, 3, 99):
        r = c.get(f"/ajax/getcustomenum/{cid}", csrf=None)
        out.setdefault("getcustomenum", {})[cid] = {"status": r.status, "ct": r.content_type,
                                                    "body": r.text[:300]}
    page = c.get(f"/admin/book/{k['dracula']}", csrf=None).text
    blocks = re.findall(r'(<label for="custom_column_\d+">.*?</div>)', page, re.S)
    out["edit_form_custom_column_markup"] = [re.sub(r"\s+", " ", b)[:600] for b in blocks]
    out["listbooks_dracula"] = {kk: v for kk, v in row(c, k["dracula"]).items() if kk.startswith("custom")}
    out["table_page_columns"] = re.findall(r'data-field="(custom_column_\d+)"[^>]*>([^<]*)<', c.get("/table", csrf=None).text)
    save_fixture("customcols/summary.json", out)
    say("customcols done")


def docker_sql(q: str):
    import subprocess
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/calibre-library/metadata.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1]).fetchall()))")
    return json.loads(subprocess.check_output(["docker", "exec", "colophon-cwa-test", "python3", "-c", code, q]))


# =========================================================================== 18 admin / CWA routes (read-only)
def section_admin() -> None:
    c = A()
    out: dict = {}
    for path in ("/duplicates/status", "/convert-library-status", "/epub-fixer-status", "/cwa-library-refresh/messages",
                 "/cwa-scheduled/upcoming", "/cwa-scheduled/upcoming-ops", "/cwa-check-monitoring",
                 "/user_profiles.json", "/admin/alive"):
        r = c.get(path, csrf=None)
        out[path] = resp_summary(r, max_body=1500)
        if r.content_type.startswith("application/json") or path.endswith("status"):
            save_fixture("admin/" + path.strip("/").replace("/", "_") + ".json", resp_summary(r, max_body=20000))
    r = c.get("/duplicates", csrf=None)
    save_fixture("admin/duplicates.html", r.text)
    out["/duplicates"] = {"status": r.status, "ct": r.content_type, "length": len(r.body),
                          "group_markers": len(re.findall(r'data-group-hash="', r.text))}
    for path in ("/cwa-convert-library-overview", "/cwa-epub-fixer-overview", "/cwa-settings", "/admin/view",
                 "/cwa-stats-show"):
        r = c.get(path, csrf=None)
        out[path] = {"status": r.status, "ct": r.content_type, "length": len(r.body)}
    # editor (non-admin)
    for path in ("/duplicates/status", "/convert-library-status", "/cwa-library-refresh/messages"):
        r = E().get(path, csrf=None)
        out[f"editor {path}"] = resp_summary(r, body=None)
    # library refresh: safe on the test server (re-scans the ingest folder, which is empty)
    r = c.post("/cwa-library-refresh", json_body={}, csrf=None)
    out["POST /cwa-library-refresh (no csrf; route is csrf-exempt)"] = resp_summary(r)
    time.sleep(6)
    out["/cwa-library-refresh/messages after"] = resp_summary(c.get("/cwa-library-refresh/messages", csrf=None))
    r = E().post("/cwa-library-refresh", json_body={}, csrf=None)
    out["editor POST /cwa-library-refresh"] = resp_summary(r)
    # kobo settings visibility on shelves
    out["kobo_sync_enabled_in_config"] = "config_kobo_sync" in c.get("/admin/config", csrf=None).text
    cfg = parse_form(c.get("/admin/config", csrf=None).text)
    out["admin_config_feature_flags"] = {f["name"]: (f["value"], f.get("checked")) for f in cfg.fields
                                         if f["name"] in ("config_kobo_sync", "config_uploading", "config_anonbrowse",
                                                          "config_public_reg", "config_remote_login",
                                                          "config_kobo_proxy", "config_session",
                                                          "config_ratelimiter", "config_upload_formats",
                                                          "config_hardcover_sync", "config_books_per_page")}
    save_fixture("admin/summary.json", out)
    say("admin done")


# =========================================================================== perf: large listbooks pages
def section_perf() -> None:
    """Temporarily add N empty records with calibredb, time listbooks, then remove them."""
    import subprocess
    n = int(os.environ.get("SPIKE_PERF_BOOKS", "3000"))
    c = A()
    before_ids = {x["id"] for x in c.get("/ajax/listbooks", params={"limit": 100000}, csrf=None).json()["rows"]}
    say(f"perf: adding {n} empty records")
    script = ("import sys\nfrom calibre.library import db\nfrom calibre.ebooks.metadata.book.base import Metadata\n"
              "d=db('/calibre-library').new_api\nn=int(sys.argv[1]) if len(sys.argv)>1 else 0\n"
              f"for i in range({n}):\n"
              "    mi=Metadata('Perf Record %05d' % i, ['Perf Author %03d' % (i % 400)])\n"
              "    mi.tags=['perf','perf-%d' % (i % 50)]\n"
              "    mi.series='Perf Series %d' % (i % 100); mi.series_index=(i % 7)+1\n"
              "    mi.comments='<p>Synthetic record %d for timing.</p>' % i\n"
              "    mi.publisher='Perf House'; mi.languages=['eng']\n"
              "    d.create_book_entry(mi)\n")
    subprocess.run(["docker", "exec", "-u", "abc", "colophon-cwa-test", "calibre-debug", "-c", script], check=True,
                   capture_output=True)
    out = {"records_added": n}
    total = c.get("/ajax/listbooks", params={"limit": 1}, csrf=None).json()["total"]
    out["total_after_add"] = total
    timings = {}
    for lim in (100, 500, 1000, 2000, 5000):
        r = c.get("/ajax/listbooks", params={"offset": 0, "limit": lim}, csrf=None, timeout=300)
        timings[lim] = {"status": r.status, "rows": len(r.json()["rows"]), "seconds": round(r.elapsed, 2),
                        "bytes": len(r.body)}
    out["listbooks_timings"] = timings
    t0 = time.time()
    seen = 0
    off = 0
    while True:
        r = c.get("/ajax/listbooks", params={"offset": off, "limit": 500}, csrf=None, timeout=300)
        rows = r.json()["rows"]
        seen += len(rows)
        off += 500
        if len(rows) < 500:
            break
    out["full_sync_500_per_page"] = {"seconds": round(time.time() - t0, 2), "rows": seen}
    r = basic_client("admin").get("/opds/new", csrf=None, timeout=300)
    out["opds_new_page_seconds"] = round(r.elapsed, 2)
    out["opds_new_entries_per_page"] = r.text.count("<entry>")
    # clean up: remove exactly the records that were added
    after = c.get("/ajax/listbooks", params={"limit": 100000}, csrf=None, timeout=300).json()["rows"]
    added = sorted(x["id"] for x in after if x["id"] not in before_ids and x["title"].startswith("Perf Record "))
    rm = ("from calibre.library import db\nd=db('/calibre-library').new_api\n"
          f"d.remove_books({added!r}, permanent=True)\n")
    subprocess.run(["docker", "exec", "-u", "abc", "colophon-cwa-test", "calibre-debug", "-c", rm], check=True,
                   capture_output=True)
    out["removed"] = len(added)
    out["total_after_cleanup"] = c.get("/ajax/listbooks", params={"limit": 1}, csrf=None).json()["total"]
    save_fixture("perf/summary.json", out)
    say("perf done")


# =========================================================================== Kobo shelf flag (temporarily enables Kobo sync)
def post_config_and_wait(c: CWA, payload: dict) -> dict:
    """/admin/ajaxconfig restarts the web server in-process when Kobo settings change."""
    try:
        r = c.post("/admin/ajaxconfig", data=payload, headers=XHR)
        res = resp_summary(r, max_body=400)
    except OSError as e:  # connection dropped by the restart
        res = {"error": repr(e)}
    t0 = time.time()
    for _ in range(120):
        time.sleep(1)
        try:
            if c.get("/login", csrf=None).status in (200, 302):
                break
        except OSError:
            pass
    res["seconds_until_back"] = round(time.time() - t0, 1)
    res["session_still_valid_after_restart"] = c.session_ok()
    return res


def section_kobo() -> None:
    c = A()
    out: dict = {}
    page = c.get("/admin/config", csrf=None)
    form = parse_form(page.text)
    orig = form_payload(form.fields)
    for junk in ("query", "btn-upload", "btn-upload2"):
        orig.pop(junk, None)
    on = dict(orig)
    on["config_kobo_sync"] = "on"
    out["enable_kobo"] = post_config_and_wait(c, on)
    ef = c.get("/shelf/create", csrf=None)
    out["shelf_create_form_with_kobo"] = form_names(ef.text.split('<form', 2)[-1] if False else ef.text)
    r = c.post("/shelf/create", data={"csrf_token": c.csrf_token(), "title": "Spike Kobo Shelf", "kobo_sync": "on"})
    sid = int(re.search(r"/shelf/(\d+)", r.location or "/shelf/0").group(1))
    out["create_kobo_shelf"] = resp_summary(r, body=None)
    f = parse_form(c.get(f"/shelf/edit/{sid}", csrf=None).text)
    out["kobo_shelf_edit_form"] = {x["name"]: (x["value"], x.get("checked")) for x in f.fields if x["name"] in ("title", "is_public", "kobo_sync")}
    side = c.get("/", csrf=None).text
    out["sidebar_markup_for_kobo_shelf"] = re.findall(rf'<a href="/shelf/{sid}"[^>]*>.*?</a>', side, re.S)[:1]
    out["opds_shelfindex_entry"] = [e for e in opds_entries(basic_client("admin").get("/opds/shelfindex", csrf=None).text)
                                    if e["id"] == f"/opds/shelf/{sid}"]
    shelf_page = c.get(f"/shelf/{sid}", csrf=None).text
    out["shelf_page_mentions_kobo"] = re.findall(r"[^<>]*[Kk]obo[^<>]*", shelf_page)[:6]
    me = parse_form(c.get("/me", csrf=None).text)
    out["me_kobo_fields"] = {x["name"]: (x["value"], x.get("checked")) for x in me.fields if "kobo" in x["name"]}
    c.post(f"/shelf/delete/{sid}", data={})
    off = dict(orig)
    off.pop("config_kobo_sync", None)
    out["restore_kobo_off"] = post_config_and_wait(c, off)
    out["kobo_after_restore"] = {x["name"]: x.get("checked") for x in parse_form(c.get("/admin/config", csrf=None).text).fields
                                 if x["name"] == "config_kobo_sync"}
    save_fixture("shelves/kobo_summary.json", out)
    say("kobo done")


SECTIONS = {
    "auth": section_auth,
    "csrf": section_csrf,
    "listbooks": section_listbooks,
    "bookdata": section_bookdata,
    "editbooks": section_editbooks,
    "editform": section_editform,
    "toggles": section_toggles,
    "bulk": section_bulk,
    "shelves": section_shelves,
    "metadata": section_metadata,
    "upload": section_upload,
    "covers": section_covers,
    "send": section_send,
    "autocomplete": section_autocomplete,
    "identity": section_identity,
    "customcols": section_customcols,
    "admin": section_admin,
    "kobo": section_kobo,
    "perf": section_perf,
}

if __name__ == "__main__":
    wanted = sys.argv[1:] or list(SECTIONS)
    for name in wanted:
        SECTIONS[name]()
