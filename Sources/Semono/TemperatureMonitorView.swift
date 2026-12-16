import Charts
import SwiftUI

private extension TemperatureSource {
    var tint: Color {
        switch self {
        case .cpu: .orange
        case .gpu: .indigo
        case .battery: .teal
        }
    }

    var symbol: String {
        switch self {
        case .cpu: "cpu"
        case .gpu: "display"
        case .battery: "battery.75percent"
        }
    }
}

struct TemperatureMonitorView: View {
    @ObservedObject var history: TemperatureHistory
    @ObservedObject private var locale = LocaleManager.shared
    @State private var minutes = 1
    @State private var expanded = false

    private func t(_ key: String) -> String { locale.localized(key) }

    var body: some View {
        let latest = history.entries.last
        let current = latest?.readings ?? TemperatureReadings()
        let end = latest?.date ?? Date()
        let start = end.addingTimeInterval(-Double(minutes * 60))
        let entries = history.entries.filter { $0.date >= start }

        VStack(spacing: 16) {
            HStack(spacing: 14) {
                ForEach(TemperatureSource.allCases) { source in
                    summary(source, current: current[source], values: entries.compactMap { $0.readings[source] })
                }
            }

            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(t("Temperature Trend")).font(.headline)
                    Spacer()
                    Picker(t("Temperature Trend"), selection: $minutes) {
                        ForEach([1, 5, 15], id: \.self) { range in
                            Text("\(range) \(t("min"))").tag(range)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 212)
                }
                TemperatureChart(entries: entries, domain: start...end)
                    .frame(height: 178)
                    .overlay {
                        if entries.allSatisfy({ $0.readings.sensors.isEmpty }) {
                            Text(t("No sensor data")).foregroundStyle(.secondary)
                        }
                    }
                HStack(spacing: 16) {
                    ForEach(TemperatureSource.allCases) { source in
                        HStack(spacing: 6) {
                            Circle().fill(source.tint).frame(width: 8, height: 8)
                            Text(label(source))
                        }
                    }
                    Spacer()
                    if let latest {
                        Image(systemName: "arrow.clockwise")
                        Text(latest.date, format: .dateTime.hour().minute().second())
                            .monospacedDigit().padding(.leading, -10)
                    }
                    Text(t("Every 3 seconds"))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .temperaturePanel()

            DisclosureGroup(isExpanded: $expanded) {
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
                                        .background(source.tint.opacity(0.09), in: .rect(cornerRadius: 7))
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
            .temperaturePanel()
        }
    }

    private func label(_ source: TemperatureSource) -> String {
        source == .battery ? t("Battery") : source.rawValue
    }

    private func formatted(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(1))) ?? "—"
    }

    private func summary(_ source: TemperatureSource, current: Double?, values: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: source.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(source.tint)
                    .frame(width: 30, height: 30)
                    .background(source.tint.opacity(0.12), in: .rect(cornerRadius: 8))
                Text(label(source)).font(.headline)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(formatted(current))
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                Text("°C").font(.title3).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Label(values.min().map { formatted($0) + "°" } ?? "—", systemImage: "arrow.down")
                Label(values.max().map { formatted($0) + "°" } ?? "—", systemImage: "arrow.up")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .leading)
        .temperaturePanel()
    }
}

private extension View {
    func temperaturePanel() -> some View {
        padding(18)
            .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.42), lineWidth: 0.75)
            }
    }
}

private struct TemperatureChart: View {
    let entries: [TemperatureHistory.Entry]
    let domain: ClosedRange<Date>

    // Keep the outer labels away from the plot edges at every window size.
    private var ticks: [Date] {
        let span = domain.upperBound.timeIntervalSince(domain.lowerBound)
        return [1, 3, 5, 7, 9].map { domain.lowerBound.addingTimeInterval(span * Double($0) / 10) }
    }

    private var bounds: ClosedRange<Double> {
        let values = entries.flatMap { entry in TemperatureSource.allCases.compactMap { entry.readings[$0] } }
        let bottom = floor(((values.min() ?? 25) - 2) / 5) * 5
        let top = ceil(((values.max() ?? 50) + 2) / 5) * 5
        return bottom...max(bottom + 10, top)
    }

    var body: some View {
        Chart {
            ForEach(TemperatureSource.allCases) { source in
                ForEach(entries) { entry in
                    if let value = entry.readings[source] {
                        LineMark(x: .value("Time", entry.date), y: .value("°C", value),
                                 series: .value("Sensor", entry.series(source)))
                            .foregroundStyle(source.tint)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
                        if entry.date == entries.last?.date {
                            PointMark(x: .value("Time", entry.date), y: .value("°C", value))
                                .symbolSize(40)
                                .foregroundStyle(source.tint)
                        }
                    }
                }
            }
        }
        .chartXScale(domain: domain, range: .plotDimension(padding: 5))
        .chartYScale(domain: bounds)
        .chartXAxis {
            AxisMarks(values: ticks) { tick in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4]))
                AxisValueLabel(anchor: .top) {
                    if let date = tick.as(Date.self) {
                        Text(date, format: .dateTime.hour().minute().second()).monospacedDigit()
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.6))
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text("\(number.formatted())°") }
                }
            }
        }
    }
}
