import Foundation
import Darwin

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
    private let cancellation = Pipe()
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
            if cancelled { terminateLocked() }
        }
        let data: Data
        do {
            data = try readOutput()
        } catch {
            cancel()
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard !lock.withLock({ cancelled }) else { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            throw SystemProfilerError.failed(process.terminationStatus)
        }
        return data
    }

    // A descendant may still hold stdout after the profiler exits. A
    // second pipe interrupts the blocking wait on cancellation, even then.
    private func readOutput() throws -> Data {
        let fd = output.fileHandleForReading.fileDescriptor
        let cancelFD = cancellation.fileHandleForReading.fileDescriptor
        var sources = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                       pollfd(fd: cancelFD, events: Int16(POLLIN), revents: 0)]
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var data = Data()
        while true {
            if Darwin.poll(&sources, 2, -1) < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if sources[1].revents != 0 { throw CancellationError() }
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 { return data }
            if count < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            data.append(contentsOf: buffer.prefix(count))
        }
    }

    func cancel() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
            try? cancellation.fileHandleForWriting.close()
            if started { terminateLocked() }
        }
    }

    private func terminateLocked() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(300)) { [weak self] in
            guard let self, process.isRunning else { return }
            Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }
}
