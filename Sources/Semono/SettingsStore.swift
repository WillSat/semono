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
            availableFonts.append((fontName, HUDSystemFont.choice(fontName).label))
        }
        if AppLanguage(rawValue: appLanguage) == nil {
            appLanguage = appLanguage.hasPrefix("zh") || appLanguage == "lzh"
                ? AppLanguage.resolve(appLanguage).rawValue : Defaults.appLanguage
        }
        if statusBarMetric == "pressure" {
            statusBarMetric = StatusBarMetric.compressed.rawValue
        }
        // Removed presets must not leave the picker on a tag it cannot display.
        if !Self.refreshOptions.contains(refreshInterval) {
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
        static let launchAtLogin = true
        static let backgroundOpacity = 0.75
        static let hudPalette = HUDPalette.classic
        static let hudCorner = HUDPosition.bottomRight.rawValue
        static let hudMarginHorizontal: Double = 0
        static let hudMarginVertical: Double = 0
        static let followPointer = false
        static let hudDisplays = ""
        static let saveMonitorHistory = false
        static let alertsEnabled = true
        static let powerAlertWatts = 40
        static let lidReminderMinutes = 60
        static let showHUD = true
        static let showInFullscreen = false
        static let hideHUDNearPointer = false
        static let fontName = HUDSystemFont.preferred
        static let fontScale: Double = 0
        static let statusBarMetric = StatusBarMetric.memory.rawValue
        static let showComputeColumn = true
        static let showTemperatureColumn = true
        static let showFanColumn = false
        static let showMemoryColumn = true
        static let showStorageColumn = false
        static let showNetworkColumn = true
        static let useBlockDisplay = true
        static let useContinuousColors = true
        static let autoUpdateCheck = true
        static let appLanguage = LocaleManager.detectSystemLanguage()
    }

    nonisolated static let refreshOptions = [1, 2, 3]

    var effectiveRefreshInterval: TimeInterval {
        TimeInterval(Self.refreshOptions.contains(refreshInterval) ? refreshInterval : Defaults.refreshInterval)
    }

    @AppStorage("refreshInterval") var refreshInterval = Defaults.refreshInterval
    @AppStorage("launchAtLogin") var launchAtLogin = Defaults.launchAtLogin
    @AppStorage("backgroundOpacity") var backgroundOpacity = Defaults.backgroundOpacity
    @AppStorage("hudPalette") var hudPalette = Defaults.hudPalette
    @AppStorage("hudCorner") var hudCorner = Defaults.hudCorner
    @AppStorage("hudMarginHorizontal") var hudMarginHorizontal = Defaults.hudMarginHorizontal
    @AppStorage("hudMarginVertical") var hudMarginVertical = Defaults.hudMarginVertical
    @AppStorage("followPointer") var followPointer = Defaults.followPointer
    @AppStorage("hudDisplays") var hudDisplays = Defaults.hudDisplays
    @AppStorage("saveMonitorHistory") var saveMonitorHistory = Defaults.saveMonitorHistory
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
        ([HUDSystemFont.preferred, HUDSystemFont.departure] + HUDSystemFont.allCases.map(\.rawValue))
            .map { ($0, HUDSystemFont.choice($0).label) }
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
        backgroundOpacity = Defaults.backgroundOpacity
        hudPalette = Defaults.hudPalette
        hudCorner = Defaults.hudCorner
        hudMarginHorizontal = Defaults.hudMarginHorizontal
        hudMarginVertical = Defaults.hudMarginVertical
        followPointer = Defaults.followPointer
        hudDisplays = Defaults.hudDisplays
        saveMonitorHistory = Defaults.saveMonitorHistory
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
