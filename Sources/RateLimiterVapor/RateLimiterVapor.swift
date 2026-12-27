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

#if Vapor
@_exported import RateLimiter
public import Vapor

extension RateLimitResult {
    /// The error to throw after a rejection: a 429 with the headers of
    /// ``httpHeaders(name:)``.
    public func tooManyRequests(name: String = "default") -> Abort {
        Abort(.tooManyRequests, headers: HTTPHeaders(httpHeaders(name: name).map { ($0.name, $0.value) }))
    }
}

/// Answers 429 to the requests over the limit, and tells the others what is
/// left.
///
/// ```swift
/// let api = app.grouped(RateLimitMiddleware(limiter) { req in
///     req.auth.get(User.self)?.id.map { "api:\($0)" }
/// })
/// ```
///
/// Keys are stored as they are, so never use a token or another secret.
///
/// When a route throws, the response is made by another middleware, without the
/// `RateLimit` headers.
public struct RateLimitMiddleware: AsyncMiddleware {
    private let limiter: RateLimiter
    private let name: String
    private let key: @Sendable (Request) async throws -> String?

    /// - Parameters:
    ///   - limiter: The limiter to apply.
    ///   - name: Names the policy in the headers, when several apply.
    ///   - key: Who or what to limit, or `nil` to let the request through.
    public init(
        _ limiter: RateLimiter,
        name: String = "default",
        key: @escaping @Sendable (Request) async throws -> String?
    ) {
        self.limiter = limiter
        self.name = name
        self.key = key
    }

    public func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        guard let key = try await key(request) else {
            return try await next.respond(to: request)
        }
        let result = try await limiter.consume(key)
        guard result.isAccepted else { throw result.tooManyRequests(name: name) }
        let response = try await next.respond(to: request)
        for header in result.httpHeaders(name: name) {
            response.headers.add(name: header.name, value: header.value)
        }
        return response
    }
}
#endif
