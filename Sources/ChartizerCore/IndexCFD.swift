import SwiftUI

/// CFD-style stock-index names (NAS100, US500, US30 …, as brokers like Capital.com, OANDA or Pepperstone name them)
/// and where their prices come from. Like a crypto coin, each one has several markets that are related but not the
/// same series (a perpetual carries funding, a future carries basis, the cash index has neither):
/// - a perpetual on Hyperliquid (trade.xyz's HIP-3 markets): free and live, around the clock, history from late 2025;
/// - the CME front-month future: live from a connected broker that carries it, otherwise Yahoo, 10 minutes late;
/// - the cash index: Yahoo, during US hours.
/// The pick is saved per symbol in prefs.json ("index.feeds", so it syncs). Without one: futures when a connected
/// broker carries them, else the perpetual, else the cash index. One source per chart: they're never spliced together.
enum IndexCFD {
    enum Kind: String, CaseIterable, Sendable {
        case perp, futures, cash
        var title: String {
            switch self { case .perp: "Perpetual"; case .futures: "Futures"; case .cash: "Cash index" }
        }
    }

    struct Family: Sendable {
        let name: String
        let aliases: [String]
        let cash: String
        let futures: String?
        let perp: String?          // HYPERLIQUID:<base>USD.P, a market listed in hip3Perps

        func symbol(_ k: Kind) -> String? {
            switch k { case .perp: perp; case .futures: futures; case .cash: cash }
        }
        var kinds: [Kind] { Kind.allCases.filter { symbol($0) != nil } }
    }

    /// HIP-3 market → the base it's listed under in CryptoDirectory (HYPERLIQUID:<base>USD.P).
    static let hip3Perps: [(String, String)] = [("xyz:XYZ100", "XYZ100"), ("xyz:SP500", "SP500")]

    static let families: [Family] = [
        Family(name: "Nasdaq 100", aliases: ["NAS100", "US100", "USTEC", "USTECH", "NDX100", "NAS100USD", "USTECH100"],
               cash: "NDX", futures: "NQ1!", perp: "HYPERLIQUID:XYZ100USD.P"),
        Family(name: "S&P 500", aliases: ["US500", "SPX500", "SP500", "USA500", "SPX500USD", "US500USD"],
               cash: "SPX", futures: "ES1!", perp: "HYPERLIQUID:SP500USD.P"),
        Family(name: "Dow Jones 30", aliases: ["US30", "DJ30", "WS30", "USA30", "US30USD"],
               cash: "DJI", futures: "YM1!", perp: nil),
        Family(name: "Russell 2000", aliases: ["US2000", "RUSSELL2000", "US2K", "US2000USD"],
               cash: "RUT", futures: "RTY1!", perp: nil),
    ]

    /// The family of an index name, with or without a broker prefix (CAPITALCOM:NAS100, OANDA:NAS100USD).
    static func family(_ raw: String) -> Family? {
        let r = raw.uppercased()
        guard !r.hasSuffix(".P") else { return nil }
        let parts = r.split(separator: ":")
        guard parts.count <= 2, let sym = parts.last.map(String.init) else { return nil }
        if parts.count == 2, !["CAPITALCOM", "OANDA", "PEPPERSTONE", "FOREXCOM", "FX", "ICMARKETS", "FPMARKETS", "EIGHTCAP",
                               "BLACKBULL", "VANTAGE", "FXCM", "SAXO", "IG", "TVC", "CURRENCYCOM", "TRADENATION", "BITGET"].contains(String(parts[0])) {
            return nil
        }
        return families.first { $0.aliases.contains(sym) }
    }

    /// The source picked for a symbol, nil = automatic.
    static func choice(_ raw: String) -> Kind? {
        ((LocalPrefs.shared.object(forKey: "index.feeds") as? [String: String])?[raw.uppercased()]).flatMap(Kind.init(rawValue:))
    }

    static func setChoice(_ k: Kind?, for raw: String) {
        var m = (LocalPrefs.shared.object(forKey: "index.feeds") as? [String: String]) ?? [:]
        m[raw.uppercased()] = k?.rawValue
        LocalPrefs.shared.set(m.isEmpty ? nil : m, forKey: "index.feeds")
    }

    /// What automatic picks: futures when a connected broker carries them, else the perpetual, else the cash index.
    static func automatic(_ f: Family) -> Kind {
        if let fut = f.futures, BrokerHub.shared.active(.bars).contains(where: { BrokerHub.brokerSymbol(fut, $0.broker) != nil }) {
            return .futures
        }
        return f.perp != nil ? .perp : .cash
    }

    static func kind(_ raw: String) -> Kind? {
        guard let f = family(raw) else { return nil }
        if let c = choice(raw), f.symbol(c) != nil { return c }
        return automatic(f)
    }

    /// The symbol whose prices an index name shows (HYPERLIQUID:XYZ100USD.P, NQ1!, NDX), or nil for any other symbol.
    static func effective(_ raw: String) -> String? {
        guard let f = family(raw), let k = kind(raw) else { return nil }
        return f.symbol(k)
    }

    /// An index name showing its perpetual: it trades around the clock in UTC days, like crypto.
    static func perpBacked(_ raw: String) -> Bool { effective(raw).map { SymbolMap.cryptoProduct($0) != nil } ?? false }

    /// "Hyperliquid perp (trade.xyz XYZ100)", "CME NQ futures", "Nasdaq 100 cash index".
    static func sourceTitle(_ f: Family, _ k: Kind) -> String {
        switch k {
        case .perp:
            let base = f.perp.flatMap { SymbolMap.cryptoParts($0)?.1 } ?? ""
            return "Hyperliquid perp (trade.xyz \(base))"
        case .futures:
            return "CME \(f.futures.map { $0.replacingOccurrences(of: "1!", with: "") } ?? "") futures"
        case .cash:
            return "\(f.name) cash index"
        }
    }

    /// "live", "10-min delayed (Yahoo/CME)", or the broker serving it.
    static func freshness(_ f: Family, _ k: Kind) -> String {
        guard let s = f.symbol(k) else { return "" }
        if k == .futures, let b = BrokerHub.shared.active(.bars).first(where: { BrokerHub.brokerSymbol(s, $0.broker) != nil }) {
            return "live via \(b.broker.title)"
        }
        switch FeedDelay.of(s) {
        case let .delayed(m, src)?: return "\(m)-min delayed (\(src))"
        case let .endOfDay(src)?: return "end of day (\(src))"
        case nil: return k == .cash ? "live in US hours (Yahoo)" : "live"
        }
    }
}

extension Store {
    /// Picks an index name's source (nil = automatic) and reloads everything showing it.
    func setIndexFeed(_ k: IndexCFD.Kind?, for symbol: String) {
        IndexCFD.setChoice(k, for: symbol)
        BarCache.shared.remove(symbol: symbol)
        BarCache.shared.remove(symbol: symbol.uppercased())
        quotes[symbol] = nil
        cryptoFeedVersion += 1
        updateCryptoSubscriptions()
        Task { await reloadAll(); await refreshQuotes() }
    }
}

/// "S&P 500 · Hyperliquid perp (trade.xyz SP500) · live": a menu to pick the source (bottom left of the chart, like
/// a crypto symbol's exchange).
struct IndexFeedLabel: View {
    @Environment(Store.self) private var store
    let symbol: String
    @StateVar private var perpLine: String?

    var body: some View {
        let _ = store.cryptoFeedVersion
        if let f = IndexCFD.family(symbol), let k = IndexCFD.kind(symbol) {
            let text = "\(IndexCFD.sourceTitle(f, k)) · \(IndexCFD.freshness(f, k))"
            Menu {
                MenuChoice("Automatic: \(IndexCFD.sourceTitle(f, IndexCFD.automatic(f)))", selected: IndexCFD.choice(symbol) == nil) {
                    store.setIndexFeed(nil, for: symbol)
                }
                Divider()
                ForEach(f.kinds, id: \.self) { kind in
                    MenuChoice("\(IndexCFD.sourceTitle(f, kind)) · \(IndexCFD.freshness(f, kind))", selected: IndexCFD.choice(symbol) == kind) {
                        store.setIndexFeed(kind, for: symbol)
                    }
                }
                Divider()
                Menu("Add one source as its own watchlist row") {
                    ForEach(f.kinds, id: \.self) { kind in
                        if let s = f.symbol(kind) {
                            Button("\(SymbolMap.display(s)) · \(IndexCFD.sourceTitle(f, kind))") { store.addSymbol(s) }
                                .disabled(store.currentList?.symbols.contains(s) ?? true || store.currentList?.isPortfolios == true)
                        }
                    }
                }
            } label: {
                #if os(iOS)
                VStack(alignment: .leading, spacing: 1) {
                    Text(text).lineLimit(1)
                    if let perpLine { Text(perpLine).lineLimit(1) }
                }
                .multilineTextAlignment(.leading)
                #else
                HStack(spacing: 4) {
                    Text(text)
                    if let perpLine { Text("· " + perpLine) }
                }
                #endif
            }
            .borderlessMenu()
            #if os(macOS)
            .fixedSize()
            #endif
            .help("\(f.name): pick where the prices come from. The perpetual, the future and the cash index are different series (funding, basis), so the chart shows one at a time.")
            .task(id: "\(symbol)|\(k.rawValue)|\(store.cryptoFeedVersion)") {
                perpLine = nil
                guard k == .perp, let s = f.perp else { return }
                await CryptoDirectory.shared.ensureLoaded()
                guard let p = CryptoDirectory.shared.resolve(s) else { return }
                while !Task.isCancelled {
                    if let st = await MultiCryptoProvider().perpStats(p) {
                        let fr = (st["funding_rate"] as? Double ?? 0) * 100
                        let oi = st["open_interest_usd"] as? Double ?? 0
                        perpLine = String(format: "funding %.4f%%/%@ · OI $%@", fr, st["funding_period"] as? String ?? "", CryptoFeedLabel.compact(oi))
                    }
                    try? await Task.sleep(for: .seconds(30))
                }
            }
        }
    }
}
