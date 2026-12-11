#!/usr/bin/env python3
"""Fetches the licence texts the package checkouts do not contain, into scripts/third-party-licenses/.

Run rarely (after Readium or Zip is updated), then run update-acknowledgements.py, which reads the
fetched files offline:

    mise exec -- python3 -I scripts/fetch-third-party-licenses.py

What it fetches, each from its own upstream:

- The npm packages Readium's navigator scripts are bundled from: every non-dev package in the
  closure of Readium's `Scripts/pnpm-lock.yaml`, at the locked version, as the published npm
  tarball. Each tarball is checked against the lockfile's `integrity` hash before its licence file
  is read, so the text is the one in the exact version Readium bundled.
- Hypothesis client's licence at the tag Readium's vendored anchoring code names.
- The Creative Commons Attribution 3.0 Unported legal code (named by the OpenDyslexic font).
- zlib's licence (MiniZip is "distributed under the terms of the same license as zlib").

Only public files are requested; nothing about this project is sent. Downloaded archives are read
in memory and never extracted.
"""
import base64
import hashlib
import io
import json
import re
import sys
import tarfile
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CHECKOUTS = ROOT / ".build/DerivedData/SourcePackages/checkouts"
SCRIPTS = CHECKOUTS / "swift-toolkit/Sources/Navigator/EPUB/Scripts"
OUT = ROOT / "scripts/third-party-licenses"

# Fixed texts: (file name, URL, what it is). Pinned to a tag where the upstream has tags.
HYPOTHESIS_TAG = "v1.1763.0"  # src/vendor/hypothesis/README.md in Readium's scripts
FIXED = [
    ("cc-by-3.0-unported.txt", "https://creativecommons.org/licenses/by/3.0/legalcode.txt",
     "Creative Commons Attribution 3.0 Unported, legal code"),
    ("zlib.txt", "https://raw.githubusercontent.com/madler/zlib/v1.3.1/LICENSE", "zlib licence (zlib 1.3.1)"),
    ("hypothesis-client.txt", f"https://raw.githubusercontent.com/hypothesis/client/{HYPOTHESIS_TAG}/LICENSE",
     f"Hypothesis client {HYPOTHESIS_TAG}"),
]

# Packages whose published tarball has no licence file: the upstream file used instead, and why.
NO_FILE_FALLBACK = {
    # v1.1.0 (June 2019) declares "MIT" by Robert Knight in package.json but ships no file; the
    # author added this MIT LICENSE to the repository in December 2020 (commit 3bc73eb).
    "approx-string-match@1.1.0": (
        "https://raw.githubusercontent.com/robertknight/approx-string-match-js/3bc73eb86e/LICENSE",
        "The package declares MIT but ships no licence file; this is the MIT LICENSE its author added to the repository later (December 2020).",
    ),
}

LICENSE_NAMES = re.compile(r"^package/(licen[cs]e|copying)(\.(md|txt|markdown))?$", re.IGNORECASE)


def get(url: str) -> bytes:
    request = urllib.request.Request(url, headers={"User-Agent": "license-fetch"})
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def lock_packages() -> dict:
    """name@version -> {deps, dev, integrity} from the pnpm lockfile (v6 layout)."""
    text = (SCRIPTS / "pnpm-lock.yaml").read_text().split("\npackages:\n", 1)[1]
    packages, current, section = {}, None, None
    for line in text.splitlines():
        match = re.match(r"^  /?'?(@?[^@'\s][^@'\s]*)@([^(:']+)[^:]*'?:$", line)
        if match:
            current = f"{match.group(1)}@{match.group(2)}"
            packages[current] = dict(deps={}, dev=False, integrity=None)
            section = None
            continue
        if current is None:
            continue
        stripped = line.strip()
        if line.startswith("    ") and not line.startswith("      "):
            section = "deps" if stripped in ("dependencies:", "optionalDependencies:") else None
            if stripped.startswith("resolution:"):
                found = re.search(r"integrity:\s*([^,}\s]+)", stripped)
                packages[current]["integrity"] = found and found.group(1)
            if stripped == "dev: true":
                packages[current]["dev"] = True
        elif section == "deps" and line.startswith("      "):
            name, version = stripped.split(":", 1)
            packages[current]["deps"][name.strip("'")] = version.strip().strip("'").split("(")[0]
    return packages


def runtime_closure(packages: dict) -> list:
    roots = re.search(r"^dependencies:\n((?:  .*\n)+)", (SCRIPTS / "pnpm-lock.yaml").read_text(), re.MULTILINE).group(1)
    stack = [f"{name.strip(chr(39))}@{version}" for name, version in re.findall(r"^  (\S+):\n    specifier: .*\n    version: ([^\s(]+)", roots, re.MULTILINE)]
    seen = set()
    while stack:
        key = stack.pop()
        if key in seen:
            continue
        if key not in packages:
            raise SystemExit(f"{key} is not in the lockfile")
        seen.add(key)
        stack += [f"{name}@{version}" for name, version in packages[key]["deps"].items()]
    return sorted(seen)


def npm_license(key: str, integrity: str) -> tuple:
    name, version = key.rsplit("@", 1)
    url = f"https://registry.npmjs.org/{name}/-/{name.split('/')[-1]}-{version}.tgz"
    data = get(url)
    algorithm, expected = integrity.split("-", 1)
    actual = base64.b64encode(hashlib.new(algorithm, data).digest()).decode()
    if actual != expected:
        raise SystemExit(f"{key}: tarball does not match the lockfile's integrity")
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        manifest = json.load(archive.extractfile("package/package.json"))
        texts = [archive.extractfile(member).read().decode("utf-8", errors="replace")
                 for member in archive.getmembers() if member.isfile() and LICENSE_NAMES.match(member.name)]
    spdx = manifest.get("license") if isinstance(manifest.get("license"), str) else (manifest.get("license") or {}).get("type", "")
    return url, spdx or "", texts[0].strip() if texts else ""


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    sources = dict(fixed=[], npm=[])
    for file_name, url, what in FIXED:
        data = get(url)
        (OUT / file_name).write_bytes(data)
        sources["fixed"].append(dict(file=file_name, url=url, what=what, sha256=hashlib.sha256(data).hexdigest()))
        print(f"{file_name}: {len(data)} bytes")
    packages = lock_packages()
    for key in runtime_closure(packages):
        integrity = packages[key]["integrity"]
        if not integrity:
            raise SystemExit(f"{key} has no integrity hash in the lockfile")
        url, spdx, text = npm_license(key, integrity)
        entry = dict(package=key, url=url, integrity=integrity, license=spdx, licenseText=text)
        if not text and key in NO_FILE_FALLBACK:
            fallback, note = NO_FILE_FALLBACK[key]
            entry.update(licenseText=get(fallback).decode().strip(), licenseSource=fallback, note=note)
        sources["npm"].append(entry)
        print(f"{key}: {spdx}{'' if text else ' (no licence file in the package)'}")
    (OUT / "npm.json").write_text(json.dumps(sources["npm"], indent=2, ensure_ascii=False) + "\n")
    (OUT / "sources.json").write_text(json.dumps(sources["fixed"], indent=2) + "\n")


if __name__ == "__main__":
    sys.exit(main())
