"""Records the pages Colophon reads in a non-English account (Fixtures/cwa-4.0.8/locale/).

    mise exec -- python test-server/record_locale_fixtures.py [de]

Switches the editor's locale (test-server/account_locale.py) for the run and restores it in a
`finally`, also after a failure. What it records, for the locale-independence work (API_NOTES §14):

- the layout (`/me`: `<html lang>`, sidebar shelves with the localized "(Public)" suffix);
- a localized listbooks page, the languages autocomplete, the OPDS shelf indexes (Basic);
- the localized refusals of a send without SMTP (`/send/...` and an empty `/send_selected/...`,
  neither queues anything), the task list, the flash for deleting a shelf that does not exist;
- the logged-out login page and the login rate-limit answer with `Accept-Language`, using a
  throwaway username (the limiter keys on the username, so no account's budget is spent);
- the partial commit of a languages write with one unknown name (on Candide, restored after).

Reuses the stored sessions of the editor and admin (no login normally). Local test server only.
"""
from __future__ import annotations

import base64
import json
import os
import sys
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "spike"))
sys.path.insert(0, HERE)
from cwa import CACHE, CWA, flash_messages, load_env, resp_summary, save_fixture  # noqa: E402
import account_locale  # noqa: E402

SECTION = "locale"


def basic_get(env: dict, path: str) -> bytes:
    request = urllib.request.Request(env["CWA_URL"] + path)
    token = base64.b64encode(f"{env['CWA_EDITOR_USER']}:{env['CWA_EDITOR_PASSWORD']}".encode()).decode()
    request.add_header("Authorization", "Basic " + token)
    request.add_header("User-Agent", "Colophon-LocaleFixtures/1")
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def pretty(body: bytes) -> str:
    return json.dumps(json.loads(body), indent=1, ensure_ascii=False)


def book_codes(env: dict, uuid: str) -> list[str]:
    return json.loads(basic_get(env, f"/ajax/book/{uuid}")).get("languages", [])


def record(locale: str) -> dict:
    env = load_env()
    editor = CWA.from_env("editor")
    editor.ensure_login()
    summary: dict[str, object] = {"locale": locale}
    ids = json.load(open(os.path.join(CACHE, "seed-book-ids.json")))

    # English first, for the parser tests of the same pages.
    # `/language` (code -> display name) is 404 unless the account shows the Languages sidebar
    # entry and has no language filter, so the app cannot rely on it; recorded as a status only.
    summary["language_list_en"] = editor.get("/language", csrf=None).status

    account_locale.set_locale(env["CWA_EDITOR_USER"], locale)
    try:
        me = editor.get("/me", csrf=None)
        save_fixture(f"{SECTION}/me_editor_{locale}.html", me.text)
        listing = editor.get("/ajax/listbooks", csrf=None, params={"offset": 0, "limit": 100})
        save_fixture(f"{SECTION}/listbooks_editor_{locale}.json", pretty(listing.body))
        summary["listbooks_languages"] = sorted({row["languages"] for row in listing.json()["rows"]})
        summary[f"language_list_{locale}"] = editor.get("/language", csrf=None).status
        for query in ("franz", "englisch", "english", "deutsch"):
            answer = editor.get("/get_languages_json", csrf=None, params={"q": query})
            save_fixture(f"{SECTION}/languages_json_{locale}_{query}.json", pretty(answer.body))
            summary[f"languages_json_{query}"] = answer.json()
        save_fixture(f"{SECTION}/opds_shelfindex_editor_{locale}.xml", basic_get(env, "/opds/shelfindex").decode())
        save_fixture(f"{SECTION}/opds_magicshelfindex_editor_{locale}.xml", basic_get(env, "/opds/magicshelfindex").decode())

        # Send without SMTP: both routes refuse at their first check and queue nothing.
        tasks_before = editor.get("/ajax/emailstat", csrf=None).json()
        xhr = {"X-Requested-With": "XMLHttpRequest"}
        send = editor.post(f"/send/{ids['pride']}/epub/0", headers=xhr)
        save_fixture(f"{SECTION}/send_refused_{locale}.json", pretty(send.body))
        selected = editor.post(f"/send_selected/{ids['pride']}", data={"book_format": "epub", "convert": "0"}, headers=xhr)
        save_fixture(f"{SECTION}/send_selected_empty_{locale}.json", pretty(selected.body))
        tasks = editor.get("/ajax/emailstat", csrf=None)
        save_fixture(f"{SECTION}/emailstat_editor_{locale}.json", pretty(tasks.body))
        summary["send"] = {"send": send.json(), "send_selected_empty": selected.json(),
                           "queued_nothing": tasks.json() == tasks_before}

        # Deleting a shelf that does not exist: redirect and a localized "danger" flash.
        delete = editor.post("/shelf/delete/999999")
        after = editor.get("/me", csrf=None)
        save_fixture(f"{SECTION}/shelf_delete_missing_{locale}.html", after.text)
        summary["shelf_delete_missing"] = {"status": delete.status, "location": delete.location,
                                           "flash": flash_messages(after.text)}

        # One unknown name in a languages write: CWA commits the known ones (and clears the
        # languages when none is known), then answers success: false. Restored right after.
        candide = next(row for row in listing.json()["rows"] if row["id"] == ids["candide"])
        before_codes = book_codes(env, candide["uuid"])
        known = candide["languages"]  # localized names of the book's languages, e.g. "Französisch,Englisch"
        first = known.split(",")[0]
        partial = editor.post("/ajax/editbooks/languages",
                              data={"pk": str(ids["candide"]), "value": f"{first}, English"}, headers=xhr)
        partial_codes = book_codes(env, candide["uuid"])
        restore = editor.post("/ajax/editbooks/languages",
                              data={"pk": str(ids["candide"]), "value": known}, headers=xhr)
        restored_codes = book_codes(env, candide["uuid"])
        save_fixture(f"{SECTION}/editbooks_languages_partial_{locale}.json", pretty(partial.body))
        summary["languages_partial_write"] = {
            "before": before_codes, "sent": f"{first}, English", "answer": partial.json(),
            "after": partial_codes, "restore_answer": restore.json(), "restored": restored_codes,
        }
        if restored_codes != before_codes:
            raise RuntimeError(f"Candide's languages were not restored: {restored_codes} != {before_codes}")
    finally:
        account_locale.restore()

    # Logged out: the page follows Accept-Language. A throwaway username trips the limiter.
    anon = CWA(env["CWA_URL"], "colophon-locale-ratelimit", "", jar_name="locale-ratelimit")
    anon.jar.clear()
    language = {"Accept-Language": f"{locale},en;q=0.5"}
    page = anon.get("/login", csrf=None, headers=language)
    save_fixture(f"{SECTION}/login_page_{locale}.html", page.text)
    attempts = []
    for attempt in range(1, 5):
        token = anon.csrf_token(refresh=True) if attempt == 1 else anon.csrf_token()
        answer = anon.post("/login", csrf=None, headers=language,
                           data={"next": "/", "csrf_token": token, "username": "colophon-locale-ratelimit",
                                 "password": "wrong-on-purpose"})
        attempts.append({"attempt": attempt, "status": answer.status, "flash": flash_messages(answer.text),
                         "ratelimit_headers": {k: v for k, v in answer.headers.items()
                                               if k.startswith("x-ratelimit") or k == "retry-after"}})
        if attempt == 3:
            save_fixture(f"{SECTION}/login_wrong_password_last_{locale}.html", answer.text)
        if attempt == 4:
            save_fixture(f"{SECTION}/login_ratelimited_{locale}.html", answer.text)
    summary["login_rate_limit"] = attempts
    save_fixture(f"{SECTION}/summary_{locale}.json", summary)
    return summary


if __name__ == "__main__":
    print(json.dumps(record(sys.argv[1] if len(sys.argv) > 1 else "de"), indent=1, ensure_ascii=False)[:6000])
