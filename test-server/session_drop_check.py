"""Strong session protection against the local CWA test server (Phase 7 contract check).

    mise exec -- python test-server/session_drop_check.py

The test server runs with "Session protection: strong", like the owner's server. Strong mode
ties the session to the client's IP address and User-Agent; a request from a different one
deletes the session. This check pins down what the app relies on (API_NOTES §1.4):

1. Signed in WITHOUT "remember me", a write from a changed User-Agent (standing in for a changed
   network address) is answered with a 302 to /login: the view never ran, so the write did not
   happen, and the session is gone for the original client too.
2. Signed in WITH "remember me" (what the app sends), the session is permanent and CWA treats
   strong protection like basic: the same change keeps the session. Calibre-Web does not: it
   ends a remembered session too, and the app signs in again with the stored password.

Uses the probe account (two logins per run, inside the login guard). Talks only to the local
test server.
"""
from __future__ import annotations

import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "spike"))
from cwa import CACHE, CONTAINER, CWA, USER_AGENT, load_env  # noqa: E402

OTHER_AGENT = "Colophon-SessionDropCheck/other-network"


def fresh_client(env: dict[str, str], jar: str) -> CWA:
    path = os.path.join(CACHE, f"cookies-{jar}.txt")
    if os.path.exists(path):
        os.remove(path)
    return CWA(env["CWA_URL"], env["CWA_PROBE_USER"], env["CWA_PROBE_PASSWORD"], jar_name=jar)


def login(client: CWA, remember: bool) -> None:
    """Logs in, waiting out the local login guard once (other contract steps use the probe account too)."""
    try:
        client.ensure_login(remember=remember)
    except RuntimeError as error:
        if "Refusing login" not in str(error):
            raise
        time.sleep(61)
        client.ensure_login(remember=remember)


def main() -> int:
    env = load_env()
    result: dict[str, object] = {}

    plain = fresh_client(env, "session-drop-plain")
    login(plain, remember=False)
    token = plain.csrf_token()
    plain.user_agent = OTHER_AGENT
    # A book id that does not exist: even if the view ran, nothing would change.
    path = "/api/v1/books/999999/read" if plain.api5 else "/ajax/toggleread/999999"
    write = plain.post(path, json_body={"status": "finished"} if plain.api5 else None, csrf=token, headers={"X-Requested-With": "XMLHttpRequest"})
    result["write_from_changed_agent"] = [write.status, (write.location or "").split("?")[0]]
    plain.user_agent = USER_AGENT
    result["original_client_after"] = plain.session_ok()

    remembered = fresh_client(env, "session-drop-remembered")
    login(remembered, remember=True)
    remembered.user_agent = OTHER_AGENT
    survives = remembered.session_ok() and remembered.session_ok()
    remembered.user_agent = USER_AGENT
    result["remembered_session_survives_change"] = survives and remembered.session_ok()

    print(json.dumps(result, indent=2))
    stock = "matrix-cw-" in CONTAINER
    ok = (result["write_from_changed_agent"] == ([401, ""] if plain.api5 else [302, "/login"])
          and result["original_client_after"] is False
          and result["remembered_session_survives_change"] is not stock)
    if not ok:
        print("FAIL: strong session protection did not behave as API_NOTES §1.4 records", file=sys.stderr)
        return 1
    print("OK: a changed client loses a plain session (write refused); a remembered one "
          + ("is lost too (Calibre-Web)" if stock else "survives"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
