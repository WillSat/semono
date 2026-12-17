import Foundation
import Testing
@testable import Semono

struct DeviceLoadingTests {
    @Test func backgroundSearchMatchesNestedLocalizedRows() async throws {
        let json = #"""
        {"SPHardwareDataType":[{"_name":"Mac","_items":[
            {"_name":"Main","physical_memory":"16 GB"},
            {"_name":"Peripheral","version":"1.0"}
        ]}]}
        """#
        let report = try SystemProfilerReportBuilder.build(category: .hardware, json: Data(json.utf8))
        let result = try await report.search("内存", chinese: true)
        #expect(result.first?.collections.first?.items.map(\.title) == [.literal("Main")])
        #expect(try await report.search("内存", chinese: false).isEmpty)
        #expect(try await report.search("Mac", chinese: false) == report.items)
    }

    @Test @MainActor func switchingToCachedCategoryCancelsPendingFetch() async throws {
        let store = DeviceInfoStore { category in
            if category == .software { try await Task.sleep(for: .seconds(30)) }
            return DeviceReport(category: category, items: [], fetchedAt: Date())
        }
        defer { store.cancel() }
        store.load(.hardware)
        let deadline = ContinuousClock.now + .seconds(8)
        while store.isLoading(.hardware), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let initial = try #require(store.report(for: .hardware))
        store.load(.software)
        #expect(store.isLoading(.software))
        store.load(.hardware)
        #expect(store.loading.isEmpty)
        #expect(store.report(for: .hardware) == initial)
        #expect(store.failure(for: .software) == nil)
        store.load(.hardware, force: true)
        store.cancel()
        #expect(store.loading.isEmpty)
        #expect(store.report(for: .hardware) == initial)
    }

    @Test @MainActor func cancelledBeforeLaunchNeverStartsProfiler() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = folder.appendingPathComponent("profiler")
        let marker = folder.appendingPathComponent("started")
        try "#!/bin/sh\necho started > \"$2\"\n".write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let task = Task { @MainActor in
            try await SystemProfilerClient.run(dataType: marker.path, executable: stub)
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        _ = try await SystemProfilerClient.run(dataType: marker.path, executable: stub)
        #expect(FileManager.default.fileExists(atPath: marker.path))
    }

    @Test(arguments: [false, true])
    func cancellationTerminatesRunningChildAndUnblocksNextRequest(ignoresTermination: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stub = folder.appendingPathComponent("profiler")
        let marker = folder.appendingPathComponent("started")
        let trap = ignoresTermination ? "trap '' TERM" : ""
        try "#!/bin/sh\n\(trap)\necho started > \"$2\"\nexec /bin/sleep 15\n"
            .write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let task = Task { try await SystemProfilerClient.run(dataType: marker.path, executable: stub) }
        defer { task.cancel() }
        let deadline = ContinuousClock.now + .seconds(8)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(FileManager.default.fileExists(atPath: marker.path))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let result = try await SystemProfilerClient.run(dataType: "next", executable: URL(fileURLWithPath: "/bin/echo"))
        #expect(String(decoding: result, as: UTF8.self).contains("next"))
        #expect(ContinuousClock.now < deadline)
    }
}
