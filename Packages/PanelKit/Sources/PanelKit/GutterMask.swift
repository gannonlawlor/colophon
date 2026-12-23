import CoreGraphics

/// The page split into gutter (reached by the flood) and content, and the panels in the content.
struct GutterMask {
    let width: Int
    let height: Int
    /// Distance of every content pixel to the nearest gutter pixel, times 3 (3-4 chamfer).
    private var distance: [Int32]
    private let contentArea: Int
    private let content: [UInt8]
    private let lineContent: [UInt8]

    init(_ page: PagePixels, gutter: GutterColor, lineRoom: Int32 = 3) {
        let w = page.width, h = page.height
        width = w; height = h
        // Like the gutter colour.
        var like = [UInt8](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let p = i * 4
            let d = max(abs(Int(page.rgba[p]) - gutter.r), abs(Int(page.rgba[p + 1]) - gutter.g), abs(Int(page.rgba[p + 2]) - gutter.b))
            like[i] = d <= gutter.tolerance ? 1 : 0
        }
        let open = Self.chamfer(like, w, h, edgeIsInside: true)
        // The flood needs room: a gap of a few pixels in a panel's border must not let it in.
        let content = Self.content(like, open, w, h, room: Int32(3 * max(2, h / 450)))
        contentArea = content.reduce(0) { $0 + Int($1) }
        distance = Self.chamfer(content, w, h, edgeIsInside: false)
        self.content = content
        // Gutter lines must be whole to count, so they can bear the leaks of a flood that also
        // squeezes through very thin gutters.
        lineContent = Self.content(like, open, w, h, room: lineRoom)
    }

    /// What a flood from the page edges leaves over, when it only passes where the gutter colour
    /// is wider than `room` (times 3) on each side.
    private static func content(_ like: [UInt8], _ open: [Int32], _ w: Int, _ h: Int, room: Int32) -> [UInt8] {
        var reached = [UInt8](repeating: 0, count: w * h)
        var stack: [Int] = []
        func visit(_ i: Int) {
            if reached[i] == 0, open[i] > room { reached[i] = 1; stack.append(i) }
        }
        for x in 0..<w { visit(x); visit((h - 1) * w + x) }
        for y in 0..<h { visit(y * w); visit(y * w + w - 1) }
        while let i = stack.popLast() {
            let x = i % w
            if x > 0 { visit(i - 1) }
            if x < w - 1 { visit(i + 1) }
            if i >= w { visit(i - w) }
            if i < w * (h - 1) { visit(i + w) }
        }
        // Give back the room taken on each side.
        let grow = chamfer(reached.map { 1 - $0 }, w, h, edgeIsInside: true)
        return (0..<(w * h)).map { reached[$0] == 1 || (grow[$0] <= room && like[$0] == 1) ? 0 : 1 }
    }

    /// Two-pass 3-4 chamfer distance of set pixels to the nearest unset pixel.
    static func chamfer(_ set: [UInt8], _ w: Int, _ h: Int, edgeIsInside: Bool) -> [Int32] {
        let far: Int32 = 1 << 20
        let edge: Int32 = edgeIsInside ? far : 0
        var d = [Int32](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                guard set[i] != 0 else { continue }
                let up = y > 0, left = x > 0, right = x < w - 1
                var m = (left ? d[i - 1] : edge) + 3
                m = min(m, (up ? d[i - w] : edge) + 3)
                m = min(m, (up && left ? d[i - w - 1] : edge) + 4)
                m = min(m, (up && right ? d[i - w + 1] : edge) + 4)
                d[i] = min(m, far)
            }
        }
        for y in stride(from: h - 1, through: 0, by: -1) {
            for x in stride(from: w - 1, through: 0, by: -1) {
                let i = y * w + x
                guard d[i] != 0 else { continue }
                let down = y < h - 1, left = x > 0, right = x < w - 1
                var m = min(d[i], (right ? d[i + 1] : edge) + 3)
                m = min(m, (down ? d[i + w] : edge) + 3)
                m = min(m, (down && right ? d[i + w + 1] : edge) + 4)
                m = min(m, (down && left ? d[i + w - 1] : edge) + 4)
                d[i] = m
            }
        }
        return d
    }

    struct Blob {
        var pixels: [Int32]
        var box: CGRect
        /// Share of the box the blob fills.
        var fill: Double { Double(pixels.count) / Double(max(1, box.width * box.height)) }
    }

    /// Connected parts of `pixels` (or the page) lying deeper than `radius` inside the content.
    private func blobs(in pixels: [Int32]?, radius: Int32, smallest: Int) -> [Blob] {
        let w = width
        var todo = [UInt8](repeating: 0, count: w * height)
        var seeds: [Int32]
        if let pixels {
            seeds = pixels.filter { distance[Int($0)] > radius }
        } else {
            seeds = (0..<Int32(w * height)).filter { distance[Int($0)] > radius }
        }
        for i in seeds { todo[Int(i)] = 1 }
        var result: [Blob] = []
        for seed in seeds where todo[Int(seed)] == 1 {
            var member: [Int32] = [seed]
            todo[Int(seed)] = 0
            var next = 0
            var x0 = w, x1 = 0, y0 = height, y1 = 0
            while next < member.count {
                let i = Int(member[next]); next += 1
                let x = i % w, y = i / w
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                if x > 0, todo[i - 1] == 1 { todo[i - 1] = 0; member.append(Int32(i - 1)) }
                if x < w - 1, todo[i + 1] == 1 { todo[i + 1] = 0; member.append(Int32(i + 1)) }
                if y > 0, todo[i - w] == 1 { todo[i - w] = 0; member.append(Int32(i - w)) }
                if y < height - 1, todo[i + w] == 1 { todo[i + w] = 0; member.append(Int32(i + w)) }
            }
            guard member.count >= smallest else { continue }
            result.append(Blob(pixels: member, box: CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)))
        }
        seeds.removeAll()
        return result
    }

    /// Cuts a blob where only a narrow bridge (a balloon, a hand over the gutter) joins its parts.
    private func separate(_ blob: Blob, radius: Int32, smallest: Int) -> [(box: CGRect, fill: Double, area: Int)] {
        let pad = CGFloat(radius) / 3
        let grown = blob.box.insetBy(dx: -pad, dy: -pad)
        var r = radius
        let limit = Int32(3 * height / 16)
        while r < limit {
            r += Int32(3 * max(2, height / 220))
            let parts = blobs(in: blob.pixels, radius: r, smallest: smallest)
            if parts.isEmpty { break }
            if parts.count > 1 {
                // A real cut leaves parts lying side by side that still fill the blob's extent.
                let cut = CGFloat(r) / 3
                let boxes = parts.map { $0.box.insetBy(dx: -cut, dy: -cut).intersection(grown) }
                let overlaps = boxes.indices.contains { a in
                    boxes.indices.contains { b in a < b && Self.overlap(boxes[a], boxes[b]) > 0.2 }
                }
                let covered = boxes.reduce(0) { $0 + $1.width * $1.height }
                if !overlaps, covered > 0.8 * CGFloat(blob.pixels.count) {
                    return parts.flatMap { separate($0, radius: r, smallest: smallest) }
                }
            }
        }
        // Eroding a filled shape by `pad` loses its rim; compare like with like.
        return [(grown, blob.fill, Int(grown.width * grown.height))]
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        return i.width * i.height / max(1, min(a.width * a.height, b.width * b.height))
    }

    private typealias Found = (box: CGRect, fill: Double, area: Int)

    /// The two ways to read the page: blobs the flood left over (each cut further along gutter
    /// lines), and gutter lines alone. The one that explains the page better wins.
    func panels(minimumArea: Double) -> (boxes: [CGRect], score: Double) {
        guard contentArea > 0 else { return ([], 0) }
        let radius = Int32(3 * max(2, height / 300))
        let smallest = Int(Double(width * height) * minimumArea * 0.5)
        let blobs = blobs(in: nil, radius: radius, smallest: smallest).flatMap { separate($0, radius: radius, smallest: smallest) }
        let flooded = judge(blobs.flatMap { blob -> [Found] in
            let parts = cut(blob.box, least: Self.leastInBlob)
            guard parts.count > 1 else { return [blob] }
            return parts.map { ($0, max(blob.fill, share($0)), Int($0.width * $0.height)) }
        }, minimumArea: minimumArea)
        let lines = judge(cut(trim(CGRect(x: 0, y: 0, width: width, height: height)), least: Self.leastOnPage).map {
            // Art in the gutter's own colour lowers this share; a page of text has far less.
            ($0, min(1, share($0) * 1.25), Int($0.width * $0.height))
        }, minimumArea: minimumArea)
        // The flood follows curved and slanted gutters, so it is trusted first. Lines win when
        // the flood fails, or when they find more without being less sure.
        if flooded.score >= 0.5, lines.boxes.count <= flooded.boxes.count || lines.score < flooded.score { return flooded }
        return lines.score > flooded.score ? lines : flooded
    }

    // MARK: Gutter lines

    /// How much of a line must be gutter (the rest may be balloons): inside a found block, and
    /// when lines are all there is.
    static let leastInBlob = 0.94
    static let leastOnPage = 0.9

    /// Share of the box that is content.
    private func share(_ box: CGRect) -> Double {
        var n = 0, all = 0
        for y in stride(from: Int(box.minY), to: min(height, Int(box.maxY)), by: 2) {
            for x in stride(from: Int(box.minX), to: min(width, Int(box.maxX)), by: 2) {
                all += 1; n += Int(content[y * width + x])
            }
        }
        return Double(n) / Double(max(1, all))
    }

    /// The box without its empty margins.
    private func trim(_ box: CGRect) -> CGRect {
        var x0 = max(0, Int(box.minX)), x1 = min(width, Int(box.maxX)), y0 = max(0, Int(box.minY)), y1 = min(height, Int(box.maxY))
        func emptyRow(_ y: Int) -> Bool {
            var n = 0
            for x in x0..<x1 { n += Int(content[y * width + x]) }
            return n * 25 < x1 - x0
        }
        func emptyColumn(_ x: Int) -> Bool {
            var n = 0
            for y in y0..<y1 { n += Int(content[y * width + x]) }
            return n * 25 < y1 - y0
        }
        while y0 < y1 - 1, emptyRow(y0) { y0 += 1 }
        while y1 - 1 > y0, emptyRow(y1 - 1) { y1 -= 1 }
        while x0 < x1 - 1, emptyColumn(x0) { x0 += 1 }
        while x1 - 1 > x0, emptyColumn(x1 - 1) { x1 -= 1 }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Splits a box along its gutter lines, again and again.
    private func cut(_ box: CGRect, least: Double, depth: Int = 0) -> [CGRect] {
        guard depth < 6, box.width > 8, box.height > 8 else { return [box] }
        let across = line(in: box, vertical: false, least: least), down = line(in: box, vertical: true, least: least)
        let vertical: Bool, best: Line
        switch (across, down) {
        case (nil, nil): return [box]
        case (let a?, nil): (vertical, best) = (false, a)
        case (nil, let d?): (vertical, best) = (true, d)
        case (let a?, let d?): (vertical, best) = d.strength > a.strength + 0.05 ? (true, d) : (false, a)
        }
        let first: CGRect, second: CGRect
        if vertical {
            first = CGRect(x: box.minX, y: box.minY, width: CGFloat(best.high) - box.minX, height: box.height)
            second = CGRect(x: CGFloat(best.low), y: box.minY, width: box.maxX - CGFloat(best.low), height: box.height)
        } else {
            first = CGRect(x: box.minX, y: box.minY, width: box.width, height: CGFloat(best.high) - box.minY)
            second = CGRect(x: box.minX, y: CGFloat(best.low), width: box.width, height: box.maxY - CGFloat(best.low))
        }
        return cut(trim(first), least: least, depth: depth + 1) + cut(trim(second), least: least, depth: depth + 1)
    }

    /// A gutter line across a box; it may slant between `low` and `high`.
    private struct Line { var low: Int; var high: Int; var strength: Double }

    private func line(in box: CGRect, vertical: Bool, least: Double) -> Line? {
        let start = Int(vertical ? box.minX : box.minY), end = Int(vertical ? box.maxX : box.maxY)
        let from = Int(vertical ? box.minY : box.minX), to = Int(vertical ? box.maxY : box.maxX)
        let page = vertical ? width : height
        let margin = page / 12
        guard end - start > 2 * margin, to - from > 8 else { return nil }
        let length = to - from
        /// Share of the line that is gutter-coloured, a few pixels wide.
        func strength(_ a: Int, _ b: Int) -> Double {
            var n = 0, all = 0
            var t = 0
            while t < length {
                let at = a + (b - a) * t / length
                let i = vertical ? (from + t) * width + at : at * width + from + t
                all += 1
                // Only gutter joined to the page margin: balloons share its colour, not its reach.
                if lineContent[i] == 0 { n += 1 }
                t += 3
            }
            return Double(n) / Double(all)
        }
        var best: Line?
        let slant = max(1, length / 10), step = max(2, slant / 6)
        for a in stride(from: start + margin, to: end - margin, by: 2) {
            for shift in stride(from: -slant, through: slant, by: step) {
                let b = a + shift
                guard b > start + margin, b < end - margin else { continue }
                let s = strength(a, b)
                // Prefer straight lines among equals.
                let rated = s - 0.02 * Double(abs(shift)) / Double(slant)
                guard s >= least, rated > (best?.strength ?? 0) else { continue }
                // A gutter is narrow: both sides must soon stop being gutter-coloured.
                let reach = page / 20
                func ends(_ sign: Int) -> Bool {
                    var d = 2
                    while d <= reach {
                        let p = a + sign * d, q = b + sign * d
                        if min(p, q) <= start || max(p, q) >= end - 1 { return false }
                        if strength(p, q) < 0.5 { return true }
                        d += 2
                    }
                    return false
                }
                if ends(-1), ends(1) { best = Line(low: min(a, b), high: max(a, b), strength: rated) }
            }
        }
        return best
    }

    // MARK: Judging

    /// Folds insets into their panel, drops specks, and scores what is left.
    private func judge(_ parts: [Found], minimumArea: Double) -> (boxes: [CGRect], score: Double) {
        let page = Double(width * height)
        var found = parts
        // Insets and captions inside another panel belong to it.
        var changed = true
        while changed {
            changed = false
            outer: for a in found.indices {
                for b in found.indices where a != b && found[a].area <= found[b].area {
                    if Self.overlap(found[a].box, found[b].box) > 0.5 {
                        let union = found[a].box.union(found[b].box)
                        found[b] = (union, found[b].fill, Int(union.width * union.height))
                        found.remove(at: a)
                        changed = true
                        break outer
                    }
                }
            }
        }
        found.removeAll { Double($0.area) < page * minimumArea }
        guard found.count > 1 else { return (found.map(\.box), 0) }

        // Confidence: panels are box-shaped, do not overlap, and explain the page.
        let boxes = found.map { $0.box.intersection(CGRect(x: 0, y: 0, width: width, height: height)) }
        let extent = boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }
        let covered = Double(boxes.reduce(0) { $0 + $1.width * $1.height })
        let tiling = min(1, covered / Double(extent.width * extent.height))
        let onPage = Double(extent.width * extent.height) / page
        let worstFill = found.map(\.fill).min() ?? 0
        var worstOverlap = 0.0
        for a in boxes.indices { for b in boxes.indices where a < b { worstOverlap = max(worstOverlap, Double(Self.overlap(boxes[a], boxes[b]))) } }
        func ramp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(1, max(0, (v - lo) / (hi - lo))) }
        // A block over half the page beside small ones is several panels not told apart.
        let largest = Double(boxes.map { $0.width * $0.height }.max() ?? 0) / page
        let score = min(
            1 - ramp(largest, 0.44, 0.56),
            ramp(tiling, 0.6, 0.9), ramp(onPage, 0.4, 0.7), ramp(worstFill, 0.5, 0.85),
            1 - ramp(worstOverlap, 0.1, 0.5), boxes.count > 14 ? 0 : 1
        )
        return (boxes, score)
    }
}
