#!/usr/bin/env python3
"""Regenerates App/Support/Acknowledgements.json from the resolved Swift packages.

Licence texts are copied from the package checkouts Xcode resolved and, for the parts whose texts
the checkouts lack, from scripts/third-party-licenses/ (fetched from upstream by
fetch-third-party-licenses.py). Never typed in by hand. Run this after `make build` whenever a
dependency is added or updated:

    mise exec -- python3 scripts/update-acknowledgements.py

It fails when Package.resolved lists a package the table below does not describe, so a new
dependency cannot ship without an acknowledgement. AcknowledgementsTests checks the same from
the app's side.
"""
import json
import re
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "Colophon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
CHECKOUTS = ROOT / ".build/DerivedData/SourcePackages/checkouts"
OUTPUT = ROOT / "App/Support/Acknowledgements.json"
# Licence texts the checkouts lack, fetched by fetch-third-party-licenses.py.
LICENSES = ROOT / "scripts/third-party-licenses"

# Every package in Package.resolved: display name, checkout folder, licence file and what it is
# for. `shipped: False` for packages that are resolved but not linked into any target.
PACKAGES = {
    "swift-toolkit": dict(name="Readium Swift Toolkit", folder="swift-toolkit", license="LICENSE",
                          note="The in-app reader (ReadiumShared, ReadiumStreamer, ReadiumNavigator), including Readium CSS and the navigator's scripts."),
    "nuke": dict(name="Nuke", folder="Nuke", license="LICENSE", note="Image loading and caching (covers)."),
    "grdb.swift": dict(name="GRDB", folder="GRDB.swift", license="LICENSE", note="The library database on this device."),
    "swiftsoup": dict(name="SwiftSoup", folder="SwiftSoup", license="LICENSE", note="Reading the server's HTML pages; also used by Readium."),
    "zip": dict(name="Zip", folder="Zip", license="LICENSE", note="Used by Readium to open book archives."),
    "zipfoundation": dict(name="ZIPFoundation", folder="ZIPFoundation", license="LICENSE", note="Used by Readium (its ReadiumZIPFoundation fork) to read EPUB files."),
    "fuzi": dict(name="Fuzi", folder="Fuzi", license="LICENSE", note="Used by Readium (its ReadiumFuzi fork) to parse XML."),
    "cryptoswift": dict(name="CryptoSwift", folder="CryptoSwift", license="LICENSE", note="Used by Readium's streamer."),
    "differencekit": dict(name="DifferenceKit", folder="DifferenceKit", license="LICENSE", note="Used by Readium's navigator."),
    "gcdwebserver": dict(name="GCDWebServer", folder="GCDWebServer", license="LICENSE", shipped=False,
                         note="Resolved because Readium's package lists it; only Readium's GCDWebServer adapter uses it, which Colophon does not include."),
    "sqlite.swift": dict(name="SQLite.swift", folder="SQLite.swift", license="LICENSE.txt", shipped=False,
                         note="Resolved because Readium's package lists it; only Readium's LCP adapter uses it, which Colophon does not include."),
}


def font_license(path: Path) -> str:
    """The licence description (name ID 13) from a font's name table."""
    data = path.read_bytes()
    tables = struct.unpack(">H", data[4:6])[0]
    for index in range(tables):
        tag, _, offset, _ = struct.unpack(">4sIII", data[12 + 16 * index:28 + 16 * index])
        if tag != b"name":
            continue
        _, count, strings = struct.unpack(">HHH", data[offset:offset + 6])
        found = {}
        for record in range(count):
            platform, _, _, name_id, length, start = struct.unpack(">HHHHHH", data[offset + 6 + 12 * record:offset + 18 + 12 * record])
            if name_id in (0, 13) and name_id not in found:
                raw = data[offset + strings + start:offset + strings + start + length]
                found[name_id] = raw.decode("utf-16-be") if platform in (0, 3) else raw.decode("latin-1")
        # The licence description, or the copyright notice when there is none.
        text = found.get(13) or found.get(0)
        if not text:
            raise SystemExit(f"no licence or copyright in {path}")
        return text.strip()
    raise SystemExit(f"no name table in {path}")


def header_comment(path: Path, lines: int) -> str:
    text = path.read_text(encoding="utf-8", errors="replace").splitlines()[:lines]
    return "\n".join(line.rstrip() for line in text).strip().removeprefix("/*").strip()


def fetched(name: str) -> str:
    """A licence text fetched by fetch-third-party-licenses.py (committed, read offline)."""
    path = LICENSES / name
    if not path.exists():
        raise SystemExit(f"{path} missing: run scripts/fetch-third-party-licenses.py")
    return path.read_text(encoding="utf-8").strip()


def npm_scripts_text(scripts_dir: Path) -> tuple:
    """Every npm package bundled into Readium's navigator scripts with its licence, checked against
    the checkout's lockfile (a Readium update needs a new fetch)."""
    entries = json.loads(fetched("npm.json"))
    lock = (scripts_dir / "pnpm-lock.yaml").read_text()
    direct = json.loads((scripts_dir / "package.json").read_text()).get("dependencies", {})
    names = {entry["package"] for entry in entries}
    for name in direct:
        locked = re.search(rf"^  '?{re.escape(name)}'?:\n    specifier: .*\n    version: ([^\s(]+)", lock, re.MULTILINE)
        if not locked or f"{name}@{locked.group(1)}" not in names:
            raise SystemExit(f"{name} is not in third-party-licenses/npm.json at the locked version: run scripts/fetch-third-party-licenses.py")
    parts = []
    for entry in entries:
        if not entry["licenseText"]:
            raise SystemExit(f"no licence text for {entry['package']}")
        heading = f"{entry['package']} ({entry['license']})"
        if entry.get("note"):
            heading += "\n" + entry["note"]
        parts.append(heading + "\n\n" + entry["licenseText"])
    return sorted(direct), len(entries), ("\n\n" + "-" * 40 + "\n\n").join(parts)


def components() -> list:
    """Third-party parts inside the packages that carry their own licences."""
    toolkit = CHECKOUTS / "swift-toolkit/Sources/Navigator/EPUB/Assets/Static"
    scripts_dir = CHECKOUTS / "swift-toolkit/Sources/Navigator/EPUB/Scripts"
    direct, count, scripts_text = npm_scripts_text(scripts_dir)
    hypothesis = (scripts_dir / "src/vendor/hypothesis/README.md").read_text().strip()
    return [
        dict(id="opendyslexic", name="OpenDyslexic (font)", partOf="swift-toolkit",
             note="The OpenDyslexic typeface (version 2.001) in the reader. The notice embedded in the font, followed by the Creative Commons Attribution 3.0 Unported licence it names. "
                  "The font also refers to a Bitstream licence at opendyslexic.org/legal; that page is no longer online and the font does not say which Bitstream licence it is, so its text is not included.",
             licenseText=font_license(toolkit / "fonts/OpenDyslexic-Regular.otf") + "\n\n" + "-" * 40 + "\n\n" + fetched("cc-by-3.0-unported.txt")),
        dict(id="accessibledfa", name="AccessibleDfA (font)", partOf="swift-toolkit", note="Bundled with Readium CSS.",
             licenseText=(toolkit / "readium-css/fonts/LICENSE-AccessibleDfa").read_text().strip()),
        dict(id="iawriterduospace", name="iA Writer Duospace (font)", partOf="swift-toolkit", note="Bundled with Readium CSS.",
             licenseText=(toolkit / "readium-css/fonts/LICENSE-IaWriterDuospace.md").read_text().strip()),
        dict(id="minizip", name="MiniZip", partOf="zip", note="Compiled into Zip. Its notice, followed by the zlib licence it refers to (the text from zlib’s own LICENSE file).",
             licenseText=header_comment(CHECKOUTS / "Zip/Zip/minizip/zip.c", 14) + "\n\n" + "-" * 40 + "\n\n" + fetched("zlib.txt")),
        dict(id="hypothesis", name="Hypothesis anchoring code", partOf="swift-toolkit",
             note="Text-anchoring code in Readium's navigator scripts. " + hypothesis,
             licenseText=fetched("hypothesis-client.txt")),
        dict(id="readium-scripts", name="JavaScript in Readium's navigator", partOf="swift-toolkit",
             note=f"Readium's navigator scripts are bundled from {', '.join(direct)} and their dependencies: {count} npm packages, each with its licence below "
                  "(from the published package at the version Readium locks).",
             licenseText=scripts_text),
    ]


def main() -> None:
    if not RESOLVED.exists():
        raise SystemExit(f"{RESOLVED} not found: run `make generate` and `make build` first")
    pins = json.loads(RESOLVED.read_text())["pins"]
    unknown = sorted(pin["identity"] for pin in pins if pin["identity"] not in PACKAGES)
    if unknown:
        raise SystemExit("No acknowledgement entry for: " + ", ".join(unknown) + ". Add them to PACKAGES in this script.")
    packages = []
    for pin in sorted(pins, key=lambda pin: PACKAGES[pin["identity"]]["name"].lower()):
        meta = PACKAGES[pin["identity"]]
        license_file = CHECKOUTS / meta["folder"] / meta["license"]
        packages.append(dict(
            id=pin["identity"], name=meta["name"], version=pin["state"].get("version", pin["state"].get("revision", "")),
            url=pin["location"].removesuffix(".git"), shipped=meta.get("shipped", True), note=meta["note"],
            licenseText=license_file.read_text(encoding="utf-8").strip(),
        ))
    OUTPUT.write_text(json.dumps(dict(packages=packages, components=components()), indent=2, ensure_ascii=False) + "\n")
    print(f"Wrote {OUTPUT.relative_to(ROOT)}: {len(packages)} packages")


if __name__ == "__main__":
    sys.exit(main())
