#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import PanelKit
import UniformTypeIdentifiers

// panelbench <pages folder> <labels.txt> [tune|held|all] [overlay folder]
// panelbench grids <folder> [first number]   draws nine-panel-grid pages with labels to score
// Scores the detector on labelled pages. Even-numbered pages are for tuning, odd ones are held out.

/// What the reader would experience on a page.
enum Verdict: String, CaseIterable {
    case exact      // every panel found, in order (a whole page shown whole counts)
    case merged     // no panel cut and the order is right, but some neighbours are shown together
    case fallback   // a page with panels, shown whole
    case wrong      // a panel cut or missed, the wrong order, or a whole page split
}

struct Page { let name: String; let truth: [CGRect] }

func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let i = a.intersection(b)
    guard !i.isNull else { return 0 }
    let s = i.width * i.height
    return s / (a.width * a.height + b.width * b.height - s)
}

func judge(_ truth: [CGRect], _ found: [CGRect]) -> Verdict {
    if truth.isEmpty { return found.isEmpty ? .exact : .wrong }
    if found.isEmpty { return .fallback }
    let same: CGFloat = 0.6
    if truth.count == found.count, zip(truth, found).allSatisfy({ iou($0, $1) >= same }) { return .exact }
    // Each step must equal the union of the next one or more labelled panels.
    var next = 0
    for box in found {
        var union = CGRect.null, best = 0, bestScore: CGFloat = 0
        for take in 1...max(1, truth.count - next) where next + take <= truth.count {
            union = union.union(truth[next + take - 1])
            let score = iou(union, box)
            if score > bestScore { bestScore = score; best = take }
        }
        guard bestScore >= 0.7 || (best == 1 && bestScore >= same) else { return .wrong }
        next += best
    }
    return next == truth.count ? .merged : .wrong
}

let args = CommandLine.arguments
if args.count >= 3, args[1] == "grids" {
    try GridPages.write(to: URL(fileURLWithPath: args[2]), from: args.count > 3 ? Int(args[3]) ?? 0 : 0)
    exit(0)
}
guard args.count >= 3 else { print("usage: panelbench <pages> <labels.txt> [tune|held|all] [overlays]"); exit(2) }
let folder = URL(fileURLWithPath: args[1])
let part = args.count > 3 ? args[3] : "all"
let overlays = args.count > 4 ? URL(fileURLWithPath: args[4]) : nil
if let overlays { try FileManager.default.createDirectory(at: overlays, withIntermediateDirectories: true) }

var pages: [Page] = []
for line in try String(contentsOfFile: args[2], encoding: .utf8).split(separator: "\n") where !line.hasPrefix("#") {
    let halves = line.split(separator: ":", maxSplits: 1)
    guard halves.count == 2, let number = Int(halves[0].split(separator: "-").last ?? "") else { continue }
    if part == "tune", number % 2 != 0 { continue }
    if part == "held", number % 2 == 0 { continue }
    let boxes = halves[1].split(separator: ";").compactMap { text -> CGRect? in
        let v = text.split(separator: " ").compactMap { Double($0) }
        return v.count == 4 ? CGRect(x: v[0] / 100, y: v[1] / 100, width: (v[2] - v[0]) / 100, height: (v[3] - v[1]) / 100) : nil
    }
    pages.append(Page(name: String(halves[0]), truth: boxes))
}

func load(_ url: URL) -> CGImage? {
    CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
}

func draw(_ image: CGImage, _ layout: PanelLayout, _ verdict: Verdict, to url: URL) {
    let w = 480, h = 480 * image.height / image.width
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    c.setLineWidth(4)
    for (n, p) in layout.panels.enumerated() {
        let hue = CGFloat(n) / CGFloat(max(1, layout.panels.count))
        c.setStrokeColor(CGColor(red: 1 - hue, green: 0.1, blue: hue, alpha: 1))   // red first, blue last
        c.stroke(CGRect(x: p.minX * CGFloat(w), y: (1 - p.maxY) * CGFloat(h), width: p.width * CGFloat(w), height: p.height * CGFloat(h)).insetBy(dx: 2, dy: 2))
    }
    if let out = c.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(d, out, nil); CGImageDestinationFinalize(d)
    }
}

struct Outcome: Sendable { let name: String; let verdict: Verdict; let line: String; let ms: Double; let panels: Bool }
// PB_LONG, PB_MIN and PB_GRID=0 try other settings without a rebuild.
let detector: PanelDetector = {
    let env = ProcessInfo.processInfo.environment
    var s = PanelDetector.Settings()
    if let v = env["PB_LONG"].flatMap(Int.init) { s.longSide = v }
    if let v = env["PB_MIN"].flatMap(Double.init) { s.minimumConfidence = v }
    if env["PB_GRID"] == "0" { s.readsGrids = false }
    return PanelDetector(settings: s)
}()
let outcomes = await withTaskGroup(of: Outcome?.self) { group in
    for page in pages {
        group.addTask {
            guard let image = load(folder.appendingPathComponent(page.name + ".jpg")) else { print("missing \(page.name)"); return nil }
            let start = ContinuousClock.now
            let layout = detector.detect(image)
            let ms = Double((ContinuousClock.now - start).components.attoseconds) / 1e15
            let verdict = judge(page.truth, layout.panels)
            if let overlays { draw(image, layout, verdict, to: overlays.appendingPathComponent("\(verdict.rawValue)-\(page.name).png")) }
            return Outcome(name: page.name, verdict: verdict,
                           line: "\(page.name) \(verdict.rawValue) want \(page.truth.count) got \(layout.panels.count) conf \(String(format: "%.2f", layout.confidence))",
                           ms: ms, panels: !page.truth.isEmpty)
        }
    }
    var all: [Outcome] = []
    for await outcome in group { if let outcome { all.append(outcome) } }
    return all.sorted { $0.name < $1.name }
}
for o in outcomes where o.verdict != .exact { print(o.line) }
func summary(_ title: String, _ set: [Outcome]) {
    guard !set.isEmpty else { return }
    let n = Dictionary(grouping: set, by: \.verdict).mapValues(\.count)
    let multi = set.filter(\.panels), split = multi.filter { $0.verdict == .exact || $0.verdict == .merged }.count
    print("\(title): \(set.count) pages; " + Verdict.allCases.map { "\($0.rawValue) \(n[$0] ?? 0)" }.joined(separator: ", ")
        + String(format: "; wrong %.0f%%; split %d of %d multi-panel (%.0f%%)", 100 * Double(n[.wrong] ?? 0) / Double(set.count), split, multi.count, 100 * Double(split) / Double(max(1, multi.count))))
}
for style in Set(outcomes.map { String($0.name.split(separator: "-")[0]) }).sorted() { summary(style, outcomes.filter { $0.name.hasPrefix(style + "-") }) }
summary("TOTAL \(part)", outcomes)
print(String(format: "slowest %.0f ms, mean %.0f ms (pages run side by side)", outcomes.map(\.ms).max() ?? 0, outcomes.map(\.ms).reduce(0, +) / Double(max(1, outcomes.count))))
#endif
