import CoreGraphics

public enum ReadingDirection: Sendable {
    case leftToRight, rightToLeft
}

/// The panels of one page.
public struct PanelLayout: Sendable, Equatable {
    /// In reading order, in 0–1 page coordinates with the origin at the top left. Empty when the
    /// page is to be shown whole (a splash, a cover, text, or panels that were not found safely).
    public var panels: [CGRect]
    /// 0–1: how well the panels explain the page. Below the detector's threshold `panels` is empty.
    public var confidence: Double

    public init(panels: [CGRect], confidence: Double) {
        self.panels = panels
        self.confidence = confidence
    }

    public var isWholePage: Bool { panels.isEmpty }

    /// The same panels in another reading direction.
    public func ordered(for direction: ReadingDirection) -> PanelLayout {
        PanelLayout(panels: PanelOrder.sorted(panels, direction: direction), confidence: confidence)
    }
}
