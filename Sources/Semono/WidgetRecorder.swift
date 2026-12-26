import Foundation
import WidgetKit
import WidgetSupport
import os

/// Uses committed memory readings only. No additional timer or sensor reads.
@MainActor
final class WidgetRecorder {
    private let file: URL
    private let queue = DispatchQueue(label: "com.semono.app.widget-history", qos: .utility)
    private var history: WidgetHistory
    private var lastFlush: Date?
    private var dirty = false

    init?() {
        guard let file = WidgetFiles.sharedHistory else { return nil }
        self.file = file
        history = .load(from: file)
    }

    func record(_ fraction: Double, at date: Date) {
        guard history.record(fraction, at: date) else { return }
        dirty = true
        let elapsed = lastFlush.map { date.timeIntervalSince($0) } ?? .infinity
        if elapsed >= 600 || elapsed < 0 {
            write(reload: lastFlush == nil ? [.combined, .memory] : [])
            lastFlush = date
        }
    }

    func setLanguage(_ language: String) {
        guard history.language != language else { return }
        history.language = language
        dirty = true
        write(reload: WidgetKind.allCases)
    }

    func flush(wait: Bool = false) {
        if dirty { write() }
        if wait { queue.sync {} }
    }

    private func write(reload: [WidgetKind] = []) {
        dirty = false
        queue.async { [history, file] in
            do {
                try history.save(to: file)
                for kind in reload { WidgetCenter.shared.reloadTimelines(ofKind: kind.rawValue) }
            } catch {
                Logger(subsystem: "com.semono.app", category: "widget")
                    .error("Unable to save widget history: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
