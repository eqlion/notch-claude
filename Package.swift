// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIWatcher",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/MrKai77/DynamicNotchKit.git", from: "1.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "AIWatcher",
            dependencies: ["DynamicNotchKit"],
            path: "Sources/AIWatcher",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
