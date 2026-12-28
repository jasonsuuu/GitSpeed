// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "GitSpeed",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "GitSpeed", targets: ["GitSpeed"]),
        .library(name: "GitSpeedCore", targets: ["GitSpeedCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.39.0")
    ],
    targets: [
        .target(
            name: "GitSpeedCore",
            dependencies: [
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl")
            ]
        ),
        .executableTarget(
            name: "GitSpeed",
            dependencies: ["GitSpeedCore"],
            path: "Sources/GitSpeed"
        ),
        .testTarget(
            name: "GitSpeedCoreTests",
            dependencies: ["GitSpeedCore"]
        )
    ],
    swiftLanguageVersions: [.v5]
)
