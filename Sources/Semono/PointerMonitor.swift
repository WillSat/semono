import AppKit

/// The HUD and the screen-corner masks are click-through. While idle, listen
/// only for the first pointer movement. During a burst, sample the latest
/// position at a bounded rate instead of handling every high-DPI mouse event.
@MainActor
final class PointerMonitor {
    static let shared = PointerMonitor()
    var hud: ((NSPoint) -> Void)? { didSet { configure() } }
    var corners: ((NSPoint) -> Void)? { didSet { configure() } }

    static let interval: TimeInterval = 0.1
    var suspended = false {
        didSet {
            configure()
            if !suspended, hud != nil || corners != nil {
                tick(fallback: false)
            }
        }
    }

    private var global: Any?
    private var local: Any?
    private var timer: Timer?
    private var lastPoint: NSPoint?
    private var lastMove = ContinuousClock.now
    private var pending = false

    private func configure() {
        guard !suspended, hud != nil || corners != nil else {
            stopListening()
            timer?.invalidate()
            timer = nil
            lastPoint = nil
            return
        }
        if timer == nil && global == nil && local == nil { listen() }
    }

    private func listen() {
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.movementBegan() }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.movementBegan() }
            return event
        }
        // If event monitoring is unavailable, preserve hover behavior.
        if global == nil || local == nil {
            stopListening()
            startTimer(fallback: true)
        }
    }

    private func stopListening() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
    }

    private func movementBegan() {
        guard !pending else { return }
        pending = true
        // Remove monitors outside their own callbacks.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            pending = false
            guard global != nil || local != nil else { return }
            stopListening()
            lastMove = .now
            startTimer(fallback: false)
            tick(fallback: false)
        }
    }

    private func startTimer(fallback: Bool) {
        let interval = Self.interval
        let next = Timer(fire: Date(timeIntervalSinceNow: interval), interval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(fallback: fallback) }
        }
        next.tolerance = interval * 0.15
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func tick(fallback: Bool) {
        let point = NSEvent.mouseLocation
        if lastPoint != point {
            lastPoint = point
            lastMove = .now
            hud?(point)
            corners?(point)
        } else if !fallback && lastMove.duration(to: .now) >= .milliseconds(200) {
            timer?.invalidate()
            timer = nil
            configure()
        }
    }
}
