import AppKit
import SwiftUI

@MainActor
final class HUDWindowController: NSObject {
    private let metrics: SamplingCoordinator
    private(set) var isDisplayed = false
    var onVisibilityChange: (() -> Void)?

    init(metrics: SamplingCoordinator) {
        self.metrics = metrics
    }

    private var window: NSWindow?
    private var hudWindowDelegate: WindowDelegate?
    private var isHUDPointerHidden = false
    private var saveSizeTimer: Timer?
    private var reanchorTimer: Timer?
    /// Guards the resize -> re-anchor -> resize cycle while SwiftUI lays the
    /// HUD out for a new set of columns or font scale.
    private var isRepositioning = false
    private var lastShowHUD: Bool?
    private var lastHUDCorner: String?
    private var lastHUDHorizontalMargin: Double?
    private var lastHUDVerticalMargin: Double?

    /// Debounce for persisting the HUD size after auto-resize ends.
    private static let sizeSaveDebounce: TimeInterval = 0.5
    /// Delay before the first size save/re-anchor so the initial auto-size
    /// settles.
    private static let initialFrameSaveDelay: TimeInterval = 0.1
    /// Hide the HUD before the pointer reaches it, and keep it hidden until the
    /// pointer has clearly moved away to avoid flicker at the boundary.
    private static let hudHideDistance: CGFloat = 24
    private static let hudRestoreDistance: CGFloat = 48

    func start() {
        showHUD()
        startSpaceObservation()
        settingsDidChange()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParamsChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    func stop() {
        onVisibilityChange = nil
        PointerMonitor.shared.hud = nil
        NotificationCenter.default.removeObserver(self)
        stopSpaceObservation()
        saveSizeTimer?.invalidate()
        saveSizeTimer = nil
        reanchorTimer?.invalidate()
        reanchorTimer = nil
    }

    @objc private func screenParamsChanged() {
        reposition()
        // Displays appearing or disappearing can move the HUD between Spaces.
        refreshOverlay()
    }

    // MARK: - Full-screen Spaces

    /// The overlay's Space policy. macOS puts every full-screen app in a Space
    /// of its own, and the "show in fullscreen" setting decides whether the HUD
    /// is allowed there — see `OverlaySpacePolicy`, where the membership, and
    /// with it the visibility on any given desktop, is left to the window
    /// server. All this class does is install the membership and then observe
    /// its consequence: whether the HUD is on the Space the user is looking at.
    private var spaceObservers: [NSObjectProtocol] = []
    /// The setting last installed on the window, so unrelated defaults writes
    /// (window size saves, slider changes, …) cannot re-order the overlay.
    private var appliedShowInFullscreen: Bool?
    /// Re-reads the state once a membership swap has settled.
    private var membershipSettle: Task<Void, Never>?

    /// Watches the user moving between Spaces — that is what decides whether
    /// the HUD is on screen, and with it whether sampling runs at all.
    private func startSpaceObservation() {
        let workspace = NSWorkspace.shared.notificationCenter
        spaceObservers = [
            workspace.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshOverlay() }
            },
            workspace.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.refreshOverlay() }
            },
        ]
        refreshOverlay()
    }

    /// Applies a pending setting change and re-reads the resulting state.
    ///
    /// Writes made by this process are announced (`UserDefaults` posts its
    /// change notification), which is how the Settings toggle takes effect at
    /// once. Writes made by *another* process — a `defaults write`, say, or a
    /// preferences sync — are not announced to this one, so the Space
    /// notifications re-read the setting as well; the membership is only
    /// touched when the value actually differs, so this costs a comparison.
    private func refreshOverlay() {
        syncOverlayMembership()
        applyHUDFrameIfChanged()
        syncHUDPointerMonitoring()
        updateOverlayState()
    }

    private func stopSpaceObservation() {
        let workspace = NSWorkspace.shared.notificationCenter
        for observer in spaceObservers { workspace.removeObserver(observer) }
        spaceObservers.removeAll()
        membershipSettle?.cancel()
        membershipSettle = nil
    }

    func settingsDidChange() {
        let show = SettingsStore.shared.showHUD
        let showChanged = show != lastShowHUD
        lastShowHUD = show
        syncOverlayMembership()
        applyHUDFrameIfChanged()
        if showChanged, show { reposition() }
        syncHUDPointerMonitoring()
        updateOverlayState()
    }

    /// Repositions the HUD when a corner or margin setting changes (including
    /// a reset or a write from another process), without reacting to unrelated
    /// defaults writes such as a font or opacity slider.
    private func applyHUDFrameIfChanged() {
        let store = SettingsStore.shared
        let changed = store.hudCorner != lastHUDCorner
            || store.hudMarginHorizontal != lastHUDHorizontalMargin
            || store.hudMarginVertical != lastHUDVerticalMargin
        guard changed else { return }
        lastHUDCorner = store.hudCorner
        lastHUDHorizontalMargin = store.hudMarginHorizontal
        lastHUDVerticalMargin = store.hudMarginVertical
        reposition()
    }

    /// Installs the setting on the live window. A collection-behaviour change
    /// only takes effect for the Space the user is on when the window is
    /// re-ordered along with it, so the swap is: order out, change membership,
    /// order back in where the window now belongs.
    ///
    /// Ordering it front *regardless* of where it belongs is what strands a
    /// window outside every desktop Space, so the HUD is only brought back when
    /// it belongs on the active Space — after a swap to "off" while the user is
    /// inside a full-screen Space that means staying out, which is the intended
    /// result anyway.
    private func syncOverlayMembership() {
        guard let w = window else { return }
        let show = SettingsStore.shared.showInFullscreen
        guard show != appliedShowInFullscreen else { return }
        appliedShowInFullscreen = show

        w.orderOut(nil)
        w.collectionBehavior = OverlaySpacePolicy.collectionBehavior(showInFullscreen: show)
        if SettingsStore.shared.showHUD, !isHUDPointerHidden, show || w.isOnActiveSpace {
            w.orderFrontRegardless()
        }

        // `isOnActiveSpace` can still describe the previous membership for a
        // moment, so the state is read once more after the swap settles.
        membershipSettle?.cancel()
        membershipSettle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.refreshOverlay()
        }
        updateOverlayState()
    }

    private func updateOverlayState() {
        guard let w = window else { return }

        let showHUD = SettingsStore.shared.showHUD && !isHUDPointerHidden
        if showHUD {
            // A swap that leaves the HUD ordered out although it belongs on the
            // active Space would keep it hidden until the next Space change;
            // order it back in. (With the overlay off inside a full-screen Space
            // the window does not belong there, so this stays quiet.)
            if !w.isVisible, w.isOnActiveSpace {
                w.orderFrontRegardless()
            }
        } else if w.isVisible {
            w.orderOut(nil)
        }

        let hudVisible = showHUD && OverlaySpacePolicy.isDisplayed(w)
        guard isDisplayed != hudVisible else { return }
        isDisplayed = hudVisible
        onVisibilityChange?()
    }

    private func syncHUDPointerMonitoring() {
        let enabled = SettingsStore.shared.showHUD && SettingsStore.shared.hideHUDNearPointer
        // While ordered out by proximity, keep watching for the pointer to
        // leave even if AppKit no longer reports the window on this Space.
        guard enabled, isHUDPointerHidden || window?.isOnActiveSpace == true else {
            PointerMonitor.shared.hud = nil
            isHUDPointerHidden = false
            return
        }
        if PointerMonitor.shared.hud == nil {
            PointerMonitor.shared.hud = { [weak self] point in self?.updateHUDPointerState(at: point) }
        }
        updateHUDPointerState(at: NSEvent.mouseLocation)
    }

    private func updateHUDPointerState(at point: NSPoint) {
        guard let window else { return }
        let frame = window.frame
        let dx = max(0, max(frame.minX - point.x, point.x - frame.maxX))
        let dy = max(0, max(frame.minY - point.y, point.y - frame.maxY))
        let distance = sqrt(dx * dx + dy * dy)
        let threshold = isHUDPointerHidden
            ? Self.hudRestoreDistance
            : Self.hudHideDistance
        let shouldHide = distance <= threshold
        guard shouldHide != isHUDPointerHidden else { return }

        isHUDPointerHidden = shouldHide
        updateOverlayState()
    }

    // MARK: - HUD Window

    /// The screen the user is most likely looking at: the one hosting the
    /// key window, else the one under the pointer, else the first screen.
    private var preferredScreen: NSScreen? {
        if let keyScreen = NSApp.keyWindow?.screen { return keyScreen }
        let mouse = NSEvent.mouseLocation
        if let mouseScreen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return mouseScreen
        }
        return NSScreen.screens.first
    }

    private func showHUD() {
        guard let screen = preferredScreen else { return }
        let frame = hudFrame(for: screen)

        let w = NSWindow(
            contentRect: frame,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.animationBehavior = .none
        // The HUD is a passive readout: every click passes through it.
        w.ignoresMouseEvents = true
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        // The membership is set at creation from the current setting, which is
        // what makes a launch while the user sits in a full-screen Space
        // correct from the first frame — with the overlay off the HUD never
        // appears there at all, rather than appearing and being ordered away.
        w.collectionBehavior = OverlaySpacePolicy.collectionBehavior(
            showInFullscreen: SettingsStore.shared.showInFullscreen
        )
        appliedShowInFullscreen = SettingsStore.shared.showInFullscreen
        w.isReleasedWhenClosed = false

        let hosting = NSHostingView(rootView: HUDView(coordinator: metrics))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        w.contentView = hosting

        let delegate = WindowDelegate(
            onResize: { [weak self, weak w] in
                self?.scheduleSizeSave(w)
                self?.reposition()
                self?.scheduleReanchor()
            }
        )
        hudWindowDelegate = delegate
        w.delegate = delegate

        // orderFrontRegardless rather than makeKeyAndOrderFront: a borderless
        // window never becomes key, and showing the HUD over a full-screen app
        // must not pull focus away from it. A launch with the HUD switched off
        // creates the window without showing it.
        if SettingsStore.shared.showHUD {
            w.orderFrontRegardless()
        }
        window = w
        updateOverlayState()

        DispatchQueue.main.asyncAfter(deadline: .now() + Self.initialFrameSaveDelay) { [weak self, weak w] in
            self?.saveSize(w)
            self?.reposition()
        }
    }

    /// Snaps the HUD to the selected corner of the screen it is on. The
    /// persisted setting is the single source of truth for launch, corner
    /// changes and content-driven resizes.
    private func reposition() {
        guard let w = window, !isRepositioning else { return }
        let screen = w.screen ?? preferredScreen
        guard let screen else { return }
        // Use the live window size, not the debounced saved size: a
        // right-anchored HUD must keep its right edge fixed while SwiftUI
        // grows it for new columns or a larger font.
        let target = hudFrame(for: screen, size: w.frame.size)
        guard w.frame != target else { return }
        isRepositioning = true
        w.setFrame(target, display: true, animate: false)
        isRepositioning = false
    }

    /// Re-anchors after SwiftUI changes the window's content size. Debounced
    /// so a layout pass does not repeatedly move the window.
    private func scheduleReanchor() {
        reanchorTimer?.invalidate()
        reanchorTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.reposition() }
        }
    }

    private func scheduleSizeSave(_ w: NSWindow?) {
        saveSizeTimer?.invalidate()
        saveSizeTimer = Timer.scheduledTimer(withTimeInterval: Self.sizeSaveDebounce, repeats: false) { [weak self, weak w] _ in
            guard let self, let w else { return }
            Task { @MainActor in self.saveSize(w) }
        }
    }

    private func saveSize(_ w: NSWindow?) {
        guard let w else { return }
        let size = w.frame.size
        let settings = SettingsStore.shared
        if settings.hudWidth != size.width { settings.hudWidth = size.width }
        if settings.hudHeight != size.height { settings.hudHeight = size.height }
    }

    /// The corner is the persisted position; the saved size is only a hint for
    /// the first layout, then the window auto-sizes to its SwiftUI content.
    private func hudFrame(for screen: NSScreen) -> NSRect {
        let store = SettingsStore.shared
        let size: CGSize
        if store.hudWidth > 0, store.hudHeight > 0 {
            size = CGSize(width: store.hudWidth, height: store.hudHeight)
        } else {
            size = HUDFrame.defaultSize
        }
        return hudFrame(for: screen, size: size)
    }

    private func hudFrame(for screen: NSScreen, size: CGSize) -> NSRect {
        let store = SettingsStore.shared
        let position = HUDPosition(rawValue: store.hudCorner) ?? .bottomLeft
        return position.frame(
            for: size,
            screenFrame: screen.frame,
            topEdge: screen.visibleFrame.maxY,
            horizontalMargin: CGFloat(store.hudMarginHorizontal),
            verticalMargin: CGFloat(store.hudMarginVertical)
        )
    }

}

// MARK: - Window Delegate

private final class WindowDelegate: NSObject, NSWindowDelegate {
    let onResize: (() -> Void)?

    init(onResize: (() -> Void)? = nil) {
        self.onResize = onResize
    }

    func windowDidResize(_ notification: Notification) { onResize?() }
}
