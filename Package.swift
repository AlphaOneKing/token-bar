// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TokenBar",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "TokenBar", targets: ["TokenBar"]),
        .executable(name: "tokenbar-cli", targets: ["TokenBarCLI"]),
        .library(name: "TokenBarCore", targets: ["TokenBarCore"]),
    ],
    targets: [
        .target(
            name: "TokenBarCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TokenBar",
            dependencies: ["TokenBarCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "TokenBarCLI",
            dependencies: ["TokenBarCore"],
            path: "Sources/tokenbar-cli",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TokenBarCoreTests",
            dependencies: ["TokenBarCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
