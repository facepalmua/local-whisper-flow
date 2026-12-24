// swift-tools-version:6.0
import PackageDescription

// `swift test` with only the Command Line Tools: Testing.framework and its macros
// sit outside the default search paths.
let tools = "/Library/Developer/CommandLineTools"
let clt = tools + "/Library/Developer"

let package = Package(
    name: "LocalWhisperFlow",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "LocalWhisperFlow",
            path: "Sources/LocalWhisperFlow",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "LocalWhisperFlowTests",
            dependencies: ["LocalWhisperFlow"],
            path: "Tests/LocalWhisperFlowTests",
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-F", clt + "/Frameworks", "-plugin-path", tools + "/usr/lib/swift/host/plugins/testing"])],
            linkerSettings: [.unsafeFlags(["-F", clt + "/Frameworks", "-Xlinker", "-rpath", "-Xlinker", clt + "/Frameworks",
                                           "-Xlinker", "-rpath", "-Xlinker", clt + "/usr/lib"])]
        ),
    ]
)
