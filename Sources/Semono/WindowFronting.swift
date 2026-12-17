import AppKit
import SwiftUI

enum SemonoWindow {
    case settings
    case deviceInfo
    case monitor
    case tools
    case guide
    case about
}

/// Weak references to the SwiftUI scene windows. The NSViewRepresentable below
/// registers the window as soon as it is attached; overriding
/// `NSWindow.identifier` would interfere with SwiftUI's own scene bookkeeping.
@MainActor
enum WindowRegistry {
    static weak var settings: NSWindow?
    static weak var deviceInfo: NSWindow?
    static weak var monitor: NSWindow?
    static weak var tools: NSWindow?
    static weak var guide: NSWindow?
    static weak var about: NSWindow?

    static var settingsWindow: NSWindow? { settings }
    static var deviceInfoWindow: NSWindow? { deviceInfo }
    static var toolsWindow: NSWindow? { tools }
    static var guideWindow: NSWindow? { guide }
    static var aboutWindow: NSWindow? { about }
}

/// Only registered SwiftUI scenes participate. Minimized and hidden windows
/// remain open. The HUD, menu bar, corner masks and panels never register.
@MainActor
final class WindowActivation: NSObject {
    static let shared = WindowActivation { policy in
        guard NSApp.activationPolicy() != policy else { return }
        if NSApp.setActivationPolicy(policy), policy == .regular {
            NSApp.activate()
        }
    }

    private let registered = NSHashTable<NSWindow>.weakObjects()
    private let opened = NSHashTable<NSWindow>.weakObjects()
    private let changePolicy: (NSApplication.ActivationPolicy) -> Void

    init(changePolicy: @escaping (NSApplication.ActivationPolicy) -> Void) {
        self.changePolicy = changePolicy
    }

    func register(_ window: NSWindow) {
        guard !registered.contains(window) else { return }
        registered.add(window)
        let center = NotificationCenter.default
        // SwiftUI can reuse a closed Window scene on the next open.
        center.addObserver(self, selector: #selector(becameKey),
                           name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(closing),
                           name: NSWindow.willCloseNotification, object: window)
        if window.isVisible || window.isMiniaturized { markOpen(window) }
    }

    func show(_ window: NSWindow) {
        register(window)
        markOpen(window)
    }

    private func markOpen(_ window: NSWindow) {
        guard !opened.contains(window) else { return }
        opened.add(window)
        if opened.count == 1 { changePolicy(.regular) }
    }

    @objc private func becameKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        markOpen(window)
    }

    @objc private func closing(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, opened.contains(window) else { return }
        opened.remove(window)
        guard opened.count == 0 else { return }
        // Let AppKit finish the close and any simultaneous window handoff.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.opened.count == 0 else { return }
            self.changePolicy(.accessory)
        }
    }
}

struct WindowRegistration: NSViewRepresentable {
    let window: SemonoWindow

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        register(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        register(nsView)
    }

    private func register(_ view: NSView) {
        DispatchQueue.main.async {
            guard let scene = view.window else { return }
            WindowActivation.shared.register(scene)
            switch window {
            case .settings: WindowRegistry.settings = scene
            case .deviceInfo: WindowRegistry.deviceInfo = scene
            case .monitor: WindowRegistry.monitor = scene
            case .tools: WindowRegistry.tools = scene
            case .guide: WindowRegistry.guide = scene
            case .about: WindowRegistry.about = scene
            }
        }
    }
}

/// Brings a SwiftUI scene window to the front from an LSUIElement app.
///
/// Activation alone does not raise a newly created window in an accessory app.
/// The window is ordered front regardless (so it cannot stay behind another
/// app's windows) and then made key. The window may not exist on the very
/// first open, hence the short retries.
@MainActor
enum WindowFronting {
    static func bringToFront(_ window: SemonoWindow) {
        NSApp.activate()
        _ = NSRunningApplication.current.activate(options: [.activateAllWindows])
        if raise(window) { return }

        Task { @MainActor in
            for delay in [80, 160, 300, 500] {
                try? await Task.sleep(for: .milliseconds(delay))
                if raise(window) { return }
            }
        }
    }

    @discardableResult
    private static func raise(_ window: SemonoWindow) -> Bool {
        let registered: NSWindow?
        switch window {
        case .settings: registered = WindowRegistry.settingsWindow
        case .deviceInfo: registered = WindowRegistry.deviceInfoWindow
        case .monitor: registered = WindowRegistry.monitor
        case .tools: registered = WindowRegistry.toolsWindow
        case .guide: registered = WindowRegistry.guideWindow
        case .about: registered = WindowRegistry.aboutWindow
        }
        let target = registered ?? NSApp.windows.first { candidate in
            titles(for: window).contains(candidate.title)
        }
        guard let target else { return false }
        WindowActivation.shared.show(target)
        if target.isMiniaturized { target.deminiaturize(nil) }
        target.orderFrontRegardless()
        target.makeKeyAndOrderFront(nil)
        return true
    }

    /// Fallback when the registration view has not attached yet. The window
    /// title is set by the scene's navigation title.
    private static func titles(for window: SemonoWindow) -> [String] {
        switch window {
        case .settings: ["Semono Settings", "Semono 设置"]
        case .deviceInfo: ["Device Information", "设备信息"]
        case .tools:
            [LocaleManager.shared.localized("Screen Corners"), "Screen Corners"]
        case .monitor: [LocaleManager.shared.localized("Data Monitor & Statistics"), "Data Monitor & Statistics"]
        case .guide:
            [LocaleManager.shared.localized("User Guide"), "User Guide", "使用说明"]
        case .about:
            [LocaleManager.shared.localized("About Semono"), "About Semono", "关于 Semono"]
        }
    }
}
