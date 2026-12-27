# swift-rate-limiter

[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDean151%2Fswift-rate-limiter%2Fbadge%3Ftype%3Dswift-versions)](https://swiftpackageindex.com/Dean151/swift-rate-limiter)
[![](https://img.shields.io/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2FDean151%2Fswift-rate-limiter%2Fbadge%3Ftype%3Dplatforms)](https://swiftpackageindex.com/Dean151/swift-rate-limiter)

Limit logins, API keys or expensive endpoints, in Swift.

- **Three policies**: fixed window, sliding window and token bucket.
- **Three storages**: memory, Valkey and Postgres, with atomic updates.
- **You decide how to respond**: the limiter returns what remains and when to
  retry, with or without a web framework.
- **Vapor and Hummingbird**: middlewares that answer 429 and set the
  `RateLimit` and `Retry-After` headers.
- **Light**: no dependency, unless you enable a storage or an adapter.

## Products

| Product | Contains | Trait |
| --- | --- | --- |
| `RateLimiter` | `RateLimiter`, `InMemoryRateLimitStorage` | |
| `RateLimiterValkey` | `ValkeyRateLimitStorage` | `Valkey` |
| `RateLimiterPostgres` | `PostgresRateLimitStorage` | `Postgres` |
| `RateLimiterVapor` | `RateLimitMiddleware` for Vapor 4 | `Vapor` |
| `RateLimiterHummingbird` | `RateLimitMiddleware` for Hummingbird 2 | `Hummingbird` |

## Requirements

- Swift **6.1** or later (Swift 6 language mode)
- Linux, macOS 14+, iOS 17+, tvOS 17+, visionOS 1+
- `RateLimiterValkey` needs macOS 15+, iOS 18+, tvOS 18+ or visionOS 2+, like
  valkey-swift

## Installation

```swift
dependencies: [
    .package(
        url: "https://github.com/Dean151/swift-rate-limiter.git", from: "0.1.0",
        traits: ["Valkey", "Vapor"]
    ),
],
targets: [
    .target(
        name: "MyServer",
        dependencies: [
            .product(name: "RateLimiter", package: "swift-rate-limiter"),
            .product(name: "RateLimiterValkey", package: "swift-rate-limiter"),
            .product(name: "RateLimiterVapor", package: "swift-rate-limiter"),
        ]
    ),
]
```

Without its trait, a module is empty and what it depends on is not even
downloaded.

## Usage

```swift
import RateLimiter
import RateLimiterValkey

let logins = RateLimiter(
    policy: .slidingWindow(limit: 5, per: .minutes(15)),
    storage: ValkeyRateLimitStorage(valkey)
)

let result = try await logins.consume("login:\(clientIP)")
guard result.isAccepted else {
    throw TooManyRequests(retryAfter: result.retryAfter)
}
```

`TooManyRequests` stands for an error of yours. The result also has `limit`,
`remaining` and `resetAfter`.

- A rejected attempt consumes nothing.
- `consume(key, cost: 10)` consumes several tokens at once.
- `reset(key)` gives the whole limit back, for example after a successful login.
- Being over the limit is not an error, but a failing storage is: `consume`
  throws `RateLimitError.storageUnavailable`.

Limiters can share a storage. Those with the same policy also share their keys,
so start keys with what they limit, such as `login:`. Changing a policy starts
again from zero.

**Never put a secret in a key**, such as a password or an API token: storages
keep keys as they are. Use the identifier of its owner.

### When the storage fails

You choose what to do with requests that cannot be counted. To let them through:

```swift
do {
    let result = try await searches.consume("search:\(userID)")
    guard result.isAccepted else {
        throw TooManyRequests(retryAfter: result.retryAfter)
    }
} catch RateLimitError.storageUnavailable(let error) {
    logger.error("Searches are not limited", metadata: ["error": "\(error)"])
}
```

For logins, let the error through instead: an outage must not allow guessing
passwords. The middlewares always do so, and the request fails.

## Policies

| Policy | Allows |
| --- | --- |
| `.fixedWindow(limit: 100, per: .minutes(1))` | 100 per window, which starts with the first attempt |
| `.slidingWindow(limit: 100, per: .minutes(1))` | About 100 over any minute |
| `.tokenBucket(capacity: 20, refill: 5, per: .seconds(1))` | Bursts of 20, then 5 per second |

- A fixed window allows up to twice the limit in a short time: at the end of a
  window, then at the start of the next.
- The sliding window supposes that the attempts of the previous window were
  evenly spread. It only needs two counters per key, but is an approximation: it
  can allow a little more or less than the limit.

## Storages

### Memory

For tests, and servers with a single instance. Tests can control the time with
`InMemoryRateLimitStorage(clock:)`.

### Valkey

```swift
let storage = ValkeyRateLimitStorage(valkey)
```

Takes a `ValkeyClient`, a `ValkeyClusterClient` or a connection. Each attempt is
one Lua script, and keys expire by themselves.

### Postgres

```swift
import RateLimiterPostgres

let storage = PostgresRateLimitStorage(postgres)
try await storage.createTable()
```

Each attempt is a single upsert. Call `deleteExpired()` from time to time, for
example every hour: Postgres does not expire rows by itself.

`createTable()` creates an `UNLOGGED` table, which is faster but emptied if
Postgres crashes. If you prefer a migration:

```sql
CREATE UNLOGGED TABLE rate_limits (
    key text PRIMARY KEY,
    amount bigint NOT NULL,
    previous bigint NOT NULL,
    time bigint NOT NULL,
    accepted boolean NOT NULL,
    expires_at bigint NOT NULL
);
```

Valkey and Postgres use their own clock, so those of your servers do not matter.

### Your own

Conform a type to `RateLimitStorage`. `RateLimitState` contains the algorithms:
load it, call `consume`, and save it, in a transaction or a lock.

## Middlewares

### Vapor

```swift
import RateLimiterVapor

let api = app.grouped(RateLimitMiddleware(limiter) { req in
    req.auth.get(User.self)?.id.map { "api:\($0)" }
})
```

### Hummingbird

```swift
import RateLimiterHummingbird

router.group("api").add(middleware: RateLimitMiddleware(limiter) { _, context in
    context.identity.map { "api:\($0.id)" }
})
```

Add them after the middleware that authenticates. Return `nil` to let a request
through without limiting it: here, anonymous requests are not limited.

To limit by IP address, make sure you use the one of the client and not of your
proxy. Only trust `X-Forwarded-For` if your proxy sets it, or clients can choose
their own key.

In a route, throw the same response as the middleware:

```swift
let result = try await logins.consume("login:\(email)")
guard result.isAccepted else { throw result.tooManyRequests() }
```

### Headers

```
RateLimit-Policy: "default";q=100;w=60
RateLimit: "default";a=42;w=18
Retry-After: 18
```

`RateLimit` and `RateLimit-Policy` follow
[draft 12](https://datatracker.ietf.org/doc/draft-ietf-httpapi-ratelimit-headers/12/)
of the IETF, which may still change. `Retry-After` is only sent with a 429. If
several limits apply to a route, give each middleware a `name`.

When a route throws, the response is made outside of the middleware, without
these headers.

## Contributions

Issues and PRs welcome. Run every test, storages included, with:

```sh
docker run -d --rm -p 6379:6379 valkey/valkey:8-alpine
docker run -d --rm -p 5432:5432 -e POSTGRES_PASSWORD=postgres postgres:17-alpine
VALKEY_HOST=localhost POSTGRES_HOST=localhost swift test --enable-all-traits
```

Without these variables, the tests of Valkey and Postgres are skipped.

## License

[MIT](LICENSE) © Thomas Durand.
