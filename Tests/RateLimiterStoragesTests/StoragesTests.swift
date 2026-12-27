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

#if Valkey && Postgres
import Foundation
import Logging
import PostgresNIO
@testable import RateLimiter
import RateLimiterPostgres
import RateLimiterValkey
import Testing
import Valkey

private let environment = ProcessInfo.processInfo.environment

private final class ManualTime: @unchecked Sendable {
    // Only used from one task at a time.
    var now = 1_800_000_000_000
}

private let policies: [RateLimitPolicy] = [
    .fixedWindow(limit: 7, per: .seconds(100)),
    .slidingWindow(limit: 7, per: .seconds(100)),
    .tokenBucket(capacity: 7, refill: 3, per: .seconds(100)),
    .tokenBucket(capacity: 1000, refill: 7, per: .seconds(10)),
]

/// Needs servers: `VALKEY_HOST` and `POSTGRES_HOST`, and optionally
/// `VALKEY_PORT` and `POSTGRES_PORT`. The password of `postgres` is `postgres`.
@Suite struct StoragesTests {
    @Suite(.enabled(if: environment["VALKEY_HOST"] != nil))
    struct ValkeyTests {
        @available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
        private func withClient(_ body: (ValkeyClient) async throws -> Void) async throws {
            let client = ValkeyClient(
                .hostname(environment["VALKEY_HOST"]!, port: Int(environment["VALKEY_PORT"] ?? "") ?? 6379),
                logger: Logger(label: "tests")
            )
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { await client.run() }
                try await body(client)
                group.cancelAll()
            }
        }

        @available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
        @Test(arguments: policies) func matchesTheReference(policy: RateLimitPolicy) async throws {
            try await withClient { client in
                let time = ManualTime()
                let storage = ValkeyRateLimitStorage(client, prefix: "test:", now: { time.now })
                try await expectReference(storage, policy: policy, time: time)
            }
        }

        @available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
        @Test func behavesWithItsOwnClock() async throws {
            try await withClient { client in
                try await expectLimits(ValkeyRateLimitStorage(client, prefix: "test:"))
            }
        }

        @available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
        @Test func keysExpire() async throws {
            try await withClient { client in
                let key = UUID().uuidString
                let storage = ValkeyRateLimitStorage(client, prefix: "test:")
                _ = try await storage.consume(1, for: key, policy: .fixedWindow(limit: 1, per: .seconds(100)))
                let ttl = try await client.pttl(ValkeyKey("test:" + key))
                #expect((90_000...100_000).contains(Int(ttl)))
            }
        }

        @available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
        @Test func reloadsAForgottenScript() async throws {
            try await withClient { client in
                let limiter = RateLimiter(
                    policy: .fixedWindow(limit: 2, per: .minutes(1)), storage: ValkeyRateLimitStorage(client)
                )
                let key = UUID().uuidString
                #expect(try await limiter.consume(key).remaining == 1)
                _ = try await client.scriptFlush()
                #expect(try await limiter.consume(key).remaining == 0)
            }
        }
    }

    @Suite(.enabled(if: environment["POSTGRES_HOST"] != nil))
    struct PostgresTests {
        private func withClient(_ body: (PostgresClient) async throws -> Void) async throws {
            let client = PostgresClient(
                configuration: .init(
                    host: environment["POSTGRES_HOST"]!, port: Int(environment["POSTGRES_PORT"] ?? "") ?? 5432,
                    username: "postgres", password: "postgres", database: "postgres", tls: .disable
                ),
                backgroundLogger: Logger(label: "tests")
            )
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { await client.run() }
                do {
                    try await body(client)
                } catch let error as PSQLError {
                    Issue.record("\(String(reflecting: error))")
                }
                group.cancelAll()
            }
        }

        @Test(arguments: policies) func matchesTheReference(policy: RateLimitPolicy) async throws {
            try await withClient { client in
                let time = ManualTime()
                // Creating the same table twice at once can fail in Postgres.
                let table = "test \"\(policy.identifier)"
                let storage = PostgresRateLimitStorage(client, table: table, logger: nil, now: { time.now })
                try await storage.createTable()
                try await expectReference(storage, policy: policy, time: time)
            }
        }

        @Test func behavesWithItsOwnClock() async throws {
            try await withClient { client in
                let storage = PostgresRateLimitStorage(client)
                try await storage.createTable()
                try await expectLimits(storage)
            }
        }

        @Test func deletesExpiredRows() async throws {
            try await withClient { client in
                let storage = PostgresRateLimitStorage(client, table: "test_expiration")
                try await storage.createTable()
                try await storage.reset("short")
                try await storage.reset("long")
                _ = try await storage.consume(1, for: "short", policy: .fixedWindow(limit: 1, per: .milliseconds(1)))
                _ = try await storage.consume(1, for: "long", policy: .slidingWindow(limit: 1, per: .days(1)))
                try await Task.sleep(for: .milliseconds(20))
                try await storage.deleteExpired()
                var keys: [String] = []
                for try await key in try await client.query("SELECT key FROM test_expiration").decode(String.self) {
                    keys.append(key)
                }
                #expect(keys == ["long"])
            }
        }
    }
}

/// Applies the same random history to the storage and to the Swift
/// implementation, which must always agree.
private func expectReference(_ storage: some RateLimitStorage, policy: RateLimitPolicy, time: ManualTime) async throws {
    let key = UUID().uuidString
    var reference: RateLimitState?
    for _ in 0..<1500 {
        let step = Int.random(in: 0..<100)
        // Mostly short steps, some long pauses, and a clock sometimes set back.
        time.now += step < 90 ? .random(in: 0...20_000) : step < 97 ? .random(in: 0...250_000) : -.random(in: 0...5000)
        let cost = Int.random(in: 1...policy.limit)
        // Both start with the first attempt.
        var state = reference ?? RateLimitState(at: time.now)
        let expected = state.consume(cost, policy: policy, at: time.now)
        reference = state
        let result = try await storage.consume(cost, for: key, policy: policy)
        try #require(result == expected)
    }
    try await storage.reset(key)
}

private func expectLimits(_ storage: some RateLimitStorage) async throws {
    for policy: RateLimitPolicy in [
        .fixedWindow(limit: 10, per: .minutes(1)),
        .slidingWindow(limit: 10, per: .minutes(1)),
        .tokenBucket(capacity: 10, refill: 1, per: .minutes(1)),
    ] {
        let limiter = RateLimiter(policy: policy, storage: storage)
        let key = UUID().uuidString
        let accepted = try await withThrowingTaskGroup(of: Bool.self) { group in
            for _ in 0..<100 { group.addTask { try await limiter.consume(key).isAccepted } }
            return try await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(accepted == 10)
        let rejected = try await limiter.consume(key)
        #expect(try #require(rejected.retryAfter) > .seconds(30))
        try await limiter.reset(key)
        #expect(try await limiter.consume(key).remaining == 9)
    }
}
#endif
