import AppKit
import Combine
import SwiftUI

/// Measure elapsed time, not the number of refreshes. Missing samples and
/// changes of threshold start a new observation period.
struct SustainedReading {
    private var since: TimeInterval?
    private var last: TimeInterval?
    private var fired = false

    mutating func observe(_ high: Bool, at now: TimeInterval, interval: TimeInterval) -> Bool {
        if !high || last.map({ now < $0 || now - $0 > interval * 1.5 + 1 }) == true {
            self = Self()
        }
        guard high else { return false }
        last = now
        if since == nil { since = now }
        guard !fired, let since, now - since >= 60 else { return false }
        fired = true
        return true
    }
}

@MainActor
final class SystemAlerts {
    private var thermal: AnyCancellable?
    private var memory: DispatchSourceMemoryPressure?
    private var power = SustainedReading()
    private var threshold = 0
    private var last = [String: TimeInterval]()
    private let banner = AlertBanner()

    func configure() {
        let settings = SettingsStore.shared
        if threshold != settings.powerAlertWatts {
            threshold = settings.powerAlertWatts
            power = .init()
        }
        guard settings.alertsEnabled else { stop(); return }
        guard thermal == nil else { return }
        thermal = NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.checkThermal() }
        checkThermal()
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.notify("High memory pressure", icon: "memorychip") }
        }
        memory = source
        source.resume()
    }

    func stop() {
        thermal = nil
        memory?.cancel()
        memory = nil
        power = .init()
        banner.dismiss()
    }

    func observePower(_ watts: Double?, interval: TimeInterval) {
        guard thermal != nil else { return }
        if power.observe((watts ?? 0) > Double(threshold), at: ProcessInfo.processInfo.systemUptime, interval: interval) {
            notify("Sustained high power", icon: "bolt.fill", detail: "> \(threshold) W")
        }
    }

    private func checkThermal() {
        let state = ProcessInfo.processInfo.thermalState
        if state == .serious || state == .critical {
            notify("High thermal pressure", icon: "thermometer.high")
        }
    }

    private func notify(_ key: String, icon: String, detail: String = "") {
        let now = ProcessInfo.processInfo.systemUptime
        guard thermal != nil, now - (last[key] ?? -.infinity) >= 600 else { return }
        last[key] = now
        banner.show(title: LocaleManager.shared.localized(key), detail: detail,
                    icon: icon, action: "Data Monitor & Statistics") {
            WindowRouter.openMonitor?()
        }
    }
}

/// Local, non-activating feedback also works for ad-hoc builds without
/// notification authorization. Only an explicit click activates Semono.
@MainActor
final class AlertBanner {
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?

    func dismiss() {
        timer?.cancel()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
    }

    func show(title: String, detail: String, icon: String, action: String,
              offset: CGFloat = 0, clicked: @escaping () -> Void) {
        dismiss()
        guard let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        let view = NSHostingView(rootView: HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 5) {
                Text("Semono").font(.caption).foregroundStyle(.secondary)
                Text(title).font(.headline)
                if !detail.isEmpty { Text(detail).font(.callout).foregroundStyle(.secondary) }
                Button(LocaleManager.shared.localized(action)) { [weak self] in
                    self?.dismiss()
                    clicked()
                }.buttonStyle(.link)
            }
            Spacer(minLength: 0)
            Button { [weak self] in self?.dismiss() } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }.buttonStyle(.plain)
        }
        .padding(16).frame(width: 348, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)))
        let size = view.fittingSize
        let rect = NSRect(x: frame.maxX - size.width - 16, y: frame.maxY - size.height - 14 - offset,
                          width: size.width, height: size.height)
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = view
        panel.orderFrontRegardless()
        self.panel = panel
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.dismiss() }
        }
    }
}
