"""Configures the local Shelfmark test server once (idempotent; safe to re-run).

    mise exec -- python test-server/shelfmark_setup.py

- Creates three built-in accounts from .env.test: an admin, `reader` (a normal user who may
  download directly) and `requester` (a normal user whose ebook policy is "request the book",
  so every attempt becomes a request an admin approves).
- Switches authentication to built-in (local) accounts.
- Turns the request workflow on (default ebook mode: download).

It never configures a release source, a download client or a metadata provider that needs a
key: Open Library is set by the container's environment (create-shelfmark-container.sh).
"""
from __future__ import annotations

import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "spike"))
from shelfmark import Shelfmark, load_env  # noqa: E402

env = load_env()
base = env["SHELFMARK_URL"]
anon = Shelfmark(base)
key = Shelfmark(base, api_key=env["SHELFMARK_API_KEY"])

accounts = [
    (env["SHELFMARK_ADMIN_USER"], env["SHELFMARK_ADMIN_PASSWORD"], "admin"),
    (env["SHELFMARK_READER_USER"], env["SHELFMARK_READER_PASSWORD"], "user"),
    (env["SHELFMARK_REQUESTER_USER"], env["SHELFMARK_REQUESTER_PASSWORD"], "user"),
]

mode = (anon.get("/api/auth/check").json() or {}).get("auth_mode")
print(f"auth mode: {mode}")
# In no-auth mode every request is an admin; afterwards the API key acts as the first admin.
admin_api = anon if mode == "none" else key

users = admin_api.get("/api/admin/users")
assert users.status == 200, users.text
existing = {u["username"]: u for u in users.json()}
for username, password, role in accounts:
    if username in existing:
        print(f"user {username}: exists (id {existing[username]['id']}, {existing[username]['role']})")
        continue
    created = admin_api.post("/api/admin/users", {"username": username, "password": password, "role": role,
                                                  "display_name": username.capitalize()})
    assert created.status in (200, 201), created.text
    existing[username] = created.json()
    print(f"user {username}: created (id {existing[username]['id']})")

if mode != "builtin":
    r = admin_api.put("/api/settings/security", {"AUTH_METHOD": "builtin"})
    assert r.status == 200, r.text
    print("auth method: builtin")

r = key.put("/api/settings/users", {
    "REQUESTS_ENABLED": True,
    "REQUEST_POLICY_DEFAULT_EBOOK": "download",
    "REQUEST_POLICY_DEFAULT_AUDIOBOOK": "download",
    "REQUESTS_ALLOW_NOTES": True,
})
assert r.status == 200, r.text
print("requests: enabled, default ebook mode download")

requester_id = existing[env["SHELFMARK_REQUESTER_USER"]]["id"]
r = key.put(f"/api/admin/users/{requester_id}", {"settings": {
    "REQUEST_POLICY_DEFAULT_EBOOK": "request_book",
    "REQUEST_POLICY_DEFAULT_AUDIOBOOK": "request_book",
}})
assert r.status == 200, r.text
print(f"user {env['SHELFMARK_REQUESTER_USER']}: ebook/audiobook policy request_book")

sources = key.get("/api/release-sources").json()
enabled = [s["name"] for s in sources if s.get("enabled")]
assert not enabled, f"Release sources must stay off on the test server, found: {enabled}"
print("release sources: none enabled (as required)")
