"""A local stand-in for an SSO gateway in front of CWA (Phase 7, B3 UI tests).

    mise exec -- python test-server/gateway_fixture.py [--port 18085] [--upstream http://127.0.0.1:18083]

Simulates what forward-auth gateways (Authelia, Authentik, oauth2-proxy, Cloudflare Access) do,
with nothing but the standard library, on loopback only:

- The protected address is http://127.0.0.1:<port>. A request without a valid gateway cookie
  (`gw_session`) is answered with a 302 to the gateway's sign-in page on ANOTHER host name,
  http://localhost:<port>/_sso/login?rd=<original URL> (an SSO redirect, as the app sees it).
- The sign-in page is a plain form. Any account name with the fixture password (env
  `GATEWAY_FIXTURE_PASSWORD`, default "fixture": a throwaway test value, not a secret) is
  accepted; the gateway then sends the browser to /_gateway/callback on the protected host, which
  sets `gw_session` there (a cookie without an expiry date, like most gateway sessions) and
  continues to the original URL.
- With a valid cookie, requests are passed to CWA unchanged (the User-Agent too, so CWA's strong
  session protection sees the client's own), and CWA's answers come back unchanged: its own
  login page, session cookie and redirects. Every path needs the cookie: pages, covers,
  downloads, uploads and /health.
- POST http://127.0.0.1:<port>/_gateway/expire ends every gateway session (the UI test uses it to
  check the app asks to sign in again). /_gateway/status answers 200 without a cookie (readiness).

The CWA login itself is untouched, so a web sign-in through this gateway signs in twice: at the
gateway, then on CWA's form.
"""
from __future__ import annotations

import argparse
import http.client
import os
import secrets
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PASSWORD = os.environ.get("GATEWAY_FIXTURE_PASSWORD", "fixture")
HOP_BY_HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers",
              "transfer-encoding", "upgrade"}

sessions: set[str] = set()
tokens: dict[str, str] = {}
lock = threading.Lock()

LOGIN_PAGE = """<!doctype html>
<html><head><meta name="viewport" content="width=device-width, initial-scale=1"><title>Gateway sign-in</title>
<style>body{{font-family:-apple-system,sans-serif;max-width:22em;margin:3em auto;padding:0 1em}}
input,button{{font-size:1.1em;width:100%;margin:.4em 0;padding:.5em;box-sizing:border-box}}</style></head>
<body><h1>Test Gateway</h1><p>Sign in to reach the library.</p>{error}
<form method="post" action="/_sso/login">
<input type="hidden" name="rd" value="{rd}">
<input id="sso-user" name="username" placeholder="Account" autocapitalize="none" autocorrect="off">
<input id="sso-password" name="password" type="password" placeholder="Gateway password">
<button id="sso-submit" type="submit">Continue</button>
</form></body></html>"""


class Handler(BaseHTTPRequestHandler):
    server_version = "ColophonGatewayFixture/1"
    upstream: urllib.parse.SplitResult
    port: int

    def log_message(self, fmt: str, *args) -> None:  # quiet unless asked
        if os.environ.get("GATEWAY_FIXTURE_VERBOSE"):
            super().log_message(fmt, *args)

    # ----------------------------------------------------------------- routing
    def host_name(self) -> str:
        return (self.headers.get("Host") or "").split(":")[0].lower()

    def do_GET(self) -> None:
        self.route()

    def do_POST(self) -> None:
        self.route()

    def do_HEAD(self) -> None:
        self.route()

    def route(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if self.host_name() == "localhost":
            return self.sso(path)
        if path == "/_gateway/status":
            return self.reply(200, b"ok", "text/plain")
        if path == "/_gateway/expire" and self.command == "POST":
            with lock:
                sessions.clear()
            return self.reply(204, b"")
        if path == "/_gateway/callback":
            return self.callback()
        if not self.has_session():
            rd = f"http://127.0.0.1:{self.port}{self.path}"
            location = f"http://localhost:{self.port}/_sso/login?" + urllib.parse.urlencode({"rd": rd})
            return self.reply(302, b"", headers={"Location": location})
        self.proxy()

    # ----------------------------------------------------------------- gateway
    def has_session(self) -> bool:
        for part in (self.headers.get("Cookie") or "").split(";"):
            name, _, value = part.strip().partition("=")
            if name == "gw_session":
                with lock:
                    if value in sessions:
                        return True
        return False

    def sso(self, path: str) -> None:
        if path != "/_sso/login":
            return self.reply(404, b"not found", "text/plain")
        if self.command == "GET":
            rd = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get("rd", ["/"])[0]
            return self.page(rd, "")
        length = int(self.headers.get("Content-Length") or 0)
        form = urllib.parse.parse_qs(self.rfile.read(length).decode())
        user = form.get("username", [""])[0].strip()
        rd = form.get("rd", ["/"])[0]
        if not user or form.get("password", [""])[0] != PASSWORD:
            return self.page(rd, '<p id="sso-error" style="color:#b00">Wrong account or password.</p>')
        token = secrets.token_urlsafe(16)
        with lock:
            tokens[token] = user
        location = f"http://127.0.0.1:{self.port}/_gateway/callback?" + urllib.parse.urlencode({"token": token, "rd": rd})
        self.reply(302, b"", headers={"Location": location})

    def page(self, rd: str, error: str) -> None:
        body = LOGIN_PAGE.format(rd=urllib.parse.quote(rd, safe=":/?=&%"), error=error).encode()
        self.reply(200, body, "text/html; charset=utf-8")

    def callback(self) -> None:
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query)
        token = query.get("token", [""])[0]
        rd = query.get("rd", ["/"])[0]
        with lock:
            user = tokens.pop(token, None)
            sid = secrets.token_urlsafe(24) if user else None
            if sid:
                sessions.add(sid)
        if not sid:
            return self.reply(403, b"invalid token", "text/plain")
        if not rd.startswith(f"http://127.0.0.1:{self.port}/"):
            rd = "/"
        self.reply(302, b"", headers={"Location": rd, "Set-Cookie": f"gw_session={sid}; Path=/; HttpOnly"})

    # ----------------------------------------------------------------- proxy
    def proxy(self) -> None:
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP and k.lower() != "host"}
        headers["Host"] = f"127.0.0.1:{self.port}"
        # Drop the gateway's own cookie; CWA's pass through.
        cookies = [c.strip() for c in (self.headers.get("Cookie") or "").split(";") if c.strip() and not c.strip().startswith("gw_session=")]
        headers.pop("Cookie", None)
        if cookies:
            headers["Cookie"] = "; ".join(cookies)
        connection = http.client.HTTPConnection(self.upstream.hostname, self.upstream.port, timeout=300)
        try:
            connection.request(self.command, self.path, body=body, headers=headers)
            response = connection.getresponse()
            data = response.read()
        except OSError as error:
            return self.reply(502, f"upstream: {error}".encode(), "text/plain")
        finally:
            connection.close()
        self.send_response(response.status)
        upstream_base = f"{self.upstream.scheme}://{self.upstream.netloc}"
        for name, value in response.getheaders():
            if name.lower() in HOP_BY_HOP or name.lower() == "content-length":
                continue
            if name.lower() == "location" and value.startswith(upstream_base):
                value = f"http://127.0.0.1:{self.port}" + value[len(upstream_base):]
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(data)

    def reply(self, status: int, body: bytes, content_type: str | None = None, headers: dict | None = None) -> None:
        self.send_response(status)
        if content_type:
            self.send_header("Content-Type", content_type)
        for name, value in (headers or {}).items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18085)
    parser.add_argument("--upstream", default="http://127.0.0.1:18083")
    args = parser.parse_args()
    upstream = urllib.parse.urlsplit(args.upstream)
    if upstream.hostname not in ("127.0.0.1", "localhost"):
        raise SystemExit("the fixture only fronts a local test server")
    Handler.upstream = upstream
    Handler.port = args.port
    server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
    print(f"gateway fixture on http://127.0.0.1:{args.port} -> {args.upstream}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
