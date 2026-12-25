// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AppCleanerPro",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AppCleanerPro", targets: ["AppCleanerPro"]),
        .executable(name: "macguard-smc", targets: ["macguard-smc"]),
        .library(name: "SharedCore", targets: ["SharedCore"])
    ],
    targets: [
        .target(
            name: "CSMC",
            path: "Sources/CSMC",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .target(
            name: "SharedCore",
            dependencies: ["CSMC"],
            path: "Sources/SharedCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreServices"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "macguard-smc",
            dependencies: ["SharedCore"],
            path: "Sources/macguard-smc"
        ),
        .executableTarget(
            name: "AppCleanerPro",
            dependencies: ["SharedCore"],
            path: "Sources/AppCleanerPro",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreServices"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "SharedCoreTests",
            dependencies: ["SharedCore"],
            path: "Tests/SharedCoreTests"
        )
    ]
)
