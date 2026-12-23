import CoreGraphics

/// Reads pages built on an even grid, such as the nine panels of Watchmen or From Hell. The even
/// spacing is evidence of its own, so gutters too thin or too interrupted for the flood still
/// count; in return every cell edge must say clearly whether it is a gutter or drawn over, and
/// the cells joined over a missing gutter must form a rectangle.
struct GridReading {
    let width: Int
    let height: Int
    private let like: [UInt8]

    init(_ page: PagePixels, gutter: GutterColor) {
        width = page.width; height = page.height
        var like = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let p = i * 4
            let d = max(abs(Int(page.rgba[p]) - gutter.r), abs(Int(page.rgba[p + 1]) - gutter.g), abs(Int(page.rgba[p + 2]) - gutter.b))
            like[i] = d <= gutter.tolerance ? 1 : 0
        }
        self.like = like
    }

    /// The panels of the best grid, or `nil` when no grid fits.
    func panels() -> [CGRect]? {
        guard let area = area() else { return nil }
        var best: (boxes: [CGRect], strength: Double)?
        for (rows, columns) in [(3, 3), (4, 3), (3, 2), (4, 2), (2, 3)] {
            guard let found = fit(rows: rows, columns: columns, in: area) else { continue }
            if best == nil || found.strength > best!.strength { best = found }
        }
        return best?.boxes
    }

    /// The page inside its margins: from the first to the last row and column with real content.
    private func area() -> CGRect? {
        func content(row y: Int) -> Double {
            var n = 0
            for x in stride(from: 0, to: width, by: 2) { n += 1 - Int(like[y * width + x]) }
            return Double(n) / Double(width / 2)
        }
        func content(column x: Int) -> Double {
            var n = 0
            for y in stride(from: 0, to: height, by: 2) { n += 1 - Int(like[y * width + x]) }
            return Double(n) / Double(height / 2)
        }
        // Panel borders are long lines; page numbers and balloons outside the grid are not.
        let least = 0.3
        guard let y0 = (0..<height).first(where: { content(row: $0) > least }), let y1 = (0..<height).last(where: { content(row: $0) > least }),
              let x0 = (0..<width).first(where: { content(column: $0) > least }), let x1 = (0..<width).last(where: { content(column: $0) > least })
        else { return nil }
        let box = CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
        guard box.width > 0.7 * CGFloat(width), box.height > 0.7 * CGFloat(height) else { return nil }
        return box
    }

    /// One cell edge read as a gutter: where it runs (its near and far side), how whole it is,
    /// and whether ink runs along both sides.
    private struct Edge { var low: Int; var high: Int; var strength: Double; var inked: Bool }
    private enum Reading {
        case gutter(Edge)
        case drawnOver
        /// Gutter-coloured without an end on either side: a gutter between pale, unbordered
        /// panels, or pale art running on.
        case pale
    }

    /// Looks for a gutter along the edge from `from` to `to`, within `search` pixels of `at`.
    /// `least` is the share of it that must be free of balloons and art.
    private func edge(at: Double, from: Double, to: Double, vertical: Bool, search: Int, least: Double) -> Reading {
        let page = vertical ? width : height
        let length = to - from
        let start = from + 0.04 * length, count = max(8, Int(0.92 * length / 2))
        func strength(_ a: Int, _ tilt: Int) -> Double {
            var n = 0
            for t in 0..<count {
                let along = Int(start) + t * 2, across = a + tilt * t / count
                let x = vertical ? across : along, y = vertical ? along : across
                guard x >= 0, x < width, y >= 0, y < height else { return 0 }
                n += Int(like[y * width + x])
            }
            return Double(n) / Double(count)
        }
        // A gutter is narrow and ends on both sides at once, at the borders; pale art does not.
        let widest = page / 25
        func side(_ sign: Int, _ a: Int, _ tilt: Int, _ s: Double) -> (reach: Int, ink: Bool)? {
            for d in 1...widest {
                let beside = strength(a + sign * d, tilt)
                if beside < 0.6 * s { return (d, min(beside, strength(a + sign * (d + 1), tilt)) < 0.2 * s) }
            }
            return nil
        }
        var best: (edge: Edge, rated: Double)?
        var pale = false
        for a in (Int(at) - search)...(Int(at) + search) {
            // The straightest of the wholest lines through here.
            var tilt = 0, s = 0.0, rated = -1.0
            for t in [0, -1, 1, -2, 2, -3, 3] {
                let v = strength(a, t), r = v - 0.005 * Double(abs(t))
                if r > rated { (tilt, s, rated) = (t, v, r) }
            }
            rated -= 0.001 * abs(Double(a) - at)
            guard s >= least, rated > best?.rated ?? 0 else { continue }
            if let before = side(-1, a, tilt, s), let after = side(1, a, tilt, s), before.reach + after.reach <= widest + 1 {
                let shift = tilt / 2
                best = (Edge(low: a - before.reach + 1 + shift, high: a + after.reach + shift, strength: s, inked: before.ink && after.ink), rated)
            } else if s > 0.9 {
                pale = true
            }
        }
        if let best { return .gutter(best.edge) }
        return pale ? .pale : .drawnOver
    }

    /// Lines of type leave many gaps across a box; a panel's art hardly any.
    private func isText(_ box: CGRect) -> Bool {
        let x0 = Int(box.minX + 0.08 * box.width), x1 = Int(box.maxX - 0.08 * box.width)
        var gaps = 0, inGap = true
        for y in Int(box.minY)..<min(height, Int(box.maxY)) {
            var n = 0, all = 0
            for x in stride(from: x0, to: min(width, x1), by: 2) { all += 1; n += Int(like[y * width + x]) }
            let share = Double(n) / Double(max(1, all))
            if inGap ? share < 0.75 : share > 0.93 {
                inGap.toggle()
                if inGap { gaps += 1 }
            }
        }
        return gaps >= 6
    }

    private func hasGutter(inside box: CGRect) -> Bool {
        for vertical in [false, true] {
            let low = Double(vertical ? box.minX : box.minY), size = Double(vertical ? box.width : box.height)
            let from = Double(vertical ? box.minY : box.minX), to = Double(vertical ? box.maxY : box.maxX)
            // Whole, or running through either half only.
            for (a, b) in [(from, to), (from, (from + to) / 2), ((from + to) / 2, to)] {
                if case .gutter = edge(at: low + size / 2, from: a, to: b, vertical: vertical, search: Int(0.38 * size), least: 0.7) { return true }
            }
        }
        return false
    }

    private func fit(rows: Int, columns: Int, in area: CGRect) -> (boxes: [CGRect], strength: Double)? {
        let cw = Double(area.width) / Double(columns), ch = Double(area.height) / Double(rows)
        func x(_ c: Int) -> Double { Double(area.minX) + Double(c) * cw }
        func y(_ r: Int) -> Double { Double(area.minY) + Double(r) * ch }
        func under(_ r: Int, _ c: Int, at: Double? = nil) -> Reading {
            edge(at: at ?? y(r + 1), from: x(c), to: x(c + 1), vertical: false, search: at == nil ? max(4, height / 45) : 3, least: at == nil ? 0.72 : 0.5)
        }
        func right(_ r: Int, _ c: Int, at: Double? = nil) -> Reading {
            edge(at: at ?? x(c + 1), from: y(r), to: y(r + 1), vertical: true, search: at == nil ? max(4, width / 45) : 3, least: at == nil ? 0.72 : 0.5)
        }
        // The grid's lines: the rows' lower edges, then the columns' right edges.
        let across = (0..<(rows - 1)).map { r in (0..<columns).map { under(r, $0) } }
        let down = (0..<(columns - 1)).map { c in (0..<rows).map { right($0, c) } }
        func gutters(_ line: [Reading]) -> [Edge] { line.compactMap { if case .gutter(let e) = $0 { e } else { nil } } }
        let certain = (across + down).flatMap(gutters)
        let edgeCount = (rows - 1) * columns + (columns - 1) * rows
        // Where the panels have inked borders, a pale edge without ink is art running on.
        let inked = 2 * certain.count { $0.inked } > certain.count

        /// The gutters of one line, or `nil` when they do not line up. An edge that is
        /// interrupted, or unbounded, is judged again where the rest of its line runs.
        func settle(_ line: [Reading], page: Int, again: (Int, Double) -> Reading) -> [Edge?]? {
            let found = gutters(line)
            guard !found.isEmpty else { return line.map { _ in nil } }
            let middles = found.map { Double($0.low + $0.high) / 2 }.sorted()
            guard middles.last! - middles.first! <= Double(page) / 70 else { return nil }
            let middle = middles[middles.count / 2]
            return line.indices.map { i in
                if case .gutter(let e) = line[i] { return e }
                switch again(i, middle) {
                case .gutter(let e): return e
                case .pale where !inked && 3 * certain.count >= 2 * edgeCount:
                    return Edge(low: found[0].low, high: found[0].high, strength: 0.6, inked: false)
                default: return nil
                }
            }
        }
        var below: [[Edge?]] = [], after = [[Edge?]](repeating: [Edge?](repeating: nil, count: columns - 1), count: rows)
        var emptyLines = 0
        for r in across.indices {
            guard let line = settle(across[r], page: height, again: { under(r, $0, at: $1) }) else { return nil }
            if line.allSatisfy({ $0 == nil }) { emptyLines += 1 }
            below.append(line)
        }
        for c in down.indices {
            guard let line = settle(down[c], page: width, again: { right($0, c, at: $1) }) else { return nil }
            if line.allSatisfy({ $0 == nil }) { emptyLines += 1 }
            for r in 0..<rows { after[r][c] = line[r] }
        }
        let all = (below + after).flatMap(\.self).compactMap(\.self)
        // Without a gutter on it a grid line is only a guess; the nine-panel grid may miss one
        // (a picture two rows high over a strip of three).
        guard emptyLines == 0 ? all.count >= 4 : (emptyLines == 1 && rows == 3 && columns == 3 && all.count >= 5) else { return nil }

        // Join cells over missing gutters.
        var group = Array(0..<(rows * columns))
        func root(_ i: Int) -> Int { var i = i; while group[i] != i { i = group[i] }; return i }
        for r in 0..<rows { for c in 0..<columns {
            if c < columns - 1, after[r][c] == nil { group[root(r * columns + c + 1)] = root(r * columns + c) }
            if r < rows - 1, below[r][c] == nil { group[root((r + 1) * columns + c)] = root(r * columns + c) }
        } }
        var boxes: [CGRect] = []
        for (_, cells) in Dictionary(grouping: 0..<(rows * columns), by: root) {
            let rs = cells.map { $0 / columns }, cs = cells.map { $0 % columns }
            let r0 = rs.min()!, r1 = rs.max()!, c0 = cs.min()!, c1 = cs.max()!
            guard cells.count == (r1 - r0 + 1) * (c1 - c0 + 1) else { return nil }
            // A gutter inside a joined panel contradicts the joining.
            for r in r0...r1 { for c in c0...c1 {
                if c < c1, after[r][c] != nil { return nil }
                if r < r1, below[r][c] != nil { return nil }
            } }
            let left = c0 == 0 ? Int(area.minX) : (r0...r1).compactMap { after[$0][c0 - 1]?.high }.min()!
            let end = c1 == columns - 1 ? Int(area.maxX) : (r0...r1).compactMap { after[$0][c1]?.low }.max()!
            let top = r0 == 0 ? Int(area.minY) : (c0...c1).compactMap { below[r0 - 1][$0]?.high }.min()!
            let bottom = r1 == rows - 1 ? Int(area.maxY) : (c0...c1).compactMap { below[r1][$0]?.low }.max()!
            guard end - left > width / 12, bottom - top > height / 12 else { return nil }
            let box = CGRect(x: left, y: top, width: end - left, height: bottom - top)
            guard !isText(box) else { return nil }
            // A picture over a missing grid line must not hold gutters that are off the grid.
            if emptyLines > 0, cells.count > 3, hasGutter(inside: box) { return nil }
            boxes.append(box)
        }
        guard boxes.count > 1 else { return nil }
        // More gutters read is a better explanation; then how whole they are.
        return (boxes, Double(all.count) + all.map(\.strength).reduce(0, +) / Double(all.count))
    }
}
