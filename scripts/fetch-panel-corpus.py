#!/usr/bin/env python3
"""Rebuilds the 100 labelled pages PanelKit is scored on, in .cache/panel-corpus (never committed).

Downloads four comics from the Internet Archive once (about 170 MB), then copies evenly spaced
pages under the names used in Packages/PanelKit/Corpus/labels.txt.
"""
import shutil
import sys
import urllib.request
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCE, PAGES = ROOT / ".cache/panel-corpus-src", ROOT / ".cache/panel-corpus"
BASE = "https://archive.org/download/"
BOOKS = {
    "ft": (30, "CoryDoctorowsFuturisticTalesOfTheHereAndNow/Cory_Doctorows_Futuristic_Tales_of_the_Here_and_Now_CBZ.cbz"),
    "tr": (25, "ThereforeRepent/thereforerepent.cbz"),
    "bt4": (25, "black-terror-004-nedor-1944.01-c-2c-agentdynamo/Black_Terror_004__Nedor_1944.01__c2c___agentdynamo.cbz"),
    "bt26": (20, "black-terror-026-1949-bchat/Black_Terror_026__1949___bchat_.cbz"),
}


def build(item):
    name, (count, path) = item
    book = SOURCE / f"{name}.cbz"
    if not book.exists():
        part = book.with_suffix(".part")
        with urllib.request.urlopen(BASE + path, timeout=60) as answer, open(part, "wb") as out:
            shutil.copyfileobj(answer, out)
        part.rename(book)
    with zipfile.ZipFile(book) as archive:
        # Sorted as paths, folder by folder; only bytes are read, nothing is extracted by name.
        images = sorted((n for n in archive.namelist() if n.lower().endswith((".jpg", ".jpeg"))), key=lambda n: Path(n))
        for k in range(count):
            page = images[int((k + 0.5) * len(images) / count)]
            (PAGES / f"{name}-{k:02d}.jpg").write_bytes(archive.read(page))
    return count


SOURCE.mkdir(parents=True, exist_ok=True)
PAGES.mkdir(parents=True, exist_ok=True)
with ThreadPoolExecutor(4) as pool:
    print(sum(pool.map(build, BOOKS.items())), "pages in", PAGES)
sys.exit(0)
