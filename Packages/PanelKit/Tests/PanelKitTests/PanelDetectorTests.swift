import CoreGraphics
import Testing
import PanelKit

/// Drawn pages with known panels. Real pages are scored by `panelbench` (see Corpus/README.md).
struct PanelDetectorTests {
    static let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
    static let black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)
    static let art = CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)

    /// Boxes in percent of the page, top left origin.
    static func box(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> CGRect {
        CGRect(x: x0 / 100, y: y0 / 100, width: (x1 - x0) / 100, height: (y1 - y0) / 100)
    }

    static func page(_ panels: [CGRect], gutter: CGColor = white, extra: (CGContext) -> Void = { _ in }) -> CGImage {
        let w = 700, h = 1050
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: CGFloat(w), y: -CGFloat(h))
        c.setFillColor(gutter); c.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        c.setFillColor(art)
        for p in panels { c.fill(p) }
        extra(c)
        return c.makeImage()!
    }

    static func matches(_ found: [CGRect], _ wanted: [CGRect]) -> Bool {
        found.count == wanted.count && zip(found, wanted).allSatisfy {
            abs($0.minX - $1.minX) < 0.02 && abs($0.minY - $1.minY) < 0.02 && abs($0.maxX - $1.maxX) < 0.02 && abs($0.maxY - $1.maxY) < 0.02
        }
    }

    static let grid = [box(5, 4, 48, 33), box(52, 4, 95, 33), box(5, 36, 48, 64), box(52, 36, 95, 64), box(5, 67, 48, 96), box(52, 67, 95, 96)]

    @Test(arguments: [white, black, CGColor(red: 0.93, green: 0.87, blue: 0.72, alpha: 1)])
    func gridOnAnyGutter(gutter: CGColor) {
        #expect(Self.matches(PanelDetector().detect(Self.page(Self.grid, gutter: gutter)).panels, Self.grid))
    }

    @Test func rightToLeftMirrorsTheRows() {
        let g = Self.grid
        let found = PanelDetector().detect(Self.page(g), direction: .rightToLeft).panels
        #expect(Self.matches(found, [g[1], g[0], g[3], g[2], g[5], g[4]]))
    }

    @Test func unevenRows() {
        let panels = [Self.box(5, 4, 95, 24), Self.box(5, 27, 30, 60), Self.box(33, 27, 62, 60), Self.box(65, 27, 95, 60), Self.box(5, 63, 60, 96), Self.box(63, 63, 95, 96)]
        #expect(Self.matches(PanelDetector().detect(Self.page(panels)).panels, panels))
    }

    /// A tall panel beside two stacked ones is read first, then the stack.
    @Test func tallPanelBesideAStack() {
        let panels = [Self.box(5, 4, 45, 48), Self.box(48, 4, 95, 24), Self.box(48, 27, 95, 48), Self.box(5, 51, 95, 96)]
        #expect(Self.matches(PanelDetector().detect(Self.page(panels)).panels, panels))
    }

    @Test func balloonOverTheGutterDoesNotJoinPanels() {
        let image = Self.page(Self.grid) { c in
            c.setFillColor(CGColor(red: 0.9, green: 0.2, blue: 0.2, alpha: 1))
            c.fillEllipse(in: Self.box(44, 10, 56, 16))
        }
        let found = PanelDetector().detect(image).panels
        #expect(found.count == 6)
    }

    @Test func whiteArtInsideABorderStaysInItsPanel() {
        let image = Self.page(Self.grid) { c in
            c.setFillColor(Self.white)
            c.fill(Self.box(6, 5, 47, 32))
        }
        #expect(Self.matches(PanelDetector().detect(image).panels, Self.grid))
    }

    @Test func panelsRunningOffThePage() {
        let panels = [Self.box(0, 0, 49, 48), Self.box(51, 0, 100, 48), Self.box(0, 50, 100, 100)]
        let found = PanelDetector().detect(Self.page(panels)).panels
        #expect(found.count == 3 || found.isEmpty)
    }

    @Test func wholePages() {
        #expect(PanelDetector().detect(Self.page([])).isWholePage)
        #expect(PanelDetector().detect(Self.page([Self.box(0, 0, 100, 100)])).isWholePage)
        #expect(PanelDetector().detect(Self.page([Self.box(5, 4, 95, 96)])).isWholePage)
    }

    /// Two columns of text lines are not panels.
    @Test func textIsNotPanels() {
        var lines: [CGRect] = []
        for y in stride(from: 6.0, to: 94, by: 2.2) { lines += [Self.box(8, y, 47, y + 0.9), Self.box(53, y, 92, y + 0.9)] }
        #expect(PanelDetector().detect(Self.page(lines)).isWholePage)
    }

    /// One block over most of the page beside small ones means panels were not told apart.
    @Test func oneHugeBlockIsNotTrusted() {
        let panels = [Self.box(5, 4, 48, 20), Self.box(52, 4, 95, 20), Self.box(5, 23, 95, 96)]
        #expect(PanelDetector().detect(Self.page(panels)).isWholePage)
    }

    @Test(arguments: [(1, 1), (3, 900), (900, 3), (100, 100), (101, 2000)])
    func oddSizesDoNotCrash(width: Int, height: Int) {
        let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        #expect(PanelDetector().detect(c.makeImage()!).isWholePage)
    }
}
