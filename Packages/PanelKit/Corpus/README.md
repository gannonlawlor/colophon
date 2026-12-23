# Test pages

`labels.txt` holds the panels of 100 comic pages, labelled by eye. The pages are not in the repository. `scripts/fetch-panel-corpus.py` rebuilds them in `.cache/panel-corpus` from four comics on the Internet Archive:

| Prefix | Comic | Terms |
|---|---|---|
| `ft` | Cory Doctorow's Futuristic Tales of the Here and Now (IDW, 2008) | CC BY-NC-SA 3.0 US, as stated by the author on the Archive |
| `tr` | Therefore Repent! (Jim Munroe, Salgood Sam, 2007) | CC BY-NC-SA 3.0, stated in the book |
| `bt4`, `bt26` | Black Terror 4 (1943/44) and 26 (1949), Nedor/Standard | Believed to be in the public domain (copyright not renewed); not verified |

The pages are only used to test on this machine. Do not ship or commit them.

Score the detector:

    cd Packages/PanelKit
    swift build -c release
    "$(swift build -c release --show-bin-path)/panelbench" ../../.cache/panel-corpus Corpus/labels.txt all /tmp/overlays

Nine-panel-grid pages (Watchmen style) are drawn, not fetched; another first number draws fresh ones:

    panelbench grids /tmp/grids 1000
    panelbench /tmp/grids /tmp/grids/labels.txt all /tmp/overlays

`PB_GRID=0` scores without the grid reading.

`tune` and `held` instead of `all` score the even or odd pages. All 100 have been used for tuning, so check a real improvement on pages that were not.
