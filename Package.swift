// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Chartizer",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Chartizer",
            path: "Sources/Chartizer",
            swiftSettings: [.unsafeFlags(["-Osize"])]
        ),
        // MCP bridge for AI agents (see README, "AI control").
        .executableTarget(
            name: "chartizer-mcp",
            path: "Sources/ChartizerMCP"
        )
    ]
)
