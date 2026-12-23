import CoreGraphics
import Foundation
import PanelKit

/// One stop of Guided View: a panel, or the whole page.
enum GuidedStep: Equatable, Sendable {
    case page
    /// In 0–1 page coordinates, origin at the top left.
    case panel(CGRect)

    /// The stops of a page, in reading order. A page without safely found panels is one stop.
    static func steps(for layout: PanelLayout, fullPage: GuidedFullPage, showWhole: Bool) -> [GuidedStep] {
        guard !showWhole, !layout.isWholePage else { return [.page] }
        let panels = layout.panels.map(GuidedStep.panel)
        return switch fullPage {
        case .never: panels
        case .before: [.page] + panels
        case .after: panels + [.page]
        }
    }
}

/// Whether Guided View also shows each page in full.
enum GuidedFullPage: String, Codable, CaseIterable, Identifiable, Sendable {
    case never, before, after
    var id: String { rawValue }
    var title: String {
        switch self {
        case .never: "Never"
        case .before: "Before Its Panels"
        case .after: "After Its Panels"
        }
    }
}

/// Where Guided View looks: a point of the page in the middle of the screen, and a zoom where
/// 1 fits the whole page on the screen.
struct GuidedCamera: Equatable {
    var center = CGPoint(x: 0.5, y: 0.5)
    var scale: CGFloat = 1

    /// Room left around a panel, as a share of the page.
    static let margin: CGFloat = 0.012
    /// Screen pixels one image pixel may cover, so that small scans do not turn to mush.
    static let maximumMagnification: CGFloat = 4

    /// The size of the whole page fitted in `viewport`.
    static func fittedSize(image: CGSize, viewport: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let scale = min(viewport.width / image.width, viewport.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    static func framing(_ step: GuidedStep, image: CGSize, viewport: CGSize, displayScale: CGFloat) -> GuidedCamera {
        guard case .panel(let panel) = step else { return GuidedCamera() }
        let fitted = fittedSize(image: image, viewport: viewport)
        guard fitted.width > 0, panel.width > 0, panel.height > 0 else { return GuidedCamera() }
        let room = panel.insetBy(dx: -margin, dy: -margin)
        let wanted = min(viewport.width / (room.width * fitted.width), viewport.height / (room.height * fitted.height))
        let sharpest = maximumMagnification * image.width / (fitted.width * max(1, displayScale))
        return GuidedCamera(center: CGPoint(x: panel.midX, y: panel.midY), scale: max(1, min(wanted, sharpest)))
    }

    /// Kept over the page and within a sensible zoom, for looking around by hand.
    func clamped(maximumScale: CGFloat) -> GuidedCamera {
        GuidedCamera(
            center: CGPoint(x: min(1, max(0, center.x)), y: min(1, max(0, center.y))),
            scale: min(max(1, maximumScale), max(1, scale))
        )
    }

    /// Zoomed by `factor` with the page point under `anchor` (from the middle of the screen,
    /// in points) staying under the fingers.
    func zoomed(by factor: CGFloat, around anchor: CGPoint, fitted: CGSize, maximumScale: CGFloat) -> GuidedCamera {
        guard fitted.width > 0, fitted.height > 0 else { return self }
        let target = min(max(1, maximumScale), max(1, scale * factor))
        let dx = anchor.x / fitted.width, dy = anchor.y / fitted.height
        return GuidedCamera(
            center: CGPoint(x: center.x + dx / scale - dx / target, y: center.y + dy / scale - dy / target),
            scale: target
        ).clamped(maximumScale: maximumScale)
    }
}
