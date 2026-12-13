// swift-tools-version:5.9
import PackageDescription
import Foundation

// CHARTIZER_RUST_CORE=1 at build time: the platform-neutral logic runs on the Rust core (core/, linked from
// build/rust/ChartizerFFI.xcframework, made by scripts/build-rust-core.sh) behind the RUST_CORE condition. Unset (the
// default), the package is exactly the Swift-only one.
let rustCore = ProcessInfo.processInfo.environment["CHARTIZER_RUST_CORE"] == "1"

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
            dependencies: rustCore ? ["ChartizerFFI"] : [],
            path: "Sources",
            exclude: ["ChartizerMCP", "ChartizerMobile"],
            sources: ["Chartizer", "ChartizerCore"],
            swiftSettings: [.unsafeFlags(["-Osize"])] + (rustCore ? [.define("RUST_CORE")] : []),
            linkerSettings: rustCore ? [.linkedLibrary("iconv"), .linkedFramework("CoreFoundation")] : []
        ),
        // Unit tests: `swift test` (they touch the test bundle's defaults only through MagnetState, which they restore).
        .testTarget(
            name: "ChartizerTests",
            dependencies: ["Chartizer"],
            path: "Tests/ChartizerTests",
            swiftSettings: rustCore ? [.define("RUST_CORE")] : []
        ),
        // MCP bridge for AI agents (see README, "AI control").
        .executableTarget(
            name: "chartizer-mcp",
            path: "Sources/ChartizerMCP"
        )
    ] + (rustCore ? [.binaryTarget(name: "ChartizerFFI", path: "build/rust/ChartizerFFI.xcframework")] : [])
)
