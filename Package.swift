// swift-tools-version:5.9
import PackageDescription

// Zero third-party dependencies on purpose: smaller attack surface, nothing to download.
let package = Package(
    name: "FuturesAI",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FuturesAI", targets: ["FuturesAIApp"]),
        .executable(name: "futures-mcp", targets: ["futures-mcp"]),
        .executable(name: "futures-cli", targets: ["futures-cli"]),
    ],
    targets: [
        .target(name: "SFCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "FuturesAIApp", dependencies: ["SFCore"]),
        .executableTarget(name: "futures-mcp", dependencies: ["SFCore"]),
        .executableTarget(name: "futures-cli", dependencies: ["SFCore"]),
        .testTarget(name: "SFCoreTests", dependencies: ["SFCore"]),
    ]
)
