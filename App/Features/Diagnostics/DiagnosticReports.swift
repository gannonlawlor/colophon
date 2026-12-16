import Foundation
import MetricKit
import Observation
import os

/// Receives MetricKit's diagnostic payloads (delivered by the system, at most about once a day and
/// on the next launch after a crash) and stores them. Nothing is uploaded.
final class MetricKitReceiver: NSObject, MXMetricManagerSubscriber, Sendable {
    let store: CrashReportStore
    let onChange: @Sendable () -> Void
    private static let logger = Logger(subsystem: "com.jackabee.colophon", category: "Diagnostics")

    init(store: CrashReportStore, onChange: @escaping @Sendable () -> Void) {
        self.store = store
        self.onChange = onChange
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        keep(Self.data(payloads))
    }

    static func data(_ payloads: [MXDiagnosticPayload]) -> [(Data, Date)] {
        payloads.map { ($0.jsonRepresentation(), $0.timeStampEnd) }
    }

    /// Stores payloads (JSON, end of the period they cover); returns how many were new.
    @discardableResult
    func keep(_ payloads: [(Data, Date)]) -> Int {
        var saved = 0
        for (json, date) in payloads {
            if case .saved = store.save(payload: json, receivedAt: date) { saved += 1 }
        }
        if saved > 0 {
            Self.logger.notice("Stored \(saved) diagnostic reports")
            onChange()
        }
        return saved
    }
}

/// Settings → Diagnostics: how many crash and hang reports are stored, and deleting them. Owns the
/// MetricKit subscription when the app enables it (not in unit-test hosts or synthetic mode).
@MainActor
@Observable
final class DiagnosticReports {
    let store: CrashReportStore
    private(set) var count = 0
    private(set) var isSubscribed = false
    @ObservationIgnored private var receiver: MetricKitReceiver?

    init(store: CrashReportStore) {
        self.store = store
        refresh()
    }

    func refresh() {
        let next = store.count
        if count != next { count = next }
    }

    func deleteAll() {
        store.deleteAll()
        refresh()
    }

    /// Subscribes to MetricKit and stores the payloads it still holds from earlier deliveries.
    func subscribe() {
        guard receiver == nil else { return }
        let receiver = MetricKitReceiver(store: store) { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        self.receiver = receiver
        MXMetricManager.shared.add(receiver)
        isSubscribed = true
        let past = MetricKitReceiver.data(MXMetricManager.shared.pastDiagnosticPayloads)
        Task.detached(priority: .utility) { receiver.keep(past) }
    }
}
