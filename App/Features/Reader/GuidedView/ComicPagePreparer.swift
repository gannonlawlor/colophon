import CoreGraphics
import Foundation
import ImageIO
import PanelKit

/// A decoded page and its panels (left to right; the model applies the book's direction).
struct PreparedComicPage: Sendable {
    let image: CGImage?
    let layout: PanelLayout
}

enum ComicPagePreparer {
    /// Large scans are decoded at this size at most (about 35 MB in memory for a usual page).
    static let maximumPixelSize = 3_600

    /// Decodes a page and finds its panels, unless they are known, away from the main actor.
    @concurrent
    static func prepare(_ data: Data, known: PanelLayout?) async -> PreparedComicPage {
        guard !Task.isCancelled, let image = decode(data) else {
            return PreparedComicPage(image: nil, layout: PanelLayout(panels: [], confidence: 0))
        }
        return PreparedComicPage(image: image, layout: known ?? PanelDetector().detect(image))
    }

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        ] as CFDictionary)
    }
}

/// The panels found so far, in `panels.json` beside the comic: removed with the download, and
/// found again when the file or the detector changes.
actor PanelCache {
    private struct Entry: Codable {
        var panels: [[Double]]
        var confidence: Double
    }

    private struct File: Codable {
        var detector: Int
        var source: String
        var pages: [Int: Entry]
    }

    private let url: URL
    private var file: File

    init(comic: URL) {
        url = comic.deletingLastPathComponent().appendingPathComponent("panels.json")
        let values = try? FileManager.default.attributesOfItem(atPath: comic.path)
        let size = (values?[.size] as? NSNumber)?.int64Value ?? 0
        let date = (values?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let source = "\(size)-\(Int(date))"
        if let data = try? Data(contentsOf: url), let stored = try? JSONDecoder().decode(File.self, from: data),
           stored.detector == PanelDetector.version, stored.source == source {
            file = stored
        } else {
            file = File(detector: PanelDetector.version, source: source, pages: [:])
        }
    }

    func layout(page: Int) -> PanelLayout? {
        guard let entry = file.pages[page] else { return nil }
        let panels = entry.panels.compactMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
        guard panels.count == entry.panels.count else { return nil }
        return PanelLayout(panels: panels, confidence: entry.confidence)
    }

    func store(_ layout: PanelLayout, page: Int) {
        file.pages[page] = Entry(panels: layout.panels.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) }, confidence: layout.confidence)
        // Lost at worst: the panels are found again.
        if let data = try? JSONEncoder().encode(file) { try? data.write(to: url, options: .atomic) }
    }
}
