import CoreGraphics
import Testing
import PanelKit

/// Nine-panel pages in the manner of Watchmen: thin gutters, inked borders, some cells joined.
struct GridReadingTests {
    /// `picture` names the panel of each cell: "abc/dde/fgh" joins two cells of the second row.
    static func boxes(_ picture: String, gutter: CGFloat) -> [CGRect] {
        let w = (0.88 - 2 * gutter) / 3, h = (0.9 - 2 * gutter * 2 / 3) / 3
        var found: [(name: Character, box: CGRect)] = []
        for (r, line) in picture.split(separator: "/").enumerated() {
            for (c, name) in line.enumerated() {
                let cell = CGRect(x: 0.06 + CGFloat(c) * (w + gutter), y: 0.05 + CGFloat(r) * (h + gutter * 2 / 3), width: w, height: h)
                if let i = found.firstIndex(where: { $0.name == name }) { found[i].box = found[i].box.union(cell) } else { found.append((name, cell)) }
            }
        }
        return found.map(\.box)
    }

    /// Every third panel is dark, every fourth as white as the paper; all have an inked border.
    static func page(_ panels: [CGRect], extra: (CGContext) -> Void = { _ in }) -> CGImage {
        PanelDetectorTests.page([]) { c in
            for (n, p) in panels.enumerated() {
                c.setFillColor(n % 4 == 3 ? PanelDetectorTests.white : n % 3 == 0 ? CGColor(red: 0.1, green: 0.08, blue: 0.15, alpha: 1) : PanelDetectorTests.art)
                c.fill(p)
                c.setFillColor(PanelDetectorTests.black)
                let ink: CGFloat = 0.004
                for side in [CGRect(x: p.minX, y: p.minY, width: p.width, height: ink), CGRect(x: p.minX, y: p.maxY - ink, width: p.width, height: ink),
                             CGRect(x: p.minX, y: p.minY, width: ink, height: p.height), CGRect(x: p.maxX - ink, y: p.minY, width: ink, height: p.height)] { c.fill(side) }
            }
            extra(c)
        }
    }

    @Test(arguments: ["abc/def/ghi", "aab/cde/fgh", "abc/dde/fgh", "aaa/bcd/efg", "abc/ddd/efg", "abb/cde/ffg", "aab/aac/def", "aaa/aaa/bcd", "abc/ddd/ddd"], [0.008, 0.014])
    func ninePanelGrid(picture: String, gutter: Double) {
        let panels = Self.boxes(picture, gutter: gutter)
        #expect(PanelDetectorTests.matches(PanelDetector().detect(Self.page(panels)).panels, panels))
    }

    @Test func balloonsOverThinGutters() {
        let panels = Self.boxes("abc/def/ghi", gutter: 0.008)
        let image = Self.page(panels) { c in
            for spot in [CGRect(x: 0.28, y: 0.08, width: 0.15, height: 0.06), CGRect(x: 0.6, y: 0.42, width: 0.12, height: 0.05), CGRect(x: 0.1, y: 0.62, width: 0.1, height: 0.06)] {
                c.setFillColor(PanelDetectorTests.black); c.fillEllipse(in: spot)
                c.setFillColor(PanelDetectorTests.white); c.fillEllipse(in: spot.insetBy(dx: 0.004, dy: 0.003))
            }
        }
        #expect(PanelDetectorTests.matches(PanelDetector().detect(image).panels, panels))
    }

    @Test func mangaOrderOnTheGrid() {
        let p = Self.boxes("abc/def/ghi", gutter: 0.008)
        let found = PanelDetector().detect(Self.page(p), direction: .rightToLeft).panels
        #expect(PanelDetectorTests.matches(found, [p[2], p[1], p[0], p[5], p[4], p[3], p[8], p[7], p[6]]))
    }

    /// Watchmen's chapters end in pages of prose: evenly spaced lines are not gutters.
    @Test(arguments: [2, 3]) func columnsOfTypeAreShownWhole(columns: Int) {
        let image = PanelDetectorTests.page([]) { c in
            c.setFillColor(PanelDetectorTests.black)
            let w = 0.88 / CGFloat(columns)
            for column in 0..<columns {
                for line in 0..<72 {
                    c.fill(CGRect(x: 0.06 + CGFloat(column) * w, y: 0.05 + CGFloat(line) * 0.0125, width: w - 0.03 - (line % 9 == 7 ? 0.1 : 0), height: 0.006))
                }
            }
        }
        #expect(PanelDetector().detect(image).isWholePage)
    }
}
