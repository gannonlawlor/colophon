"""CWA reverse-proxy header login on the local test server (Phase 7, B3).

    mise exec -- python test-server/header_login.py enable    # turn it on (remembers the old values)
    mise exec -- python test-server/header_login.py restore   # put the old values back
    mise exec -- python test-server/header_login.py check     # enable, check, restore

CWA can trust a header set by a gateway in front of it ("Allow Reverse Proxy Authentication",
`config_allow_reverse_proxy_header_login` + `config_reverse_proxy_login_header_name`). With it on,
a request carrying the header is signed in as that user, with no login form and no password:
this is what a "header-only" profile in the app relies on.

The test server keeps it OFF (like the owner's server); it is switched on only for the duration
of the header-only contract check and UI test, and restored afterwards (`restore` is idempotent,
and the saved previous state lives in .cache/header-login-previous.json until restored).

`check` verifies what the app relies on (API_NOTES §2.5):
1. /me with the header names the user; without it the request is sent to /login.
2. An OPDS (HTTP Basic) route accepts the header with no Authorization header.
3. A header naming no account is not signed in.

Uses the admin account (one login at most, reusing its stored session). Talks only to the local
test server.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "spike"))
import api5  # noqa: E402
from cwa import CACHE, CONTAINER, CWA, form_payload, load_env, parse_form  # noqa: E402

# HEADER_LOGIN_NAME overrides the header (the gateway fixtures use what their gateway sends, e.g. Remote-User).
HEADER = os.environ.get("HEADER_LOGIN_NAME") or "X-Colophon-User"
# Calibre-Web also wants the proxy's address on a list; requests reach the container from Docker's
# gateway. (The server is bound to 127.0.0.1 on the host, so everything private is only this machine.)
STOCK = "matrix-cw-" in CONTAINER
TRUSTED = "127.0.0.1,::1,::ffff:172.16.0.0/108,::ffff:192.168.0.0/112"
STATE = os.path.join(CACHE, "header-login-previous.json")


def app_sql(query: str) -> list:
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/config/app.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1]).fetchall()))")
    out = subprocess.run(["docker", "exec", CONTAINER, "python3", "-c", code, query],
                         check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def current() -> tuple[bool, str]:
    allowed, name = app_sql("select config_allow_reverse_proxy_header_login, "
                            "config_reverse_proxy_login_header_name from settings")[0]
    return bool(allowed), name or ""


def admin_client() -> CWA:
    env = load_env()
    client = CWA(env["CWA_URL"], env["CWA_ADMIN_USER"], env["CWA_ADMIN_PASSWORD"])
    try:
        client.ensure_login()
    except RuntimeError as error:
        if "Refusing login" not in str(error):
            raise
        time.sleep(61)
        client.ensure_login()
    return client


def apply(allowed: bool, name: str) -> None:
    if current() == (allowed, name):
        return
    admin = admin_client()
    if admin.api5:
        api5.patch_features(admin, {"reverse_proxy_login": allowed, "reverse_proxy_header_name": name})
        if current() != (allowed, name):
            raise RuntimeError(f"reverse-proxy header login did not change to {(allowed, name)}")
        return
    form = parse_form(admin.get("/admin/config", csrf=None).text)
    payload = form_payload(form.fields)
    for junk in ("query", "btn-upload", "btn-upload2"):
        payload.pop(junk, None)
    if allowed:
        payload["config_allow_reverse_proxy_header_login"] = "on"
    else:
        payload.pop("config_allow_reverse_proxy_header_login", None)
    payload["config_reverse_proxy_login_header_name"] = name
    if STOCK:
        payload["config_reverse_proxy_trusted_ips"] = TRUSTED if allowed else "127.0.0.1,::1"  # its default
    try:
        admin.post("/admin/ajaxconfig", data=payload, headers={"X-Requested-With": "XMLHttpRequest"})
    except OSError:
        pass  # a settings change can restart the web server in-process
    deadline = time.time() + 120
    while time.time() < deadline:
        try:
            if current() == (allowed, name) and admin.get("/login", csrf=None).status in (200, 302):
                return
        except (OSError, subprocess.CalledProcessError):
            pass
        time.sleep(1)
    raise RuntimeError(f"reverse-proxy header login did not change to {(allowed, name)}")


def enable() -> None:
    if not os.path.exists(STATE):
        allowed, name = current()
        os.makedirs(CACHE, exist_ok=True)
        with open(STATE, "w") as f:
            json.dump({"allowed": allowed, "name": name}, f)
    apply(True, HEADER)


def restore() -> None:
    if not os.path.exists(STATE):
        return
    with open(STATE) as f:
        previous = json.load(f)
    apply(bool(previous["allowed"]), previous["name"])
    os.remove(STATE)


def check() -> int:
    env = load_env()
    enable()
    try:
        probe = CWA(env["CWA_URL"], "header-check", "", jar_name="header-login-check")
        probe.jar.clear()
        # 5.x: the API, which says 401 instead of sending the request to /login.
        account = "/api/v1/auth/me" if probe.api5 else "/me"
        refused = 401 if probe.api5 else 302
        result: dict[str, object] = {}
        me = probe.get(account, csrf=None, headers={HEADER: env["CWA_EDITOR_USER"]})
        result["me_with_header"] = [me.status, env["CWA_EDITOR_USER"] in me.text]
        probe.jar.clear()
        bare = probe.get(account, csrf=None)
        result["me_without_header"] = [bare.status, (bare.location or "").split("?")[0].endswith("/login")]
        probe.jar.clear()
        feed = probe.get("/opds/new", csrf=None, headers={HEADER: env["CWA_EDITOR_USER"]})
        result["opds_with_header"] = [feed.status, feed.content_type.split(";")[0]]
        probe.jar.clear()
        nobody = probe.get(account, csrf=None, headers={HEADER: "no-such-account"})
        result["unknown_user"] = nobody.status
        probe.jar.clear()
    finally:
        restore()
    print(json.dumps(result, indent=2))
    ok = (result["me_with_header"] == [200, True]
          and result["me_without_header"] == [refused, refused == 302]
          # NextGen ignores the header on device routes unless "Accept the header for OPDS and KOReader too" is on;
          # CWA 5 does unless it checks Cloudflare Access's signature.
          and result["opds_with_header"][0] == (401 if "matrix-ng-" in CONTAINER or refused == 401 else 200)
          and result["unknown_user"] == refused
          and current() == (False, current()[1]))
    if not ok:
        print("FAIL: reverse-proxy header login did not behave as API_NOTES §2.5 records", file=sys.stderr)
        return 1
    print("OK: the header signs requests in (pages, and OPDS on CWA 4 and Calibre-Web); without it, or naming no account, it does not")
    return 0


if __name__ == "__main__":
    command = sys.argv[1] if len(sys.argv) > 1 else "check"
    if command == "enable":
        enable()
    elif command == "restore":
        restore()
    elif command == "check":
        sys.exit(check())
    else:
        raise SystemExit(f"unknown command {command}")
