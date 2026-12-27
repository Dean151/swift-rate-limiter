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

/// What a storage remembers for a key.
///
/// Storages that can run Swift code atomically, in a lock or a transaction,
/// only have to load the state, call ``consume(_:policy:at:)``, and save it.
///
/// Times are in milliseconds since any fixed origin, as long as it is always
/// the same.
public struct RateLimitState: Sendable, Hashable, Codable {
    /// The tokens consumed in the current window. For a token bucket, the
    /// tokens missing from it, multiplied by the milliseconds of the period.
    package var amount: Int
    /// The tokens consumed in the previous window, for a sliding window.
    package var previous: Int
    /// When the current window started or, for a token bucket, when `amount`
    /// was computed.
    package var time: Int

    package init(amount: Int, previous: Int, time: Int) {
        self.amount = amount
        self.previous = previous
        self.time = time
    }

    /// The state of a key that never consumed anything.
    public init(at now: Int) {
        self.init(amount: 0, previous: 0, time: now)
    }

    /// Consumes tokens if enough are available, and none otherwise.
    ///
    /// - Parameters:
    ///   - cost: The tokens to consume, from 1 to the limit of the policy.
    ///   - policy: The policy, which must always be the same for this state.
    ///   - now: The current time, in milliseconds.
    public mutating func consume(_ cost: Int, policy: RateLimitPolicy, at now: Int) -> RateLimitResult {
        advance(to: now, policy: policy)
        let isAccepted = accepts(cost, policy: policy, at: now)
        if isAccepted {
            amount += policy.weight(of: cost)
        }
        return result(accepted: isAccepted, cost: cost, policy: policy, at: now)
    }

    /// Forgets what is not limited anymore.
    private mutating func advance(to now: Int, policy: RateLimitPolicy) {
        let period = policy.period.milliseconds
        // The clock may have been set back.
        let elapsed = max(0, now - time)
        switch policy.algorithm {
        case .fixedWindow:
            if elapsed >= period {
                self = RateLimitState(at: now)
            }
        case .slidingWindow:
            if elapsed >= 2 * period {
                self = RateLimitState(at: now)
            } else if elapsed >= period {
                self = RateLimitState(amount: 0, previous: amount, time: time + period)
            }
        case .tokenBucket(let refill):
            // Compares first, because the product could overflow.
            let isFull = elapsed >= amount.dividedRoundingUp(by: refill)
            amount = isFull ? 0 : amount - elapsed * refill
            time += elapsed
        }
    }

    private func accepts(_ cost: Int, policy: RateLimitPolicy, at now: Int) -> Bool {
        used(policy: policy, at: now) + cost * policy.period.milliseconds <= policy.limit * policy.period.milliseconds
    }

    /// The tokens in use, multiplied by the milliseconds of the period: only
    /// integers, so that every storage finds the same result.
    private func used(policy: RateLimitPolicy, at now: Int) -> Int {
        let period = policy.period.milliseconds
        return switch policy.algorithm {
        case .fixedWindow: amount * period
        case .slidingWindow: amount * period + previous * (period - max(0, now - time))
        case .tokenBucket: amount
        }
    }

    /// Describes the state after an attempt, which the storage has already
    /// accepted or rejected.
    package func result(accepted: Bool, cost: Int, policy: RateLimitPolicy, at now: Int) -> RateLimitResult {
        let period = policy.period.milliseconds
        let available = policy.limit * period - used(policy: policy, at: now)
        return RateLimitResult(
            isAccepted: accepted,
            policy: policy,
            remaining: max(0, available / period),
            retryAfter: accepted ? nil : .milliseconds(delay(before: cost, policy: policy, at: now)),
            resetAfter: .milliseconds(delayBeforeReset(policy: policy, at: now))
        )
    }

    /// The milliseconds until `cost` tokens are available, if nothing else is
    /// consumed.
    private func delay(before cost: Int, policy: RateLimitPolicy, at now: Int) -> Int {
        let period = policy.period.milliseconds
        let elapsed = max(0, now - time)
        switch policy.algorithm {
        case .fixedWindow:
            return period - elapsed
        case .slidingWindow:
            let free = policy.limit - amount - cost
            if free >= 0, previous > 0 {
                // The previous window has to slide out far enough.
                return period - free * period / previous - elapsed
            }
            // Same thing, once the current window becomes the previous one.
            return (period - elapsed) + period - (policy.limit - cost) * period / max(1, amount)
        case .tokenBucket(let refill):
            return (amount + cost * period - policy.limit * period).dividedRoundingUp(by: refill)
        }
    }

    /// The milliseconds until the whole limit is available. The state can then
    /// be deleted.
    package func delayBeforeReset(policy: RateLimitPolicy, at now: Int) -> Int {
        let period = policy.period.milliseconds
        let elapsed = max(0, now - time)
        return switch policy.algorithm {
        case .fixedWindow: amount > 0 ? period - elapsed : 0
        case .slidingWindow: amount > 0 ? 2 * period - elapsed : previous > 0 ? period - elapsed : 0
        case .tokenBucket(let refill): amount.dividedRoundingUp(by: refill)
        }
    }
}

extension RateLimitPolicy {
    /// What accepting `cost` tokens adds to ``RateLimitState/amount``.
    package func weight(of cost: Int) -> Int {
        switch algorithm {
        case .fixedWindow, .slidingWindow: cost
        case .tokenBucket: cost * period.milliseconds
        }
    }
}
