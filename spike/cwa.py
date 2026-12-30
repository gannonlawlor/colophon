"""Minimal stdlib HTTP client for the local CWA test server (Phase 0 spike + seeding).

Reads CWA_URL and credentials from the untracked .env.test at the repo root.
Persists one cookie jar per user under .cache/ (untracked) so that each script run
logs in at most once, and keeps a local log of login attempts to stay well inside
CWA's login rate limit (3/minute, 40/day per username).

Only ever talks to 127.0.0.1 / localhost: refuses any other host.
"""
from __future__ import annotations

import http.cookiejar
import json
import mimetypes
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from dataclasses import dataclass, field

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# A version-matrix run (test-server/matrix.sh) points every helper at its own server, container and
# cache directory (sessions, login attempts, saved state) through these variables. Unset, they mean
# the everyday test server.
CACHE = os.environ.get("COLOPHON_CACHE_DIR") or os.path.join(REPO, ".cache")
CONTAINER = os.environ.get("COLOPHON_CWA_CONTAINER") or "colophon-cwa-test"
FIXTURES = os.path.join(REPO, "Fixtures", "cwa-4.0.8")
USER_AGENT = "colophon-spike/0.1 (+local test server)"

CSRF_INPUT_RE = re.compile(r'name="csrf_token"\s+value="([^"]+)"')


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
    if os.environ.get("COLOPHON_CWA_URL"):
        env["CWA_URL"] = os.environ["COLOPHON_CWA_URL"]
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
    url: str

    @property
    def text(self) -> str:
        return self.body.decode("utf-8", errors="replace")

    def json(self):
        return json.loads(self.body)

    @property
    def location(self) -> str | None:
        return self.headers.get("location")

    @property
    def content_type(self) -> str:
        return self.headers.get("content-type", "")


@dataclass
class LoginGuard:
    """Local record of login attempts so scripts never trip the server limiter."""

    path: str = os.path.join(CACHE, "login-attempts.json")

    def _load(self) -> list[dict]:
        try:
            with open(self.path) as fh:
                return json.load(fh)
        except (OSError, ValueError):
            return []

    def check_and_record(self, username: str) -> None:
        now = time.time()
        entries = [e for e in self._load() if now - e["t"] < 86400]
        mine = [e for e in entries if e["u"] == username.lower()]
        if len([e for e in mine if now - e["t"] < 60]) >= 2:
            raise RuntimeError(f"Refusing login for {username}: 2 attempts in the last minute (limit 3/min)")
        if len(mine) >= 30:
            raise RuntimeError(f"Refusing login for {username}: 30 attempts in 24h (server limit 40/day)")
        entries.append({"u": username.lower(), "t": now})
        os.makedirs(CACHE, exist_ok=True)
        with open(self.path, "w") as fh:
            json.dump(entries, fh)


@dataclass
class CWA:
    base: str
    username: str
    password: str
    jar_name: str | None = None
    user_agent: str = USER_AGENT
    verbose: bool = False
    _csrf: str | None = field(default=None, init=False)
    _api5: bool | None = field(default=None, init=False)
    logins_this_run: int = field(default=0, init=False)

    def __post_init__(self):
        host = urllib.parse.urlparse(self.base).hostname
        if host not in ("127.0.0.1", "localhost"):
            raise SystemExit(f"Refusing to talk to non-local host {host!r}")
        self.base = self.base.rstrip("/")
        os.makedirs(CACHE, exist_ok=True)
        jar_path = os.path.join(CACHE, f"cookies-{self.jar_name or self.username}.txt")
        self.jar = http.cookiejar.MozillaCookieJar(jar_path)
        if os.path.exists(jar_path):
            try:
                self.jar.load(ignore_discard=True, ignore_expires=True)
            except (OSError, http.cookiejar.LoadError):
                pass
        self.opener = urllib.request.build_opener(
            urllib.request.HTTPCookieProcessor(self.jar), _NoRedirect()
        )

    @classmethod
    def from_env(cls, role: str = "admin", **kw) -> "CWA":
        env = load_env()
        if role == "admin":
            return cls(env["CWA_URL"], env["CWA_ADMIN_USER"], env["CWA_ADMIN_PASSWORD"], **kw)
        return cls(env["CWA_URL"], env["CWA_EDITOR_USER"], env["CWA_EDITOR_PASSWORD"], **kw)

    # ------------------------------------------------------------------ transport
    def save_jar(self) -> None:
        self.jar.save(ignore_discard=True, ignore_expires=True)

    def request(self, method: str, path: str, *, params=None, data=None, json_body=None,
                files=None, headers=None, follow: bool = False, csrf: str | None = "auto",
                timeout: float = 120) -> Resp:
        url = path if path.startswith("http") else self.base + path
        if params:
            url += ("&" if "?" in url else "?") + urllib.parse.urlencode(params, doseq=True)
        hdrs = {"User-Agent": self.user_agent}
        body = None
        if files is not None:
            body, ctype = encode_multipart(data or {}, files)
            hdrs["Content-Type"] = ctype
        elif json_body is not None:
            body = json.dumps(json_body).encode()
            hdrs["Content-Type"] = "application/json"
        elif data is not None:
            body = urllib.parse.urlencode(data, doseq=True).encode()
            hdrs["Content-Type"] = "application/x-www-form-urlencoded"
        if method.upper() in ("POST", "PUT", "PATCH", "DELETE") and csrf == "auto":
            hdrs["X-CSRFToken"] = self.csrf_token()
        elif csrf not in (None, "auto"):
            hdrs["X-CSRFToken"] = csrf
        hdrs.update(headers or {})
        hops = 0
        while True:
            req = urllib.request.Request(url, data=body, method=method.upper(), headers=hdrs)
            t0 = time.monotonic()
            try:
                with self.opener.open(req, timeout=timeout) as r:
                    raw, status, rh = r.read(), r.status, r.headers
            except urllib.error.HTTPError as e:
                raw, status, rh = e.read(), e.code, e.headers
            elapsed = time.monotonic() - t0
            resp = Resp(status, {k.lower(): v for k, v in rh.items()}, rh.get_all("Set-Cookie") or [],
                        raw, elapsed, url)
            if self.verbose:
                print(f"{method} {url} -> {status} ({elapsed:.2f}s)")
            self.save_jar()
            if follow and status in (301, 302, 303, 307, 308) and hops < 5:
                url = urllib.parse.urljoin(url, resp.location)
                method, body = ("GET", None) if status in (301, 302, 303) else (method, body)
                hdrs.pop("Content-Type", None) if body is None else None
                hops += 1
                continue
            return resp

    def get(self, path, **kw) -> Resp:
        return self.request("GET", path, **kw)

    def post(self, path, **kw) -> Resp:
        return self.request("POST", path, **kw)

    # ------------------------------------------------------------------ auth
    @property
    def api5(self) -> bool:
        """CWA 5.x and later: no web pages to read, only the JSON API (test-server/api5.py)."""
        if self._api5 is None:
            m = re.search(r'"CWA/v(\d+)\.', self.get("/health", csrf=None).text)
            self._api5 = bool(m) and int(m.group(1)) >= 5
        return self._api5

    def csrf_token(self, refresh: bool = False) -> str:
        """CSRF token from a logged-in HTML page (every layout page embeds one)."""
        if self._csrf and not refresh:
            return self._csrf
        if self.api5:
            self._csrf = self.get("/api/v1/auth/csrf", csrf=None).json()["csrf_token"]
            return self._csrf
        r = self.get("/me", csrf=None)
        if r.status != 200:
            r = self.get("/login", csrf=None)
        m = CSRF_INPUT_RE.search(r.text)
        if not m:
            raise RuntimeError(f"No csrf_token in {r.url} (status {r.status})")
        self._csrf = m.group(1)
        return self._csrf

    def session_ok(self) -> bool:
        if self.api5:
            r = self.get("/api/v1/auth/me", csrf=None)
            return r.status == 200 and not r.json().get("anonymous")
        r = self.get("/ajax/listbooks", params={"limit": 1}, csrf=None)
        return r.status == 200 and r.content_type.startswith("application/json")

    def ensure_login(self, remember: bool = True) -> bool:
        """Reuse the stored session; log in once if needed. Returns True if a login happened."""
        if self.session_ok():
            return False
        if self.logins_this_run:
            raise RuntimeError("Session lost again after a login in this run; not retrying")
        LoginGuard().check_and_record(self.username)
        if self.api5:
            self._csrf = None
            r = self.post("/api/v1/auth/login", json_body={"username": self.username, "password": self.password,
                                                           "remember": remember})
            self.logins_this_run += 1
            self._csrf = None
            if r.status != 200:
                raise RuntimeError(f"Login failed for {self.username}: HTTP {r.status}; {r.text[:200]}")
            return True
        page = self.get("/login", csrf=None)
        token = CSRF_INPUT_RE.search(page.text).group(1)
        form = {"next": "/", "csrf_token": token, "username": self.username, "password": self.password}
        if remember:
            form["remember_me"] = "on"
        r = self.post("/login", data=form, csrf=None)
        self.logins_this_run += 1
        if r.status != 302:
            raise RuntimeError(f"Login failed for {self.username}: HTTP {r.status}; {flash_messages(r.text)}")
        self._csrf = None
        return True


def flash_messages(html: str) -> list[str]:
    """Flash messages rendered into a page: ["success: ...", "danger: ..."]."""
    out = []
    for cat, inner in re.findall(r'<div id="flash_([a-z]+)"[^>]*>(.*?)</div>', html, re.S):
        text = re.sub(r"<[^>]+>", " ", inner)
        text = re.sub(r"\s+", " ", text).replace("&#39;", "'").replace("&times;", "").strip()
        if text:
            out.append(f"{cat}: {text}")
    return out


def encode_multipart(fields: dict, files: dict) -> tuple[bytes, str]:
    """files: {field: (filename, bytes, content_type|None)} or {field: [(...), ...]}"""
    boundary = "----colophon" + uuid.uuid4().hex
    out = bytearray()
    for k, v in fields.items():
        vals = v if isinstance(v, list) else [v]
        for one in vals:
            out += f"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n".encode()
            out += str(one).encode() + b"\r\n"
    for k, v in files.items():
        for fname, content, ctype in (v if isinstance(v, list) else [v]):
            ctype = ctype or mimetypes.guess_type(fname)[0] or "application/octet-stream"
            out += (f"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"; filename=\"{fname}\"\r\n"
                    f"Content-Type: {ctype}\r\n\r\n").encode()
            out += content + b"\r\n"
    out += f"--{boundary}--\r\n".encode()
    return bytes(out), f"multipart/form-data; boundary={boundary}"


# ---------------------------------------------------------------------- fixtures
_SECRET_PATTERNS = [
    (re.compile(r'(name="csrf_token"\s+value=")[^"]+'), r"\1<REDACTED_CSRF>"),
    (re.compile(r'(name="csrf-token"\s+content=")[^"]+'), r"\1<REDACTED_CSRF>"),
    (re.compile(r'(csrf_token["\']?\s*[:=]\s*["\'])[^"\']+'), r"\1<REDACTED_CSRF>"),
    (re.compile(r'((?:session|remember_token)=)[^;,\s"]+'), r"\1<REDACTED>"),
    (re.compile(r'(kobo/)[0-9a-f]{20,}'), r"\1<REDACTED_KOBO_TOKEN>"),
]


def redact(text: str, extra: list[str] | None = None) -> str:
    for pat, rep in _SECRET_PATTERNS:
        text = pat.sub(rep, text)
    for secret in extra or []:
        if secret:
            text = text.replace(secret, "<REDACTED>")
    return text


def resp_summary(r: Resp, body: str | None = "auto", max_body: int = 4000) -> dict:
    """A JSON-able description of a response, with secrets redacted."""
    d = {
        "status": r.status,
        "url": "/" + r.url.split("://", 1)[-1].split("/", 1)[-1],
        "content_type": r.content_type,
        "location": r.location,
        "set_cookie": [redact(c) for c in r.set_cookies],
        "elapsed_s": round(r.elapsed, 3),
        "length": len(r.body),
    }
    if body == "auto":
        if r.content_type.startswith("application/json"):
            try:
                d["json"] = json.loads(redact(r.text))
            except ValueError:
                d["body"] = redact(r.text)[:max_body]
        elif r.content_type.startswith(("text/", "application/xml", "application/atom")):
            d["body"] = redact(r.text)[:max_body]
            if len(r.body) > max_body:
                d["body_truncated"] = True
        else:
            d["body"] = f"<{len(r.body)} bytes binary>"
    return d


def save_fixture(name: str, obj) -> str:
    """Write Fixtures/cwa-4.0.8/<name>; dict/list -> pretty JSON, str -> text (redacted)."""
    path = os.path.join(FIXTURES, name)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if isinstance(obj, (dict, list)):
        text = json.dumps(obj, indent=2, ensure_ascii=False, sort_keys=False)
        text = redact(text)
    elif isinstance(obj, bytes):
        with open(path, "wb") as fh:
            fh.write(obj)
        return path
    else:
        text = redact(str(obj))
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(text if text.endswith("\n") else text + "\n")
    return path


# ---------------------------------------------------------------------- HTML forms
from html.parser import HTMLParser  # noqa: E402


class FormParser(HTMLParser):
    """Collect the controls of the <form> with a given id (or all forms).

    fields: ordered list of dicts {name, tag, type, value, checked, options, selected}
    """

    def __init__(self, form_id: str | None = None):
        super().__init__(convert_charrefs=True)
        self.form_id = form_id
        self.in_form = form_id is None
        self.form_attrs: dict = {}
        self.fields: list[dict] = []
        self._textarea: dict | None = None
        self._select: dict | None = None
        self._option: dict | None = None

    def handle_starttag(self, tag, attrs):
        a = dict(attrs)
        if tag == "form":
            if self.form_id is not None and a.get("id") == self.form_id:
                self.in_form = True
                self.form_attrs = a
            return
        if not self.in_form:
            return
        if tag == "input" and a.get("name"):
            self.fields.append({"name": a["name"], "tag": "input", "type": a.get("type", "text"),
                                "value": a.get("value", ""), "checked": "checked" in a})
        elif tag == "textarea" and a.get("name"):
            self._textarea = {"name": a["name"], "tag": "textarea", "type": "textarea", "value": ""}
            self.fields.append(self._textarea)
        elif tag == "select" and a.get("name"):
            self._select = {"name": a["name"], "tag": "select", "type": "select", "value": None, "options": []}
            self.fields.append(self._select)
        elif tag == "option" and self._select is not None:
            self._option = {"value": a.get("value"), "selected": "selected" in a, "text": ""}
            self._select["options"].append(self._option)

    def handle_endtag(self, tag):
        if tag == "form" and self.form_id is not None and self.in_form:
            self.in_form = False
        elif tag == "textarea":
            self._textarea = None
        elif tag == "select" and self._select is not None:
            opts = self._select["options"]
            sel = [o for o in opts if o["selected"]] or opts[:1]
            if sel:
                self._select["value"] = sel[0]["value"] if sel[0]["value"] is not None else sel[0]["text"].strip()
            self._select = None
        elif tag == "option":
            self._option = None

    def handle_data(self, data):
        if self._textarea is not None:
            self._textarea["value"] += data
        elif self._option is not None:
            self._option["text"] += data


def parse_form(html: str, form_id: str | None = None) -> FormParser:
    p = FormParser(form_id)
    p.feed(html)
    return p


def form_payload(fields: list[dict]) -> dict:
    """What a browser would submit for these controls (unchecked checkboxes and files omitted)."""
    out: dict = {}
    for f in fields:
        if f["type"] in ("file", "submit", "button"):
            continue
        if f["type"] in ("checkbox", "radio") and not f.get("checked"):
            continue
        val = f["value"] if f["value"] is not None else ""
        if f["type"] == "checkbox" and val == "":
            val = "on"
        out[f["name"]] = val
    return out
