import Foundation

/// Per-window cache of `system_profiler` reports. Each data type is fetched
/// lazily and remembered for the lifetime of the Device Information window;
/// Refresh replaces the entry without emptying the view first.
@MainActor
final class DeviceInfoStore: ObservableObject {
    @Published private(set) var reports: [DeviceCategory: DeviceReport] = [:]
    @Published private(set) var failures: [DeviceCategory: String] = [:]
    @Published private(set) var loading: Set<DeviceCategory> = []

    private var task: Task<Void, Never>?
    private let fetch: @Sendable (DeviceCategory) async throws -> DeviceReport

    init(fetch: @escaping @Sendable (DeviceCategory) async throws -> DeviceReport = SystemProfilerClient.report) {
        self.fetch = fetch
    }

    func report(for category: DeviceCategory) -> DeviceReport? {
        reports[category]
    }

    func failure(for category: DeviceCategory) -> String? {
        failures[category]
    }

    func isLoading(_ category: DeviceCategory) -> Bool {
        loading.contains(category)
    }

    func cancel() {
        task?.cancel()
        task = nil
        if !loading.isEmpty { loading.removeAll() }
    }

    func load(_ category: DeviceCategory, force: Bool = false) {
        if !force, isLoading(category) { return }
        cancel()
        if !force, reports[category] != nil { return }

        failures[category] = nil
        loading.insert(category)
        task = Task { [weak self, fetch] in
            defer {
                if !Task.isCancelled {
                    self?.loading.remove(category)
                    self?.task = nil
                }
            }
            do {
                try Task.checkCancellation()
                let report = try await fetch(category)
                try Task.checkCancellation()
                self?.reports[category] = report
            } catch is CancellationError {
                // A cancelled refresh leaves the cached report untouched.
            } catch {
                guard !Task.isCancelled else { return }
                self?.failures[category] = error.localizedDescription
            }
        }
    }
}
