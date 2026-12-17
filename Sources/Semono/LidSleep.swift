import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt

/// A system switch, shared with pmset and other power utilities. Never infer
/// the current value from a saved preference or a previous authorization.
enum LidSleep {
    enum State: Equatable {
        case unavailable, off, on

        init(hasLid: Bool, sleepDisabled: Bool?) {
            guard hasLid, let sleepDisabled else {
                self = .unavailable
                return
            }
            self = sleepDisabled ? .on : .off
        }

        /// Never invert a stale checkmark if another utility changed the setting.
        func toggleTarget(checked: Bool) -> Bool? {
            switch (self, checked) {
            case (.off, false): true
            case (.on, true): false
            default: nil
            }
        }
    }

    static var state: State {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return .unavailable }
        defer { IOObjectRelease(root) }
        return State(hasLid: flag(kAppleClamshellStateKey, on: root) != nil,
                     sleepDisabled: flag("SleepDisabled", on: root))
    }

    static func flag(_ key: String, on root: io_service_t) -> Bool? {
        IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool
    }

    enum Result {
        case changed, cancelled, failed

        init(status: Int32, output: String) {
            switch (status, output.trimmingCharacters(in: .whitespacesAndNewlines)) {
            case (0, "changed"): self = .changed
            case (0, "cancelled"): self = .cancelled
            default: self = .failed
            }
        }
    }

    // The prompt is a separate argument, never interpolated into executable
    // code. Only the two fixed pmset commands can run as administrator.
    static func script(enable: Bool) -> String {
        """
        on run argv
            try
                do shell script "/usr/bin/pmset -a disablesleep \(enable ? 1 : 0)" with prompt (item 1 of argv) with administrator privileges
                return "changed"
            on error number -128
                return "cancelled"
            end try
        end run
        """
    }

    static func setEnabled(_ enable: Bool, prompt: String) async -> Result {
        let result: Result = await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", script(enable: enable), prompt]
            let output = Pipe()
            process.standardOutput = output
            process.terminationHandler = { process in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: Result(status: process.terminationStatus,
                                                      output: String(decoding: data, as: UTF8.self)))
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: .failed)
            }
        }
        guard result == .changed else { return result }
        // powerd may publish the new value just after pmset returns.
        for _ in 0..<10 {
            if state == (enable ? .on : .off) { return .changed }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return .failed
    }
}

/// Disabling system sleep can leave the panel lit on some MacBooks. Request
/// display sleep only on lid close, without changing display idle timers.
final class LidDisplayObserver {
    private let root: io_service_t
    private let port: IONotificationPortRef
    private var token: io_object_t = 0

    init?() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return nil }
        IONotificationPortSetDispatchQueue(port, .main)
        let status = IOServiceAddInterestNotification(port, root, kIOGeneralInterest, { _, service, message, argument in
            guard LidDisplayObserver.isClose(message: message, flags: UInt(bitPattern: argument)),
                  LidSleep.flag(kAppleClamshellStateKey, on: service) == true,
                  LidSleep.flag("SleepDisabled", on: service) == true,
                  LidDisplayObserver.onlyBuiltInDisplay else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
            process.arguments = ["displaysleepnow"]
            try? process.run()
        }, nil, &token)
        guard status == KERN_SUCCESS else { return nil }
    }

    static func isClose(message: UInt32, flags: UInt) -> Bool {
        // kIOPMMessageClamshellStateChange is a C macro unavailable in Swift.
        message == 0xe0034100 && flags & UInt(kClamshellStateBit) != 0
    }

    // displaysleepnow affects *all* displays, including mirrored ones.
    private static var onlyBuiltInDisplay: Bool {
        var displays = [CGDirectDisplayID](repeating: 0, count: 2)
        var count: UInt32 = 0
        return CGGetOnlineDisplayList(2, &displays, &count) == .success &&
            count == 1 && CGDisplayIsBuiltin(displays[0]) != 0
    }

    deinit {
        if token != 0 { IOObjectRelease(token) }
        IONotificationPortDestroy(port)
        if root != 0 { IOObjectRelease(root) }
    }
}
