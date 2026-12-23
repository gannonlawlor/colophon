# Guided View Plan (panel-by-panel comics)

Status: G0, G1 and most of G2 built 2026-12-22 (what is in the app: `docs/STATUS.md`, "Guided View"). Not built: small-panel grouping. Not done: a run on a real iPhone. Follows `docs/COMIC_READER_PLAN.md` (CBZ/CBR reading, done 2026-12-18).

Goal: read a comic one panel at a time, as in Marvel Unlimited. A tap glides the camera to the next panel, the rest of the page is dimmed or hidden, and the last panel of a page leads into the next page.

## The main constraint

Publishers supply panel coordinates for services like Marvel Unlimited. CBZ and CBR files have none: `ComicInfo.xml` describes pages, not panels. Colophon must work the panels out from the artwork, on the device. So the quality of detection decides whether this feature is good, and it is tested first (G0) before any UI is built.

**Rule: when unsure, show the whole page.** An extra full page is a small annoyance; a panel cut in half or read in the wrong order spoils the story.

## Reading experience

- **Start and stop**: a Guided View button in the bottom bar, opposite the menu, for comics only. It starts at the current page. The choice is remembered per book.
- **Move**: tap the right or left side, or swipe, for next or previous; mirrored for right-to-left comics. Arrow keys and space on iPad. A tap in the middle shows the controls.
- **Camera**: the page image pans and zooms to the panel, and a mask animates to the panel's shape. With Reduce Motion on, a cross-fade.
- **Framing**: small padding around each panel. Zoom is capped so low-resolution scans do not blur. Very small neighbouring panels are shown together.
- **Whole pages**: splash pages, covers and uncertain pages show in full as one step. Options: show the full page before its panels, after them, both, or neither (default: neither).
- **Look around**: pinch and drag freely at any time; the next tap returns to the sequence.
- **Leaving**: normal page view opens on the same page.
- **VoiceOver**: Next and Previous actions, announcing "Panel 2 of 6, page 4".

## Architecture

### 1. Detection: a new local package, `Packages/PanelKit`
No UI, no store, no third-party code. Input: a `CGImage` and a reading direction. Output: ordered panel rectangles in 0–1 page coordinates, plus a confidence. As a package it runs with `swift test` on the Mac and can have a small command-line tool that draws its result over a folder of pages.

First detector (Core Graphics / Accelerate):
1. Shrink the page to about 1,000 px on the long side.
2. Estimate the gutter colour from the page edges (white, black or tinted).
3. Flood-fill gutters inwards from the edges; what remains is candidate panels.
4. Break thin bridges (balloons or art crossing a gutter), take bounding boxes, drop specks, merge overlaps and insets.
5. Order by recursive row/column cuts, using the reading direction.
6. Score by page coverage, overlaps and panel count. A low score returns the whole page.

Vision can help where G0 shows a need: text boxes, so a balloon that crosses a border is not cropped, and rectangle or contour detection for pages without clean gutters.

Expected to be hard: full-bleed art, borderless or overlapping panels, much modern manga, and double-page spreads stored as one image.

A trained Core ML model is the fallback (G4), not the start: it needs weights and training data whose licences allow App Store distribution, which has to be checked. No GPL/AGPL detector code may be copied.

### 2. Display: our own view over Readium
Readium draws comics in a web view and exposes no public control of its zoom, so it cannot do the camera work. `GuidedComicView` (UIKit image view in a scroll view, with a mask layer) sits over the navigator while Guided View is on. It reads page images through `publication.get(link)`, decodes with ImageIO at a capped size, and keeps only the previous, current and next pages in memory. Normal page view stays as it is.

### 3. State: `GuidedViewModel`
Holds the page and panel index, and detects the current page plus the next two in the background so moving on does not wait.

### 4. Position and Kobo sync (needs care)
`ReaderModel` currently treats the navigator as the only source of position. In Guided View:
- The guided page drives `locationDidChange`; the hidden navigator follows, and its own reports are ignored. In two-page spreads its location may name the other page.
- `flush` and `checkKobo` read `navigator.currentLocation` first. They must use the guided position while it is active.
- The scrubber, Pages sheet, and Kobo jumps and banners must move Guided View too. Route them all through one "show page" function.
- The panel index is saved inside the Readium locator (`otherLocations`), so reopening returns to the same panel. The Kobo still gets a page-level percentage, and moving between panels on one page sends nothing.
- The last page is marked finished on arrival today; in Guided View, wait for its last panel.

### 5. Panel cache
`panels.json` beside `book.cbz` in the book's folder, with a detector version. It is removed with the download and rebuilt when the detector improves. No database migration.

## Phases

| Phase | Work | Done when |
|---|---|---|
| **G0 Detection spike** | `PanelKit`, the overlay tool, and a labelled set of about 100 pages in several styles | Meets the gate below, or we know which styles fail |
| **G1 Guided View** | Overlay, camera, taps and swipes, full-page fallback, button, position and Kobo handling | A comic reads start to finish on the simulator; position tests pass |
| **G2 Polish** | Right-to-left, full-page options, free zoom, small-panel grouping (not built), panel cache, iPad and rotation, keyboard, VoiceOver, Reduce Motion | UI tests pass; tried on a real iPhone |
| **G3 Corrections (optional)** | "Show this page whole", reverse the order, and perhaps edit panel boxes, saved per book apart from the detection cache | A bad page can be fixed in a few taps |
| **G4 Trained model (only if needed)** | Core ML detector for the styles G0 fails | Beats the first detector on the same pages |

**G0 gate (proposed)**: at most 2% of pages show wrong panels or wrong order, and at least 80% of multi-panel pages are split into panels rather than falling back. Report results per style: classic American, modern American, manga, European. If only some styles pass, ship for those and let the rest fall back.

## G0 results (2026-12-22)

American comics first (the owner's choice). `panelbench` compares the detector with hand-made labels: *exact*, *merged* (nothing cut, order right, some neighbours shown together), *fallback* (shown whole) or *wrong*.

| Pages | Wrong | Multi-panel pages split (exact or merged) |
|---|---|---|
| 100 labelled pages, final detector | 5 (5%) | 41 of 81 (51%) |
| – Black Terror 26, 1949 (straight gutters) | 0 of 20 | 13 of 16 |
| – Futuristic Tales, 2007 (modern colour) | 1 of 30 | 15 of 23 |
| – Black Terror 4, 1944 (curved gutters) | 3 of 25 | 10 of 21 |
| – Therefore Repent!, 2007 (black and white, panels run together) | 1 of 25 | 3 of 21 |
| 40 fresh pages from the same four books, never used before | 0 | 22 of 36 (61%); 22 of 29 without Therefore Repent! |

How far to trust this:
- The 100 labelled pages were used for tuning, so their numbers flatter. An earlier version tuned on half of them had 0% wrong there and 12% wrong on the other half; that led to more changes, and the fresh pages are the check on the final version.
- The fresh pages were judged by eye with the detector's boxes drawn on them, by the same agent that wrote it. One panel on them is trimmed at a dark edge. 0 of 40 still allows a true rate of several percent.
- Four books are few, and none is a current superhero comic with overlapping, full-bleed panels. Expect more whole pages there.

**The proposed gate (at most 2% wrong, at least 80% split) is not met.** Different thresholds hardly change the result, so the method itself is at its limit; a trained model (G4) is the way to more. Decision: build Guided View on it anyway, because the owner accepted whole pages as the fallback, and add "Show This Page Whole" for the pages it gets wrong.

About 0.3 s of processor time per page on the Mac mini; not measured on an iPhone.

## Nine-panel grids (2026-12-22, `PanelDetector.version` 2)

The owner asked for graphic novels like Watchmen. Its pages are an even three-by-three grid with thin gutters, some cells joined. `GridReading` tests whether a page fits an even grid (3×3, and 4×3, 3×2, 4×2, 2×3): each cell edge is measured separately, interrupted edges are judged again where the rest of their line runs, joined cells must form rectangles, and pages of type are refused. It is used when it finds at least as many panels as the flood.

| Pages | Before | With grid reading |
|---|---|---|
| 60 drawn pages used for tuning (54 grids, 6 splash or prose) | 39 of 54 split, 5 wrong | 52 of 54 split, 1 wrong |
| 60 fresh drawn pages, not used for tuning | 42 of 54 split, 3 wrong | 53 of 54 split, 0 wrong |
| 100 labelled real pages | 41 of 81 split, 5 wrong | 45 of 81 split, 5 wrong |

On all 408 pages of the four sample comics the grid reading changed 13; judged by eye all 13 are in the right order, some still show neighbours together, and two trim a balloon at the page edge.

**No page of Watchmen itself was tested**: it is in copyright and there was no copy on this Mac. The drawn pages imitate its layout (`panelbench grids <folder> [first number]`), not its drawing, so expect real pages to do somewhat worse. The one real nine-panel page in the set (ft-08) went from whole to 7 steps for 9 panels, because its art has the gutter's colour.

## Testing
- `PanelKit`: drawn layouts with known answers (grids, uneven rows, black gutters, insets, bleeds, splash, right-to-left) and the labelled pages as a regression score.
- Test pages: public-domain or openly licensed comics, with each licence checked before a page is committed. Pages from the owner's comics stay untracked.
- App tests: panel and page stepping in both directions, fallback, locator round trip, no Kobo send for panel moves, Kobo jump while guided, finished on the last panel.
- UI test: extend `ComicReaderUITests` with a multi-panel page.
- On a device: detection time per page, memory with large scans, smoothness of the camera.

## Not included
- PDF and EPUB comics, continuous vertical webtoons, and server-side panel data.
- New third-party dependencies. A model or library would need approval first.

## Decisions for the owner
1. Answered 2026-12-22: American comics first.
2. Open: a few comics you actually read, as local files, would be the best test. They would stay untracked.
3. Answered 2026-12-22: the full page on difficult pages is fine.
