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
            dependencies: ["YapEngine"]
        ),
        .testTarget(
            name: "YapCLITests",
            dependencies: ["YapEngine", "YapCLI"]
        ),
    ]
)
