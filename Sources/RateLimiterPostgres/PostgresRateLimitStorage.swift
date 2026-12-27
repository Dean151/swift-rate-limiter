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

#if Postgres
public import Logging
public import PostgresNIO
@_exported import RateLimiter

/// Keeps the state in a table of Postgres 12 and later.
///
/// Each attempt is a single upsert, atomic without a transaction, with the
/// clock of the database: the clocks of the servers do not matter.
///
/// Create the table with ``createTable()`` or your own migration, and call
/// ``deleteExpired()`` from time to time, because Postgres does not expire rows
/// by itself.
public struct PostgresRateLimitStorage: RateLimitStorage {
    private let client: PostgresClient
    private let table: String
    private let logger: Logger?
    /// Replaces the clock of the database, in tests.
    private let now: (@Sendable () -> Int)?

    /// - Parameters:
    ///   - client: The client, which only answers while it runs.
    ///   - table: The name of the table.
    ///   - logger: Logs the queries.
    public init(_ client: PostgresClient, table: String = "rate_limits", logger: Logger? = nil) {
        self.init(client, table: table, logger: logger, now: nil)
    }

    package init(_ client: PostgresClient, table: String, logger: Logger?, now: (@Sendable () -> Int)?) {
        self.client = client
        self.table = "\"" + table.split(separator: "\"", omittingEmptySubsequences: false).joined(separator: "\"\"") + "\""
        self.logger = logger
        self.now = now
    }

    /// Creates the table, unless it exists.
    ///
    /// The table is `UNLOGGED`: much faster to write, but emptied if Postgres
    /// crashes, and absent from replicas.
    public func createTable() async throws {
        try await run(
            """
            CREATE UNLOGGED TABLE IF NOT EXISTS \(unescaped: table) (
                key text PRIMARY KEY,
                amount bigint NOT NULL,
                previous bigint NOT NULL,
                time bigint NOT NULL,
                accepted boolean NOT NULL,
                expires_at bigint NOT NULL
            )
            """
        )
    }

    /// Deletes the rows that do not limit anything anymore.
    public func deleteExpired() async throws {
        try await run("DELETE FROM \(unescaped: table) WHERE expires_at <= \(unescaped: Self.clock)")
    }

    public func reset(_ key: String) async throws {
        try await run("DELETE FROM \(unescaped: table) WHERE key = \(key)")
    }

    public func consume(_ cost: Int, for key: String, policy: RateLimitPolicy) async throws -> RateLimitResult {
        let period = policy.period.milliseconds
        let weight = policy.weight(of: cost)
        // How long the first attempt of a key limits it.
        let firstReset = RateLimitState(amount: weight, previous: 0, time: 0).delayBeforeReset(policy: policy, at: 0)

        // `r` is the stored row, and `excluded` the one of a first attempt, whose
        // time is now. The steps are the same as in `RateLimitState.consume`.
        let update: (advanced: String, used: String, expiration: String)
        switch policy.algorithm {
        case .fixedWindow:
            update = (
                advanced: """
                    SELECT CASE WHEN expired THEN 0 ELSE r.amount END AS amount,
                        0::bigint AS previous,
                        CASE WHEN expired THEN excluded.time ELSE r.time END AS time
                    FROM (SELECT excluded.time - r.time >= p.period AS expired) AS e
                    """,
                used: "amount * p.period",
                expiration: "time + p.period"
            )
        case .slidingWindow:
            update = (
                advanced: """
                    SELECT CASE WHEN elapsed >= p.period THEN 0 ELSE r.amount END AS amount,
                        CASE WHEN elapsed >= 2 * p.period THEN 0
                            WHEN elapsed >= p.period THEN r.amount
                            ELSE r.previous END AS previous,
                        CASE WHEN elapsed >= 2 * p.period THEN excluded.time
                            WHEN elapsed >= p.period THEN r.time + p.period
                            ELSE r.time END AS time
                    FROM (SELECT excluded.time - r.time AS elapsed) AS e
                    """,
                used: "amount * p.period + previous * (p.period - greatest(0, excluded.time - time))",
                expiration: "time + 2 * p.period"
            )
        case .tokenBucket:
            // Compares before multiplying, because the product could overflow.
            update = (
                advanced: """
                    SELECT CASE WHEN elapsed > r.amount / p.refill THEN 0
                            ELSE greatest(0, r.amount - elapsed * p.refill) END AS amount,
                        0::bigint AS previous,
                        r.time + elapsed AS time
                    FROM (SELECT greatest(0, excluded.time - r.time) AS elapsed) AS e
                    """,
                used: "amount",
                expiration: "time + (amount + CASE WHEN accepted THEN p.weight ELSE 0 END) / p.refill + 1"
            )
        }
        let refill = if case .tokenBucket(let refill) = policy.algorithm { refill } else { 1 }

        let rows = try await client.query(
            """
            WITH clock AS MATERIALIZED (
                SELECT coalesce(\(now?())::bigint, \(unescaped: Self.clock)) AS now
            )
            INSERT INTO \(unescaped: table) AS r (key, amount, previous, time, accepted, expires_at)
            SELECT \(key)::text, \(weight)::bigint, 0, now, true, now + \(firstReset)::bigint FROM clock
            ON CONFLICT (key) DO UPDATE SET (amount, previous, time, accepted, expires_at) = (
                SELECT amount + CASE WHEN accepted THEN p.weight ELSE 0 END, previous, time, accepted,
                    \(unescaped: update.expiration)
                FROM (SELECT \(period)::bigint AS period, \(weight)::bigint AS weight, \(refill)::bigint AS refill,
                        \(cost * period)::bigint AS cost, \(policy.limit * period)::bigint AS capacity) AS p,
                    LATERAL (\(unescaped: update.advanced)) AS s,
                    LATERAL (SELECT \(unescaped: update.used) + p.cost <= p.capacity AS accepted) AS a
            )
            RETURNING accepted, (SELECT now FROM clock), amount, previous, time
            """,
            logger: logger
        )
        for try await (accepted, now, amount, previous, time) in rows.decode((Bool, Int, Int, Int, Int).self) {
            return RateLimitState(amount: amount, previous: previous, time: time)
                .result(accepted: accepted, cost: cost, policy: policy, at: now)
        }
        // An upsert without a condition always returns its row, unless a
        // trigger or a rule of the table prevents it.
        throw PostgresRateLimitError.noRow
    }

    private func run(_ query: PostgresQuery) async throws {
        for try await _ in try await client.query(query, logger: logger) {}
    }

    /// The time in milliseconds. Unlike `now()`, not the start of the
    /// transaction.
    private static let clock = "floor(extract(epoch FROM clock_timestamp()) * 1000)::bigint"
}

public enum PostgresRateLimitError: Error, Sendable {
    /// The table did not accept the row, probably because of a trigger.
    case noRow
}
#endif
