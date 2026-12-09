"""HTTPS with a self-signed certificate in front of the local CWA test server (Phase 7, B4).

    mise exec -- python test-server/tls_fixture.py [--port 18086] [--upstream http://127.0.0.1:18083]

Stands in for a home server with a self-signed certificate (or a private CA), on loopback only:

- Two throwaway certificates ("first" and "second", CN colophon-tls-fixture, valid for
  127.0.0.1 and localhost) are made at start in a temporary directory with `openssl`; nothing
  is written to the repository and no key outlives the process.
- Every request is passed to CWA unchanged and the answer comes back unchanged.
- POST https://127.0.0.1:<port>/_tls/rotate makes NEW connections present the other
  certificate (a changed certificate at the same address). GET /_tls/fingerprint returns the
  SHA-256 fingerprint new connections get, in the colon-separated upper-case form.

`make test-contract` starts it for the certificate checks and stops it afterwards.
"""
from __future__ import annotations

import argparse
import hashlib
import http.client
import os
import ssl
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOP_BY_HOP = {"connection", "keep-alive", "proxy-authenticate", "proxy-authorization", "te", "trailers",
              "transfer-encoding", "upgrade"}


def make_certificate(directory: str, name: str) -> tuple[str, str, str]:
    cert, key = os.path.join(directory, f"{name}.pem"), os.path.join(directory, f"{name}.key")
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out", cert,
                    "-days", "2", "-subj", f"/CN=colophon-tls-fixture-{name}",
                    "-addext", "subjectAltName=IP:127.0.0.1,DNS:localhost"],
                   check=True, capture_output=True)
    der = ssl.PEM_cert_to_DER_cert(open(cert).read())
    fingerprint = ":".join(f"{b:02X}" for b in hashlib.sha256(der).digest())
    return cert, key, fingerprint


class State:
    lock = threading.Lock()
    contexts: list[ssl.SSLContext] = []
    fingerprints: list[str] = []
    current = 0


class Handler(BaseHTTPRequestHandler):
    server_version = "ColophonTLSFixture/1"
    upstream: urllib.parse.SplitResult
    port: int

    def log_message(self, fmt: str, *args) -> None:
        if os.environ.get("TLS_FIXTURE_VERBOSE"):
            super().log_message(fmt, *args)

    def do_GET(self) -> None:
        self.route()

    def do_POST(self) -> None:
        self.route()

    def route(self) -> None:
        path = urllib.parse.urlsplit(self.path).path
        if path == "/_tls/rotate" and self.command == "POST":
            with State.lock:
                State.current = 1 - State.current
            return self.reply(204, b"")
        if path == "/_tls/fingerprint":
            with State.lock:
                return self.reply(200, State.fingerprints[State.current].encode(), "text/plain")
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        headers = {k: v for k, v in self.headers.items() if k.lower() not in HOP_BY_HOP and k.lower() != "host"}
        headers["Host"] = f"127.0.0.1:{self.port}"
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
                value = f"https://127.0.0.1:{self.port}" + value[len(upstream_base):]
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def reply(self, status: int, body: bytes, content_type: str | None = None) -> None:
        self.send_response(status)
        if content_type:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18086)
    parser.add_argument("--upstream", default="http://127.0.0.1:18083")
    args = parser.parse_args()
    upstream = urllib.parse.urlsplit(args.upstream)
    if upstream.hostname not in ("127.0.0.1", "localhost"):
        raise SystemExit("the fixture only fronts a local test server")
    with tempfile.TemporaryDirectory(prefix="colophon-tls-") as directory:
        for name in ("first", "second"):
            cert, key, fingerprint = make_certificate(directory, name)
            context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            context.minimum_version = ssl.TLSVersion.TLSv1_2
            context.load_cert_chain(cert, key)
            State.contexts.append(context)
            State.fingerprints.append(fingerprint)
        base = State.contexts[0]

        def choose(sock: ssl.SSLSocket, server_name: str | None, _context: ssl.SSLContext) -> None:
            with State.lock:
                sock.context = State.contexts[State.current]

        base.sni_callback = choose
        Handler.upstream = upstream
        Handler.port = args.port
        server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
        server.socket = base.wrap_socket(server.socket, server_side=True)
        print(f"tls fixture on https://127.0.0.1:{args.port} -> {args.upstream}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
