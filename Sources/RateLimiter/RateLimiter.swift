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

/// Limits how often something can be done.
///
/// ```swift
/// let logins = RateLimiter(
///     policy: .slidingWindow(limit: 5, per: .minutes(15)),
///     storage: InMemoryRateLimitStorage()
/// )
///
/// let result = try await logins.consume("login:\(clientIP)")
/// guard result.isAccepted else {
///     throw TooManyRequests(retryAfter: result.retryAfter)
/// }
/// ```
///
/// Limiters can share a storage. Those with the same policy also share their
/// keys, so start keys with what they limit, such as `login:`.
///
/// Storages keep keys as they are. Never put a secret in a key, such as a
/// password or an API token: use the identifier of its owner.
public struct RateLimiter: Sendable {
    public let policy: RateLimitPolicy
    private let storage: any RateLimitStorage

    public init(policy: RateLimitPolicy, storage: any RateLimitStorage) {
        self.policy = policy
        self.storage = storage
    }

    /// Consumes tokens if enough are available, and none otherwise.
    ///
    /// - Parameters:
    ///   - key: Who or what to limit.
    ///   - cost: The tokens to consume. Give expensive operations a higher cost.
    /// - Throws: ``RateLimitError`` if the cost can never be accepted or if the
    ///   storage fails, or a `CancellationError`. Being over the limit is not
    ///   an error.
    @discardableResult
    public func consume(_ key: String, cost: Int = 1) async throws -> RateLimitResult {
        guard (1...policy.limit).contains(cost) else {
            throw RateLimitError.invalidCost(cost, limit: policy.limit)
        }
        return try await withStorage {
            try await $0.consume(cost, for: storageKey(key), policy: policy)
        }
    }

    /// Gives its whole limit back to `key`, for example after a successful
    /// login.
    ///
    /// - Throws: ``RateLimitError/storageUnavailable(_:)`` if the storage
    ///   fails, or a `CancellationError`.
    public func reset(_ key: String) async throws {
        try await withStorage { try await $0.reset(storageKey(key)) }
    }

    private func withStorage<Result: Sendable>(
        _ body: (any RateLimitStorage) async throws -> Result
    ) async throws -> Result {
        do {
            return try await body(storage)
        } catch {
            // Clients have their own errors for this, but it is not a failure.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            throw RateLimitError.storageUnavailable(error)
        }
    }

    private func storageKey(_ key: String) -> String {
        "\(policy.identifier):\(key)"
    }
}

/// Why a limiter could not answer.
///
/// Descriptions never contain keys, so they can be logged.
public enum RateLimitError: Error, Sendable {
    /// The cost is not positive, or is above the limit of the policy: waiting
    /// would not help.
    case invalidCost(Int, limit: Int)
    /// The storage failed, with its own error. Nobody knows whether the key is
    /// over its limit: refuse, or let through what can do without a limit.
    case storageUnavailable(any Error)
}

extension RateLimitError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .invalidCost(let cost, let limit): "The cost must be between 1 and \(limit), not \(cost)"
        case .storageUnavailable(let error): "The storage failed with \(type(of: error))"
        }
    }
}
