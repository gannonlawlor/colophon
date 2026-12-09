"""Configures the local Shelfmark test server once (idempotent; safe to re-run).

    mise exec -- python test-server/shelfmark_setup.py

Phase 7: the server signs users in as the owner's does, with AUTH_METHOD=cwa (set by the
container's environment, see create-shelfmark-container.sh). Accounts are the CWA test server's
own users, so there is nothing to create here:

- CWA `admin` (admin role in CWA) is a Shelfmark admin; CWA `editor` is a normal user who may
  download directly; CWA `probe` is a normal user whose ebook policy is "request the book".
- Shelfmark's user rows for CWA users are made by "Sync CWA users" (admin route), so the
  per-user policy can be set before anyone has signed in.
- Requests stay enabled (default ebook mode: download) so the request flow keeps its tests; the
  owner's server has requests disabled (docs/STATUS.md, Phase 7 decisions).

Signing in to Shelfmark in CWA mode never touches CWA's own login route or its rate limit:
Shelfmark reads the password hash from app.db itself.

It never configures a release source, a download client or a metadata provider that needs a
key: Open Library is set by the container's environment.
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

check = anon.get("/api/auth/check").json() or {}
mode = check.get("auth_mode")
print(f"auth mode: {mode}")
if mode != "cwa":
    raise SystemExit("Expected AUTH_METHOD=cwa from the container environment; recreate the container "
                     "with test-server/create-shelfmark-container.sh --recreate")

r = key.post("/api/admin/users/sync-cwa")
assert r.status == 200, r.text
print(f"CWA users synced: {r.json()}")

users = {u["username"]: u for u in key.get("/api/admin/users").json()}
for name in (env["CWA_ADMIN_USER"], env["CWA_EDITOR_USER"], env["CWA_PROBE_USER"]):
    user = users.get(name)
    assert user, f"CWA user {name} missing from Shelfmark after the sync: {sorted(users)}"
    print(f"user {name}: id {user['id']}, role {user['role']}, source {user.get('auth_source')}")

r = key.put("/api/settings/users", {
    "REQUESTS_ENABLED": True,
    "REQUEST_POLICY_DEFAULT_EBOOK": "download",
    "REQUEST_POLICY_DEFAULT_AUDIOBOOK": "download",
    "REQUESTS_ALLOW_NOTES": True,
})
assert r.status == 200, r.text
print("requests: enabled, default ebook mode download")

probe_id = users[env["CWA_PROBE_USER"]]["id"]
r = key.put(f"/api/admin/users/{probe_id}", {"settings": {
    "REQUEST_POLICY_DEFAULT_EBOOK": "request_book",
    "REQUEST_POLICY_DEFAULT_AUDIOBOOK": "request_book",
}})
assert r.status == 200, r.text
print(f"user {env['CWA_PROBE_USER']}: ebook/audiobook policy request_book")

sources = key.get("/api/release-sources").json()
enabled = [s["name"] for s in sources if s.get("enabled")]
assert not enabled, f"Release sources must stay off on the test server, found: {enabled}"
print("release sources: none enabled (as required)")
