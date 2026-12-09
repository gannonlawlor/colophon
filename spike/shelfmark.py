"""Minimal stdlib HTTP client for the local Shelfmark test server (Phase 6 spike, setup, cleanup).

Reads SHELFMARK_URL, the API key and the test accounts from the untracked .env.test at the
repo root. Keeps one cookie jar per user under .cache/ (untracked) so a run signs in at most
once per account (Shelfmark locks an account for 30 minutes after 10 failed sign-ins).

Only ever talks to 127.0.0.1 / localhost: refuses any other host. Never searches release
sources or queues downloads: the test server has no release source, and this module has no
helper that would add one.
"""
from __future__ import annotations

import http.cookiejar
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CACHE = os.path.join(REPO, ".cache")
USER_AGENT = "colophon-spike/0.1 (+local test server)"


def load_env(path: str | None = None) -> dict[str, str]:
    path = path or os.path.join(REPO, ".env.test")
    env: dict[str, str] = {}
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            env[k.strip()] = v.strip().strip('"').strip("'")
    return env


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):  # noqa: D401
        return None


@dataclass
class Resp:
    status: int
    headers: dict[str, str]
    set_cookies: list[str]
    body: bytes
    elapsed: float
    method: str
    path: str

    @property
    def text(self) -> str:
        return self.body.decode("utf-8", "replace")

    def json(self):
        return json.loads(self.body) if self.body else None


class Shelfmark:
    """One identity: a cookie-session user, an API key, or anonymous."""

    def __init__(self, base: str, *, user: str | None = None, api_key: str | None = None,
                 key_header: str = "bearer", extra_headers: dict[str, str] | None = None):
        parsed = urllib.parse.urlparse(base)
        if parsed.hostname not in ("127.0.0.1", "localhost"):
            raise SystemExit(f"Refusing non-loopback Shelfmark URL: {base}")
        self.base = base.rstrip("/")
        self.user = user
        self.api_key = api_key
        self.key_header = key_header
        self.extra_headers = extra_headers or {}
        os.makedirs(CACHE, exist_ok=True)
        self.cookie_path = os.path.join(CACHE, f"shelfmark-{user or 'anon'}.cookies") if user else None
        self.jar = http.cookiejar.MozillaCookieJar(self.cookie_path) if self.cookie_path else http.cookiejar.CookieJar()
        if self.cookie_path and os.path.exists(self.cookie_path):
            try:
                self.jar.load(ignore_discard=True, ignore_expires=True)
            except (OSError, http.cookiejar.LoadError):
                pass
        self.opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.jar), _NoRedirect())

    def save(self) -> None:
        if self.cookie_path:
            self.jar.save(ignore_discard=True, ignore_expires=True)

    def request(self, method: str, path: str, *, query: dict | None = None, body=None,
                headers: dict[str, str] | None = None, timeout: float = 60) -> Resp:
        url = self.base + path
        if query:
            url += "?" + urllib.parse.urlencode(query)
        data = None
        hdrs = {"User-Agent": USER_AGENT, "Accept": "application/json", **self.extra_headers}
        if self.api_key:
            if self.key_header == "bearer":
                hdrs["Authorization"] = f"Bearer {self.api_key}"
            else:
                hdrs["X-Api-Key"] = self.api_key
        if body is not None:
            data = json.dumps(body).encode()
            hdrs["Content-Type"] = "application/json"
        hdrs.update(headers or {})
        req = urllib.request.Request(url, data=data, method=method, headers=hdrs)
        start = time.monotonic()
        try:
            with self.opener.open(req, timeout=timeout) as r:
                raw, status, h = r.read(), r.status, r.headers
        except urllib.error.HTTPError as e:
            raw, status, h = e.read(), e.code, e.headers
        elapsed = time.monotonic() - start
        self.save()
        return Resp(status, {k: v for k, v in h.items()}, h.get_all("Set-Cookie") or [], raw, elapsed, method, path)

    def get(self, path: str, **kw) -> Resp:
        return self.request("GET", path, **kw)

    def post(self, path: str, body=None, **kw) -> Resp:
        return self.request("POST", path, body=body if body is not None else {}, **kw)

    def put(self, path: str, body=None, **kw) -> Resp:
        return self.request("PUT", path, body=body if body is not None else {}, **kw)

    def delete(self, path: str, **kw) -> Resp:
        return self.request("DELETE", path, **kw)

    def ensure_login(self, password: str) -> Resp | None:
        """Signs in only when the stored cookie no longer gives a session."""
        check = self.get("/api/auth/check").json() or {}
        if check.get("authenticated") and check.get("username") == self.user:
            return None
        resp = self.post("/api/auth/login", {"username": self.user, "password": password, "remember_me": True})
        if resp.status != 200:
            raise SystemExit(f"Login for {self.user} failed: {resp.status} {resp.text[:200]}")
        return resp


# Since Phase 7 the test server runs AUTH_METHOD=cwa (as the owner's does): its accounts are the
# CWA test server's. The roles keep their Phase 6 names.
ACCOUNTS = {
    "admin": ("CWA_ADMIN_USER", "CWA_ADMIN_PASSWORD"),          # CWA admin -> Shelfmark admin
    "reader": ("CWA_EDITOR_USER", "CWA_EDITOR_PASSWORD"),       # may download directly
    "requester": ("CWA_PROBE_USER", "CWA_PROBE_PASSWORD"),      # ebook policy: request the book
}


def account(env: dict[str, str], role: str) -> tuple[str, str]:
    user_key, password_key = ACCOUNTS[role]
    return env[user_key], env[password_key]


def clients(env: dict[str, str] | None = None):
    env = env or load_env()
    base = env["SHELFMARK_URL"]
    return {
        "anon": Shelfmark(base),
        "key": Shelfmark(base, api_key=env["SHELFMARK_API_KEY"]),
        **{role: Shelfmark(base, user=account(env, role)[0]) for role in ACCOUNTS},
    }
