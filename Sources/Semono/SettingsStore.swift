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
        static let hudTheme = HUDTheme.light.rawValue
        static let hudWidth: Double = -1
        static let hudHeight: Double = -1
        static let hudCorner = HUDPosition.bottomRight.rawValue
        static let hudMarginHorizontal: Double = 0
        static let hudMarginVertical: Double = 0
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
    @AppStorage("hudWidth") var hudWidth = Defaults.hudWidth
    @AppStorage("hudHeight") var hudHeight = Defaults.hudHeight
    @AppStorage("hudCorner") var hudCorner = Defaults.hudCorner
    @AppStorage("hudMarginHorizontal") var hudMarginHorizontal = Defaults.hudMarginHorizontal
    @AppStorage("hudMarginVertical") var hudMarginVertical = Defaults.hudMarginVertical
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
    @AppStorage("autoUpdateCheck") var autoUpdateCheck = Defaults.autoUpdateCheck
    @AppStorage("appLanguage") var appLanguage = Defaults.appLanguage

    /// Fixed-pitch fonts available for the HUD. Starts with the bundled
    /// Departure Mono; `loadAvailableFontsIfNeeded` fills in the system's
    /// fixed-pitch families off the main thread (the enumeration constructs
    /// an NSFont per candidate and can take hundreds of milliseconds).
    @Published private(set) var availableFonts: [(name: String, label: String)] = [
        (Defaults.fontName, "Departure Mono")
    ]

    @MainActor
    func loadAvailableFontsIfNeeded() {
        guard availableFonts.count <= 1 else { return }
        let bundled = (name: Defaults.fontName, label: "Departure Mono")
        Task.detached(priority: .userInitiated) {
            let fonts = Self.loadAvailableFonts(bundled: bundled)
            await MainActor.run {
                SettingsStore.shared.availableFonts = fonts
            }
        }
    }

    /// Enumerates the system's fixed-pitch fonts. Not actor-isolated so it
    /// can run off the main thread.
    nonisolated static func loadAvailableFonts(bundled: (name: String, label: String)) -> [(name: String, label: String)] {
        var fonts: [(String, String)] = [bundled]

        for family in NSFontManager.shared.availableFontFamilies.sorted() {
            guard let members = NSFontManager.shared.availableMembers(ofFontFamily: family) else { continue }
            for m in members {
                // Members are [PostScriptName, familyName, traits, weight]; the
                // traits mask is not checked because `isFixedPitch` already
                // covers the intent (a trait test like `== 5` would wrongly
                // admit only the bold-italic member of each family).
                guard let psName = m[0] as? String,
                      let font = NSFont(name: psName, size: 11),
                      font.isFixedPitch
                else { continue }
                fonts.append((psName, family))
                break
            }
        }
        return fonts
    }

    func resetToDefaults() {
        if Defaults.launchAtLogin {
            try? SMAppService.mainApp.register()
        } else if launchAtLogin {
            try? SMAppService.mainApp.unregister()
        }
        refreshInterval = Defaults.refreshInterval
        refreshCustomSeconds = Defaults.refreshCustomSeconds
        launchAtLogin = Defaults.launchAtLogin
        backgroundOpacity = Defaults.backgroundOpacity
        hudTheme = Defaults.hudTheme
        hudWidth = Defaults.hudWidth
        hudHeight = Defaults.hudHeight
        hudCorner = Defaults.hudCorner
        hudMarginHorizontal = Defaults.hudMarginHorizontal
        hudMarginVertical = Defaults.hudMarginVertical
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
        autoUpdateCheck = Defaults.autoUpdateCheck
        appLanguage = Defaults.appLanguage
    }
}
