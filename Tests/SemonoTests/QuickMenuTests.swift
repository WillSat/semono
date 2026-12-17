import AppKit
import Testing
@testable import Semono

struct QuickMenuTests {
    @MainActor
    @Test func primaryClickUsesQuickMenuAndSecondaryClicksUseFullMenu() {
        _ = NSApplication.shared
        let view = MenubarContentView()
        let quick = NSMenu()
        let full = NSMenu()
        view.quickMenu = quick
        view.menu = full
        #expect(view.menuForClick(rightButton: false, modifiers: []) === quick)
        #expect(view.menuForClick(rightButton: false, modifiers: [.control]) === full)
        #expect(view.menuForClick(rightButton: true, modifiers: []) === full)
    }

    @Test func missingLidOrUnknownPowerSettingDisablesTheAction() {
        #expect(LidSleep.State(hasLid: false, sleepDisabled: false) == .unavailable)
        #expect(LidSleep.State(hasLid: true, sleepDisabled: nil) == .unavailable)
        #expect(LidSleep.State.unavailable.toggleTarget(checked: false) == nil)
    }

    @Test func toggleOnlyChangesTheStateTheUserSaw() {
        let off = LidSleep.State(hasLid: true, sleepDisabled: false)
        let on = LidSleep.State(hasLid: true, sleepDisabled: true)
        #expect(off.toggleTarget(checked: false) == true)
        #expect(on.toggleTarget(checked: true) == false)
        #expect(on.toggleTarget(checked: false) == nil)
        #expect(off.toggleTarget(checked: true) == nil)
    }

    @Test func authorizationMustSucceedAndReturnTheExpectedResponse() {
        #expect(LidSleep.Result(status: 0, output: "changed\n") == .changed)
        #expect(LidSleep.Result(status: 0, output: "cancelled\n") == .cancelled)
        #expect(LidSleep.Result(status: 1, output: "changed") == .failed)
        #expect(LidSleep.Result(status: 0, output: "") == .failed)
    }

    @Test func onlyClosedLidMessagesRequestDisplaySleep() {
        #expect(LidDisplayObserver.isClose(message: 0xe0034100, flags: 1))
        #expect(LidDisplayObserver.isClose(message: 0xe0034100, flags: 3))
        #expect(!LidDisplayObserver.isClose(message: 0xe0034100, flags: 2))
        #expect(!LidDisplayObserver.isClose(message: 0xe0034100, flags: 0))
        #expect(!LidDisplayObserver.isClose(message: 0, flags: 1))
    }
}
