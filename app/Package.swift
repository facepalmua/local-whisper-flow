// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LocalWhisperFlow",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LocalWhisperFlow",
            path: "Sources/LocalWhisperFlow",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
