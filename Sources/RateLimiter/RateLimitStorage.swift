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

/// Where the state of each key is kept.
///
/// Conform your own type to use another database. ``RateLimitState`` contains
/// the algorithms, so a storage only has to make its update atomic.
public protocol RateLimitStorage: Sendable {
    /// Consumes tokens if enough are available, and none otherwise.
    ///
    /// This must be atomic: two simultaneous calls must not both consume the
    /// last token.
    ///
    /// - Parameters:
    ///   - cost: The tokens to consume, from 1 to the limit of the policy.
    ///   - key: The key to limit. It is always used with the same policy.
    ///   - policy: The policy to apply.
    func consume(_ cost: Int, for key: String, policy: RateLimitPolicy) async throws -> RateLimitResult

    /// Forgets everything consumed by `key`.
    func reset(_ key: String) async throws
}
