import Foundation

/// Watchlists live in the user's own config, never in the source tree:
/// ~/Library/Application Support/Chartizer/watchlists.json (same structure as in memory; "###NAME" rows are section headers).
enum LocalWatchlists {
    private struct File: Codable {
        var version = 1
        var watchlists: [Watchlist]
        var selectedListID: UUID?
    }

    static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // A copy of the app with another bundle id (e.g. a test build) keeps its own file.
        let bid = Bundle.main.bundleIdentifier ?? "local.chartizer"
        let folder = bid == "local.chartizer" ? "Chartizer" : bid
        return base.appendingPathComponent(folder, isDirectory: true).appendingPathComponent("watchlists.json")
    }

    static func load() -> (lists: [Watchlist], selected: UUID?)? {
        guard let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d), !f.watchlists.isEmpty else { return nil }
        return (f.watchlists, f.selectedListID)
    }

    static func save(_ lists: [Watchlist], selected: UUID?) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted]
        guard let d = try? enc.encode(File(watchlists: lists, selectedListID: selected)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }

    /// First-run default when there is no saved watchlist.
    static let defaults: [Watchlist] = [
        Watchlist(name: "Watchlist", symbols: [
            "###INDICES", "SPY", "QQQ", "DIA", "IWM",
            "###STOCKS", "AAPL", "MSFT", "NVDA", "AMZN", "GOOGL", "META", "TSLA", "COST", "WMT",
            "###CRYPTO", "COINBASE:BTCUSD", "COINBASE:ETHUSD",
            "###MACRO", "US10Y", "GOLD", "USOIL", "DXY",
        ]),
    ]
}
