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

/// How many tokens a key may consume, and how fast it gets them back.
///
/// Policies are meant to be constants. A limit or a period that is not
/// positive is a programming mistake, and stops the program.
public struct RateLimitPolicy: Sendable, Hashable {
    /// A length of time, with a precision of one millisecond.
    ///
    /// Use the shorthands, such as `.minutes(15)`, or convert a `Duration` with
    /// ``init(_:)``.
    public struct Period: Sendable, Hashable {
        /// The length in milliseconds, at least 1.
        public let milliseconds: Int

        private init(_ count: Int, unit: Int) {
            precondition(count > 0, "A period must be positive")
            milliseconds = count * unit
        }

        /// Rounds `duration` up to the next millisecond.
        public init(_ duration: Duration) {
            self.init(duration.millisecondsRoundedUp, unit: 1)
        }

        public static func milliseconds(_ count: Int) -> Period { Period(count, unit: 1) }
        public static func seconds(_ count: Int) -> Period { Period(count, unit: 1000) }
        public static func minutes(_ count: Int) -> Period { Period(count, unit: 60_000) }
        public static func hours(_ count: Int) -> Period { Period(count, unit: 3_600_000) }
        public static func days(_ count: Int) -> Period { Period(count, unit: 86_400_000) }
    }

    public enum Algorithm: Sendable, Hashable {
        /// See ``RateLimitPolicy/fixedWindow(limit:per:)``.
        case fixedWindow
        /// See ``RateLimitPolicy/slidingWindow(limit:per:)``.
        case slidingWindow
        /// See ``RateLimitPolicy/tokenBucket(capacity:refill:per:)``.
        case tokenBucket(refill: Int)
    }

    public let algorithm: Algorithm
    /// The most tokens that can be consumed at once.
    public let limit: Int
    /// The length of the window or, for a token bucket, the time between two
    /// refills.
    public let period: Period

    private init(_ algorithm: Algorithm, limit: Int, period: Period) {
        precondition(limit > 0, "A limit must be positive")
        // Amounts are multiplied by milliseconds, and up to three are added.
        precondition(limit <= (1 << 60) / period.milliseconds, "The limit is too large for the period")
        self.algorithm = algorithm
        self.limit = limit
        self.period = period
    }

    /// Allows `limit` tokens per window, which starts with the first token
    /// consumed.
    ///
    /// The cheapest policy, but it allows up to twice the limit in a short
    /// time: at the end of a window, then at the start of the next.
    public static func fixedWindow(limit: Int, per period: Period) -> RateLimitPolicy {
        RateLimitPolicy(.fixedWindow, limit: limit, period: period)
    }

    /// Allows about `limit` tokens over any window of this length.
    ///
    /// Tokens of the previous window count in proportion of how much of it is
    /// still covered, as if they had been spread evenly. This needs two
    /// counters per key, whatever the limit, instead of a log of every request.
    public static func slidingWindow(limit: Int, per period: Period) -> RateLimitPolicy {
        RateLimitPolicy(.slidingWindow, limit: limit, period: period)
    }

    /// Allows bursts of `capacity` tokens, then `refill` tokens per period.
    ///
    /// Tokens come back continuously: with 60 tokens per minute, one per
    /// second.
    public static func tokenBucket(capacity: Int, refill: Int, per period: Period) -> RateLimitPolicy {
        precondition(refill > 0, "A refill must be positive")
        precondition(refill <= 1 << 60, "The refill is too large")
        return RateLimitPolicy(.tokenBucket(refill: refill), limit: capacity, period: period)
    }

    /// The time it takes to get the whole limit back.
    package var window: Duration {
        switch algorithm {
        case .fixedWindow, .slidingWindow: .milliseconds(period.milliseconds)
        case .tokenBucket(let refill): .milliseconds((limit * period.milliseconds).dividedRoundingUp(by: refill))
        }
    }

    /// Identifies the policy in stored keys, so that two policies never read
    /// the state of each other.
    var identifier: String {
        switch algorithm {
        case .fixedWindow: "fixed-\(limit)-\(period.milliseconds)"
        case .slidingWindow: "sliding-\(limit)-\(period.milliseconds)"
        case .tokenBucket(let refill): "bucket-\(limit)-\(refill)-\(period.milliseconds)"
        }
    }
}

extension Duration {
    var millisecondsRoundedUp: Int {
        let (seconds, attoseconds) = components
        return Int(seconds) * 1000 + Int(attoseconds).dividedRoundingUp(by: 1_000_000_000_000_000)
    }

    package var secondsRoundedUp: Int {
        let (seconds, attoseconds) = components
        return Int(seconds) + (attoseconds > 0 ? 1 : 0)
    }
}

extension Int {
    /// For a positive divisor.
    func dividedRoundingUp(by divisor: Int) -> Int {
        let (quotient, remainder) = quotientAndRemainder(dividingBy: divisor)
        return remainder > 0 ? quotient + 1 : quotient
    }
}
