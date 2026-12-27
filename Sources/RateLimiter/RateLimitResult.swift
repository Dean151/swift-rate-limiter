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

/// Whether tokens were consumed, and what is left.
public struct RateLimitResult: Sendable, Hashable {
    /// Whether the tokens were consumed. A rejected attempt consumes none.
    public let isAccepted: Bool
    /// The policy that was applied.
    public let policy: RateLimitPolicy
    /// The tokens that can still be consumed right now.
    public let remaining: Int
    /// How long to wait before the same attempt can be accepted, or `nil` if it
    /// was.
    public let retryAfter: Duration?
    /// How long until the whole limit is available again, if nothing else is
    /// consumed.
    public let resetAfter: Duration

    /// The most tokens that can be consumed at once.
    public var limit: Int { policy.limit }

    /// The HTTP headers that tell a client about its limit.
    ///
    /// `RateLimit-Policy` and `RateLimit` follow
    /// [draft 12](https://datatracker.ietf.org/doc/draft-ietf-httpapi-ratelimit-headers/12/)
    /// of the IETF. `Retry-After` is only there after a rejection. Durations
    /// are in seconds, rounded up.
    ///
    /// - Parameter name: Names the policy, when several apply to a request.
    ///   Quotes, backslashes and characters outside of printable ASCII are
    ///   removed.
    public func httpHeaders(name: String = "default") -> [(name: String, value: String)] {
        let name = String(name.unicodeScalars.filter { (" "..."~").contains($0) && $0 != "\"" && $0 != "\\" })
        let window = (retryAfter ?? resetAfter).secondsRoundedUp
        var headers = [
            (name: "RateLimit-Policy", value: "\"\(name)\";q=\(limit);w=\(policy.window.secondsRoundedUp)"),
            (name: "RateLimit", value: "\"\(name)\";a=\(remaining);w=\(window)"),
        ]
        if let retryAfter {
            headers.append((name: "Retry-After", value: "\(retryAfter.secondsRoundedUp)"))
        }
        return headers
    }
}
