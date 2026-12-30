// swift-tools-version: 6.1

import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let vendorLibPath = "\(packageRoot)/Vendor/TinyASR/lib"

let package = Package(
    name: "yap",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "yap", targets: ["YapCLI"]),
        .executable(name: "YapApp", targets: ["YapApp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
    ],
    targets: [
        .target(
            name: "CTinyASR",
            publicHeadersPath: "include",
            linkerSettings: [
                .unsafeFlags(["-L\(vendorLibPath)", "-ltinyasr"]),
            ]
        ),
        .testTarget(
            name: "CTinyASRTests",
            dependencies: ["CTinyASR"]
        ),
        .target(
            name: "YapEngine",
            dependencies: ["CTinyASR"]
        ),
        .testTarget(
            name: "YapEngineTests",
            dependencies: ["YapEngine"]
        ),
        .executableTarget(
            name: "YapCLI",
            dependencies: ["YapEngine", "YapServer"]
        ),
        .testTarget(
            name: "YapCLITests",
            dependencies: ["YapEngine", "YapServer", "YapCLI"]
        ),
        .target(
            name: "YapServer",
            dependencies: [
                "YapEngine",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
                .product(name: "NIOWebSocket", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
            ]
        ),
        .testTarget(
            name: "YapServerTests",
            dependencies: [
                "YapServer",
                "YapEngine",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ]
        ),
        .target(
            name: "YapMac",
            dependencies: ["YapEngine"]
        ),
        .testTarget(
            name: "YapMacTests",
            dependencies: ["YapMac"]
        ),
        .executableTarget(
            name: "YapApp",
            dependencies: ["YapEngine", "YapServer", "YapMac"]
        ),
    ]
)
