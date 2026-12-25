import SwiftUI

struct ProcessPanel: View {
    let active: Bool
    @ObservedObject private var locale = LocaleManager.shared
    @State private var memory = false
    @State private var cpuRows: [ProcessReading] = []
    @State private var memoryRows: [ProcessReading] = []
    @State private var loading = true
    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        let rows = memory ? memoryRows : cpuRows
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Label(t("Top 5 Processes"), systemImage: "list.number").font(.title3.bold())
                    Spacer()
                    Picker("", selection: $memory) {
                        Text("CPU").tag(false)
                        Text(t("Memory")).tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 210)
                }
                VStack(spacing: 0) {
                    HStack {
                        Text(t("Process")).frame(maxWidth: .infinity, alignment: .leading)
                        Text("PID").frame(width: 80, alignment: .trailing)
                        Text("CPU").frame(width: 115, alignment: .trailing)
                        Text(t("Memory")).frame(width: 125, alignment: .trailing)
                    }
                    .font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.bottom, 12)
                    if rows.isEmpty {
                        if loading { ProgressView().frame(height: 300) }
                        else { ContentUnavailableView(t("Unable to Read"), systemImage: "list.bullet") }
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        Divider()
                        HStack {
                            Text("\(index + 1)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(row.name).lineLimit(1).truncationMode(.middle).font(.headline)
                                let magnitude = memory ? Double(row.footprint) : row.cpu ?? 0
                                let peak = memory ? Double(rows[0].footprint) : rows[0].cpu ?? 0
                                ProgressView(value: magnitude, total: max(1, peak))
                                    .tint(memory ? .blue : .orange).controlSize(.small)
                            }
                            Text(String(row.id)).foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                            Text(row.cpu.map { $0.formatted(.number.precision(.fractionLength(1))) + "%" } ?? "—")
                                .fontWeight(memory ? .regular : .bold).frame(width: 115, alignment: .trailing)
                            Text(row.footprint.formatted(.byteCount(style: .memory)))
                                .fontWeight(memory ? .bold : .regular).frame(width: 125, alignment: .trailing)
                        }.monospacedDigit().padding(.vertical, 17)
                    }
                }.monitorPanel()
                Label(t("100% CPU equals one core. Memory shows physical footprint. Only readable processes are listed."),
                      systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                Button {
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") {
                        NSWorkspace.shared.open(url)
                    }
                } label: { Label(t("Open Activity Monitor"), systemImage: "arrow.up.forward.app") }
            }
            .padding(24)
        }
        .task(id: active) {
            guard active else { return }
            loading = true
            cpuRows = []
            memoryRows = []
            var previous: [Int32: ProcessReading] = [:]
            while !Task.isCancelled {
                let result = await Task.detached(priority: .utility) { [previous] in
                    let all = ProcessReading.snapshot(previous: previous)
                    return (all, ProcessReading.top(all, byMemory: false), ProcessReading.top(all, byMemory: true))
                }.value
                guard !Task.isCancelled else { return }
                let first = previous.isEmpty && loading
                previous = result.0
                cpuRows = result.1
                memoryRows = result.2
                loading = first && !previous.isEmpty
                try? await Task.sleep(for: .seconds(first ? 1 : 3))
            }
        }
    }
}

struct BatteryPanel: View {
    let active: Bool
    @ObservedObject var history: MonitorHistory
    @ObservedObject private var locale = LocaleManager.shared
    @State private var battery: BatteryReading?
    @State private var loaded = false
    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        ScrollView {
            if let b = battery {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 30) {
                        ZStack {
                            Circle().stroke(.secondary.opacity(0.12), lineWidth: 12)
                            Circle().trim(from: 0, to: b.level ?? 0)
                                .stroke((b.level ?? 1) < 0.2 ? Color.orange : .green,
                                        style: StrokeStyle(lineWidth: 12, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text(percent(b.level)).font(.system(size: 34, weight: .medium, design: .rounded))
                        }.frame(width: 146, height: 146)
                        VStack(alignment: .leading, spacing: 12) {
                            Label(t(b.state), systemImage: b.charging ? "bolt.fill" : "battery.75")
                                .font(.title.bold())
                            Text(t(b.charging ? "Time to Full" : "Time Remaining")).foregroundStyle(.secondary)
                            Text(b.minutes.map { "\($0 / 60) \(t("hr"))  \($0 % 60) \(t("min"))" } ?? "—")
                                .font(.title2.monospacedDigit())
                        }
                        Spacer()
                    }.padding(22).monitorPanel()
                    LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 14) {
                        tile("Battery Power", "bolt", b.watts.map { String(format: "%+.1f W", $0) })
                        tile("Battery Temperature", "thermometer.medium",
                             history[.battery].current.map { String(format: "%.1f °C", $0) })
                        tile("Estimated Health", "heart", percent(b.health))
                        tile("Cycle Count", "arrow.triangle.2.circlepath", b.cycles.map(String.init))
                    }
                    Label(t("Positive power charges the battery. Health compares full capacity to design capacity."),
                          systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }.padding(24)
            } else if loaded {
                ContentUnavailableView(t("No battery data"), systemImage: "battery.0").padding(.top, 150)
            } else { ProgressView().padding(60) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: active) {
            guard active else { return }
            while !Task.isCancelled {
                let value = await Task.detached(priority: .utility) { BatteryReading.read() }.value
                guard !Task.isCancelled else { return }
                battery = value
                loaded = true
                try? await Task.sleep(for: .seconds(value == nil ? 30 : 5))
            }
        }
    }

    private func percent(_ value: Double?) -> String {
        value.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—"
    }

    private func tile(_ title: String, _ symbol: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(t(title), systemImage: symbol).foregroundStyle(.secondary)
            Text(value ?? "—").font(.title.monospacedDigit())
        }.frame(maxWidth: .infinity, alignment: .leading).padding(4).monitorPanel()
    }
}
