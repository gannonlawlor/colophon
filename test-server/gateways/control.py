"""Loopback control endpoint for the gateway UI tests (scripts/test-gateways.sh starts and stops it).

The simulator's test runner cannot run shell commands, so the tests ask this server to end
sessions mid-run. Only these fixed actions exist; nothing else is executed:

    POST /expire/<gateway>         end every session at that gateway fixture (gateway.sh expire)
    POST /cwa/delete-uploads       remove the books the UI tests uploaded (calibredb in the CWA container)
    POST /cwa/end-sessions/<user>  end every CWA session of that account on the fixtures' CWA
                                   (deletes its rows in app.db's user_session: the session and the
                                   remember-me cookie stop working, exactly as after a logout elsewhere)
    POST /proxy/<gateway>/stop     stop that fixture's reverse proxy (the address stops answering)
    POST /proxy/<gateway>/start    start it again
    GET  /status                   200

Binds 127.0.0.1 only.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
GATEWAYS = {name for name in os.listdir(HERE) if os.path.isfile(os.path.join(HERE, name, "gateway.sh"))}
CWA_CONTAINER = os.environ.get("GW_CWA_CONTAINER", "colophon-cwa-matrix-v4.0.8-gw")


def run(args: list[str]) -> tuple[int, str]:
    done = subprocess.run(args, capture_output=True, text=True, timeout=180)
    return done.returncode, (done.stdout + done.stderr)[-2000:]


def end_cwa_sessions(user: str) -> tuple[int, str]:
    code = ("import sqlite3,sys;c=sqlite3.connect('/config/app.db');"
            "r=c.execute('select id from user where name=?',(sys.argv[1],)).fetchone();"
            "n=c.execute('delete from user_session where user_id=?',(r[0],)).rowcount if r else 0;"
            "c.commit();print(n)")
    return run(["docker", "exec", CWA_CONTAINER, "python3", "-c", code, user])


def delete_uploads() -> tuple[int, str]:
    """Removes the books the UI tests uploaded (titles starting "Colophon UI Test Upload") with
    calibredb inside the fixtures' CWA container: works whatever CWA's sign-in (an OAuth login makes
    CWA's session cookie Secure, so a plain-HTTP admin session is impossible)."""
    script = ('set -e; export HOME=/tmp; ids=$(calibredb list --with-library /calibre-library -s \'title:"Colophon UI Test Upload"\' '
              '--fields id --for-machine | python3 -c "import json,sys;'
              'print(\',\'.join(str(b[\'id\']) for b in json.load(sys.stdin)))"); '
              '[ -z "$ids" ] && echo 0 || { calibredb remove --with-library /calibre-library --permanent "$ids" && echo "$ids"; }')
    return run(["docker", "exec", "-u", "abc", CWA_CONTAINER, "sh", "-c", script])


class Handler(BaseHTTPRequestHandler):
    def _answer(self, status: int, text: str) -> None:
        body = text.encode()
        self.send_response(status)
        self.send_header("Content-Type", "text/plain")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        self._answer(200 if self.path == "/status" else 404, "ok" if self.path == "/status" else "")

    def do_POST(self) -> None:  # noqa: N802
        if m := re.fullmatch(r"/expire/([a-z0-9-]+)", self.path):
            if m[1] not in GATEWAYS:
                return self._answer(404, "no such gateway")
            status, out = run([os.path.join(HERE, m[1], "gateway.sh"), "expire"])
        elif m := re.fullmatch(r"/cwa/end-sessions/([A-Za-z0-9_.-]+)", self.path):
            status, out = end_cwa_sessions(m[1])
        elif self.path == "/cwa/delete-uploads":
            status, out = delete_uploads()
        elif m := re.fullmatch(r"/proxy/([a-z0-9-]+)/(stop|start)", self.path):
            if m[1] not in GATEWAYS:
                return self._answer(404, "no such gateway")
            status, out = run([os.path.join(HERE, m[1], "gateway.sh"), "proxy-" + m[2]])
        else:
            return self._answer(404, "unknown action")
        self._answer(204 if status == 0 else 500, "" if status == 0 else out)

    def log_message(self, fmt: str, *args) -> None:
        print("control:", fmt % args, flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18139)
    port = parser.parse_args().port
    print(f"gateway control on http://127.0.0.1:{port}", flush=True)
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
