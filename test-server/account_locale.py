"""The interface language ("locale") of a test account on the local test server.

    mise exec -- python test-server/account_locale.py set de       # editor's locale to German (remembers the old one)
    mise exec -- python test-server/account_locale.py restore      # put the old locale back (idempotent)
    mise exec -- python test-server/account_locale.py show         # print every account's locale

CWA renders pages, flash messages, task names and language names in the signed-in account's
locale (`user.locale`, `cps/cw_babel.get_locale`); logged-out pages follow the request's
Accept-Language instead. `make test-contract` switches the editor to a non-English locale for a
second contract run and restores it afterwards, also after a failure (scripts/test-contract.sh
traps EXIT). The previous locale waits in .cache/account-locale-previous.json until restored; if a
run was killed, run `restore`.

The change goes through the admin user table route (`POST /ajax/editlistusers/locale`, the same
one the web UI's user list uses), with the admin's stored session: normally no login. The current
value is read from app.db (read-only) to confirm it. Talks only to the local test server.

Options: `--user <name>` (default: the editor from .env.test).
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
from cwa import CACHE, CONTAINER, CWA, load_env  # noqa: E402

STATE = os.path.join(CACHE, "account-locale-previous.json")


def app_sql(query: str, *args: str) -> list:
    code = ("import sqlite3,json,sys;c=sqlite3.connect('file:/config/app.db?mode=ro',uri=True);"
            "print(json.dumps(c.execute(sys.argv[1], sys.argv[2:]).fetchall()))")
    out = subprocess.run(["docker", "exec", CONTAINER, "python3", "-c", code, query, *args],
                         check=True, capture_output=True, text=True).stdout
    return json.loads(out)


def account(name: str) -> tuple[int, str]:
    rows = app_sql("select id, locale from user where lower(name) = lower(?)", name)
    if not rows:
        raise SystemExit(f"no account named {name!r} on the test server")
    return int(rows[0][0]), rows[0][1] or "en"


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


def apply(name: str, locale: str) -> None:
    user_id, current = account(name)
    if current == locale:
        return
    admin = admin_client()
    if admin.api5:
        api5.patch_user(admin, user_id, {"locale": locale})
        if account(name)[1] != locale:
            raise RuntimeError(f"{name}'s locale did not change to {locale!r}")
        return
    response = admin.post("/ajax/editlistusers/locale", data={"pk": str(user_id), "value": locale},
                          headers={"X-Requested-With": "XMLHttpRequest"})
    if response.status != 200:
        raise RuntimeError(f"setting {name}'s locale answered {response.status}: {response.text[:200]}")
    if account(name)[1] != locale:
        raise RuntimeError(f"{name}'s locale did not change to {locale!r}: {response.text[:200]}")


def set_locale(name: str, locale: str) -> None:
    os.makedirs(CACHE, exist_ok=True)
    saved: dict[str, str] = {}
    if os.path.exists(STATE):
        with open(STATE) as f:
            saved = json.load(f)
    if name not in saved:  # keep the first remembered value across repeated `set`s
        saved[name] = account(name)[1]
        with open(STATE, "w") as f:
            json.dump(saved, f)
    apply(name, locale)


def restore() -> None:
    if not os.path.exists(STATE):
        return
    with open(STATE) as f:
        saved = json.load(f)
    for name, locale in saved.items():
        apply(name, locale)
    os.remove(STATE)


def show() -> None:
    for name, locale in app_sql("select name, locale from user order by id"):
        print(f"{name}\t{locale}")


if __name__ == "__main__":
    args = sys.argv[1:]
    user = load_env()["CWA_EDITOR_USER"]
    if "--user" in args:
        index = args.index("--user")
        user = args[index + 1]
        del args[index:index + 2]
    command = args[0] if args else "show"
    if command == "set" and len(args) == 2:
        set_locale(user, args[1])
    elif command == "restore":
        restore()
    elif command == "show":
        show()
    else:
        raise SystemExit(__doc__)
