#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws pages in the manner of a nine-panel-grid graphic novel (Watchmen, From Hell): thin
/// gutters, inked borders, dark, pale and white panels, balloons over the gutters, cells joined
/// into wide or tall panels, now and then a scan's tilt and grain. No real page is copied.
/// Writes the pages and their `labels.txt`.
enum GridPages {
    /// Cells (row, column) joined into each panel, in reading order.
    private static func layout(_ picture: String) -> [[(Int, Int)]] {
        var cells: [Character: [(Int, Int)]] = [:], order: [Character] = []
        for (r, line) in picture.split(separator: "/").enumerated() {
            for (c, name) in line.enumerated() {
                if cells[name] == nil { order.append(name) }
                cells[name, default: []].append((r, c))
            }
        }
        return order.map { cells[$0]! }
    }

    private static let layouts = [
        "abc/def/ghi", "abc/def/ghi", "abc/def/ghi", "aab/cde/fgh", "abc/dde/fgh", "abc/def/ggh", "aaa/bcd/efg",
        "abc/ddd/efg", "abc/def/ggg", "abb/cde/ffg", "aab/aac/def", "abc/dee/dee", "aaa/aaa/bcd", "abc/ddd/ddd",
    ]

    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double((state >> 33) % 1_000_000) / 1_000_000
        }
        mutating func pick(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
    }

    static func write(to folder: URL, from first: Int = 0, count: Int = 60) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var labels = "# Drawn by panelbench grids; see GridPages.swift\n"
        for n in first..<(first + count) {
            var random = Random(state: UInt64(n) &* 7919 &+ 17)
            let kind = n % 10 == 9 ? (n % 20 == 9 ? "splash" : "prose") : "grid"
            let w = 1200, h = 1846
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let paper = n % 3 == 1 ? CGColor(red: 0.95, green: 0.92, blue: 0.83, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1)
            c.setFillColor(paper); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
            let tilt = n % 4 == 2 ? random.pick(-0.006, 0.006) : 0
            c.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2); c.rotate(by: tilt); c.translateBy(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2)
            let area = CGRect(x: 0.06 * Double(w), y: 0.045 * Double(h), width: 0.88 * Double(w), height: 0.9 * Double(h))
            var panels: [CGRect] = []
            switch kind {
            case "splash": art(c, area, &random)
            case "prose": prose(c, area, &random)
            default:
                let gutter = [0.007, 0.010, 0.014][n % 3] * Double(w)
                let cw = (area.width - 2 * gutter) / 3, ch = (area.height - 2 * gutter) / 3
                for cells in layout(layouts[n % layouts.count]) {
                    let boxes = cells.map { CGRect(x: area.minX + Double($0.1) * (cw + gutter), y: area.minY + Double($0.0) * (ch + gutter), width: cw, height: ch) }
                    panels.append(boxes.dropFirst().reduce(boxes[0]) { $0.union($1) })
                }
                for p in panels { art(c, p, &random) }
                for p in panels {
                    for _ in 0..<Int(random.pick(0, 2.9)) { balloon(c, p, area, &random) }
                }
            }
            var image = c.makeImage()!
            if n % 4 == 2 { image = grain(image, &random) }
            let name = String(format: "grid-%02d", n)
            let d = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name + ".jpg") as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
            CGImageDestinationFinalize(d)
            func percent(_ v: CGFloat, _ of: Int) -> String { String(format: "%.1f", 100 * v / CGFloat(of)) }
            labels += "\(name): " + (panels.isEmpty ? "W" : panels.map { "\(percent($0.minX, w)) \(percent($0.minY, h)) \(percent($0.maxX, w)) \(percent($0.maxY, h))" }.joined(separator: "; ")) + "\n"
        }
        try labels.write(to: folder.appendingPathComponent("labels.txt"), atomically: true, encoding: .utf8)
    }

    /// A panel: a ground that may be dark, coloured, pale or bare paper, shapes, and an inked border.
    private static func art(_ c: CGContext, _ p: CGRect, _ random: inout Random) {
        c.saveGState(); c.clip(to: p)
        let ground = random.next()
        func color(_ lo: Double, _ hi: Double) -> CGColor { CGColor(red: random.pick(lo, hi), green: random.pick(lo, hi), blue: random.pick(lo, hi), alpha: 1) }
        c.setFillColor(ground < 0.3 ? color(0.02, 0.2) : ground < 0.75 ? color(0.25, 0.85) : ground < 0.88 ? color(0.86, 0.97) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.fill(p)
        for _ in 0..<Int(random.pick(3, 9)) {
            c.setFillColor(random.next() < 0.35 ? color(0, 0.12) : color(0.1, 1))
            let r = CGRect(x: random.pick(p.minX - 40, p.maxX), y: random.pick(p.minY, p.maxY), width: random.pick(30, p.width * 0.8), height: random.pick(30, p.height * 0.6))
            if random.next() < 0.5 { c.fillEllipse(in: r) } else {
                c.move(to: CGPoint(x: r.minX, y: r.maxY)); c.addLine(to: CGPoint(x: r.midX, y: r.minY)); c.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); c.closePath(); c.fillPath()
            }
        }
        c.restoreGState()
        c.setStrokeColor(CGColor(red: 0.05, green: 0.05, blue: 0.05, alpha: 1)); c.setLineWidth(3.5)
        c.stroke(p.insetBy(dx: 1.5, dy: 1.5))
    }

    private static func balloon(_ c: CGContext, _ p: CGRect, _ area: CGRect, _ random: inout Random) {
        let w = random.pick(0.3, 0.6) * min(p.width, 360), h = random.pick(0.15, 0.32) * min(p.height, 540)
        // Some sit across the edge of their panel, over the gutter.
        var x = random.pick(p.minX + 8, p.maxX - w - 8)
        if random.next() < 0.3 { x = random.next() < 0.5 ? p.minX - 25 : p.maxX - w + 25 }
        x = min(max(x, area.minX - 10), area.maxX - w + 10)
        let r = CGRect(x: x, y: random.next() < 0.15 ? p.minY - 18 : random.pick(p.minY + 8, p.maxY - h - 8), width: w, height: h)
        c.setFillColor(random.next() < 0.25 ? CGColor(red: 0.98, green: 0.9, blue: 0.5, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        c.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1)); c.setLineWidth(3)
        let path = random.next() < 0.3 ? CGPath(rect: r, transform: nil) : CGPath(ellipseIn: r, transform: nil)
        c.addPath(path); c.drawPath(using: .fillStroke)
        c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        var y = r.minY + 0.28 * h
        while y < r.maxY - 0.28 * h {
            var tx = r.minX + 0.2 * w
            while tx < r.maxX - 0.25 * w { let lw = random.pick(8, 26); c.fill(CGRect(x: tx, y: y, width: lw, height: 8)); tx += lw + 7 }
            y += 18
        }
    }

    private static func prose(_ c: CGContext, _ area: CGRect, _ random: inout Random) {
        c.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
        let columns = random.next() < 0.5 ? 2 : 3, width = area.width / Double(columns)
        for column in 0..<columns {
            var y = area.minY, line = 0
            while y < area.maxY - 14 {
                var x = area.minX + Double(column) * width
                let end = x + width - 30
                if line % 9 == 8 { x += 40 }
                while x < end { let lw = min(random.pick(10, 60), end - x); c.fill(CGRect(x: x, y: y, width: lw, height: 10)); x += lw + 8 }
                y += line % 9 == 7 ? 34 : 22; line += 1
            }
        }
    }

    private static func grain(_ image: CGImage, _ random: inout Random) -> CGImage {
        let w = image.width, h = image.height
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = c.data!.assumingMemoryBound(to: UInt8.self)
        for i in 0..<(w * h) {
            let d = Int(random.pick(-14, 14))
            for k in 0..<3 { bytes[i * 4 + k] = UInt8(min(255, max(0, Int(bytes[i * 4 + k]) + d))) }
        }
        return c.makeImage()!
    }
}
#endif
