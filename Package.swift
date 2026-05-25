// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NotchClaude",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/MrKai77/DynamicNotchKit.git", from: "1.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "NotchClaude",
            dependencies: ["DynamicNotchKit"],
            path: "Sources/NotchClaude",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
