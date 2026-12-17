import AppKit
import Testing
@testable import Semono

@MainActor
struct WindowActivationTests {
    private func window() -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func onlyRegisteredWindowsCountAndOnlyLastCloseDemotes() async {
        var policies: [NSApplication.ActivationPolicy] = []
        let mode = WindowActivation { policies.append($0) }
        let hud = window(), first = window(), second = window()
        let center = NotificationCenter.default
        center.post(name: NSWindow.didBecomeKeyNotification, object: hud)
        mode.register(first)
        #expect(policies.isEmpty)
        mode.show(first)
        mode.show(first)
        mode.show(second)
        center.post(name: NSWindow.didMiniaturizeNotification, object: second)
        center.post(name: NSWindow.willCloseNotification, object: first)
        await settle()
        #expect(policies == [.regular])
        center.post(name: NSWindow.willCloseNotification, object: second)
        await settle()
        #expect(policies == [.regular, .accessory])
        center.post(name: NSWindow.didBecomeKeyNotification, object: first)
        #expect(policies == [.regular, .accessory, .regular])
    }

    @Test func openingAnotherWindowDuringCloseKeepsDockVisible() async {
        var policies: [NSApplication.ActivationPolicy] = []
        let mode = WindowActivation { policies.append($0) }
        let a = window(), b = window()
        mode.show(a)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: a)
        mode.show(b)
        await settle()
        #expect(!policies.contains(.accessory))
    }
}
