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

#if Valkey
import Crypto
@_exported import RateLimiter
public import Valkey

/// Keeps the state in Valkey, or Redis 5 and later.
///
/// Each attempt is one Lua script, which Valkey runs atomically with its own
/// clock: the clocks of the servers do not matter. Keys expire by themselves.
@available(macOS 15.0, iOS 18.0, tvOS 18.0, visionOS 2.0, *)
public struct ValkeyRateLimitStorage<Client: ValkeyClientProtocol>: RateLimitStorage {
    private let client: Client
    private let prefix: String
    /// Replaces the clock of the server, in tests.
    private let now: (@Sendable () -> Int)?

    /// - Parameters:
    ///   - client: A `ValkeyClient`, a `ValkeyClusterClient` or a connection.
    ///     Clients only answer while they run.
    ///   - prefix: What the keys start with in Valkey.
    public init(_ client: Client, prefix: String = "ratelimit:") {
        self.init(client, prefix: prefix, now: nil)
    }

    package init(_ client: Client, prefix: String, now: (@Sendable () -> Int)?) {
        self.client = client
        self.prefix = prefix
        self.now = now
    }

    public func consume(_ cost: Int, for key: String, policy: RateLimitPolicy) async throws -> RateLimitResult {
        let algorithm: String
        var refill = 0
        switch policy.algorithm {
        case .fixedWindow: algorithm = "fixed"
        case .slidingWindow: algorithm = "sliding"
        case .tokenBucket(let tokens): (algorithm, refill) = ("bucket", tokens)
        }
        let reply = try await run(
            key: ValkeyKey(prefix + key),
            arguments: [
                algorithm, "\(policy.limit)", "\(policy.period.milliseconds)", "\(cost)", "\(refill)",
                now.map { "\($0())" } ?? "",
            ]
        )
        let (accepted, now, amount, previous, time) = try reply.decodeArrayElements(
            as: (Int, Int, Int, Int, Int).self
        )
        return RateLimitState(amount: amount, previous: previous, time: time)
            .result(accepted: accepted == 1, cost: cost, policy: policy, at: now)
    }

    public func reset(_ key: String) async throws {
        _ = try await client.del(keys: [ValkeyKey(prefix + key)])
    }

    /// Sends the hash of the script, and the script itself only if Valkey does
    /// not know it yet.
    private func run(key: ValkeyKey, arguments: [String]) async throws -> RESPToken {
        do {
            return try await client.evalsha(sha1: scriptHash, keys: [key], args: arguments)
        } catch let error where error.errorCode == .commandError && error.message?.hasPrefix("NOSCRIPT") == true {
            return try await client.eval(script: script, keys: [key], args: arguments)
        }
    }
}

private let scriptHash = Insecure.SHA1.hash(data: Array(script.utf8))
    .map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }
    .joined()

/// The same steps as `RateLimitState.consume`.
///
/// Lua numbers are doubles, exact up to 2^53. `%.0f` writes all their digits,
/// unlike `tostring`.
private let script = """
    local algorithm = ARGV[1]
    local limit, period = tonumber(ARGV[2]), tonumber(ARGV[3])
    local cost, refill = tonumber(ARGV[4]), tonumber(ARGV[5])
    local now = tonumber(ARGV[6])
    if not now then
        local clock = redis.call('TIME')
        now = tonumber(clock[1]) * 1000 + math.floor(tonumber(clock[2]) / 1000)
    end

    local amount, previous, time = 0, 0, now
    local stored = redis.call('GET', KEYS[1])
    if stored then
        local a, p, t = string.match(stored, '^(%d+) (%d+) (%d+)$')
        amount, previous, time = tonumber(a), tonumber(p), tonumber(t)
    end

    local elapsed = math.max(0, now - time)
    local used, weight, ttl
    if algorithm == 'fixed' then
        if elapsed >= period then
            amount, time, elapsed = 0, now, 0
        end
        used, weight, ttl = amount * period, cost, period - elapsed
    elseif algorithm == 'sliding' then
        if elapsed >= 2 * period then
            amount, previous, time, elapsed = 0, 0, now, 0
        elseif elapsed >= period then
            amount, previous, time, elapsed = 0, amount, time + period, elapsed - period
        end
        used, weight, ttl = amount * period + previous * (period - elapsed), cost, 2 * period - elapsed
    else
        amount, time = math.max(0, amount - elapsed * refill), time + elapsed
        used, weight = amount, cost * period
    end

    local accepted = 0
    if used + cost * period <= limit * period then
        accepted = 1
        amount = amount + weight
    end
    -- A rejected attempt always leaves something to remember: this is above 0.
    ttl = ttl or math.ceil(amount / refill)
    redis.call('SET', KEYS[1], string.format('%.0f %.0f %.0f', amount, previous, time),
        'PX', string.format('%.0f', ttl))
    return {accepted, now, amount, previous, time}
    """
#endif
