// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Chartizer",
    platforms: [.macOS(.v14)],
    targets: [
        // The Mac app: its own shell (Sources/Chartizer: windows, menus, MCP server) plus the code it shares with
        // the iOS app (Sources/ChartizerCore: data feeds, models, store, charts, financials, options, curves).
        // One module, so the shared code needs no public API; the iOS project (ios/project.yml) compiles
        // Sources/ChartizerCore together with Sources/ChartizerMobile the same way.
        .executableTarget(
            name: "Chartizer",
            path: "Sources",
            exclude: ["ChartizerMCP", "ChartizerMobile"],
            sources: ["Chartizer", "ChartizerCore"],
            swiftSettings: [.unsafeFlags(["-Osize"])]
        ),
        // Unit tests: `swift test` (they touch the test bundle's defaults only through MagnetState, which they restore).
        .testTarget(
            name: "ChartizerTests",
            dependencies: ["Chartizer"],
            path: "Tests/ChartizerTests"
        ),
        // MCP bridge for AI agents (see README, "AI control").
        .executableTarget(
            name: "chartizer-mcp",
            path: "Sources/ChartizerMCP"
        )
    ]
)
