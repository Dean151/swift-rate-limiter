//
//  MIT License
//
//  Copyright (c) 2026 Thomas Durand
//
//  Permission is hereby granted, free of charge, to any person obtaining a copy
//  of this software and associated documentation files (the "Software"), to deal
//  in the Software without restriction, including without limitation the rights
//  to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//  copies of the Software, and to permit persons to whom the Software is
//  furnished to do so, subject to the following conditions:
//
//  The above copyright notice and this permission notice shall be included in all
//  copies or substantial portions of the Software.
//
//  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//  AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//  OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//  SOFTWARE.
//

import Testing
@testable import RateLimiter

/// A clock that only moves when told to.
private final class ManualClock: Clock, @unchecked Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    // Only used from one task at a time.
    private(set) var now = Instant(offset: .zero)
    let minimumResolution = Duration.zero

    func advance(by duration: Duration) { now = now.advanced(by: duration) }
    func sleep(until deadline: Instant, tolerance: Duration?) async throws { now = max(now, deadline) }
}

private struct StorageError: Error, CustomStringConvertible {
    var description: String { "failed for secret" }
}

private struct FailingStorage: RateLimitStorage {
    var error: any Error
    func consume(_ cost: Int, for key: String, policy: RateLimitPolicy) async throws -> RateLimitResult { throw error }
    func reset(_ key: String) async throws { throw error }
}

private let policies: [RateLimitPolicy] = [
    .fixedWindow(limit: 7, per: .milliseconds(100)),
    .slidingWindow(limit: 7, per: .milliseconds(100)),
    .slidingWindow(limit: 1, per: .milliseconds(3)),
    .tokenBucket(capacity: 7, refill: 3, per: .milliseconds(100)),
    .tokenBucket(capacity: 5, refill: 900, per: .milliseconds(100)),
]

@Suite struct RateLimiterTests {
    private let clock = ManualClock()

    private func limiter(_ policy: RateLimitPolicy) -> RateLimiter {
        RateLimiter(policy: policy, storage: InMemoryRateLimitStorage(clock: clock))
    }

    @Test func fixedWindow() async throws {
        let limiter = limiter(.fixedWindow(limit: 2, per: .minutes(1)))
        #expect(try await limiter.consume("a").remaining == 1)
        clock.advance(by: .seconds(20))
        let last = try await limiter.consume("a")
        #expect(last.isAccepted && last.remaining == 0 && last.retryAfter == nil)
        #expect(last.resetAfter == .seconds(40))
        let rejected = try await limiter.consume("a")
        #expect(!rejected.isAccepted && rejected.retryAfter == .seconds(40))
        #expect(try await limiter.consume("b").isAccepted)
        clock.advance(by: .seconds(40))
        #expect(try await limiter.consume("a").remaining == 1)
    }

    @Test func slidingWindow() async throws {
        let limiter = limiter(.slidingWindow(limit: 4, per: .seconds(60)))
        for _ in 0..<4 { #expect(try await limiter.consume("a").isAccepted) }
        // A fixed window would accept four more.
        clock.advance(by: .seconds(60))
        let rejected = try await limiter.consume("a")
        #expect(!rejected.isAccepted && rejected.retryAfter == .seconds(15))
        clock.advance(by: .seconds(15))
        #expect(try await limiter.consume("a").isAccepted)
        #expect(try await limiter.consume("a").isAccepted == false)
    }

    @Test func tokenBucket() async throws {
        let limiter = limiter(.tokenBucket(capacity: 3, refill: 1, per: .seconds(10)))
        #expect(try await limiter.consume("a", cost: 3).remaining == 0)
        let rejected = try await limiter.consume("a", cost: 2)
        #expect(!rejected.isAccepted && rejected.retryAfter == .seconds(20) && rejected.resetAfter == .seconds(30))
        clock.advance(by: .seconds(20))
        #expect(try await limiter.consume("a", cost: 2).isAccepted)
        // Never more than the capacity.
        clock.advance(by: .seconds(86_400))
        #expect(try await limiter.consume("a").remaining == 2)
    }

    @Test func reset() async throws {
        let limiter = limiter(.fixedWindow(limit: 1, per: .hours(1)))
        try await limiter.consume("a")
        #expect(try await limiter.consume("a").isAccepted == false)
        try await limiter.reset("a")
        #expect(try await limiter.consume("a").isAccepted)
    }

    @Test(arguments: [-1, 0, 4]) func refusesImpossibleCosts(cost: Int) async throws {
        let limiter = limiter(.fixedWindow(limit: 3, per: .seconds(1)))
        let error = await #expect(throws: RateLimitError.self) {
            try await limiter.consume("a", cost: cost)
        }
        guard case .invalidCost(cost, limit: 3) = error else {
            Issue.record("Unexpected error: \(String(describing: error))")
            return
        }
    }

    @Test func wrapsStorageErrors() async throws {
        let limiter = RateLimiter(
            policy: .fixedWindow(limit: 1, per: .seconds(1)), storage: FailingStorage(error: StorageError())
        )
        for operation in [{ _ = try await limiter.consume("secret") }, { try await limiter.reset("secret") }] {
            let error = try #require(await #expect(throws: RateLimitError.self) { try await operation() })
            guard case .storageUnavailable(let underlying) = error else {
                Issue.record("Unexpected error: \(error)")
                continue
            }
            #expect(underlying is StorageError)
            #expect(!error.description.contains("secret"))
        }
    }

    @Test func cancellationIsNotAStorageFailure() async {
        let policy = RateLimitPolicy.fixedWindow(limit: 1, per: .seconds(1))
        await #expect(throws: CancellationError.self) {
            try await RateLimiter(policy: policy, storage: FailingStorage(error: CancellationError())).consume("a")
        }
        // Clients may report a cancellation with an error of their own.
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await RateLimiter(policy: policy, storage: FailingStorage(error: StorageError())).consume("a")
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func policiesDoNotShareTheirState() async throws {
        let storage = InMemoryRateLimitStorage(clock: clock)
        let short = RateLimiter(policy: .fixedWindow(limit: 1, per: .seconds(1)), storage: storage)
        let long = RateLimiter(policy: .tokenBucket(capacity: 1, refill: 1, per: .days(1)), storage: storage)
        #expect(try await short.consume("a").isAccepted)
        #expect(try await long.consume("a").isAccepted)
    }

    @Test func neverAcceptsMoreThanTheLimitConcurrently() async throws {
        let limiter = limiter(.slidingWindow(limit: 10, per: .minutes(1)))
        let accepted = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<200 { group.addTask { try await limiter.consume("a").isAccepted } }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(accepted == 10)
    }

    @Test func forgetsExpiredKeys() async throws {
        let storage = InMemoryRateLimitStorage(clock: clock)
        let limiter = RateLimiter(policy: .fixedWindow(limit: 1, per: .seconds(1)), storage: storage)
        for key in 0..<1024 { try await limiter.consume("\(key)") }
        clock.advance(by: .seconds(1))
        try await limiter.consume("last")
        #expect(await storage.count == 1)
    }

    /// `retryAfter` and `resetAfter` are exact, to the millisecond.
    @Test(arguments: policies) func delaysAreExact(policy: RateLimitPolicy) {
        var state = RateLimitState(at: 0)
        var now = 0
        var rejections = 0
        for _ in 0..<20_000 {
            now += Int.random(in: 0...30)
            let cost = Int.random(in: 1...policy.limit)
            let result = state.consume(cost, policy: policy, at: now)
            #expect((0...policy.limit).contains(result.remaining))

            var later = state
            let reset = now + result.resetAfter.millisecondsRoundedUp
            #expect(later.consume(policy.limit, policy: policy, at: reset).isAccepted)

            guard let retryAfter = result.retryAfter?.millisecondsRoundedUp else { continue }
            rejections += 1
            #expect(retryAfter > 0)
            var tooEarly = state, onTime = state
            #expect(!tooEarly.consume(cost, policy: policy, at: now + retryAfter - 1).isAccepted)
            #expect(onTime.consume(cost, policy: policy, at: now + retryAfter).isAccepted)
        }
        #expect(rejections > 100)
    }

    @Test(arguments: policies) func toleratesAClockSetBack(policy: RateLimitPolicy) {
        var state = RateLimitState(at: 1000)
        #expect(state.consume(policy.limit, policy: policy, at: 1000).isAccepted)
        #expect(!state.consume(1, policy: policy, at: 0).isAccepted)
    }

    @Test func largeValuesDoNotOverflow() {
        let limit = (1 << 60) / 86_400_000
        for policy in [
            RateLimitPolicy.fixedWindow(limit: limit, per: .days(1)),
            .slidingWindow(limit: limit, per: .days(1)),
            .tokenBucket(capacity: limit, refill: 1 << 60, per: .days(1)),
        ] {
            var state = RateLimitState(at: 0)
            for now in [0, 1, 86_400_000, 90_000_000, 1 << 50] {
                _ = state.consume(limit, policy: policy, at: now)
            }
        }
    }

    @Test func httpHeaders() async throws {
        let limiter = limiter(.tokenBucket(capacity: 3, refill: 2, per: .seconds(5)))
        let accepted = try await limiter.consume("a", cost: 3).httpHeaders()
        #expect(accepted.map(\.name) == ["RateLimit-Policy", "RateLimit"])
        #expect(accepted.map(\.value) == [#""default";q=3;w=8"#, #""default";a=0;w=8"#])
        let rejected = try await limiter.consume("a").httpHeaders(name: "a\"\r\nb\\é")
        #expect(rejected.map(\.name) == ["RateLimit-Policy", "RateLimit", "Retry-After"])
        #expect(rejected.map(\.value) == [#""ab";q=3;w=8"#, #""ab";a=0;w=3"#, "3"])
    }

    @Test func periods() {
        #expect(RateLimitPolicy.Period(.seconds(90)).milliseconds == 90_000)
        #expect(RateLimitPolicy.Period(.microseconds(1)).milliseconds == 1)
        #expect(RateLimitPolicy.Period.minutes(15).milliseconds == 900_000)
    }
}
