# ``RateLimiter``

Limit how often something can be done.

## Overview

A ``RateLimiter/RateLimiter`` applies a ``RateLimitPolicy`` to keys, and keeps their state in a ``RateLimitStorage``. It returns a ``RateLimitResult`` and lets you decide how to respond.

```swift
import RateLimiter

let logins = RateLimiter(
    policy: .slidingWindow(limit: 5, per: .minutes(15)),
    storage: InMemoryRateLimitStorage()
)

let result = try await logins.consume("login:\(clientIP)")
guard result.isAccepted else {
    throw TooManyRequests(retryAfter: result.retryAfter)
}
```

The other products of the package store the state in Valkey or Postgres, and provide middlewares for Vapor and Hummingbird.

## Topics

### Limiting

- ``RateLimiter/RateLimiter``
- ``RateLimitPolicy``
- ``RateLimitResult``
- ``RateLimitError``

### Storing

- ``InMemoryRateLimitStorage``
- ``RateLimitStorage``
- ``RateLimitState``
