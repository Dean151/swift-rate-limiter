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

#if Hummingbird
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import RateLimiterHummingbird
import Testing

@Suite struct RateLimiterHummingbirdTests {
    private static let user = HTTPField.Name("X-User")!
    private static let rateLimit = HTTPField.Name("RateLimit")!
    private static let policy = HTTPField.Name("RateLimit-Policy")!

    private func application() -> some ApplicationProtocol {
        let limiter = RateLimiter(policy: .fixedWindow(limit: 1, per: .minutes(1)), storage: InMemoryRateLimitStorage())
        let daily = RateLimiter(policy: .fixedWindow(limit: 9, per: .days(1)), storage: InMemoryRateLimitStorage())
        let router = Router()
        router.group("limited")
            .add(middleware: RateLimitMiddleware(limiter) { request, _ in request.headers[Self.user] })
            .add(middleware: RateLimitMiddleware(daily, name: "daily") { request, _ in request.headers[Self.user] })
            .get { _, _ in "ok" }
        return Application(router: router)
    }

    @Test func limits() async throws {
        try await application().test(.router) { client in
            try await client.execute(uri: "/limited", method: .get, headers: [Self.user: "a"]) {
                #expect($0.status == .ok)
                #expect(Set($0.headers[values: Self.policy]) == [#""default";q=1;w=60"#, #""daily";q=9;w=86400"#])
                #expect(Set($0.headers[values: Self.rateLimit]) == [#""default";a=0;w=60"#, #""daily";a=8;w=86400"#])
                #expect($0.headers[.retryAfter] == nil)
            }
            try await client.execute(uri: "/limited", method: .get, headers: [Self.user: "a"]) {
                #expect($0.status == .tooManyRequests)
                #expect($0.headers[values: Self.rateLimit] == [#""default";a=0;w=60"#])
                #expect($0.headers[.retryAfter] == "60")
            }
            try await client.execute(uri: "/limited", method: .get, headers: [Self.user: "b"]) {
                #expect($0.status == .ok)
            }
        }
    }

    @Test func ignoresRequestsWithoutKey() async throws {
        try await application().test(.router) { client in
            for _ in 0..<3 {
                try await client.execute(uri: "/limited", method: .get) {
                    #expect($0.status == .ok)
                    #expect($0.headers[Self.rateLimit] == nil)
                }
            }
        }
    }
}
#endif
