// swift-tools-version:5.9
import PackageDescription
import Foundation

// The platform-neutral logic runs on the Rust core (core/), linked from build/rust/ChartizerFFI.xcframework, which
// scripts/build-rust-core.sh makes (./build.sh runs it first). It is required: most of that logic has no Swift copy.
let root = Context.packageDirectory
guard FileManager.default.fileExists(atPath: root + "/build/rust/ChartizerFFI.xcframework/Info.plist") else {
    fatalError("""

        build/rust/ChartizerFFI.xcframework is missing: the app needs the Rust core (core/).
        Build it with scripts/build-rust-core.sh macos (needs rustup and the Apple targets it names), or run ./build.sh.

        """)
}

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
            dependencies: ["ChartizerFFI"],
            path: "Sources",
            exclude: ["ChartizerMCP", "ChartizerMobile"],
            sources: ["Chartizer", "ChartizerCore"],
            swiftSettings: [.unsafeFlags(["-Osize"])],
            linkerSettings: [.linkedLibrary("iconv"), .linkedFramework("CoreFoundation")]
        ),
        // Unit tests: `swift test` (they touch the test bundle's defaults only through MagnetState, which they restore).
        .testTarget(
            name: "ChartizerTests",
            dependencies: ["Chartizer"],
            path: "Tests/ChartizerTests",
            exclude: ["fixtures"]
        ),
        // MCP bridge for AI agents (see README, "AI control").
        .executableTarget(
            name: "chartizer-mcp",
            path: "Sources/ChartizerMCP"
        ),
        .binaryTarget(name: "ChartizerFFI", path: "build/rust/ChartizerFFI.xcframework"),
    ]
)
