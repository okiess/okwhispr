import Foundation
import Testing
@testable import OkWhisprCore

@Suite struct SharedLoadTests {

    private struct Failure: Error {}

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    @Test func concurrentCallersShareOneLoad() async throws {
        let shared = SharedLoad<String, Int>()
        let counter = Counter()
        let operation: @Sendable () async throws -> Int = {
            try await Task.sleep(nanoseconds: 50_000_000)
            return counter.next()
        }
        async let first = shared.load("a", using: operation)
        async let second = shared.load("a", using: operation)
        let results = try await [first, second]
        #expect(results == [1, 1])
        #expect(counter.value == 1)
        #expect(shared.value == 1)
        #expect(try await shared.load("a", using: operation) == 1)
    }

    @Test func failedLoadIsRetried() async throws {
        let shared = SharedLoad<String, Int>()
        await #expect(throws: Failure.self) { try await shared.load("a") { throw Failure() } }
        #expect(shared.value == nil)
        #expect(try await shared.load("a") { 7 } == 7)
    }

    @Test func resetReleasesTheValueAndLoadsAgain() async throws {
        let shared = SharedLoad<String, Int>()
        let counter = Counter()
        _ = try await shared.load("a") { counter.next() }
        shared.reset()
        #expect(shared.value == nil)
        #expect(try await shared.load("a") { counter.next() } == 2)
    }

    @Test func otherKeyReplacesTheValue() async throws {
        let shared = SharedLoad<String, Int>()
        _ = try await shared.load("a") { 1 }
        #expect(try await shared.load("b") { 2 } == 2)
        #expect(shared.value == 2)
    }

    @Test func outdatedLoadDoesNotOverwriteANewerOne() async throws {
        let shared = SharedLoad<String, Int>()
        async let slow = shared.load("a") { try await Task.sleep(nanoseconds: 150_000_000); return 1 }
        try await Task.sleep(nanoseconds: 50_000_000)
        _ = try await shared.load("b") { 2 }
        #expect(try await slow == 1)
        #expect(shared.value == 2)
    }
}
