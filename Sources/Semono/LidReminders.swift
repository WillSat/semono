import Foundation
import IOKit.ps

@MainActor
final class LidReminders {
    private let banner = AlertBanner()
    private var source: CFRunLoopSource?
    private var plugged: Bool?
    private var timer: Task<Void, Never>?
    private var interval: Int?
    private enum Reason: String {
        case timer = "System sleep is still disabled."
        case unplugged = "Power disconnected. Sleep is disabled."
    }
    private var pending: Reason?
    private var restore: (() -> Void)?
    private var suspended = false

    func configure(enabled: Bool, restore: @escaping () -> Void) {
        guard enabled else { stop(); return }
        self.restore = restore
        if source == nil {
            plugged = Self.onAC
            source = IOPSNotificationCreateRunLoopSource({ context in
                guard let context else { return }
                MainActor.assumeIsolated {
                    Unmanaged<LidReminders>.fromOpaque(context).takeUnretainedValue().powerChanged()
                }
            }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
            if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        }
        let minutes = SettingsStore.shared.lidReminderMinutes
        guard interval != minutes else { return }
        interval = minutes
        timer?.cancel()
        guard (1...1440).contains(minutes) else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
                guard let self else { return }
                self.remind(.timer)
            }
        }
    }

    private static var onAC: Bool? {
        guard let name = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() else { return nil }
        return name as String == kIOPSACPowerValue
    }

    private func powerChanged() {
        guard let next = Self.onAC else { return }
        if plugged == true && !next { remind(.unplugged) }
        plugged = next
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        if !value, let pending {
            self.pending = nil
            remind(pending)
        }
    }

    func stop() {
        if let source { CFRunLoopSourceInvalidate(source) }
        source = nil
        timer?.cancel()
        timer = nil
        interval = nil
        pending = nil
        restore = nil
        banner.dismiss()
    }

    private func remind(_ reason: Reason) {
        guard LidSleep.state == .on else { stop(); return }
        if suspended {
            if pending == nil || reason == .unplugged { pending = reason }
            return
        }
        let locale = LocaleManager.shared
        banner.show(title: locale.localized("Keep Awake with Lid Closed"), detail: locale.localized(reason.rawValue),
                    icon: "laptopcomputer", action: "Restore sleep", offset: 135) { [weak self] in
            guard LidSleep.state == .on else { return }
            self?.restore?()
        }
    }
}
