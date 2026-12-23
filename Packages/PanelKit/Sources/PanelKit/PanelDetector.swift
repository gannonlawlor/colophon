import CoreGraphics

/// Finds panels by their gutters: flood-fills the gutter colour inwards from the page edges and
/// takes what the flood cannot reach as panels. When the result does not explain the page well,
/// it answers "show the whole page" instead of guessing.
public struct PanelDetector: Sendable {
    /// Raise when results change, so stored layouts are found again.
    public static let version = 2

    /// A grid that fits is all but certain.
    static let gridConfidence = 0.9

    public struct Settings: Sendable {
        public var longSide = 1100
        /// Below this the page is shown whole.
        public var minimumConfidence = 0.6
        /// Smallest panel, as a share of the page.
        public var minimumPanelArea = 0.012
        /// Also read even grids (nine-panel pages).
        public var readsGrids = true
        public init() {}
    }

    public var settings: Settings

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    public func detect(_ image: CGImage, direction: ReadingDirection = .leftToRight) -> PanelLayout {
        guard let pixels = PagePixels(image, longSide: settings.longSide),
              min(pixels.width, pixels.height) >= 100 else {   // too small to hold panels
            return PanelLayout(panels: [], confidence: 0)
        }
        let gutters = GutterColor.candidates(pixels)
        var best = read(pixels, gutters)
        // An even grid is read on its own terms, and believed when it sees no less than the
        // flood: its boxes are straight where the flood's bulge with balloons. The first gutter
        // colour wins ties; the later ones are less likely (black would be the ink lines).
        if settings.readsGrids {
            var grid: [CGRect] = []
            for gutter in gutters {
                if let found = GridReading(pixels, gutter: gutter).panels(), found.count > grid.count { grid = found }
            }
            if grid.count > 1, best.score < settings.minimumConfidence || grid.count >= best.boxes.count {
                best = (grid, max(best.score, Self.gridConfidence))
            }
        }
        guard best.score >= settings.minimumConfidence, best.boxes.count > 1 else {
            return PanelLayout(panels: [], confidence: best.score)
        }
        let w = CGFloat(pixels.width), h = CGFloat(pixels.height)
        let page = best.boxes.map { CGRect(x: $0.minX / w, y: $0.minY / h, width: $0.width / w, height: $0.height / h) }
        return PanelLayout(panels: PanelOrder.sorted(page, direction: direction), confidence: best.score)
    }

    /// The best reading over the possible gutter colours.
    private func read(_ pixels: PagePixels, _ gutters: [GutterColor]) -> (boxes: [CGRect], score: Double) {
        var best: (boxes: [CGRect], score: Double) = ([], 0)
        for gutter in gutters {
            let result = GutterMask(pixels, gutter: gutter).panels(minimumArea: settings.minimumPanelArea)
            // Among readings that explain the page well, the finer one is the better one.
            let sure = 0.7
            if best.score >= sure, result.score >= sure {
                if (result.boxes.count, result.score) > (best.boxes.count, best.score) { best = result }
            } else if result.score > best.score {
                best = result
            }
        }
        return best
    }
}

/// A colour the gutters may have, and how far a pixel may differ from it.
struct GutterColor {
    var r: Int, g: Int, b: Int
    var tolerance: Int

    /// The most common colours along the page edges, plus white and black when some edge pixels
    /// are close to them (pages whose art runs to the edge have only the gutter ends there).
    static func candidates(_ page: PagePixels) -> [GutterColor] {
        let w = page.width, h = page.height
        var counts: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        var total = 0
        func add(_ x: Int, _ y: Int) {
            let i = (y * w + x) * 4
            let r = Int(page.rgba[i]), g = Int(page.rgba[i + 1]), b = Int(page.rgba[i + 2])
            let key = (r >> 5) << 6 | (g >> 5) << 3 | (b >> 5)
            let c = counts[key] ?? (0, 0, 0, 0)
            counts[key] = (c.n + 1, c.r + r, c.g + g, c.b + b)
            total += 1
        }
        let inset = max(1, min(w, h) / 200)
        for depth in [inset, inset * 3] {
            for x in stride(from: 0, to: w, by: 2) { add(x, depth); add(x, h - 1 - depth) }
            for y in stride(from: 0, to: h, by: 2) { add(depth, y); add(w - 1 - depth, y) }
        }
        var result: [GutterColor] = []
        func offer(_ color: GutterColor) {
            if !result.contains(where: { max(abs($0.r - color.r), abs($0.g - color.g), abs($0.b - color.b)) < 24 }) {
                result.append(color)
            }
        }
        for c in counts.values.sorted(by: { $0.n > $1.n }).prefix(2) where c.n * 8 > total {
            offer(GutterColor(r: c.r / c.n, g: c.g / c.n, b: c.b / c.n, tolerance: 46))
        }
        // Again, stricter: art close to the gutter's colour (grey on grey) would be flooded.
        if let main = result.first {
            result.append(GutterColor(r: main.r, g: main.g, b: main.b, tolerance: 20))
        }
        offer(GutterColor(r: 250, g: 250, b: 250, tolerance: 40))
        offer(GutterColor(r: 8, g: 8, b: 8, tolerance: 30))
        return result
    }
}
