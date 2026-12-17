import Foundation
import Synchronization
import Testing
@testable import Semono

struct UpdateCheckerTests {
    @Test func semanticVersionsCompareNumerically() {
        #expect(SemanticVersion("v2.2.0")! < SemanticVersion("v2.2.1")!)
        #expect(SemanticVersion("2.10.0")! > SemanticVersion("2.9.9")!)
        #expect(!(SemanticVersion("v2.2.0")! < SemanticVersion("2.2.0")!))
        #expect(SemanticVersion("2.2.0-beta")! < SemanticVersion("2.2.1")!)
        #expect(SemanticVersion("") == nil)
    }

    @Test @MainActor func disablingAutomaticChecksCancelsRequestsAndRetries() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UpdateStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        for mode in ["pending", "fail"] {
            let url = try #require(URL(string: "https://updates.invalid/" + mode))
            var enabled = true
            let before = UpdateStub.requests.withLock { $0 }
            let checker = UpdateChecker(session: session, releasesURL: url,
                                        automaticEnabled: { enabled }, retryDelay: .milliseconds(150))
            checker.checkForUpdates(manual: false)
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                if mode == "pending" ? UpdateStub.requests.withLock({ $0 > before }) : checker.state == .failed {
                    break
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            try #require(ContinuousClock.now < deadline)
            enabled = false
            checker.settingsChanged()
            #expect(!checker.isChecking)
            try await Task.sleep(for: .milliseconds(250))
            #expect(UpdateStub.requests.withLock { $0 } == before + 1)
            if mode == "pending" {
                #expect(checker.state == .idle)
                #expect(UpdateStub.cancelled.withLock { $0 })
            }
        }
    }

    @Test @MainActor func automaticUpdatesAreOnByDefault() {
        #expect(SettingsStore.Defaults.autoUpdateCheck)
    }
}

private final class UpdateStub: URLProtocol, @unchecked Sendable {
    static let requests = Mutex(0)
    static let cancelled = Mutex(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0 += 1 }
        if request.url?.lastPathComponent == "fail" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
    }

    override func stopLoading() {
        if request.url?.lastPathComponent == "pending" {
            Self.cancelled.withLock { $0 = true }
        }
    }
}
