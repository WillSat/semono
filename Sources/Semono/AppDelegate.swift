import AppKit
import SwiftUI
import WidgetSupport
import WidgetKit
import Combine
import os

/// A login item can start during DarkWake, after the display sleep notification.
/// Probe on launch and system wake only, never on the sampling timer.
struct SamplingSleepState {
    private let hasAwakeDisplay: () -> Bool
    private var screensAsleep: Bool
    private var systemAsleep = false
    var suspended: Bool { screensAsleep || systemAsleep }

    init(hasAwakeDisplay: @escaping () -> Bool = DisplayState.displayIsAwake) {
        self.hasAwakeDisplay = hasAwakeDisplay
        screensAsleep = !hasAwakeDisplay()
    }

    mutating func receive(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.screensDidSleepNotification: screensAsleep = true
        case NSWorkspace.screensDidWakeNotification: screensAsleep = false
        case NSWorkspace.willSleepNotification: systemAsleep = true
        case NSWorkspace.didWakeNotification:
            systemAsleep = false
            screensAsleep = !hasAwakeDisplay()
        default: break
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let alerts = SystemAlerts()
    private let widgetRecorder = WidgetRecorder()
    let metrics = SamplingCoordinator()
    private lazy var hud = HUDWindowController(metrics: metrics)
    private lazy var statusBar = StatusBarController(metrics: metrics)
    private var cancellables = Set<AnyCancellable>()
    private lazy var sleepState = SamplingSleepState()
    private var wakeObservers: [NSObjectProtocol] = []
    private static let firstRunGuideKey = "hasShownFirstRunGuide"

    func applicationDidFinishLaunching(_ aNotification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        #if DEBUG
        // Screenshot/behaviour hooks for development builds only.
        if let raw = ProcessInfo.processInfo.environment["SEMONO_STATUS_BAR_METRIC"],
           StatusBarMetric(rawValue: raw) != nil {
            SettingsStore.shared.statusBarMetric = raw
        }
        if let raw = ProcessInfo.processInfo.environment["SEMONO_SHOW_HUD"] {
            SettingsStore.shared.showHUD = raw != "0"
        }
        #endif

        pruneLegacyDefaults()
        registerFont()
        alerts.configure()
        syncHistoryPreference()
        widgetRecorder?.setLanguage(SettingsStore.shared.appLanguage)
        metrics.onMemorySample = { [weak self] in self?.widgetRecorder?.record($0, at: $1) }
        metrics.onPowerSample = { [weak self] in self?.alerts.observePower($0, interval: $1) }
        metrics.onMonitorChange = { [weak self] in self?.updateSampling() }
        statusBar.onOpenSettings = { SettingsStore.shared.syncLoginItemState() }
        statusBar.start()
        startWakeObservation()
        statusBar.onVisibilityChange = { [weak self] in self?.updateSampling() }
        ScreenCornerOverlayController.shared.start()
        hud.onVisibilityChange = { [weak self] in self?.updateSampling() }
        hud.start()
        updateSampling()
        SettingsStore.shared.syncLoginItemState()
        showFirstRunGuideIfNeeded()
        observeSettings()

        #if DEBUG
        // Screenshot-automation hooks. Debug builds only, so they can never
        // leak into a shipped bundle.
        if CommandLine.arguments.contains("--open-windows") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                NSApp.activate()
                WindowRouter.openSettings?()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
                NSApp.terminate(nil)
            }
        }
        if CommandLine.arguments.contains("--open-device-info") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.activate()
                WindowRouter.openDeviceInfo?()
            }
        }
        if CommandLine.arguments.contains("--open-monitor") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                NSApp.activate()
                WindowRouter.openMonitor?()
            }
        }
        if CommandLine.arguments.contains("--open-tools") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.activate()
                WindowRouter.openTools?()
            }
        }
        if CommandLine.arguments.contains("--open-guide") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.activate()
                WindowRouter.openGuide?()
            }
        }
        if CommandLine.arguments.contains("--open-about") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                NSApp.activate()
                WindowRouter.openAbout?()
            }
        }

        if CommandLine.arguments.contains("--open-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let view = self.statusBar.menubarView, let menu = view.menu else { return }
                NSApp.activate()
                menu.appearance = MenubarContentView.systemMenuAppearance()
                menu.popUp(
                    positioning: nil,
                    at: NSPoint(x: 0, y: view.bounds.height + 5),
                    in: view
                )
            }
        }
        #endif
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        statusBar.confirmTermination()
    }

    func applicationWillTerminate(_ aNotification: Notification) {
        cancellables.removeAll()
        stopWakeObservation()
        hud.stop()
        alerts.stop()
        statusBar.stop()
        metrics.stop()
        metrics.history.finish()
        widgetRecorder?.flush(wait: true)
    }

    /// Removes preference keys left behind by features that no longer exist
    /// (adaptive sleep, pre-1.5 window keys), so the preferences file stays
    /// tidy across upgrades.
    private func pruneLegacyDefaults() {
        let legacyKeys = [
            "refreshCustomSeconds", "adaptiveSleep", "sleepSensitivity", "sleepHysteresis", "sleepInterval",
            "hideInFullscreen",
        ]
        for key in legacyKeys {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // System and display sleep can overlap. A background system wake
    // must not resume the HUD while the screens are still off.
    private func startWakeObservation() {
        let center = NSWorkspace.shared.notificationCenter
        let events = [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                      NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification]
        wakeObservers = events.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.sleepState.receive(name)
                    self?.applySleepState()
                }
            }
        }
        applySleepState()
    }

    private func applySleepState() {
        let suspended = sleepState.suspended
        guard suspended != metrics.suspended else { return }
        statusBar.lidReminders.setSuspended(suspended)
        PointerMonitor.shared.suspended = suspended
        statusBar.menubarView?.suspended = suspended
        if suspended {
            metrics.setSuspended(true)
            metrics.history.flush()
            widgetRecorder?.flush()
        }
        // Resolve current demand while paused so wake produces just one sample.
        updateSampling()
        if !suspended { metrics.setSuspended(false) }
    }

    private func stopWakeObservation() {
        let center = NSWorkspace.shared.notificationCenter
        for observer in wakeObservers { center.removeObserver(observer) }
        wakeObservers.removeAll()
    }

    // The archive survives opt-out. Share only the enabled bit, never the app preferences.
    private var historyPreference: Bool?

    private func syncHistoryPreference() {
        let enabled = SettingsStore.shared.saveMonitorHistory
        guard historyPreference != enabled else { return }
        metrics.history.setPersistence(enabled)
        let folder = URL.applicationSupportDirectory.appending(path: "com.semono.app")
        let marker = folder.appending(path: WidgetMemoryArchive.marker)
        do {
            if enabled {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data().write(to: marker, options: .atomic)
            } else if FileManager.default.fileExists(atPath: marker.path) {
                try FileManager.default.removeItem(at: marker)
            }
            historyPreference = enabled
            for kind in [WidgetKind.memory, .combined] {
                WidgetCenter.shared.reloadTimelines(ofKind: kind.rawValue)
            }
        } catch {
            Logger(subsystem: "com.semono.app", category: "history").error("Cannot update widget history preference: \(error)")
        }
    }

    private func observeSettings() {
        NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { _ in WidgetCenter.shared.reloadAllTimelines() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.settingsDidChange() }
            .store(in: &cancellables)
    }

    /// The one path through which a defaults write reaches the live window,
    /// the status item and the sampling loop.
    private func settingsDidChange() {
        syncHistoryPreference()
        widgetRecorder?.setLanguage(SettingsStore.shared.appLanguage)
        alerts.configure()
        statusBar.settingsDidChange()
        hud.settingsDidChange()
        updateSampling()
    }

    private func updateSampling() {
        let demand = SamplingDemand.current()
        let visible = hud.isDisplayed
        let needsProbe = !sleepState.suspended &&
            StatusBarVisibility.affectsSampling(hudVisible: visible, demand: demand,
                                                monitorVisible: metrics.monitorVisible)
        let barVisible = statusBar.visibilityForSampling(needsProbe: needsProbe)
        metrics.configure(
            scope: .resolve(hudVisible: visible, statusBarVisible: barVisible),
            demand: demand,
            interval: SettingsStore.shared.effectiveRefreshInterval
        )
    }

    private func showFirstRunGuideIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.firstRunGuideKey) else { return }
        defaults.set(true, forKey: Self.firstRunGuideKey)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            NSApp.activate()
            WindowRouter.openGuide?()
        }
    }

    // MARK: - Font

    private func registerFont() {
        guard let url = Bundle.main.url(forResource: "DepartureMono-Regular", withExtension: "otf") else {
            return
        }
        var error: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        if !registered {
            // The HUD falls back to the monospaced system font; log the
            // failure instead of letting it pass silently.
            Logger(subsystem: "com.semono.app", category: "font")
                .error("Departure Mono registration failed: \(String(describing: error?.takeRetainedValue().localizedDescription), privacy: .public)")
        }
    }
}
