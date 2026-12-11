"""Record the pages of another CWA version that differ from 4.0.8 and that a unit test reads.

    eval "$(test-server/matrix.sh env V3.1.4)"
    mise exec -- python test-server/record_version_fixtures.py V3.1.4

Writes `Fixtures/cwa-<version>/` (redacted like the spike's fixtures): `/health` (status and body),
the editor's `/me`, and Pride and Prejudice's book page as the editor and as `probe` (no edit
role). Uses the matrix server's stored sessions (.cache/matrix/<tag>/); talks only to the local
matrix server the environment names.
"""
from __future__ import annotations

import json
import os
import sys
import urllib.error
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "spike"))
from cwa import CACHE, CWA, REPO, load_env, redact  # noqa: E402


def main() -> None:
    if len(sys.argv) != 2 or "COLOPHON_CWA_URL" not in os.environ:
        raise SystemExit("usage: eval \"$(test-server/matrix.sh env <tag>)\"; record_version_fixtures.py <tag>")
    version = sys.argv[1].lstrip("vV")
    out = os.path.join(REPO, "Fixtures", f"cwa-{version}")
    os.makedirs(out, exist_ok=True)
    env = load_env()
    secrets = [env[k] for k in env if k.endswith("PASSWORD")]

    def save(name: str, text: str) -> None:
        with open(os.path.join(out, name), "w", encoding="utf-8") as fh:
            fh.write(redact(text, secrets))
        print("wrote", os.path.join("Fixtures", f"cwa-{version}", name))

    try:
        with urllib.request.urlopen(env["CWA_URL"] + "/health", timeout=10) as r:
            status, body = r.status, r.read().decode()
    except urllib.error.HTTPError as error:
        status, body = error.code, error.read().decode()
    save("health.json", json.dumps({"status": status, "body": json.loads(body)}, indent=2) + "\n")

    ids = json.load(open(os.path.join(CACHE, "seed-book-ids.json")))
    pride = ids["pride"]
    editor = CWA(env["CWA_URL"], env["CWA_EDITOR_USER"], env["CWA_EDITOR_PASSWORD"])
    editor.ensure_login()
    save("me_editor.html", editor.get("/me", csrf=None).text)
    save("book_detail_editor.html", editor.get(f"/book/{pride}", csrf=None).text)
    probe = CWA(env["CWA_URL"], env["CWA_PROBE_USER"], env["CWA_PROBE_PASSWORD"])
    probe.ensure_login()
    save("book_detail_probe.html", probe.get(f"/book/{pride}", csrf=None).text)


if __name__ == "__main__":
    main()
