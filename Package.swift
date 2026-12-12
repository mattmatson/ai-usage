// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AIUsage",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "AIUsageCore", targets: ["AIUsageCore"]),
        .executable(name: "AIUsage", targets: ["AIUsage"])
    ],
    targets: [
        .target(
            name: "AIUsageCore",
            path: "Sources/AIUsageCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .executableTarget(
            name: "AIUsage",
            dependencies: ["AIUsageCore"],
            path: "Sources/AIUsage",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "AIUsageTests",
            dependencies: ["AIUsageCore"],
            path: "Tests/AIUsageTests"
        )
    ]
)
