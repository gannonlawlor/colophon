# Shelfmark v1.8.0 fixtures

Two kinds, kept apart on purpose:

| Folder | What | How made |
|---|---|---|
| `live/<section>/` | Real responses from the local test server (`colophon-shelfmark-test`, `ghcr.io/calibrain/shelfmark-lite:v1.8.0`) | `mise exec -- python spike/shelfmark_spike.py` |
| `source-derived/` | Release search results, a moving download queue, request records in states the test server cannot reach | `mise exec -- python spike/shelfmark_synthetic.py`, hand-built from the v1.8.0 source |

Every `source-derived` object carries `"_fixture": "source-derived ..."`. Its values are
synthetic: public-domain titles, ids that start with `synthetic-`, and URLs on `example.invalid`.

The test server has no release source enabled. This is deliberate: the project does not query
piracy sources or download copyrighted books. Shelfmark v1.8.0 has no source that queues a plain
direct URL, so the path from release search through queue to ingest was never exercised live.

Redaction: the spike replaces the API key, passwords and session cookie values with
`<api-key>`, `<password>` and `<redacted>`. `live/*/summary.json` records each call's status,
timing, keys and any `Set-Cookie`.
