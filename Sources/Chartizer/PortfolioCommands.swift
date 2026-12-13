import Foundation

// MCP tools for portfolios (Portfolio.swift) and net dollar volume (NetVolume.swift), registered in AppCommands.all.

@MainActor
enum PortfolioCommands {
    private static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    private static func date(_ s: String) -> Date? {
        day.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }
    private static func r(_ v: Double, _ p: Double = 10_000) -> Double { v.isFinite ? (v * p).rounded() / p : 0 }

    static func info(_ p: Portfolio) -> [String: Any] {
        var d: [String: Any] = [
            "id": p.id.uuidString, "name": p.name, "symbol": p.symbol, "geometric_symbol": p.geoSymbol,
            "start": day.string(from: p.start), "start_value": p.startValue, "base_currency": p.base,
            "rebalance": p.rebalance.rawValue, "dividends": p.dividends,
            "holdings": p.holdings.enumerated().map { k, h in
                var d: [String: Any] = ["symbol": h.symbol, "weight": h.weight, "side": h.short ? "short" : "long",
                                        "currency": h.currency ?? SymbolNames.shared.currency(h.symbol) ?? "unknown until quoted",
                                        "currency_source": h.currency == nil ? "quotes" : "set"]
                if let r = PortfolioBook.shared.result(p.id), r.fxRates.indices.contains(k) { d["fx_rate_to_base"] = r.fxRates[k] }
                return d
            },
            "long_percent": p.longWeight, "short_percent": p.shortWeight, "cash_percent": p.cashWeight,
        ]
        if !p.problems.isEmpty { d["problems"] = p.problems }
        return d
    }

    /// Holdings from [{symbol, weight, side?, currency?}]; a negative weight is a short.
    private static func holdings(_ raw: [Any]) throws -> [Holding] {
        try raw.map { e in
            guard let o = e as? [String: Any], let s = o["symbol"] as? String,
                  let w = (o["weight"] as? NSNumber)?.doubleValue ?? (o["weight"] as? String).flatMap(Double.init)
            else { throw ControlError("Each holding needs symbol and weight (percent of the starting value)") }
            let side = (o["side"] as? String)?.lowercased()
            return Holding(symbol: s.uppercased(), weight: abs(w), short: side == "short" || w < 0,
                           currency: (o["currency"] as? String).map { $0.uppercased() })
        }
    }

    private static func apply(_ a: CommandArgs, to p: inout Portfolio) throws {
        if let n = a.optString("new_name") ?? (p.name.isEmpty ? a.optString("name") : nil) { p.name = n }
        if let h = a.array("holdings") { p.holdings = try holdings(h) }
        if let s = a.optString("start") {
            guard let d = date(s) else { throw ControlError("start as YYYY-MM-DD") }
            p.start = d
        }
        if let v = a.double("start_value") { p.startValue = v }
        if let b = a.optString("base_currency") { p.base = b.uppercased() }
        if let r = a.optString("rebalance") {
            guard let v = Rebalance(rawValue: r.lowercased()) else { throw ControlError("rebalance: never, monthly, quarterly or yearly") }
            p.rebalance = v
        }
        if let d = a.bool("dividends") { p.dividends = d }
        if let why = p.problems.first { throw ControlError(why) }
    }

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

    static let netVolumeParams: [CommandParam] = [
        .opt("mode", .string, "Net Dollar Volume: net (long − short), gross, or one line per holding", choices: NetVolumeOptions.Mode.allCases.map(\.rawValue)),
        .opt("all_venues", .boolean, "Net Dollar Volume, crypto: add up every venue (Coinbase, Kraken, Binance, OKX, Hyperliquid)"),
        .opt("perps", .boolean, "Net Dollar Volume, crypto: include perpetuals"),
        .opt("filter_outliers", .boolean, "Net Dollar Volume, crypto: drop a venue's bar whose volume per unit of range is an outlier vs the other venues (wash trading)"),
        .opt("exclude_venues", .array, "Net Dollar Volume, crypto: venues to leave out", items: .string),
    ]

    static func add(_ c: inout [AppCommand]) {
        c.append(AppCommand(name: "list_portfolios", summary: "Portfolios: each one's holdings, start date and value, rebalancing, and the symbol it's charted as (PF:NAME; PFGEO:NAME is its geometric-mean index).", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            s.portfolios.map(info)
        })
        let fields: [CommandParam] = [
            .opt("holdings", .array, "Holdings: [{symbol, weight (percent of the starting value), side: long|short, currency (only to override what its quotes say)}]; a negative weight is a short", items: .object),
            .opt("start", .string, "Bought on (YYYY-MM-DD)"), .opt("start_value", .number, "Starting value (default 10000)"),
            .opt("base_currency", .string, "Base currency (default USD)"),
            .opt("rebalance", .string, "Back to the target weights", choices: Rebalance.allCases.map(\.rawValue)),
            .opt("dividends", .boolean, "Pay dividends into cash (total return)"),
        ]
        c.append(AppCommand(name: "create_portfolio", summary: "Create a portfolio from a starting composition: holdings bought at the start date's first open and held (weights drift), shorts' proceeds held as cash. Chart it as PF:NAME anywhere a symbol goes.",
                            params: [.req("name", .string, "Name (letters and digits)")] + fields + [.opt("chart", .boolean, "Chart it now")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let n = try a.string("name")
            guard s.portfolio(n) == nil else { throw ControlError("There's already a portfolio \(n): use update_portfolio") }
            var p = Portfolio(name: n)
            try apply(a, to: &p)
            s.portfolios.append(p)
            if a.bool("chart") == true { s.selectedSymbol = p.symbol }
            return info(p)
        })
        c.append(AppCommand(name: "update_portfolio", summary: "Change a portfolio: rename, replace its holdings, start, starting value, currency, rebalancing or dividends.",
                            params: [.req("name", .string, "Portfolio name or symbol"), .opt("new_name", .string, "New name")] + fields) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try find(s, a)
            var p = s.portfolios[i]
            try apply(a, to: &p)
            s.portfolios[i] = p
            return info(p)
        })
        c.append(AppCommand(name: "delete_portfolio", summary: "Delete a portfolio.", params: [.req("name", .string, "Portfolio name or symbol")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try find(s, a)
            let p = s.portfolios.remove(at: i)
            return ["deleted": p.name]
        })
        c.append(AppCommand(name: "get_portfolio_series", summary: "A portfolio's value over time (open, high and low bounds, close), each holding's drifted weight and P&L, cash, rebalance dates, the geometric-mean index alongside, and optionally its net dollar volume.",
                            params: [.req("name", .string, "Portfolio name or symbol"), .opt("timeframe", .string, "Timeframe (default D)"),
                                     .opt("count", .integer, "Latest bars (default 30)"), .opt("net_volume", .boolean, "Add net / gross dollar volume per bar")] + netVolumeParams,
                            mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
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
        c.append(AppCommand(name: "get_net_volume", summary: "Net Dollar Volume of a symbol or portfolio per bar: dollar volume (volume × typical price), for a portfolio signed by side (long − short) and gross; crypto summed across venues with the wash-trade outlier filter, reporting which venues were counted or filtered.",
                            params: [.opt("symbol", .string, "Symbol or PF:NAME (default: the chart's)"), .opt("timeframe", .string, "Timeframe (default: the chart's)"),
                                     .opt("count", .integer, "Latest bars (default 30)")] + netVolumeParams, mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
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
