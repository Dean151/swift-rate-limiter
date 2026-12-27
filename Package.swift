// swift-tools-version: 6.1
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let valkey: TargetDependencyCondition? = .when(traits: ["Valkey"])
let postgres: TargetDependencyCondition? = .when(traits: ["Postgres"])
let vapor: TargetDependencyCondition? = .when(traits: ["Vapor"])
let hummingbird: TargetDependencyCondition? = .when(traits: ["Hummingbird"])

let package = Package(
    name: "swift-rate-limiter",
    platforms: [
        // The floor of Hummingbird 2. Linux is unaffected by this declaration.
        .macOS(.v14),
        .iOS(.v17),
        .tvOS(.v17),
        .visionOS(.v1),
    ],
    products: [
        .library(name: "RateLimiter", targets: ["RateLimiter"]),
        .library(name: "RateLimiterValkey", targets: ["RateLimiterValkey"]),
        .library(name: "RateLimiterPostgres", targets: ["RateLimiterPostgres"]),
        .library(name: "RateLimiterVapor", targets: ["RateLimiterVapor"]),
        .library(name: "RateLimiterHummingbird", targets: ["RateLimiterHummingbird"]),
    ],
    // Off by default, so that nobody downloads a client or framework they do not use.
    traits: [
        .trait(name: "Valkey", description: "Enables the RateLimiterValkey product"),
        .trait(name: "Postgres", description: "Enables the RateLimiterPostgres product"),
        .trait(name: "Vapor", description: "Enables the RateLimiterVapor product"),
        .trait(name: "Hummingbird", description: "Enables the RateLimiterHummingbird product"),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", "3.9.0"..<"6.0.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.3.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.3"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.2.0"),
        .package(url: "https://github.com/valkey-io/valkey-swift.git", from: "1.0.0"),
        .package(url: "https://github.com/vapor/postgres-nio.git", from: "1.25.0"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.115.0"),
    ],
    targets: [
        .target(name: "RateLimiter"),
        .target(
            name: "RateLimiterValkey",
            dependencies: [
                "RateLimiter",
                .product(name: "Crypto", package: "swift-crypto", condition: valkey),
                .product(name: "Valkey", package: "valkey-swift", condition: valkey),
            ]
        ),
        .target(
            name: "RateLimiterPostgres",
            dependencies: [
                "RateLimiter",
                .product(name: "Logging", package: "swift-log", condition: postgres),
                .product(name: "PostgresNIO", package: "postgres-nio", condition: postgres),
            ]
        ),
        .target(
            name: "RateLimiterVapor",
            dependencies: ["RateLimiter", .product(name: "Vapor", package: "vapor", condition: vapor)]
        ),
        .target(
            name: "RateLimiterHummingbird",
            dependencies: [
                "RateLimiter",
                .product(name: "HTTPTypes", package: "swift-http-types", condition: hummingbird),
                .product(name: "Hummingbird", package: "hummingbird", condition: hummingbird),
            ]
        ),
        .testTarget(name: "RateLimiterTests", dependencies: ["RateLimiter"]),
        .testTarget(
            name: "RateLimiterStoragesTests",
            dependencies: [
                "RateLimiterValkey",
                "RateLimiterPostgres",
                .product(name: "Logging", package: "swift-log", condition: .when(traits: ["Valkey", "Postgres"])),
            ]
        ),
        .testTarget(
            name: "RateLimiterVaporTests",
            dependencies: ["RateLimiterVapor", .product(name: "VaporTesting", package: "vapor", condition: vapor)]
        ),
        .testTarget(
            name: "RateLimiterHummingbirdTests",
            dependencies: [
                "RateLimiterHummingbird",
                .product(name: "HummingbirdTesting", package: "hummingbird", condition: hummingbird),
            ]
        ),
    ],
    swiftLanguageModes: [.v6]
)
