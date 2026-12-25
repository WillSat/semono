import AppKit
import SwiftUI

/// Routes window requests from the AppKit menu bar into the SwiftUI scene
/// system.
@MainActor
enum WindowRouter {
    static var openSettings: (() -> Void)?
    static var openDeviceInfo: (() -> Void)?
    static var openMonitor: (() -> Void)?
    static var openTools: (() -> Void)?
    static var openGuide: (() -> Void)?
    static var openAbout: (() -> Void)?

    static func register(openWindow: OpenWindowAction) {
        openSettings = {
            openWindow(id: "settings")
            WindowFronting.bringToFront(.settings)
        }
        openDeviceInfo = {
            openWindow(id: "device-info")
            WindowFronting.bringToFront(.deviceInfo)
        }
        openMonitor = {
            openWindow(id: "monitor")
            WindowFronting.bringToFront(.monitor)
        }
        openTools = {
            openWindow(id: "tools")
            WindowFronting.bringToFront(.tools)
        }
        openGuide = {
            openWindow(id: "guide")
            WindowFronting.bringToFront(.guide)
        }
        openAbout = {
            openWindow(id: "about")
            WindowFronting.bringToFront(.about)
        }
    }
}

private struct SemonoCommands: Commands {
    @ObservedObject private var locale = LocaleManager.shared

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(locale.localized("About Semono")) { WindowRouter.openAbout?() }
        }
        CommandGroup(replacing: .appSettings) {
            Button(locale.localized("Settings...")) {
                SettingsStore.shared.syncLoginItemState()
                WindowRouter.openSettings?()
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// Native SwiftUI scene for the settings window: macOS 26/27 chrome, a native
/// toolbar, and the System Settings look.
///
/// Note: the `Settings` scene doesn't present for LSUIElement (menu-bar-only)
/// apps, so settings is a regular `Window` scene.
@main
struct SemonoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        // `body` can be re-evaluated; registration just rewrites the same
        // closure, so the repeat is harmless.
        let _ = WindowRouter.register(openWindow: openWindow)

        Window("Semono Settings", id: "settings") {
            SettingsView()
        }
        .commands { SemonoCommands() }
        .defaultSize(width: 900, height: 640)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("Device Information", id: "device-info") {
            DeviceInfoView()
        }
        .defaultSize(width: 1080, height: 720)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("Data Monitor & Statistics", id: "monitor") {
            MonitorView(coordinator: appDelegate.metrics, history: appDelegate.metrics.history)
                .onOpenURL { url in
                    guard url.scheme == "semono", url.host == "monitor" else { return }
                    DispatchQueue.main.async { WindowFronting.bringToFront(.monitor) }
                }
        }
        // Let SwiftUI route the widget URL to this scene instead of opening
        // the first window (Settings) before an AppKit delegate receives it.
        .handlesExternalEvents(matching: ["monitor"])
        .defaultSize(width: 1040, height: 810)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("Screen Corners", id: "tools") {
            ToolsView()
        }
        .defaultSize(width: 650, height: 480)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("User Guide", id: "guide") {
            UserGuideView()
        }
        .defaultSize(width: 820, height: 720)
        .windowResizability(.contentMinSize)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)

        Window("About Semono", id: "about") {
            AboutView()
        }
        .defaultSize(width: 520, height: 400)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unified)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.suppressed)
    }
}
