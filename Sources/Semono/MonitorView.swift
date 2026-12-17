import SwiftUI

struct MonitorView: View {
    let coordinator: SamplingCoordinator
    @ObservedObject var history: MonitorHistory
    @ObservedObject private var locale = LocaleManager.shared
    @State private var minutes = 1
    @State private var expanded = false
    @State private var visible = false

    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label(t("Time Range"), systemImage: "clock")
                        .font(.headline)
                    Picker(t("Time Range"), selection: $minutes) {
                        ForEach([1, 5, 15, 60, 360, 720, 1440], id: \.self) { value in
                            Text(value < 60 ? "\(value) \(t("min"))" : "\(value / 60) \(t("hr"))")
                                .tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 510)
                    Spacer()
                    if history.end > 0 {
                        Label {
                            Text(Date(timeIntervalSince1970: history.end), format: .dateTime.hour().minute().second())
                                .monospacedDigit()
                        } icon: { Image(systemName: "arrow.clockwise") }
                        .foregroundStyle(.secondary)
                    }
                }
                // Keep the last frame for window previews. The history stops
                // publishing updates while the window is fully occluded.
                HStack(alignment: .top, spacing: 14) {
                    panel("Temperature Trend", "thermometer.medium", [.cpuTemp, .gpuTemp, .battery])
                    panel("Processor Usage", "cpu", [.cpu, .gpu])
                }
                HStack(alignment: .top, spacing: 14) {
                    panel("Power Draw", "bolt.fill", [.power])
                    panel("Memory Usage", "memorychip", [.memory])
                }
                sensorDetails
                Label(t("History uses available readings from this session. Gaps indicate missing samples."), systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(20)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 900, minHeight: 640)
        .navigationTitle(t("Data Monitor & Statistics"))
        .background(WindowRegistration(window: .monitor))
        .background(MonitorVisibility { visible = $0 })
        .onChange(of: visible) { _, value in coordinator.setMonitorVisible(value) }
        .onDisappear { visible = false; coordinator.setMonitorVisible(false) }
    }

    private func panel(_ title: String, _ symbol: String, _ metrics: [MonitorMetric]) -> some View {
        let end = history.end > 0 ? history.end : Date().timeIntervalSince1970
        let duration = Double(minutes * 60)
        let rows = metrics.map { metric in
            MonitorRow(metric: metric, current: history[metric].current,
                       samples: history[metric].samples(endingAt: end, duration: duration))
        }
        return VStack(alignment: .leading, spacing: 12) {
            Label(t(title), systemImage: symbol).font(.headline)
            TrendPlot(rows: rows, start: end - duration, end: end)
                .frame(height: 134 + CGFloat(metrics.count == 2 ? 23 : 0))
                .overlay {
                    if rows.allSatisfy({ $0.samples.isEmpty }) {
                        Text(t("No sensor data")).foregroundStyle(.secondary)
                    }
                }
            Grid(alignment: .trailing, horizontalSpacing: 8, verticalSpacing: 7) {
                GridRow {
                    Color.clear.frame(height: 1)
                    ForEach(["Current", "Minimum", "Average", "Maximum"], id: \.self) { key in
                        Text(t(key)).font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                ForEach(rows) { row in
                    GridRow {
                        HStack(spacing: 6) {
                            Circle().fill(row.metric.tint).frame(width: 8, height: 8)
                            Text(t(row.metric.name)).lineLimit(1)
                        }
                        .gridColumnAlignment(.leading)
                        Text(row.display(row.current)).fontWeight(.semibold)
                        Text(row.display(row.minimum))
                        Text(row.display(row.average))
                        Text(row.display(row.maximum))
                    }
                    .font(.callout.monospacedDigit())
                    .frame(height: 16)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .monitorPanel()
    }

    private var sensorDetails: some View {
        let current = history.sensors
        return DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(TemperatureSource.allCases) { source in
                    let sensors = current.sensors[source] ?? []
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        Text(label(source)).font(.headline)
                            .frame(width: 80, alignment: .leading)
                        if sensors.isEmpty {
                            Text("—").foregroundStyle(.secondary)
                        } else {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 124), spacing: 10)], spacing: 8) {
                                ForEach(sensors) { sensor in
                                    HStack {
                                        Text(sensor.id).foregroundStyle(.secondary)
                                        Spacer()
                                        Text("\(formatted(sensor.celsius))°").fontWeight(.medium)
                                    }
                                    .font(.system(.callout, design: .monospaced))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(MonitorMetric.temperature(source).tint.opacity(0.09), in: .rect(cornerRadius: 7))
                                }
                            }
                        }
                    }
                }
            }
            .padding(.top, 12)
        } label: {
            HStack {
                Text(t("Sensor Details")).font(.headline)
                Spacer()
                Text(t("CPU and GPU show sensor averages. A dash means no reading is available."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .monitorPanel()
    }

    private func label(_ source: TemperatureSource) -> String {
        source == .battery ? t("Battery") : source.rawValue
    }

    private func formatted(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "—"
    }

}

private extension View {
    func monitorPanel() -> some View {
        padding(16)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.42), lineWidth: 0.75)
            }
    }
}

private extension MonitorMetric {
    static func temperature(_ source: TemperatureSource) -> Self {
        switch source {
        case .cpu: .cpuTemp
        case .gpu: .gpuTemp
        case .battery: .battery
        }
    }

    var name: String {
        switch self {
        case .cpu, .cpuTemp: "CPU"
        case .gpu, .gpuTemp: "GPU"
        case .battery: "Battery"
        case .memory: "MEM"
        case .power: "PWR"
        }
    }

    var tint: Color {
        switch self {
        case .cpu, .cpuTemp: .orange
        case .gpu, .gpuTemp: .indigo
        case .battery: .teal
        case .memory: .blue
        case .power: .green
        }
    }

    var unit: String {
        switch self {
        case .power: " W"
        case .cpuTemp, .gpuTemp, .battery: "°C"
        default: "%"
        }
    }
}

private struct MonitorRow: Identifiable {
    let metric: MonitorMetric
    let current: Double?
    let samples: [MonitorBucket]
    var id: MonitorMetric { metric }
    var minimum: Double? { samples.lazy.map(\.minimum).min() }
    var maximum: Double? { samples.lazy.map(\.maximum).max() }
    var average: Double? {
        guard !samples.isEmpty else { return nil }
        return samples.reduce(0) { $0 + $1.sum } / Double(samples.reduce(0) { $0 + $1.count })
    }
    func display(_ value: Double?) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(1))) + metric.unit
    }
}

/// Batch line segments into paths, without a SwiftUI view per sample. A faint
/// min/max stroke preserves brief spikes in the minute-resolution overview.
private struct TrendPlot: View {
    let rows: [MonitorRow]
    let start: TimeInterval
    let end: TimeInterval

    private var bounds: ClosedRange<Double> {
        let peak = rows.compactMap(\.maximum).max() ?? 0
        switch rows.first?.metric {
        case .cpuTemp:
            let low = floor(((rows.compactMap(\.minimum).min() ?? 25) - 2) / 5) * 5
            return low...max(low + 20, ceil((peak + 2) / 5) * 5)
        case .power: return 0...max(4, ceil(peak * 1.1 / 4) * 4)
        default: return 0...100
        }
    }

    var body: some View {
        let scale = bounds
        let unit = rows.first?.metric.unit ?? ""
        let span = end - start
        Canvas { context, size in
            let plot = CGRect(x: 46, y: 8, width: max(1, size.width - 52), height: max(1, size.height - 31))
            func x(_ time: Double) -> CGFloat { plot.minX + (time - start) / span * plot.width }
            func y(_ value: Double) -> CGFloat {
                plot.maxY - (value - scale.lowerBound) / (scale.upperBound - scale.lowerBound) * plot.height
            }
            for i in 0...4 {
                let n = scale.lowerBound + Double(i) * (scale.upperBound - scale.lowerBound) / 4
                var path = Path()
                path.move(to: .init(x: plot.minX, y: y(n)))
                path.addLine(to: .init(x: plot.maxX, y: y(n)))
                context.stroke(path, with: .color(.secondary.opacity(0.35)), lineWidth: 0.5)
                let text = Text(n.formatted(.number.precision(.fractionLength(0...1))) + unit)
                context.draw(text.font(.caption2).foregroundColor(.secondary),
                             at: .init(x: plot.minX - 6, y: y(n)), anchor: .trailing)
            }
            for i in 0..<4 {
                let time = start + (Double(i) + 0.5) / 4 * span
                var path = Path()
                path.move(to: .init(x: x(time), y: plot.minY))
                path.addLine(to: .init(x: x(time), y: plot.maxY))
                context.stroke(path, with: .color(.secondary.opacity(0.35)), style: .init(lineWidth: 0.5, dash: [3, 4]))
                let format = span <= 900 ? Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute().second()
                                         : Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute()
                let text = Text(Date(timeIntervalSince1970: time), format: format)
                context.draw(text.font(.caption2).foregroundColor(.secondary),
                             at: .init(x: x(time), y: plot.maxY + 12))
            }
            for row in rows {
                var line = Path()
                var peaks = Path()
                var dots = Path()
                var previous: Int?
                for bucket in row.samples {
                    let point = CGPoint(x: x(bucket.end), y: y(bucket.mean))
                    if previous != bucket.segment {
                        line.move(to: point)
                        dots.addEllipse(in: CGRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2))
                    } else {
                        line.addLine(to: point)
                    }
                    if bucket.minimum < bucket.maximum {
                        peaks.move(to: .init(x: point.x, y: y(bucket.minimum)))
                        peaks.addLine(to: .init(x: point.x, y: y(bucket.maximum)))
                    }
                    previous = bucket.segment
                }
                if let point = line.currentPoint {
                    dots.addEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                }
                context.stroke(peaks, with: .color(row.metric.tint.opacity(0.35)), lineWidth: 1)
                context.stroke(line, with: .color(row.metric.tint), style: .init(lineWidth: 1.8, lineJoin: .round))
                context.fill(dots, with: .color(row.metric.tint))
            }
        }
    }
}

private struct MonitorVisibility: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.changed = changed
        return view
    }

    func updateNSView(_ view: Observer, context: Context) { view.changed = changed }

    final class Observer: NSView {
        var changed: ((Bool) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let window {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh),
                    name: NSWindow.didChangeOcclusionStateNotification, object: window)
            }
            refresh()
        }

        @objc private func refresh() {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                changed?(window?.occlusionState.contains(.visible) == true)
            }
        }
    }
}
