"""Phase 6 API spike against the local Shelfmark v1.8.0 test server.

    mise exec -- python spike/shelfmark_spike.py              # every section
    mise exec -- python spike/shelfmark_spike.py auth requests  # chosen sections

Writes pretty-printed, redacted responses to Fixtures/shelfmark-1.8.0/live/<section>/ and a
summary.json per section (status, timing, headers of interest). Everything here is
live-verified. Release search results and the download queue cannot be exercised live (the
test server deliberately has no release source); their fixtures are hand-built from the
v1.8.0 source and live in Fixtures/shelfmark-1.8.0/source-derived/ (see its README).

Safety: talks to 127.0.0.1 only (spike/shelfmark.py refuses anything else). Never enables a
release source. The only download calls it makes are ones the server refuses before any
network access: a missing field, a policy refusal, or a source that is not configured.
Requests it creates are cancelled or rejected, then dismissed, at the end of the section.
"""
from __future__ import annotations

import json
import os
import re
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from shelfmark import ACCOUNTS, REPO, Resp, Shelfmark, account, clients, load_env  # noqa: E402

OUT = os.path.join(REPO, "Fixtures", "shelfmark-1.8.0", "live")
env = load_env()
C = clients(env)
STABLE_QUERY = "pride and prejudice austen"
ISBN_QUERY = "9780141439518"  # Penguin Classics Pride and Prejudice


def redact(text: str) -> str:
    text = text.replace(env["SHELFMARK_API_KEY"], "<api-key>")
    for k in ("SHELFMARK_ADMIN_PASSWORD", "SHELFMARK_READER_PASSWORD", "SHELFMARK_REQUESTER_PASSWORD",
              "CWA_ADMIN_PASSWORD", "CWA_EDITOR_PASSWORD", "CWA_PROBE_PASSWORD"):
        if env.get(k):
            text = text.replace(env[k], "<password>")
    return re.sub(r"(shelfmark_session=)[^;\"]+", r"\1<redacted>", text)


class Section:
    def __init__(self, name: str):
        self.name = name
        self.dir = os.path.join(OUT, name)
        os.makedirs(self.dir, exist_ok=True)
        self.summary: dict[str, dict] = {}

    def record(self, label: str, resp: Resp, *, keep_body: bool = True) -> Resp:
        ctype = resp.headers.get("Content-Type", "")
        entry = {
            "request": f"{resp.method} {resp.path}",
            "status": resp.status,
            "content_type": ctype,
            "elapsed_s": round(resp.elapsed, 3),
            "set_cookie": [redact(c) for c in resp.set_cookies],
        }
        if "json" in ctype and resp.body:
            body = resp.json()
            if keep_body:
                with open(os.path.join(self.dir, f"{label}.json"), "w", encoding="utf-8") as fh:
                    fh.write(redact(json.dumps(body, indent=2, sort_keys=True, ensure_ascii=False)) + "\n")
            entry["body_kind"] = type(body).__name__
            if isinstance(body, dict):
                entry["keys"] = sorted(body.keys())
                if "error" in body:
                    entry["error"] = body["error"]
                    entry["code"] = body.get("code")
        else:
            entry["bytes"] = len(resp.body)
        self.summary[label] = entry
        print(f"  {label}: {resp.status} {entry.get('error', '')} ({entry['elapsed_s']}s)")
        return resp

    def note(self, label: str, value) -> None:
        self.summary[label] = {"note": value}

    def close(self) -> None:
        with open(os.path.join(self.dir, "summary.json"), "w", encoding="utf-8") as fh:
            fh.write(redact(json.dumps(self.summary, indent=2, sort_keys=True, ensure_ascii=False)) + "\n")


def login(name: str) -> Shelfmark:
    client = C[name]
    client.ensure_login(account(env, name)[1])
    return client


# --- sections -------------------------------------------------------------------------------

def s_health(s: Section):
    s.record("health", C["anon"].get("/api/health"))
    s.record("config_anonymous", C["anon"].get("/api/config"))
    s.record("unknown_api_route", C["anon"].get("/api/does-not-exist"))


def s_auth(s: Section):
    fresh = Shelfmark(env["SHELFMARK_URL"])  # no stored cookies
    s.record("check_anonymous", fresh.get("/api/auth/check"))
    s.record("login_no_body", fresh.request("POST", "/api/auth/login"))
    s.record("login_missing_password", fresh.post("/api/auth/login", {"username": account(env, "reader")[0]}))
    # One wrong password (10 in a row lock the account for 30 minutes; the success below clears it).
    s.record("login_wrong_password", fresh.post("/api/auth/login", {"username": account(env, "reader")[0], "password": "wrong"}))
    s.record("login_ok", fresh.post("/api/auth/login", {"username": account(env, "reader")[0],
                                                          "password": account(env, "reader")[1], "remember_me": True}))
    s.record("check_signed_in", fresh.get("/api/auth/check"))
    s.record("users_me_edit_context", fresh.get("/api/users/me/edit-context"))
    s.record("status_signed_in", fresh.get("/api/status"))
    s.record("logout", fresh.post("/api/auth/logout"))
    s.record("check_after_logout", fresh.get("/api/auth/check"))
    s.record("status_after_logout", fresh.get("/api/status"))
    admin = Shelfmark(env["SHELFMARK_URL"])
    s.record("login_admin_no_remember", admin.post("/api/auth/login", {"username": account(env, "admin")[0],
                                                                         "password": account(env, "admin")[1]}))
    s.record("check_admin", admin.get("/api/auth/check"))
    admin.post("/api/auth/logout")


def s_auth_cwa(s: Section):
    """Phase 7: AUTH_METHOD=cwa. Passwords are checked against CWA's app.db; the admin flag is
    CWA's admin role bit. Shelfmark's own lockout applies, CWA's login rate limit does not."""
    base = env["SHELFMARK_URL"]
    fresh = Shelfmark(base)
    s.record("check_anonymous", fresh.get("/api/auth/check"))
    s.record("login_wrong_password", fresh.post("/api/auth/login", {"username": account(env, "reader")[0], "password": "wrong"}))
    s.record("login_builtin_account_inactive", fresh.post("/api/auth/login", {
        "username": env["SHELFMARK_READER_USER"], "password": env["SHELFMARK_READER_PASSWORD"]}))
    s.record("login_user", fresh.post("/api/auth/login", {"username": account(env, "reader")[0],
                                                            "password": account(env, "reader")[1], "remember_me": True}))
    s.record("check_user", fresh.get("/api/auth/check"))
    s.record("edit_context_user", fresh.get("/api/users/me/edit-context"))
    s.record("request_policy_user", fresh.get("/api/request-policy"))
    s.record("logout_user", fresh.post("/api/auth/logout"))
    admin = Shelfmark(base)
    s.record("login_admin", admin.post("/api/auth/login", {"username": account(env, "admin")[0],
                                                             "password": account(env, "admin")[1]}))
    s.record("check_admin", admin.get("/api/auth/check"))
    s.record("edit_context_admin", admin.get("/api/users/me/edit-context"))
    admin.post("/api/auth/logout")
    key = Shelfmark(base, api_key=env["SHELFMARK_API_KEY"])
    s.record("check_with_key", key.get("/api/auth/check"))
    s.record("edit_context_with_key", key.get("/api/users/me/edit-context"))
    s.note("no_key_configured", "Verified on a throwaway container without SHELFMARK_API_KEY: "
           "Authorization: Bearer <any> and X-Api-Key: <any> both answer 401 (the request falls "
           "through to session auth); /api/auth/check is unchanged.")


def s_apikey(s: Section):
    base = env["SHELFMARK_URL"]
    bearer = Shelfmark(base, api_key=env["SHELFMARK_API_KEY"], key_header="bearer")
    xkey = Shelfmark(base, api_key=env["SHELFMARK_API_KEY"], key_header="x-api-key")
    wrong = Shelfmark(base, api_key="not-the-key")
    s.record("status_bearer", bearer.get("/api/status"))
    s.record("status_x_api_key", xkey.get("/api/status"))
    s.record("status_wrong_key", wrong.get("/api/status"))
    s.record("auth_check_with_key", bearer.get("/api/auth/check"))
    s.record("request_policy_with_key", bearer.get("/api/request-policy"))
    s.record("users_me_with_key", bearer.get("/api/users/me/edit-context"))
    s.record("activity_snapshot_with_key", bearer.get("/api/activity/snapshot"))
    s.record("admin_users_with_key", bearer.get("/api/admin/users"))


def s_config(s: Section):
    reader = login("reader")
    requester = login("requester")
    s.record("config_reader", reader.get("/api/config"))
    s.record("metadata_providers", reader.get("/api/metadata/providers"))
    s.record("metadata_config", reader.get("/api/metadata/config", query={"content_type": "ebook"}))
    s.record("metadata_config_audiobook", reader.get("/api/metadata/config", query={"content_type": "audiobook"}))
    s.record("metadata_config_unknown_provider", reader.get("/api/metadata/config", query={"provider": "nope"}))
    s.record("release_sources", reader.get("/api/release-sources"))
    s.record("request_policy_reader", reader.get("/api/request-policy"))
    s.record("request_policy_requester", requester.get("/api/request-policy"))
    s.record("request_policy_admin_key", C["key"].get("/api/request-policy"))
    s.record("settings_as_user", reader.get("/api/settings"), keep_body=False)


def s_metadata(s: Section):
    reader = login("reader")
    r = s.record("search_query", reader.get("/api/metadata/search", query={"query": STABLE_QUERY, "limit": 10, "content_type": "ebook"}))
    s.record("search_page2", reader.get("/api/metadata/search", query={"query": STABLE_QUERY, "limit": 10, "page": 2}))
    s.record("search_isbn", reader.get("/api/metadata/search", query={"query": ISBN_QUERY, "limit": 5}))
    s.record("search_fields", reader.get("/api/metadata/search", query={"title": "The Hound of the Baskervilles",
                                                                         "author": "Arthur Conan Doyle", "limit": 5}))
    s.record("search_sort_newest", reader.get("/api/metadata/search", query={"query": "frankenstein", "limit": 5, "sort": "newest"}))
    s.record("search_empty", reader.get("/api/metadata/search", query={"query": ""}))
    s.record("search_unknown_provider", reader.get("/api/metadata/search", query={"query": "x", "provider": "nope"}))
    s.record("search_disabled_provider", reader.get("/api/metadata/search", query={"query": "x", "provider": "hardcover"}))
    s.record("search_no_results", reader.get("/api/metadata/search", query={"query": "zzqxjv colophon nonexistent qqq", "limit": 5}))
    books = (r.json() or {}).get("books") or []
    if books:
        first = books[0]
        s.record("book_detail", reader.get(f"/api/metadata/book/{first['provider']}/{first['provider_id']}"))
        cover = first.get("cover_url")
        if cover:
            s.record("cover", reader.get(cover), keep_body=False)
    s.record("book_not_found", reader.get("/api/metadata/book/openlibrary/OL1W999999999"))
    s.record("book_unknown_provider", reader.get("/api/metadata/book/nope/1"))
    s.record("field_options", reader.get("/api/metadata/field-options", query={"field": "author", "query": "austen"}))


def s_releases(s: Section):
    reader = login("reader")
    requester = login("requester")
    search = reader.get("/api/metadata/search", query={"query": STABLE_QUERY, "limit": 1}).json()
    book = search["books"][0]
    q = {"provider": book["provider"], "book_id": book["provider_id"], "content_type": "ebook", "title": book["title"]}
    s.record("releases_no_sources", reader.get("/api/releases", query=q))
    s.record("releases_missing_params", reader.get("/api/releases"))
    s.record("releases_unknown_provider", reader.get("/api/releases", query={"provider": "nope", "book_id": "1"}))
    s.record("releases_requester_request_book", requester.get("/api/releases", query=q))
    s.record("releases_audiobook", reader.get("/api/releases", query={**q, "content_type": "audiobook"}))
    # Refused before any network access:
    s.record("download_no_body", reader.request("POST", "/api/releases/download"))
    s.record("download_missing_source_id", reader.post("/api/releases/download", {"source": "prowlarr", "title": "x"}))
    s.record("download_missing_source", reader.post("/api/releases/download", {"source_id": "x", "title": "x"}))
    s.record("download_unconfigured_source", reader.post("/api/releases/download", {
        "source": "prowlarr", "source_id": "colophon-spike-not-a-release", "title": "Spike", "format": "epub"}))
    s.record("download_requester_policy", requester.post("/api/releases/download", {
        "source": "prowlarr", "source_id": "colophon-spike-not-a-release", "title": "Spike", "format": "epub",
        "content_type": "ebook"}))


def s_queue(s: Section):
    reader = login("reader")
    s.record("status", reader.get("/api/status"))
    s.record("downloads_active", reader.get("/api/downloads/active"))
    s.record("queue_order", reader.get("/api/queue/order"))
    s.record("activity_snapshot", reader.get("/api/activity/snapshot"))
    s.record("activity_history", reader.get("/api/activity/history", query={"limit": 50, "offset": 0}))
    s.record("cancel_unknown", reader.delete("/api/download/colophon-spike-unknown/cancel"))
    s.record("retry_unknown", reader.post("/api/download/colophon-spike-unknown/retry"))
    s.record("dismiss_bad_key", reader.post("/api/activity/dismiss", {"item_type": "download", "item_key": "nope"}))
    s.record("dismiss_unknown_download", reader.post("/api/activity/dismiss", {"item_type": "download", "item_key": "download:colophon-spike-unknown"}))
    s.record("localdownload_missing", reader.get("/api/localdownload", query={"id": "colophon-spike-unknown"}))
    s.record("status_key", C["key"].get("/api/status"))


def s_requests(s: Section):
    reader = login("reader")
    requester = login("requester")
    admin = login("admin")
    search = requester.get("/api/metadata/search", query={"query": "the time machine wells", "limit": 1}).json()
    book = search["books"][0]
    book_data = {
        "title": book["title"], "author": ", ".join(book["authors"]), "content_type": "ebook",
        "provider": book["provider"], "provider_id": book["provider_id"], "year": str(book.get("publish_year") or ""),
        "preview": book.get("cover_url"), "source_url": book.get("source_url"),
    }
    payload = {"book_data": book_data, "release_data": None, "note": "Colophon spike: please ignore",
               "context": {"source": "*", "content_type": "ebook", "request_level": "book"}}
    created = s.record("create_book_request", requester.post("/api/requests", payload)).json()
    s.record("create_duplicate", requester.post("/api/requests", payload))
    s.record("create_no_book_data", requester.post("/api/requests", {"context": {"source": "*"}}))
    s.record("create_release_level_for_request_book", requester.post("/api/requests", {
        **payload, "release_data": {"source": "prowlarr", "source_id": "x", "title": "x"},
        "context": {"source": "prowlarr", "content_type": "ebook", "request_level": "release"}}))
    s.record("reader_book_request_in_download_mode", reader.post("/api/requests", payload))
    s.record("list_own", requester.get("/api/requests"))
    s.record("list_own_pending", requester.get("/api/requests", query={"status": "pending"}))
    s.record("list_bad_status", requester.get("/api/requests", query={"status": "bogus"}))
    s.record("admin_list_as_user", requester.get("/api/admin/requests"))
    s.record("admin_list_pending", admin.get("/api/admin/requests", query={"status": "pending"}))
    s.record("admin_counts", admin.get("/api/admin/requests/count"))
    s.record("activity_snapshot_requester", requester.get("/api/activity/snapshot"))
    s.record("activity_snapshot_admin", admin.get("/api/activity/snapshot"))
    rid = created["id"]
    s.record("admin_fulfil_book_level_without_release", admin.post(f"/api/admin/requests/{rid}/fulfil", {}))
    s.record("admin_reject", admin.post(f"/api/admin/requests/{rid}/reject", {"admin_note": "Colophon spike"}))
    s.record("admin_reject_again", admin.post(f"/api/admin/requests/{rid}/reject", {}))
    s.record("admin_reopen", admin.post(f"/api/admin/requests/{rid}/reopen", {}))
    s.record("cancel_own", requester.delete(f"/api/requests/{rid}"))
    s.record("cancel_again", requester.delete(f"/api/requests/{rid}"))
    s.record("cancel_unknown", requester.delete("/api/requests/999999"))
    s.record("list_after", requester.get("/api/requests"))
    s.record("dismiss_request", requester.post("/api/activity/dismiss", {"item_type": "request", "item_key": f"request:{rid}"}))
    s.record("history_after_dismiss", requester.get("/api/activity/history"))
    s.record("history_clear", requester.delete("/api/activity/history"))
    s.record("activity_snapshot_after", requester.get("/api/activity/snapshot"))


SECTIONS = {
    "health": s_health, "auth": s_auth, "auth_cwa": s_auth_cwa, "apikey": s_apikey, "config": s_config, "metadata": s_metadata,
    "releases": s_releases, "queue": s_queue, "requests": s_requests,
}


def main(argv: list[str]) -> None:
    chosen = argv or list(SECTIONS)
    for name in chosen:
        print(f"[{name}]")
        section = Section(name)
        started = time.monotonic()
        SECTIONS[name](section)
        section.note("_section_seconds", round(time.monotonic() - started, 2))
        section.close()


if __name__ == "__main__":
    main(sys.argv[1:])
