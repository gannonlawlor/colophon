#if DEBUG
import QuartzCore
import SwiftUI

/// Debug only (`-ColophonFrameGapMonitor YES`): counts display-link callbacks that arrive late,
/// which is what a blocked main thread looks like while the library scrolls. A coarse check for
/// the simulator, where Xcode's hitch metrics are not reported: it sees main-thread stalls, not
/// the render server's work, and the Mac is faster than a phone (docs/PERFORMANCE.md).
@MainActor
@Observable
final class FrameGapMonitor: NSObject {
    static let shared = FrameGapMonitor()

    /// Published twice a second so the report itself does not add work to every frame.
    private(set) var summary = "frames=0;late=0;worstMs=0;lateMs=0"

    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var last: CFTimeInterval = 0
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var late = 0
    @ObservationIgnored private var worst: CFTimeInterval = 0
    @ObservationIgnored private var lateTotal: CFTimeInterval = 0
    @ObservationIgnored private var lastPublished: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func reset() {
        frames = 0; late = 0; worst = 0; lateTotal = 0; last = 0
        publish()
    }

    @objc private func tick(_ link: CADisplayLink) {
        let interval = link.targetTimestamp - link.timestamp
        if last > 0, interval > 0 {
            let gap = link.timestamp - last
            frames += 1
            // A callback more than half a frame behind its slot missed at least one frame.
            if gap > interval * 1.5 {
                late += 1
                lateTotal += gap - interval
                worst = max(worst, gap)
            }
        }
        last = link.timestamp
        if link.timestamp - lastPublished > 0.5 {
            lastPublished = link.timestamp
            publish()
        }
    }

    private func publish() {
        summary = "frames=\(frames);late=\(late);worstMs=\(Int((worst * 1000).rounded()));lateMs=\(Int((lateTotal * 1000).rounded()))"
    }
}

/// The monitor's numbers as an element a UI test can read; a tap starts a new count.
struct FrameGapOverlay: View {
    @State private var monitor = FrameGapMonitor.shared

    var body: some View {
        Button(monitor.summary) { monitor.reset() }
            .font(.caption2.monospaced())
            .padding(4)
            .background(.thinMaterial, in: .rect(cornerRadius: 4))
            .accessibilityIdentifier("debug.frameGaps")
            .onAppear { monitor.start() }
    }
}
#endif
