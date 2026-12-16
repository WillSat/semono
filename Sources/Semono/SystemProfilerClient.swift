import Foundation

enum SystemProfilerError: LocalizedError {
    case launchFailed(String)
    case failed(Int32)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .launchFailed(let message):
            return "system_profiler could not be launched: \(message)"
        case .failed(let status):
            return "system_profiler exited with status \(status)."
        case .timedOut:
            return "system_profiler did not answer in time."
        }
    }
}

/// Runs `system_profiler -json <dataType>` off the main thread, with a
/// watchdog and cooperative cancellation. The JSON is decoded into the
/// immutable display tree before it leaves this type, so the main actor only
/// ever receives `Sendable` values.
enum SystemProfilerClient {
    private static let timeout: Duration = .seconds(30)

    @concurrent static func report(for category: DeviceCategory) async throws -> DeviceReport {
        try Task.checkCancellation()
        let data = try await json(for: category)
        try Task.checkCancellation()
        let report = try SystemProfilerReportBuilder.build(category: category, json: data, now: Date())
        try Task.checkCancellation()
        return report
    }

    private static func json(for category: DeviceCategory) async throws -> Data {
        try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await run(dataType: category.dataType)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw SystemProfilerError.timedOut
            }
            do {
                guard let data = try await group.next() else {
                    throw SystemProfilerError.failed(-1)
                }
                group.cancelAll()
                return data
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    // Keep blocking pipe reads off the cooperative pool. Serializing the
    // worker also bounds child count while a cancelled child is exiting.
    private static let worker = DispatchQueue(label: "com.semono.app.profiler", qos: .userInitiated)

    static func run(
        dataType: String,
        executable: URL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    ) async throws -> Data {
        try Task.checkCancellation()
        let box = SystemProfilerProcess(dataType: dataType, executable: executable)
        return try await withTaskCancellationHandler {
            let data: Data = try await withCheckedThrowingContinuation { continuation in
                worker.async {
                    continuation.resume(with: Result { try box.read() })
                }
            }
            try Task.checkCancellation()
            return data
        } onCancel: {
            box.cancel()
        }
    }
}

/// GCD workers don't inherit Task cancellation. Record it even before run()
/// returns, without making the cancelling thread wait for process launch.
private final class SystemProfilerProcess: @unchecked Sendable {
    private let process = Process()
    private let output = Pipe()
    private let lock = NSLock()
    private var cancelled = false
    private var started = false

    init(dataType: String, executable: URL) {
        process.executableURL = executable
        process.arguments = ["-json", dataType]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
    }

    func read() throws -> Data {
        guard !lock.withLock({ cancelled }) else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            throw SystemProfilerError.launchFailed(error.localizedDescription)
        }
        lock.withLock {
            started = true
            if cancelled, process.isRunning { process.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard !lock.withLock({ cancelled }) else { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            throw SystemProfilerError.failed(process.terminationStatus)
        }
        return data
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if started, process.isRunning { process.terminate() }
        }
    }
}
