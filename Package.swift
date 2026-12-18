// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "usnap",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "UsnapCore", targets: ["UsnapCore"]),
        .executable(name: "usnap", targets: ["usnap"])
    ],
    targets: [
        .target(
            name: "UsnapCore",
            path: "Sources/UsnapCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "usnap",
            dependencies: ["UsnapCore"],
            path: "Sources/usnap",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreImage"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .testTarget(
            name: "UsnapCoreTests",
            dependencies: ["UsnapCore"],
            path: "Tests/UsnapCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
