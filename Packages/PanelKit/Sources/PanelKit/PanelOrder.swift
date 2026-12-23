import CoreGraphics

/// Reading order by recursive cuts: rows first, then columns inside a row.
enum PanelOrder {
    /// Panels overlap a little (slanted gutters, balloons), so a cut may pass this far into one.
    static let slack = 0.18

    static func sorted(_ boxes: [CGRect], direction: ReadingDirection) -> [CGRect] {
        guard boxes.count > 1 else { return boxes }
        if let (above, below) = split(boxes, low: \.minY, high: \.maxY) {
            return sorted(above, direction: direction) + sorted(below, direction: direction)
        }
        if let (left, right) = split(boxes, low: \.minX, high: \.maxX) {
            let l = sorted(left, direction: direction), r = sorted(right, direction: direction)
            return direction == .leftToRight ? l + r : r + l
        }
        return boxes.sorted {
            let dy = $0.midY - $1.midY
            if abs(dy) > 0.25 * min($0.height, $1.height) { return dy < 0 }
            return direction == .leftToRight ? $0.minX < $1.minX : $0.maxX > $1.maxX
        }
    }

    /// The first cut that leaves boxes on both sides.
    private static func split(
        _ boxes: [CGRect], low: KeyPath<CGRect, CGFloat>, high: KeyPath<CGRect, CGFloat>
    ) -> ([CGRect], [CGRect])? {
        let shrunk = boxes.map { box -> (lo: CGFloat, hi: CGFloat, box: CGRect) in
            let lo = box[keyPath: low], hi = box[keyPath: high], pad = (hi - lo) * slack
            return (lo + pad, hi - pad, box)
        }.sorted { $0.lo < $1.lo }
        var reach = shrunk[0].hi
        for i in 1..<shrunk.count {
            if shrunk[i].lo >= reach {
                return (shrunk[..<i].map(\.box), shrunk[i...].map(\.box))
            }
            reach = max(reach, shrunk[i].hi)
        }
        return nil
    }
}
