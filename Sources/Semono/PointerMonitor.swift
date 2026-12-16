import AppKit

/// Click-through windows cannot rely on tracking areas. Share one position
/// read, with the faster corner animation cadence only during movement.
@MainActor
final class PointerMonitor {
    static let shared = PointerMonitor()
    var hud: ((NSPoint) -> Void)? { didSet { updateTimer() } }
    var corners: ((NSPoint) -> Void)? { didSet { updateTimer() } }

    private var timer: Timer?
    private var lastPoint: NSPoint?
    private var fastUntil: TimeInterval = 0

    private func updateTimer() {
        guard hud != nil || corners != nil else {
            timer?.invalidate()
            timer = nil
            lastPoint = nil
            return
        }
        let fast = corners != nil && ProcessInfo.processInfo.systemUptime < fastUntil
        let interval = fast ? 1.0 / 30 : 0.1
        guard timer?.timeInterval != interval else { return }
        timer?.invalidate()
        let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        next.tolerance = interval * 0.15
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func tick() {
        let point = NSEvent.mouseLocation
        if lastPoint != point {
            lastPoint = point
            fastUntil = ProcessInfo.processInfo.systemUptime + 0.3
            hud?(point)
            corners?(point)
        }
        if corners != nil { updateTimer() }
    }
}
