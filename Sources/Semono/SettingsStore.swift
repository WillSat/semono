import SwiftUI
import ServiceManagement
import AppKit
import Combine

@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    /// `@AppStorage` reads and writes UserDefaults, but an
    /// `ObservableObject` does not automatically publish those writes to
    /// SwiftUI. Bridge the defaults notification so views observing this
    /// store (the HUD, the settings form) refresh immediately instead of
    /// waiting for the next metric tick.
    private var defaultsObserver: NSObjectProtocol?

    private init() {
        if !availableFonts.contains(where: { $0.name == fontName }) {
            availableFonts.append((fontName, NSFont(name: fontName, size: 11)?.displayName ?? fontName))
        }
        if AppLanguage(rawValue: appLanguage) == nil {
            appLanguage = appLanguage.hasPrefix("zh") || appLanguage == "lzh"
                ? AppLanguage.resolve(appLanguage).rawValue : Defaults.appLanguage
        }
        if statusBarMetric == "pressure" {
            statusBarMetric = StatusBarMetric.compressed.rawValue
        }
        // Removed presets must not leave the picker on a tag it cannot display.
        if refreshInterval != Self.customRefreshTag && !Self.refreshOptions.contains(refreshInterval) {
            refreshInterval = Defaults.refreshInterval
        }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.objectWillChange.send()
            }
        }
    }

    /// Single source for default values. The `@AppStorage` declarations and
    /// `resetToDefaults` both reference these, so the two lists cannot drift.
    enum Defaults {
        static let refreshInterval = 2
        static let refreshCustomSeconds: Double = 1.0
        static let launchAtLogin = true
        static let backgroundOpacity = 0.9
        static let hudTheme = HUDTheme.dark.rawValue
        static let hudCorner = HUDPosition.bottomRight.rawValue
        static let hudMarginHorizontal: Double = 0
        static let hudMarginVertical: Double = 0
        static let followPointer = false
        static let hudDisplays = ""
        static let alertsEnabled = true
        static let powerAlertWatts = 40
        static let lidReminderMinutes = 60
        static let showHUD = true
        static let showInFullscreen = false
        static let hideHUDNearPointer = false
        static let fontName = "DepartureMono-Regular"
        static let fontScale: Double = 0
        static let statusBarMetric = StatusBarMetric.memory.rawValue
        static let showComputeColumn = true
        static let showTemperatureColumn = true
        static let showFanColumn = false
        static let showMemoryColumn = true
        static let showStorageColumn = false
        static let showNetworkColumn = true
        static let useBlockDisplay = false
        static let useContinuousColors = false
        static let autoUpdateCheck = true
        static let appLanguage = LocaleManager.detectSystemLanguage()
    }

    /// Refresh tiers offered by the picker, followed by "More…" (tag 0).
    nonisolated static let refreshOptions = [1, 2, 3]
    nonisolated static let customRefreshTag = 0
    nonisolated static let refreshSecondsRange: ClosedRange<Double> = 0.10...100.00

    /// Rounds to two decimals and keeps the custom interval inside the
    /// supported range. Used by the field and by the sampling loop.
    nonisolated static func clampedRefreshSeconds(_ value: Double) -> Double {
        guard value.isFinite else { return Defaults.refreshCustomSeconds }
        let clamped = min(max(value, refreshSecondsRange.lowerBound), refreshSecondsRange.upperBound)
        return (clamped * 100).rounded() / 100
    }

    var effectiveRefreshInterval: TimeInterval {
        guard refreshInterval == Self.customRefreshTag else {
            return TimeInterval(Self.refreshOptions.contains(refreshInterval) ? refreshInterval : Defaults.refreshInterval)
        }
        return Self.clampedRefreshSeconds(refreshCustomSeconds)
    }

    @AppStorage("refreshInterval") var refreshInterval = Defaults.refreshInterval
    @AppStorage("refreshCustomSeconds") var refreshCustomSeconds = Defaults.refreshCustomSeconds
    @AppStorage("launchAtLogin") var launchAtLogin = Defaults.launchAtLogin
    @AppStorage("backgroundOpacity") var backgroundOpacity = Defaults.backgroundOpacity
    @AppStorage("hudTheme") var hudTheme = Defaults.hudTheme
    @AppStorage("hudCorner") var hudCorner = Defaults.hudCorner
    @AppStorage("hudMarginHorizontal") var hudMarginHorizontal = Defaults.hudMarginHorizontal
    @AppStorage("hudMarginVertical") var hudMarginVertical = Defaults.hudMarginVertical
    @AppStorage("followPointer") var followPointer = Defaults.followPointer
    @AppStorage("hudDisplays") var hudDisplays = Defaults.hudDisplays
    @AppStorage("alertsEnabled") var alertsEnabled = Defaults.alertsEnabled
    @AppStorage("powerAlertWatts") var powerAlertWatts = Defaults.powerAlertWatts
    @AppStorage("lidReminderMinutes") var lidReminderMinutes = Defaults.lidReminderMinutes
    @AppStorage("showHUD") var showHUD = Defaults.showHUD
    @AppStorage("showInFullscreen") var showInFullscreen = Defaults.showInFullscreen
    @AppStorage("hideHUDNearPointer") var hideHUDNearPointer = Defaults.hideHUDNearPointer
    @AppStorage("fontName") var fontName = Defaults.fontName
    @AppStorage("fontScale") var fontScale = Defaults.fontScale
    @AppStorage("statusBarMetric") var statusBarMetric = Defaults.statusBarMetric
    @AppStorage("showComputeColumn") var showComputeColumn = Defaults.showComputeColumn
    @AppStorage("showTemperatureColumn") var showTemperatureColumn = Defaults.showTemperatureColumn
    @AppStorage("showFanColumn") var showFanColumn = Defaults.showFanColumn
    @AppStorage("showMemoryColumn") var showMemoryColumn = Defaults.showMemoryColumn
    @AppStorage("showStorageColumn") var showStorageColumn = Defaults.showStorageColumn
    @AppStorage("showNetworkColumn") var showNetworkColumn = Defaults.showNetworkColumn
    @AppStorage("useBlockDisplay") var useBlockDisplay = Defaults.useBlockDisplay
    @AppStorage("useContinuousColors") var useContinuousColors = Defaults.useContinuousColors
    @AppStorage("autoUpdateCheck") var autoUpdateCheck = Defaults.autoUpdateCheck
    @AppStorage("appLanguage") var appLanguage = Defaults.appLanguage

    @Published private(set) var availableFonts: [(name: String, label: String)] =
        [(Defaults.fontName, "Departure Mono")] + HUDSystemFont.allCases.map { ($0.rawValue, $0.label) }
    private var requestedFonts = false

    func loadAvailableFontsIfNeeded() {
        guard !requestedFonts else { return }
        requestedFonts = true
        let existing = Set(availableFonts.map(\.name))
        Task {
            let installed = await Task.detached(priority: .userInitiated) {
                let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
                return Set(names).subtracting(existing).compactMap { name -> (String, String)? in
                    guard let font = NSFont(name: name, size: 11), font.isFixedPitch else { return nil }
                    return (name, font.displayName ?? name)
                }.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
            }.value
            availableFonts.append(contentsOf: installed)
        }
    }

    private var loginSync: Task<Void, Never>?

    func syncLoginItemState() {
        loginSync?.cancel()
        loginSync = Task {
            let enabled = await Task.detached(priority: .utility) {
                SMAppService.mainApp.status == .enabled
            }.value
            guard !Task.isCancelled else { return }
            if launchAtLogin != enabled { launchAtLogin = enabled }
        }
    }

    /// Only explicit user actions touch the login service. A status sync or
    /// rollback must never register or unregister the app a second time.
    func setLaunchAtLogin(_ enabled: Bool,
                          status: () -> SMAppService.Status = { SMAppService.mainApp.status },
                          change: (Bool) throws -> Void = { enabled in
                              if enabled { try SMAppService.mainApp.register() }
                              else { try SMAppService.mainApp.unregister() }
                          }) throws {
        loginSync?.cancel()
        let current = status()
        let registered = current == .enabled || current == .requiresApproval
        guard enabled != registered else {
            launchAtLogin = current == .enabled
            return
        }
        defer { launchAtLogin = status() == .enabled }
        try change(enabled)
    }

    nonisolated static let memoryIntervalKey = "memoryMonitorRefreshInterval"
    nonisolated static let legacyMemoryIntervalKey = "memoryDetailRefreshInterval"

    static func resetTools(in defaults: UserDefaults) {
        for key in [ScreenCornerSettings.enabledKey, ScreenCornerSettings.modeKey,
                    ScreenCornerSettings.radiusKey, ScreenCornerSettings.curvatureKey,
                    ScreenCornerSettings.showInFullScreenKey, memoryIntervalKey, legacyMemoryIntervalKey] {
            defaults.removeObject(forKey: key)
        }
    }

    func resetToDefaults() throws {
        refreshInterval = Defaults.refreshInterval
        refreshCustomSeconds = Defaults.refreshCustomSeconds
        backgroundOpacity = Defaults.backgroundOpacity
        hudTheme = Defaults.hudTheme
        hudCorner = Defaults.hudCorner
        hudMarginHorizontal = Defaults.hudMarginHorizontal
        hudMarginVertical = Defaults.hudMarginVertical
        followPointer = Defaults.followPointer
        hudDisplays = Defaults.hudDisplays
        alertsEnabled = Defaults.alertsEnabled
        powerAlertWatts = Defaults.powerAlertWatts
        lidReminderMinutes = Defaults.lidReminderMinutes
        showHUD = Defaults.showHUD
        showInFullscreen = Defaults.showInFullscreen
        hideHUDNearPointer = Defaults.hideHUDNearPointer
        fontName = Defaults.fontName
        fontScale = Defaults.fontScale
        statusBarMetric = Defaults.statusBarMetric
        showComputeColumn = Defaults.showComputeColumn
        showTemperatureColumn = Defaults.showTemperatureColumn
        showFanColumn = Defaults.showFanColumn
        showMemoryColumn = Defaults.showMemoryColumn
        showStorageColumn = Defaults.showStorageColumn
        showNetworkColumn = Defaults.showNetworkColumn
        useBlockDisplay = Defaults.useBlockDisplay
        useContinuousColors = Defaults.useContinuousColors
        autoUpdateCheck = Defaults.autoUpdateCheck
        appLanguage = Defaults.appLanguage
        Self.resetTools(in: .standard)
        try setLaunchAtLogin(Defaults.launchAtLogin)
    }
}
