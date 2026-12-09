"""Writes the source-derived Shelfmark v1.8.0 fixtures (no server needed).

    mise exec -- python spike/shelfmark_synthetic.py

The test server has no release source (by design: no piracy sources, no copyrighted
downloads), so release search results and a moving download queue cannot be recorded live.
These fixtures are built by hand from the v1.8.0 source:

  * Release:            shelfmark/release_sources/__init__.py (Release dataclass),
                        src/frontend/src/types/index.ts (Release, ReleasesResponse)
  * Queue task:         shelfmark/download/orchestrator.py `_task_to_dict`
  * History download:   shelfmark/core/download_history_service.py `to_download_payload`
  * Progress message:   shelfmark/download/clients/base_handler.py `_build_progress_message`
  * Queue/cancel/retry: shelfmark/core/queue_routes.py, shelfmark/core/releases_routes.py
  * Requests:           shelfmark/core/request_routes.py, requests_service.py

Every value is synthetic: public-domain titles, ids prefixed `synthetic-`, URLs on
`example.invalid`. Field names, nesting, types and status strings follow the source exactly.
"""
from __future__ import annotations

import json
import os

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(REPO, "Fixtures", "shelfmark-1.8.0", "source-derived")
MARK = {"_fixture": "source-derived from Shelfmark v1.8.0; synthetic values; not recorded from a server"}
T0 = 1797000000.0  # fixed epoch seconds so fixtures are stable


def write(name: str, body) -> None:
    os.makedirs(OUT, exist_ok=True)
    if isinstance(body, dict):
        body = {**MARK, **body}
    with open(os.path.join(OUT, f"{name}.json"), "w", encoding="utf-8") as fh:
        fh.write(json.dumps(body, indent=2, sort_keys=True, ensure_ascii=False) + "\n")


BOOK = {
    "authors": ["Mary Shelley"], "cover_aspect": None,
    "cover_url": "/api/covers/openlibrary_OL450063W?url=aHR0cHM6Ly9leGFtcGxlLmludmFsaWQvY292ZXIuanBn",
    "description": "A synthetic description.", "display_fields": [], "genres": ["Fiction"],
    "isbn_10": None, "isbn_13": "9780141439471", "language": "eng", "library": {"ebook": None},
    "provider": "openlibrary", "provider_display_name": "Open Library", "provider_id": "OL450063W",
    "publish_year": 1818, "publisher": None, "search_author": None, "search_title": None,
    "series_count": None, "series_id": None, "series_name": None, "series_position": None,
    "source_url": "https://openlibrary.org/works/OL450063W", "subtitle": None,
    "title": "Frankenstein", "titles_by_language": {},
}


def release(source, sid, fmt, size, size_bytes, *, lang="en", protocol="http", indexer=None,
            seeders=None, peers=None, extra=None, title="Frankenstein; or, The Modern Prometheus"):
    return {
        "source": source, "source_id": f"synthetic-{sid}", "title": title, "format": fmt,
        "language": lang, "size": size, "size_bytes": size_bytes,
        "download_url": f"https://example.invalid/{sid}", "info_url": f"https://example.invalid/info/{sid}",
        "protocol": protocol, "indexer": indexer, "seeders": seeders, "peers": peers,
        "content_type": "ebook", "extra": extra or {},
    }


RELEASES = [
    release("prowlarr", "p1", "epub", "512.0 KB", 524288, protocol="torrent", indexer="Synthetic Indexer",
            seeders=12, peers="12/1", extra={"publish_date": "2024-01-01T00:00:00Z", "grabs": 40,
                                            "categories": [7020], "indexer_id": 1, "freeleech": False}),
    release("prowlarr", "p2", "pdf", "3.1 MB", 3250585, protocol="nzb", indexer="Synthetic Usenet",
            extra={"grabs": 3}),
    release("direct_download", "d1", "epub", "430.2 KB", 440524, extra={"preview": None, "year": "1818"}),
    release("direct_download", "d2", "mobi", "601.0 KB", 615424),
    release("direct_download", "d3", "azw3", "590.0 KB", 604160, lang="de"),
    release("newznab", "n1", "epub", "1.2 MB", 1258291, protocol="nzb", indexer="Synthetic Newznab", lang="fr",
            extra={"future_field": {"nested": True}}),
    release("prowlarr", "p3", None, "8.0 MB", None, protocol="torrent", indexer="Synthetic Indexer",
            seeders=0, peers="0/0"),
    release("someNewSource", "x1", "fb2", "700 KB", 716800, protocol="carrier-pigeon"),
]

COLUMN_CONFIG = {
    "columns": [
        {"key": "extra.language", "label": "Language", "render_type": "badge", "align": "center",
         "width": "60px", "hide_mobile": False, "sortable": True},
        {"key": "format", "label": "Format", "render_type": "badge", "align": "center", "width": "80px",
         "hide_mobile": False, "sortable": True},
        {"key": "size", "label": "Size", "render_type": "size", "align": "center", "width": "80px",
         "hide_mobile": False, "sortable": True, "sort_key": "size_bytes"},
    ],
    "grid_template": "minmax(0,2fr) 60px 80px 80px",
    "cache_ttl_seconds": 300,
    "supported_filters": ["format", "language"],
}


def task(tid, status, *, progress=0.0, message=None, title="Frankenstein", fmt="epub", source="direct_download",
         source_display="Direct Download", finished=None, retry=False, request_id=None, path=None, added=0.0,
         user_id=2, username="reader"):
    return {
        "id": tid, "title": title, "author": "Mary Shelley", "format": fmt, "size": "430.2 KB", "downloads": None,
        "preview": f"/api/covers/{tid}?url=aHR0cHM6Ly9leGFtcGxlLmludmFsaWQvY292ZXIuanBn",
        "content_type": "ebook", "source": source, "source_display_name": source_display, "priority": 0,
        "added_time": T0 + added, "progress": progress, "status": status, "status_message": message,
        "download_path": path, "user_id": user_id, "username": username, "request_id": request_id,
        "request_attempt_id": None, "retry_available": retry, "reattached": False, "finished_at": finished,
    }


def buckets(**tasks_by_bucket):
    out = {k: {} for k in ("queued", "resolving", "locating", "downloading", "complete", "error", "cancelled")}
    for bucket, tasks in tasks_by_bucket.items():
        for t in tasks:
            out[bucket][t["id"]] = t
    return out


def main() -> None:
    # Releases
    write("releases_results", {"book": BOOK, "releases": RELEASES, "sources_searched": ["direct_download", "prowlarr", "newznab"],
                               "column_config": COLUMN_CONFIG,
                               "search_info": {"direct_download": {"search_type": "isbn", "total_results": 5},
                                               "prowlarr": {"search_type": "title_author", "total_results": "3"}}})
    write("releases_partial_errors", {"book": BOOK, "releases": RELEASES[:2], "sources_searched": ["prowlarr", "newznab"],
                                      "column_config": None, "search_info": {},
                                      "errors": ["Newznab: Connection refused"]})
    write("releases_all_failed_503", {"error": "Prowlarr: Connection refused"})
    write("releases_policy_requires_request_403", {"error": "Release listing not allowed by policy",
                                                    "code": "policy_requires_request", "required_mode": "request_book"})
    write("releases_policy_blocked_403", {"error": "Release listing not allowed by policy",
                                          "code": "policy_blocked", "required_mode": "blocked"})
    # Queueing
    write("download_queued", {"status": "queued", "priority": 0})
    write("download_policy_request_release_403", {"error": "Download not allowed by policy",
                                                   "code": "policy_requires_request", "required_mode": "request_release"})
    # Queue status with a task in every state (reader's own view)
    write("status_every_state", buckets(
        queued=[task("synthetic-q1", "queued", added=1)],
        resolving=[task("synthetic-r1", "resolving", message="Bypassing protection...", added=2)],
        locating=[task("synthetic-l1", "locating", progress=100.0, message="Waiting for completed files...", added=3,
                       source="prowlarr", source_display="Prowlarr")],
        downloading=[task("synthetic-d1", "downloading", progress=42.0, message="42% (1.2 MB/s) - 3m left", added=4,
                          source="prowlarr", source_display="Prowlarr")],
        complete=[task("synthetic-c1", "complete", progress=100.0, message="Complete", added=5, finished=T0 + 60,
                       path="/cwa-book-ingest/Frankenstein - Mary Shelley.epub")],
        error=[task("synthetic-e1", "error", message="Download failed: ConnectionError", added=6, finished=T0 + 70,
                    retry=True)],
        cancelled=[task("synthetic-x1", "cancelled", message="Cancelled", added=7, finished=T0 + 80, retry=True)],
    ))
    # Unknown state from a future server, plus unknown fields on a task
    future = task("synthetic-f1", "seeding", progress=100.0)
    future["brand_new_field"] = [1, 2, 3]
    st = buckets()
    st["seeding"] = {"synthetic-f1": future}
    write("status_unknown_bucket", st)
    # The replay sequence the UI test transport walks through for one user-started download
    seq_id = "synthetic-flow-1"
    write("status_flow_1_queued", buckets(queued=[task(seq_id, "queued")]))
    write("status_flow_2_resolving", buckets(resolving=[task(seq_id, "resolving", message="Bypassing protection...")]))
    write("status_flow_3_downloading", buckets(downloading=[task(seq_id, "downloading", progress=55.0,
                                                                 message="55% (2.0 MB/s) - 12s left")]))
    write("status_flow_4_complete", buckets(complete=[task(seq_id, "complete", progress=100.0, message="Complete",
                                                          finished=T0 + 30,
                                                          path="/cwa-book-ingest/Frankenstein - Mary Shelley.epub")]))
    # Non-admin redaction: other users' tasks are not listed; admin sees everyone's with user fields.
    write("status_admin_view", buckets(downloading=[task("synthetic-a1", "downloading", progress=10.0, user_id=3,
                                                         username="requester", request_id=7)]))
    write("downloads_active", {"active_downloads": ["synthetic-d1", "synthetic-r1"]})
    # Cancel / retry
    write("cancel_ok", {"status": "cancelled", "book_id": "synthetic-d1"})
    write("cancel_not_owned_403", {"error": "Forbidden", "code": "download_not_owned"})
    write("cancel_requested_forbidden_403", {"error": "Forbidden", "code": "requested_download_cancel_forbidden"})
    write("retry_ok", {"status": "queued", "book_id": "synthetic-e1"})
    write("retry_not_retryable_409", {"error": "Download cannot be retried"})
    write("retry_requested_forbidden_403", {"error": "Forbidden", "code": "requested_download_retry_forbidden"})
    # Activity snapshot with a live download, a finished history row and a request
    history_dl = {k: v for k, v in task("synthetic-h1", "complete", finished=T0 + 90).items()
                  if k in ("id", "title", "author", "format", "size", "preview", "content_type", "source",
                           "source_display_name", "downloads", "status_message", "download_path", "added_time",
                           "finished_at", "user_id", "username", "request_id", "retry_available")}
    write("activity_snapshot_mixed", {
        "status": buckets(downloading=[task("synthetic-d1", "downloading", progress=42.0,
                                            message="42% (1.2 MB/s) - 3m left")],
                          complete=[history_dl]),
        "requests": [],
        "dismissed": [{"item_type": "download", "item_key": "download:synthetic-old"}],
    })
    # Requests: download-mode create, release-level pending, fulfilled, and an unknown status
    write("request_create_download_mode", {"kind": "download", "status": "queued", "priority": 0,
                                           "title": "Frankenstein", "source": "direct_download",
                                           "source_id": "synthetic-d1", "content_type": "ebook"})
    base_req = {
        "admin_note": None, "content_type": "ebook", "created_at": "2026-12-09 10:00:00", "delivery_attempt_id": None,
        "delivery_state": "none", "delivery_updated_at": None, "last_failure_reason": None, "note": None,
        "reviewed_at": None, "reviewed_by": None, "updated_at": "2026-12-09 10:00:00", "user_id": 3,
        "username": "requester",
        "book_data": {"title": "Frankenstein", "author": "Mary Shelley", "content_type": "ebook",
                      "provider": "openlibrary", "provider_id": "OL450063W", "year": "1818"},
    }
    pending_release = {**base_req, "id": 7, "status": "pending", "request_level": "release",
                       "policy_mode": "request_release", "source_hint": "direct_download",
                       "release_data": RELEASES[2]}
    fulfilled = {**base_req, "id": 8, "status": "fulfilled", "request_level": "release", "policy_mode": "request_release",
                 "source_hint": "direct_download", "release_data": RELEASES[2], "delivery_state": "complete",
                 "delivery_updated_at": "2026-12-09 10:05:00", "reviewed_by": 1, "reviewer_username": "smadmin",
                 "reviewed_at": "2026-12-09 10:01:00", "admin_note": "Enjoy"}
    failed = {**fulfilled, "id": 9, "delivery_state": "error", "last_failure_reason": "Download failed: ConnectionError"}
    future = {**base_req, "id": 10, "status": "escalated", "request_level": "book", "policy_mode": "request_anything",
              "source_hint": "*", "release_data": None, "delivery_state": "teleporting", "shiny": True}
    write("requests_list_mixed", [pending_release, fulfilled, failed, future])
    write("admin_fulfil_ok", {**pending_release, "status": "fulfilled", "delivery_state": "queued",
                              "reviewed_by": 1, "reviewed_at": "2026-12-09 10:01:00"})
    write("request_queue_failed_409", {"error": "Prowlarr is unavailable. Enable and configure the source in Settings.",
                                       "code": "queue_failed"})


if __name__ == "__main__":
    main()
    print(f"wrote {len(os.listdir(OUT))} files to {OUT}")
