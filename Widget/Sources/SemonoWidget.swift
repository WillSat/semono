import SwiftUI
import WidgetKit

struct StorageEntry: TimelineEntry, Sendable {
    let date: Date
    let disk: DiskSpace?
    let diskChange: Int64?
    let memory: MemoryDay
    let battery: BatteryDay?
    let language: String?

    static var example: Self {
        let hours: [Double?] = [0.35, 0.37, 0.32, 0.36, 0.42, 0.41, 0.39, 0.48,
                                0.52, 0.67, 0.56, 0.58, 0.6, 0.66, 0.53, 0.44,
                                0.48, 0.54, 0.56, 0.71, 0.77, 0.65, 0.58, 0.57]
        return Self(date: .now, disk: DiskSpace(available: 186_000_000_000, total: 494_000_000_000),
                    diskChange: -3_200_000_000,
                    memory: MemoryDay(average: 0.52, hours: hours, count: 1440),
                    battery: nil, language: nil)
    }
}

struct StorageProvider: TimelineProvider {
    let kind: WidgetKind
    // WidgetKit may request each kind concurrently. Serialize read-modify-write
    // so a disk refresh cannot overwrite a memory sample (or vice versa).
    private static let historyLock = NSLock()

    func placeholder(in context: Context) -> StorageEntry { .example }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (StorageEntry) -> Void) {
        completion(context.isPreview && kind != .battery ? .example : current(record: false))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<StorageEntry>) -> Void) {
        let entry = current(record: true)
        let interval = WidgetRefresh.interval(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(interval))))
    }

    private func current(record: Bool) -> StorageEntry {
        let host = WidgetHistory.load(from: WidgetFiles.sharedHistory)
        if kind == .battery {
            let now = Date()
            #if SEMONO_POWERLOG
            let day = BatteryDay.systemReadings(PowerlogBattery.readings(at: now), at: now)
            #else
            let day: BatteryDay? = nil
            #endif
            return StorageEntry(date: now, disk: nil, diskChange: nil,
                                memory: MemoryDay(average: nil, hours: [], count: 0),
                                battery: day, language: host.language)
        }
        let file = URL.applicationSupportDirectory.appendingPathComponent("widget-samples-v1.plist")
        return Self.historyLock.withLock {
            let now = Date()
            var local = WidgetHistory.load(from: file)
            let sample = local.refresh(at: now, record: record, displayAwake: DisplayState.displayIsAwake(), kind: kind)
            if sample.needsSave { try? local.save(to: file) }
            let archive = kind == .memory || kind == .combined ? WidgetMemoryArchive.summary(at: now) : nil
            let memory = archive ?? host.summary(at: now, fallback: local)
            return StorageEntry(date: now, disk: sample.disk, diskChange: sample.change,
                                memory: memory, battery: nil,
                                language: host.language)
        }
    }
}

@main
struct SemonoWidgets: WidgetBundle {
    var body: some Widget {
        SemonoWidget()
        DiskWidget()
        MemoryWidget()
        #if SEMONO_POWERLOG
        BatteryWidget()
        #endif
    }
}

@MainActor
private func configuration(for kind: WidgetKind) -> some WidgetConfiguration {
    StaticConfiguration(kind: kind.rawValue, provider: StorageProvider(kind: kind)) { entry in
        StorageCard(entry: entry, kind: kind)
            .widgetURL(URL(string: "semono://monitor"))
            .containerBackground(for: .widget) { WidgetBackground() }
    }
    .supportedFamilies([.systemSmall])
}

struct SemonoWidget: Widget {
    var body: some WidgetConfiguration {
        configuration(for: .combined)
            .configurationDisplayName("Storage & Memory")
            .description("Available startup disk space and average memory use over the last 24 hours.")
    }
}

struct DiskWidget: Widget {
    var body: some WidgetConfiguration {
        configuration(for: .disk)
            .configurationDisplayName("Disk")
            .description("Available startup disk space and change since yesterday.")
    }
}

struct MemoryWidget: Widget {
    var body: some WidgetConfiguration {
        configuration(for: .memory)
            .configurationDisplayName("Memory")
            .description("Average memory use and hourly readings over the last 24 hours.")
    }
}

struct BatteryWidget: Widget {
    var body: some WidgetConfiguration {
        configuration(for: .battery)
            .configurationDisplayName("Battery")
            .description("Average hourly drain while not charging and battery levels over the last 24 hours.")
    }
}
