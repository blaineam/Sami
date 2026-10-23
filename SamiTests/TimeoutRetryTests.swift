//
//  TimeoutRetryTests.swift
//  SamiTests
//
//  A read from a mounted remote volume can time out while its download
//  carries on; the same read a moment later succeeds. Only timeouts are
//  retried, and only so many times.
//

import Foundation
import Testing

@testable import Sami

@Suite("Timeout retries")
struct TimeoutRetryTests {
    private let timeout = NSError(domain: NSPOSIXErrorDomain, code: Int(ETIMEDOUT))

    @Test("A read that times out is tried again, and the later success is returned")
    func retriesTimeouts() async throws {
        var calls = 0
        let value = try await LatheMetadata.retryingTimeouts(attempts: 3, pause: .milliseconds(1)) {
            calls += 1
            if calls < 3 { throw timeout }
            return "header"
        }
        #expect(value == "header")
        #expect(calls == 3)
    }

    @Test("It gives up after the last attempt, with the timeout")
    func givesUp() async {
        var calls = 0
        await #expect(throws: NSError.self) {
            try await LatheMetadata.retryingTimeouts(attempts: 3, pause: .milliseconds(1)) {
                calls += 1
                throw timeout
            } as String
        }
        #expect(calls == 3)
    }

    @Test("Any other failure is reported at once")
    func otherErrorsAreNotRetried() async {
        var calls = 0
        let missing = CocoaError(.fileReadNoSuchFile)
        await #expect(throws: CocoaError.self) {
            try await LatheMetadata.retryingTimeouts(attempts: 3, pause: .milliseconds(1)) {
                calls += 1
                throw missing
            } as String
        }
        #expect(calls == 1)
    }

    @Test("A timeout is recognised wrapped, underlying, or as Lathe's text")
    func recognisesTimeouts() {
        #expect(LatheMetadata.isTimeout(timeout))
        #expect(LatheMetadata.isTimeout(URLError(.timedOut)))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileReadUnknownError,
                              userInfo: [NSUnderlyingErrorKey: timeout])
        #expect(LatheMetadata.isTimeout(wrapped))
        let text = NSError(domain: "Lathe", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Reading 50 First Dates.mp4 failed: The operation couldn’t be completed. Operation timed out",
        ])
        #expect(LatheMetadata.isTimeout(text))
        #expect(!LatheMetadata.isTimeout(CocoaError(.fileReadNoSuchFile)))
    }
}
