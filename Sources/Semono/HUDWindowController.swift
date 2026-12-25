import AppKit
import Combine

struct DisplaySelection {
    let saved: Set<String>

    init(_ raw: String) {
        saved = Set(raw.split(separator: ",").map(String.init))
    }

    func targets(connected: [String], following: Bool, pointer: String?) -> Set<String> {
        if following, let pointer, connected.contains(pointer) { return [pointer] }
        if !following && !saved.isEmpty { return saved.intersection(connected) }
        return Set(connected.prefix(1))
    }

    func toggling(_ id: String, connected: [String]) -> String {
        var ids = saved.isEmpty ? Set(connected.prefix(1)) : saved
        if ids.contains(id) {
            if ids.intersection(connected).count > 1 { ids.remove(id) }
        } else {
            ids.insert(id)
        }
        return ids.sorted().joined(separator: ",")
    }
}

enum HUDProximity {
    static func shouldHide(pointer: CGPoint, screen: CGRect, hud: CGRect, wasHidden: Bool) -> Bool {
        // A pointer on a neighboring display can be only one point away.
        guard screen.contains(pointer) else { return false }
        let dx = max(0, max(hud.minX - pointer.x, pointer.x - hud.maxX))
        let dy = max(0, max(hud.minY - pointer.y, pointer.y - hud.maxY))
        return hypot(dx, dy) <= (wasHidden ? 48 : 24)
    }
}

extension NSScreen {
    var semonoID: String {
        let id = (deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
            return CFUUIDCreateString(nil, uuid) as String
        }
        return "display-\(id)"
    }
}

@MainActor
final class HUDWindowController {
    private let metrics: SamplingCoordinator
    private(set) var isDisplayed = false
    var onVisibilityChange: (() -> Void)?
    private var overlays: [String: HUDOverlay] = [:]
    private var observations = Set<AnyCancellable>()
    private var membershipSettle: Task<Void, Never>?
    private var frames: [(id: String, frame: NSRect)] = []
    private var following = false
    private var hideNear = false

    init(metrics: SamplingCoordinator) { self.metrics = metrics }

    func start() {
        metrics.$snapshot.sink { [weak self] sample in
            guard let self, isDisplayed else { return }
            for overlay in overlays.values where overlay.visible { overlay.view.update(sample) }
        }.store(in: &observations)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)
            .merge(with: workspace.publisher(for: NSWorkspace.didActivateApplicationNotification),
                   NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.settingsDidChange() }
            .store(in: &observations)
        settingsDidChange()
    }

    func stop() {
        onVisibilityChange = nil
        PointerMonitor.shared.hud = nil
        observations.removeAll()
        membershipSettle?.cancel()
        for overlay in overlays.values { overlay.window.orderOut(nil) }
        overlays.removeAll()
        isDisplayed = false
    }

    func settingsDidChange() {
        let store = SettingsStore.shared
        let screens = NSScreen.screens
        frames = screens.map { ($0.semonoID, $0.frame) }
        let point = NSEvent.mouseLocation
        following = store.followPointer && screens.count > 1
        hideNear = store.hideHUDNearPointer
        let selected = DisplaySelection(store.hudDisplays).targets(
            connected: frames.map(\.id), following: store.followPointer, pointer: screenID(at: point))
        let targets: Set<String> = store.showHUD ? selected : []
        for id in overlays.keys where !targets.contains(id) {
            overlays.removeValue(forKey: id)?.window.orderOut(nil)
        }
        let style = HUDStyle.current()
        var changed = false
        for (screen, entry) in zip(screens, frames) where targets.contains(entry.id) {
            let position = HUDPosition(rawValue: store.hudCorner) ?? .bottomRight
            let frame = position.frame(for: style.size, screenFrame: screen.frame,
                                       topEdge: screen.visibleFrame.maxY,
                                       horizontalMargin: store.hudMarginHorizontal,
                                       verticalMargin: store.hudMarginVertical)
            let overlay = overlays[entry.id] ?? HUDOverlay(frame: frame, style: style)
            overlays[entry.id] = overlay
            overlay.screenFrame = entry.frame
            overlay.view.configure(style)
            if overlay.window.frame != frame {
                overlay.window.setFrame(frame, display: true, animate: false)
            }
            let behavior = OverlaySpacePolicy.collectionBehavior(showInFullscreen: store.showInFullscreen)
            if overlay.window.collectionBehavior != behavior {
                overlay.window.orderOut(nil)
                overlay.window.collectionBehavior = behavior
                changed = true
            }
            overlay.update(point: point, hideNear: hideNear, sample: metrics.snapshot)
        }
        if changed {
            membershipSettle?.cancel()
            membershipSettle = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.settingsDidChange()
            }
        }
        if store.showHUD && (following || (hideNear && !overlays.isEmpty)) {
            if PointerMonitor.shared.hud == nil {
                PointerMonitor.shared.hud = { [weak self] in self?.pointerMoved($0) }
            }
        } else {
            PointerMonitor.shared.hud = nil
        }
        updateVisibility()
    }

    private func screenID(at point: NSPoint) -> String? {
        frames.first { NSMouseInRect(point, $0.frame, false) }?.id
    }

    private func pointerMoved(_ point: NSPoint) {
        if following, let id = screenID(at: point), overlays[id] == nil {
            settingsDidChange()
        } else if hideNear {
            for overlay in overlays.values {
                overlay.update(point: point, hideNear: true, sample: metrics.snapshot)
            }
            updateVisibility()
        }
    }

    private func updateVisibility() {
        let any = overlays.values.contains(where: \.visible)
        guard any != isDisplayed else { return }
        isDisplayed = any
        onVisibilityChange?()
    }
}

@MainActor
private final class HUDOverlay {
    let window: NSWindow
    let view: HUDView
    var screenFrame = CGRect.zero
    private(set) var visible = false
    private var hidden = false
    private var firstOrder = true

    init(frame: NSRect, style: HUDStyle) {
        window = NSWindow(contentRect: frame, styleMask: [.borderless, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.animationBehavior = .none
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.isReleasedWhenClosed = false
        view = HUDView(style: style)
        window.contentView = view
    }

    func update(point: NSPoint, hideNear: Bool, sample: Sampler.Sample) {
        let wasHidden = hidden
        hidden = hideNear && HUDProximity.shouldHide(pointer: point, screen: screenFrame,
                                                      hud: window.frame, wasHidden: wasHidden)
        if hidden {
            if window.isVisible { window.orderOut(nil) }
        } else if !window.isVisible && (firstOrder || wasHidden || window.isOnActiveSpace || window.collectionBehavior.contains(.fullScreenAuxiliary)) {
            // An unordered window may have no Space yet. Let the installed
            // collection behavior decide its membership on the first order.
            firstOrder = false
            window.orderFrontRegardless()
        }
        let now = !hidden && OverlaySpacePolicy.isDisplayed(window)
        if now && !visible { view.update(sample) }
        visible = now
    }
}
