import Combine
import SwiftUI

@MainActor
final class StorageModel: ObservableObject {
    @Published private(set) var root: URL?
    @Published private(set) var report: StorageReport?
    @Published private(set) var running = false
    @Published private(set) var moving = false
    @Published private(set) var ignored = Set<URL>()
    @Published var duplicates = false
    @Published var failure: String?
    private var worker: Task<StorageReport, Error>?
    private var operation: Task<Void, Error>?
    private var revision = 0

    func choose(_ start: URL? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.directoryURL = start
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let root, root != url { duplicates = false }
        root = url
        ignored.removeAll()
        scan()
    }

    func ignore(_ url: URL?) {
        if let url { ignored.insert(url) } else { ignored.removeAll() }
        scan()
    }

    func trash(_ index: Int, scanID: UUID) {
        guard !moving, !running, let report, report.id == scanID else { return }
        moving = true
        let token = revision
        let task = Task.detached(priority: .userInitiated) { try StorageTrash.move(index, in: report) }
        operation = task
        Task {
            let result = await task.result
            guard revision == token else { return }
            moving = false
            operation = nil
            if case .failure(let error) = result {
                let chinese = LocaleManager.shared.currentLanguage.usesChineseTechnicalLabels
                failure =
                    error is StorageTrash.Failure
                    ? (chinese ? "项目已变化或无法完整核对，已停止删除。" : "The item changed or could not be verified.")
                    : error.localizedDescription
            }
            scan()
        }
    }

    func scan() {
        guard !moving, let root else { return }
        cancel()
        report = nil
        running = true
        let token = revision
        let task = Task.detached(priority: .utility) { [ignored, duplicates] in
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            var scanner = StorageScan(root: root, ignored: ignored, duplicates: duplicates)
            return try scanner.run()
        }
        worker = task
        Task {
            let result = try? await task.value
            guard token == revision else { return }
            report = result
            running = false
            worker = nil
        }
    }

    func cancel() {
        revision += 1
        worker?.cancel()
        worker = nil
        running = false
    }

    func close() {
        operation?.cancel()
        operation = nil
        moving = false
        failure = nil
        cancel()
        report = nil
        root = nil
        ignored.removeAll()
        duplicates = false
    }
}
