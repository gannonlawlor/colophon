#!/usr/bin/env python3
"""Fails when app code can load something from the network outside the reviewed call sites.

Everything the app sends goes to the user's server through CWAClient/UploadKit (their own
URLSession, with the server's cookies and certificate pins). The exceptions are reviewed and
listed in REVIEWED below; in particular every image from a metadata provider's host goes
through `ProviderImageGate` (App/Features/ProviderImages), which honours Settings → Privacy →
"Load Cover Previews from Providers". A new `AsyncImage`, `URLSession`, web view or remote
`ImageRequest` anywhere else would bypass that switch, so this check refuses it until it is
reviewed (docs/store/PRIVACY_POLICY.md's appendix must then be updated too).

Run by `make test` (scripts/test.sh). Usage:

    python3 -I scripts/check-network-call-sites.py
    python3 -I scripts/check-network-call-sites.py --self-test
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# The packages talk to the user's server by design; the app targets are checked.
SOURCE_DIRS = ["App", "ShareUpload", "Widgets", "Shared"]

PATTERNS = {
    "AsyncImage": r"\bAsyncImage\b",
    "URLSession": r"\bURLSession\s*(\.shared|\()",
    "remote ImageRequest": r"\bImageRequest\s*\(\s*(url|urlRequest)\s*:",
    "LazyImage(url:)": r"\bLazyImage\s*\(\s*url\s*:",
    "web view": r"\bWKWebView\s*\(",
    "Safari view": r"\bSFSafariViewController\s*\(",
    "Data(contentsOf:)": r"\bData\s*\(\s*contentsOf\s*:",
    "NWConnection": r"\bNWConnection\s*\(",
}

# file (relative to the repository) -> kinds allowed there, with the reason.
REVIEWED = {
    "App/Features/ProviderImages/ProviderImageGate.swift": {
        "URLSession": "the provider-image gate's own cookie-less session; checks the switch before every request",
    },
    "App/Features/Connection/BrowserSignIn.swift": {
        "web view": "web-page sign-in to the user's server or its gateway (non-persistent data store)",
    },
    "App/Features/Admin/AdminView.swift": {
        "Safari view": "the user's server's admin pages, opened by the user",
    },
    "App/Features/Connectivity/LocalNetworkAccess.swift": {
        "NWConnection": "Apple's local-network permission check against the server's own address",
    },
    # Local files only:
    "App/Features/Settings/AboutView.swift": {"Data(contentsOf:)": "bundled licence file"},
    "App/Features/Diagnostics/DiagnosticsExporter.swift": {"Data(contentsOf:)": "stored crash report file"},
    "App/Features/Diagnostics/CrashReportStore.swift": {"Data(contentsOf:)": "stored crash report file"},
    "App/Features/Offline/OfflineCoverStore.swift": {"Data(contentsOf:)": "offline cover file"},
    "App/Features/Reader/GuidedView/ComicPagePreparer.swift": {"Data(contentsOf:)": "stored panels.json file"},
    "Shared/RecentlyAddedSnapshot.swift": {"Data(contentsOf:)": "widget snapshot file"},
    "App/Features/SystemIntegration/SpotlightIndexer.swift": {"Data(contentsOf:)": "stored Spotlight digests file"},
}


def strip_comments(line: str) -> str:
    return line.split("//", 1)[0]


def findings(files):
    problems = []
    for path, text in files:
        allowed = REVIEWED.get(path, {})
        for number, line in enumerate(text.splitlines(), 1):
            code = strip_comments(line)
            for kind, pattern in PATTERNS.items():
                if re.search(pattern, code) and kind not in allowed:
                    problems.append(f"{path}:{number}: {kind} outside the reviewed call sites: {line.strip()}")
    return problems


def source_files():
    for directory in SOURCE_DIRS:
        for file in sorted((ROOT / directory).rglob("*.swift")):
            yield str(file.relative_to(ROOT)), file.read_text(encoding="utf-8")


def self_test():
    bad = [("App/X.swift", 'AsyncImage(url: u)\nlet s = URLSession.shared\nImageRequest(url: u)\n'
                           'LazyImage(url: u)\nURLSession(configuration: c)')]
    assert len(findings(bad)) == 5, findings(bad)
    ok = [("App/X.swift", "// AsyncImage(url: u) in a comment\nImageRequest(id: key, data: { d })"),
          ("App/Features/ProviderImages/ProviderImageGate.swift", "URLSession(configuration: c)")]
    assert findings(ok) == [], findings(ok)
    stale = [p for p in REVIEWED if not (ROOT / p).exists()]
    assert stale == [], f"reviewed files that no longer exist: {stale}"
    print("self-test passed")


def main():
    if "--self-test" in sys.argv:
        self_test()
        return 0
    problems = findings(source_files())
    missing = [p for p in REVIEWED if not (ROOT / p).exists()]
    problems += [f"{p}: listed in REVIEWED but missing" for p in missing]
    if problems:
        print("Network call sites not reviewed (scripts/check-network-call-sites.py):", file=sys.stderr)
        for problem in problems:
            print("  " + problem, file=sys.stderr)
        return 1
    print("Network call sites: all reviewed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
