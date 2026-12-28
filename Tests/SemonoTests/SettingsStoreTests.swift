import Combine
import Foundation
import ServiceManagement
import Testing
@testable import Semono

struct SettingsStoreTests {
    @Test @MainActor func currentSettingsAreTheDefaults() {
        #expect(SettingsStore.Defaults.refreshInterval == 2)
        #expect(SettingsStore.Defaults.backgroundOpacity == 0.75)
        #expect(SettingsStore.Defaults.fontName == "PTMono-Bold")
        #expect(SettingsStore.Defaults.fontScale == 0)
        #expect(SettingsStore.Defaults.useBlockDisplay)
        #expect(SettingsStore.Defaults.hudCorner == HUDPosition.bottomRight.rawValue)
        #expect(SettingsStore.Defaults.hudPalette == .classic)
        #expect(SettingsStore.Defaults.useContinuousColors)
        #expect(SettingsStore.Defaults.showInFullscreen == false)
        #expect(SettingsStore.Defaults.statusBarMetric == StatusBarMetric.memory.rawValue)
        #expect(SettingsStore.Defaults.showComputeColumn)
        #expect(SettingsStore.Defaults.showTemperatureColumn)
        #expect(!SettingsStore.Defaults.showFanColumn)
        #expect(SettingsStore.Defaults.showMemoryColumn)
        #expect(!SettingsStore.Defaults.showStorageColumn)
        #expect(SettingsStore.Defaults.showNetworkColumn)
        #expect(SettingsStore.Defaults.launchAtLogin)
        #expect(SettingsStore.Defaults.showHUD)
        #expect(SettingsStore.Defaults.autoUpdateCheck)
    }

    @Test @MainActor func resetClearsCurrentAndLegacyToolPreferences() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for key in ["screenCornersEnabled", "screenCornerMode", "screenCornerRadius", "screenCornerCurvature",
                    "screenCornersShowInFullScreen", "memoryMonitorRefreshInterval", "memoryDetailRefreshInterval"] {
            defaults.set(1, forKey: key)
        }
        defaults.set(true, forKey: "hasShownFirstRunGuide")
        SettingsStore.resetTools(in: defaults)
        #expect(defaults.persistentDomain(forName: name)?.keys.sorted() == ["hasShownFirstRunGuide"])
    }

    @Test @MainActor func loginChangeUsesActualStatusEvenOnFailure() throws {
        let store = SettingsStore.shared
        let old = store.launchAtLogin
        defer { store.launchAtLogin = old }
        enum Failure: Error { case rejected }
        store.launchAtLogin = true
        #expect(throws: Failure.self) {
            try store.setLaunchAtLogin(true, status: { .notRegistered }, change: { _ in throw Failure.rejected })
        }
        #expect(!store.launchAtLogin)
        try store.setLaunchAtLogin(true, status: { .enabled }, change: { _ in Issue.record("Duplicate registration") })
        #expect(store.launchAtLogin)
    }

    @Test func refreshOptionsAreOrdered() {
        #expect(SettingsStore.refreshOptions == [1, 2, 3])
    }

    @Test @MainActor func refreshRejectsRemovedAndUnknownPresets() {
        let store = SettingsStore.shared
        let previous = store.refreshInterval
        defer { store.refreshInterval = previous }
        for value in [0, 1, 2, 3, 10] {
            store.refreshInterval = value
            #expect(store.effectiveRefreshInterval == ([1, 2, 3].contains(value) ? Double(value) : 2))
        }
    }

    @Test func hudPalettesHaveStableKeys() {
        #expect(HUDPalette.allCases.map(\.rawValue) == ["classic", "vaporwave", "whiteRed", "blueYellow"])
    }

    @Test @MainActor func defaultsChangePublishesObjectWillChange() async {
        let store = SettingsStore.shared
        let original = store.showComputeColumn
        var changed = false
        let cancellable = store.objectWillChange.sink { changed = true }
        defer {
            store.showComputeColumn = original
            cancellable.cancel()
        }

        store.showComputeColumn = !original
        try? await Task.sleep(for: .milliseconds(150))
        #expect(changed)
    }
}
