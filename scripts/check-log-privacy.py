#!/usr/bin/env python3
"""Fails when a log statement makes a value public that nobody has reviewed.

On a public build, values logged with `privacy: .public` can be read by anyone who connects the
device to a Mac, and they are part of every sysdiagnose. The rule (docs/ARCHITECTURE.md,
"Conventions"): counts, durations, states, HTTP status codes, fixed words and ids may be public;
anything from the user's library, account, server address or typing is private.

A Python script cannot see types, so it checks the interpolated expression's text:

- Expressions matching ALWAYS_SAFE below are accepted anywhere (`LogSafe.error(error)`,
  `LogSafe.route(path)`, `x.logName`, `x.count`, …).
- Every other `\\(expr, privacy: .public)` must be listed in scripts/log-privacy-allowlist.txt
  for its file, with the reason it is safe.
- `%{public}` format strings (`os_log`) and other spellings of public privacy are refused.
- An allow-list entry that no longer matches any statement fails too, so the list stays true.

Run by `make test` (scripts/test.sh). Usage:

    python3 -I scripts/check-log-privacy.py            # check the sources
    python3 -I scripts/check-log-privacy.py --self-test
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE_DIRS = ["App", "ShareUpload", "Widgets", "Shared", "Packages/CWAClient/Sources",
               "Packages/LibraryStore/Sources", "Packages/UploadKit/Sources"]
ALLOWLIST = ROOT / "scripts" / "log-privacy-allowlist.txt"

# Expressions that are safe by construction, wherever they appear.
ALWAYS_SAFE = [
    r"LogSafe\.(error|route)\(.*\)",        # type/case names and codes; a route without ids
    r"[\w.]+\.logName",                       # case names written for logs
    r"[\w.()]+\.count( - [\w.()]+\.count)*",  # counts (and differences of counts)
    r"Self\.secondsText\([\w.]+\)",           # a duration
    r"-?\d+(\.\d+)?",                         # a literal number
]

PUBLIC_MARK = re.compile(r"privacy:\s*\.public\b")
OTHER_PUBLIC = re.compile(r"OSLogPrivacy\.public\b|%\{public\}")


def interpolations(text):
    """Yields (line, expression, arguments) for each `\\( ... )` in Swift source, with nesting."""
    i = 0
    while True:
        start = text.find("\\(", i)
        if start < 0:
            return
        depth, j, in_string = 0, start + 1, False
        while j < len(text):
            c = text[j]
            if c == '"' and text[j - 1] != "\\":
                in_string = not in_string
            elif not in_string and c == "(":
                depth += 1
            elif not in_string and c == ")":
                depth -= 1
                if depth == 0:
                    break
            j += 1
        inner = text[start + 2:j]
        line = text.count("\n", 0, start) + 1
        yield line, inner
        i = start + 2


def split_privacy(inner):
    """Splits `expr, privacy: .public` at the top-level comma before `privacy:`."""
    depth = 0
    for k, c in enumerate(inner):
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        elif c == "," and depth == 0 and PUBLIC_MARK.match(inner[k + 1:].lstrip()):
            return inner[:k].strip()
    return None


def load_allowlist(path):
    entries = {}
    for number, raw in enumerate(path.read_text().splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("|")]
        if len(parts) != 3 or not all(parts):
            raise SystemExit(f"{path.name}:{number}: expected `file | expression | reason`")
        entries[(parts[0], parts[1])] = number
    return entries


def check(files, allowlist):
    """Returns (problems, used allow-list keys). `files` maps a relative path to its text."""
    problems, used = [], set()
    safe = [re.compile(rf"^(?:{p})$") for p in ALWAYS_SAFE]
    for rel, text in sorted(files.items()):
        for match in OTHER_PUBLIC.finditer(text):
            line = text.count("\n", 0, match.start()) + 1
            if text.splitlines()[line - 1].lstrip().startswith("//"):
                continue  # a comment that mentions the spelling
            problems.append(f"{rel}:{line}: `{match.group(0)}`: use Logger with `privacy: .public` on a reviewed value")
        found = 0
        for line, inner in interpolations(text):
            expression = split_privacy(inner)
            if expression is None:
                continue
            found += 1
            expression = " ".join(expression.split())
            if any(p.match(expression) for p in safe):
                continue
            if (rel, expression) in allowlist:
                used.add((rel, expression))
                continue
            problems.append(
                f"{rel}:{line}: `{expression}` is logged public without review. Make it "
                f"`.private` (or `.private(mask: .hash)`), log `LogSafe.error(error)` / a `logName`, "
                f"or add `{rel} | {expression} | <why it is safe>` to scripts/{ALLOWLIST.name}"
            )
        # A `privacy: .public` that is not inside an interpolation we understood.
        if len(PUBLIC_MARK.findall(text)) != found:
            for number, source in enumerate(text.splitlines(), 1):
                if PUBLIC_MARK.search(source) and "\\(" not in source and not source.strip().startswith("//") \
                        and not source.strip().startswith("///"):
                    problems.append(f"{rel}:{number}: `privacy: .public` outside a recognised interpolation")
    return problems, used


def source_files():
    files = {}
    for directory in SOURCE_DIRS:
        for path in sorted((ROOT / directory).rglob("*.swift")):
            files[str(path.relative_to(ROOT))] = path.read_text()
    return files


def self_test():
    sample = {
        "A.swift": 'log.info("q \\(text, privacy: .public) n \\(items.count, privacy: .public) '
                   'e \\(LogSafe.error(error), privacy: .public) p \\(name, privacy: .private)")\n'
                   'log.info("ok \\(format, privacy: .public)")\nos_log("%{public}@", x)\n',
    }
    problems, used = check(sample, {("A.swift", "format"): 1})
    assert len(problems) == 2, problems
    assert any("`text`" in p for p in problems) and any("%{public}" in p for p in problems), problems
    assert used == {("A.swift", "format")}
    nested = {"B.swift": 'l.notice("\\(a.map { "\\($0)" }.joined(), privacy: .public)")\n'}
    problems, _ = check(nested, {})
    assert len(problems) == 1 and 'a.map { "\\($0)" }.joined()' in problems[0], problems
    print("check-log-privacy self-test: ok")


def main():
    if "--self-test" in sys.argv:
        self_test()
        return 0
    self_test()
    allowlist = load_allowlist(ALLOWLIST)
    problems, used = check(source_files(), allowlist)
    for key in sorted(set(allowlist) - used):
        problems.append(f"scripts/{ALLOWLIST.name}:{allowlist[key]}: `{key[0]} | {key[1]}` matches no log "
                        f"statement any more; remove it")
    if problems:
        print("Log privacy check failed:", file=sys.stderr)
        for problem in problems:
            print("  " + problem, file=sys.stderr)
        return 1
    print(f"check-log-privacy: ok ({len(used)} reviewed call-site values, the rest safe by construction)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
