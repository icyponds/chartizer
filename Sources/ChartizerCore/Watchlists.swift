import Foundation

/// Watchlists live in the user's own config, never in the source tree:
/// ~/Library/Application Support/Chartizer/watchlists.json (same structure as in memory; "###NAME" rows are section
/// headers). The Rust core reads and writes the file (watchlist.rs, FileModels.swift).
enum LocalWatchlists {
    static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A copy of the app with another bundle id (e.g. a test build) keeps its own file.
        let bid = Bundle.main.bundleIdentifier ?? "local.chartizer"
        let folder = bid == "local.chartizer" ? "Chartizer" : bid
        return base.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("watchlists.json")
    }

    static func load() -> (lists: [Watchlist], selected: UUID?)? {
        (try? Data(contentsOf: url)).flatMap(decode)
    }

    static func save(_ lists: [Watchlist], selected: UUID?) {
        guard let t = text(lists, selected: selected) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(t.utf8).write(to: url, options: .atomic)
    }

    /// First-run default when there is no saved watchlist (watchlist.rs `defaults`).
    static let defaults: [Watchlist] = RustCore.call("wlDefaults", ["id": UUID().uuidString]).flatMap(RustCore.lists)?.lists
        ?? [Watchlist(name: "Watchlist", symbols: [])]
}
