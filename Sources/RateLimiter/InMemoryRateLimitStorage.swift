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

/// Keeps the state in the memory of the process.
///
/// For tests, and servers with a single instance: several instances would each
/// apply the limit on their own, and a restart forgets everything.
public actor InMemoryRateLimitStorage: RateLimitStorage {
    private struct Entry {
        var state: RateLimitState
        var expiration: Int
    }

    private static let minimumSweepThreshold = 1024

    private let now: @Sendable () -> Int
    private var entries: [String: Entry] = [:]
    private var sweepThreshold = minimumSweepThreshold

    /// - Parameter clock: Measures the time. Tests can use one they control.
    public init(clock: some Clock<Duration> = ContinuousClock()) {
        let origin = clock.now
        now = {
            let (seconds, attoseconds) = origin.duration(to: clock.now).components
            return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
        }
    }

    public func consume(_ cost: Int, for key: String, policy: RateLimitPolicy) -> RateLimitResult {
        let now = now()
        var state = entries[key]?.state ?? RateLimitState(at: now)
        let result = state.consume(cost, policy: policy, at: now)
        entries[key] = Entry(state: state, expiration: now + state.delayBeforeReset(policy: policy, at: now))
        sweepIfNeeded(at: now)
        return result
    }

    public func reset(_ key: String) {
        entries[key] = nil
    }

    /// Removes expired keys each time their number has doubled, which costs
    /// nothing noticeable per call.
    private func sweepIfNeeded(at now: Int) {
        guard entries.count > sweepThreshold else { return }
        entries = entries.filter { $0.value.expiration > now }
        sweepThreshold = max(Self.minimumSweepThreshold, entries.count * 2)
    }

    /// The number of keys in memory.
    var count: Int { entries.count }
}
