import Foundation

// MCP tools for portfolios (Portfolio.swift) and net dollar volume (NetVolume.swift), registered in AppCommands.all.

@MainActor
enum PortfolioCommands {
    private static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private static func r(_ v: Double, _ p: Double = 10_000) -> Double { v.isFinite ? (v * p).rounded() / p : 0 }

    private static func find(_ s: Store, _ a: CommandArgs) throws -> Int {
        let n = try a.string("name")
        guard let p = s.portfolio(n), let i = s.portfolios.firstIndex(where: { $0.id == p.id }) else {
            throw ControlError("No portfolio \(n); there are: \(s.portfolios.map(\.name).joined(separator: ", "))")
        }
        return i
    }

    static func netVolumeOptions(_ a: CommandArgs, base: NetVolumeOptions = NetVolumeOptions()) throws -> NetVolumeOptions {
        var o = base
        if let m = a.optString("mode") {
            guard let v = NetVolumeOptions.Mode(rawValue: m) else { throw ControlError("mode: net, gross or holdings") }
            o.mode = v
        }
        if let v = a.bool("all_venues") { o.allVenues = v }
        if let v = a.bool("perps") { o.perps = v }
        if let v = a.bool("filter_outliers") { o.dropOutliers = v }
        if let v = a.array("exclude_venues") {
            o.excluded = try v.compactMap { $0 as? String }.map { n in
                guard let c = CryptoVenue.allCases.first(where: { $0.rawValue.lowercased() == n.lowercased() || $0.title.lowercased() == n.lowercased() })
                else { throw ControlError("Unknown venue \(n): \(CryptoVenue.allCases.map(\.title).joined(separator: ", "))") }
                return c.rawValue
            }
        }
        return o
    }

    static func add(_ c: inout [AppCommand]) {
        c.append(AppCommand(name: "get_portfolio_series") { (s: Store, a: CommandArgs) async throws -> Any in
            let p = s.portfolios[try find(s, a)]
            if let why = p.problems.first { throw ControlError(why) }
            let iv = a.optString("timeframe").flatMap(Interval.init(rawValue:)) ?? .d1
            let res = try await PortfolioEngine.run(p, interval: iv, leaf: s.dataProvider) { sym in (try? await s.dataProvider.events(symbol: sym)) ?? [] }
            let n = max(1, a.int("count") ?? 30)
            var nv: NetVolumeService.Series?
            if a.bool("net_volume") == true || a.has("mode") {
                nv = await NetVolumeService.shared.fetch(.init(symbol: p.symbol, interval: iv, options: try netVolumeOptions(a)))
            }
            let rows: [[String: Any]] = res.bars.indices.suffix(n).map { k in
                let b = res.bars[k]
                var d: [String: Any] = ["time": ISO8601DateFormatter().string(from: b.time), "open": r(b.open, 100), "high_bound": r(b.high, 100),
                                        "low_bound": r(b.low, 100), "close": r(b.close, 100), "geometric": r(res.geometric[k].close, 100),
                                        "weights": Dictionary(uniqueKeysWithValues: p.holdings.enumerated().map { ($1.symbol + ($1.short ? " (short)" : ""), r(res.weights[k][$0])) })]
                if let nv {
                    let t = ExpressionProvider.bucket(b.time, iv)
                    d["net_dollar_volume"] = r(nv.net[t] ?? 0, 1); d["gross_dollar_volume"] = r(nv.gross[t] ?? 0, 1)
                }
                return d
            }
            var out: [String: Any] = [
                "symbol": p.symbol, "timeframe": iv.rawValue, "bars": rows, "cash": r(res.cash, 100),
                "started": res.startedAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                "rebalances": res.rebalances.map { day.string(from: $0) },
                "holdings": p.holdings.enumerated().map { k, h in
                    ["symbol": h.symbol, "side": h.short ? "short" : "long", "start_weight": h.weight,
                     "weight_now": r((res.weights.last?[k] ?? 0) * 100, 100), "pnl": r(res.pnl[safe: k] ?? 0, 100)] as [String: Any]
                },
                "note": "high_bound / low_bound assume every holding at its extreme at once.",
            ]
            if let nv { out["venues"] = nv.venues.map { ["coin": $0.coin, "counted": $0.counted, "left_out": $0.leftOut, "filtered_bars": $0.filtered] as [String: Any] } }
            return out
        })
        c.append(AppCommand(name: "get_net_volume") { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol").map { s.portfolio($0)?.symbol ?? $0 } ?? s.selectedSymbol ?? ""
            guard !sym.isEmpty else { throw ControlError("No symbol") }
            let iv = a.optString("timeframe").flatMap(Interval.init(rawValue:)) ?? s.interval
            let nv = await NetVolumeService.shared.fetch(.init(symbol: sym, interval: iv, options: try netVolumeOptions(a)))
            let times = Set(nv.gross.keys).sorted().suffix(max(1, a.int("count") ?? 30))
            return ["symbol": sym, "timeframe": iv.rawValue,
                    "bars": times.map { t in ["time": ISO8601DateFormatter().string(from: t), "net": r(nv.net[t] ?? 0, 1), "gross": r(nv.gross[t] ?? 0, 1),
                                              "by_holding": Dictionary(nv.holdings.map { ($0.name, r($0.values[t] ?? 0, 1)) }, uniquingKeysWith: { a, _ in a })] as [String: Any] },
                    "venues": nv.venues.map { ["coin": $0.coin, "counted": $0.counted, "left_out": $0.leftOut, "filtered_bars": $0.filtered] as [String: Any] }]
        })
    }
}
