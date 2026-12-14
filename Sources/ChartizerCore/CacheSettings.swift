import SwiftUI

/// Settings > Data Sources > Cache: the cache folder's size and "Clear cache" (chartizer-data cache.rs: financials,
/// chart events, SEC series, logos, market lists in Platform.cacheDir, capped at 200 MB with the least recently used
/// removed first). Settings, layouts and watchlists aren't in it. The same on Linux, Windows and Android.
struct CacheSettings: View {
    @StateVar private var text = ""

    var body: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cached data")
                    Text(text).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear cache", role: .destructive) {
                    Task { await AppCache.clear(); text = await AppCache.status() }
                }
                .help("Removes downloaded financials, chart events, SEC filings, logos and market lists; they load again when needed")
            }
        } header: {
            Text("Cache")
        } footer: {
            Text("Financials, chart events, SEC filings, logos and market lists are kept to load faster. The cache is capped in size; the least recently used go first.")
        }
        .task { text = await AppCache.status() }
    }
}

/// The core's cache folder from Swift: its size, and clearing it with the in-memory copies.
enum AppCache {
    /// "12.3 MB in 245 files (limit 200 MB)".
    static func status() async -> String {
        ((try? await RustData.call("cacheStatus", [:]))?["text"] as? String) ?? ""
    }

    static func clear() async {
        _ = try? await RustData.call("cacheClear", [:])
        await FinancialsProvider.shared.forget()
        await LogoStore.shared.forget()
    }
}
