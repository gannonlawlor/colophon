#!/usr/bin/env python3
"""Regenerates App/Support/Acknowledgements.json from the resolved Swift packages.

Licence texts are copied from the package checkouts Xcode resolved (never typed in by hand), so
run this after `make build` whenever a dependency is added or updated:

    mise exec -- python3 scripts/update-acknowledgements.py

It fails when Package.resolved lists a package the table below does not describe, so a new
dependency cannot ship without an acknowledgement. AcknowledgementsTests checks the same from
the app's side.
"""
import json
import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RESOLVED = ROOT / "Colophon.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
CHECKOUTS = ROOT / ".build/DerivedData/SourcePackages/checkouts"
OUTPUT = ROOT / "App/Support/Acknowledgements.json"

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


def components() -> list:
    """Third-party parts inside the packages that carry their own licences."""
    toolkit = CHECKOUTS / "swift-toolkit/Sources/Navigator/EPUB/Assets/Static"
    scripts = json.loads((CHECKOUTS / "swift-toolkit/Sources/Navigator/EPUB/Scripts/package.json").read_text())
    return [
        dict(id="opendyslexic", name="OpenDyslexic (font)", partOf="swift-toolkit",
             note="The OpenDyslexic typeface in the reader. Licence text as embedded in the font file; the Bitstream licence it refers to is at http://opendyslexic.org/legal/.",
             licenseText=font_license(toolkit / "fonts/OpenDyslexic-Regular.otf")),
        dict(id="accessibledfa", name="AccessibleDfA (font)", partOf="swift-toolkit", note="Bundled with Readium CSS.",
             licenseText=(toolkit / "readium-css/fonts/LICENSE-AccessibleDfa").read_text().strip()),
        dict(id="iawriterduospace", name="iA Writer Duospace (font)", partOf="swift-toolkit", note="Bundled with Readium CSS.",
             licenseText=(toolkit / "readium-css/fonts/LICENSE-IaWriterDuospace.md").read_text().strip()),
        dict(id="minizip", name="MiniZip", partOf="zip", note="Compiled into Zip. Notice from its source.",
             licenseText=header_comment(CHECKOUTS / "Zip/Zip/minizip/zip.c", 14)),
        dict(id="readium-scripts", name="JavaScript in Readium's navigator", partOf="swift-toolkit",
             note="Readium's navigator scripts are built with these npm packages (and their dependencies), which carry their own licences: "
                  + ", ".join(sorted(scripts.get("dependencies", {}))) + ".",
             licenseText=""),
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
