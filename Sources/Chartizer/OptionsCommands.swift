import Foundation

// MCP tools for options: chains, greeks, strategies and their payoff (registered in AppCommands.all).

@MainActor
enum OptionsCommands {
    static func day(_ d: Date) -> String { OptionDays.day(d) }
    static func dte(_ d: Date) -> Int { OptionDays.dte(d) }
    static var nyDay: DateFormatter { OptionDays.nyDay }
    static func r(_ v: Double?, _ places: Int = 4) -> Any {
        guard let v, v.isFinite else { return NSNull() }
        let p = pow(10, Double(places)); return (v * p).rounded() / p
    }

    /// The listed expiry on a YYYY-MM-DD day (or the nearest one), or the chain's.
    static func expiry(_ s: String?, in c: OptionChain?) throws -> Date? {
        guard let s else { return nil }
        guard let d = nyDay.date(from: s) else { throw ControlError("Expiry as YYYY-MM-DD") }
        guard let c else { return d.addingTimeInterval(16 * 3600) }
        return c.expiries.min { abs($0.timeIntervalSince(d)) < abs($1.timeIntervalSince(d)) }
    }

    static func ensureChain(_ s: Store, _ a: CommandArgs) async throws -> OptionChain {
        let sym = a.optString("symbol") ?? s.options.strategy.symbol.nilIfEmpty ?? s.selectedSymbol ?? ""
        guard !sym.isEmpty else { throw ControlError("No symbol") }
        if let e = a.optString("expiry") {
            // The expiry list comes with any chain of the symbol.
            if s.options.chain?.symbol != sym { await s.loadOptionChain(symbol: sym) }
            let ex = try expiry(e, in: s.options.chain)
            await s.loadOptionChain(symbol: sym, expiry: ex)
        } else if s.options.chain?.symbol != sym {
            await s.loadOptionChain(symbol: sym)
        }
        guard let c = s.options.chain else { throw ControlError(s.options.error ?? "No options chain for \(sym)") }
        return c
    }

    static func contractInfo(_ c: OptionContract?) -> Any {
        guard let c else { return NSNull() }
        return ["contract": c.id, "bid": r(c.bid, 2), "ask": r(c.ask, 2), "mid": r(c.mid, 3), "last": r(c.last, 2), "change": r(c.change, 2),
                "volume": c.volume ?? NSNull(), "open_interest": c.openInterest ?? NSNull(), "iv": r(c.iv), "delta": r(c.greeks?.delta),
                "gamma": r(c.greeks?.gamma, 5), "theta": r(c.greeks?.theta), "vega": r(c.greeks?.vega), "rho": r(c.greeks?.rho), "theoretical": r(c.theo, 3)] as [String: Any]
    }

    /// The payoff chart's zoom: null when it fits the strategy by default.
    static func payoffRange(_ s: Store) -> Any {
        guard let v = s.options.strategy.view else { return NSNull() }
        return ["min": r(v.lo, 2), "max": r(v.hi, 2), "pnl_min": r(v.pnlLo, 2), "pnl_max": r(v.pnlHi, 2)] as [String: Any]
    }

    static func legInfo(_ l: OptionLeg, _ k: Int) -> [String: Any] {
        ["leg": k + 1, "type": l.kind == .underlying ? "shares" : l.kind.name.lowercased(), "quantity": l.quantity,
         "strike": l.kind == .underlying ? NSNull() : r(l.strike, 2), "expiry": l.kind == .underlying ? NSNull() : day(l.expiry) as Any,
         "price": r(l.price, 3), "iv": l.kind == .underlying ? NSNull() : r(l.iv)]
    }

    static func analysisInfo(_ s: Store, points: Int = 25) -> [String: Any] {
        let o = s.options
        var out: [String: Any] = ["symbol": o.strategy.symbol, "name": o.strategy.name, "spot": r(o.spot, 2),
                                  "multiplier": o.strategy.multiplier, "model": o.strategy.model == .black76 ? "Black-76" : "Black-Scholes",
                                  "rate": r(o.strategy.rate), "legs": o.strategy.legs.enumerated().map { legInfo($1, $0) },
                                  "days_forward": o.daysForward, "iv_change": o.ivShift, "payoff_range": payoffRange(s)]
        guard let a = o.analysis() else { return out }
        out["net"] = a.cost >= 0 ? "debit \(String(format: "%.2f", a.cost))" : "credit \(String(format: "%.2f", -a.cost))"
        out["max_profit"] = a.maxProfit.map { r($0, 2) } ?? "unlimited"
        out["max_loss"] = a.maxLoss.map { r($0, 2) } ?? "unlimited"
        out["breakevens"] = a.breakevens.map { r($0, 2) }
        out["probability_of_profit"] = r(a.probProfit, 3)
        out["greeks"] = ["delta": r(a.greeks.delta, 2), "gamma": r(a.greeks.gamma, 4), "theta_per_day": r(a.greeks.theta, 2),
                         "vega_per_vol_point": r(a.greeks.vega, 2), "rho_per_rate_point": r(a.greeks.rho, 2)]
        out["valued_at_expiry"] = a.expiry.map(day) ?? NSNull()
        let step = max(1, a.prices.count / max(points, 2))
        out["payoff"] = stride(from: 0, to: a.prices.count, by: step).map { i in
            ["price": r(a.prices[i], 2), "at_expiry": r(a.atExpiry[i], 2), "on_date": r(a.atDate[i], 2)]
        }
        return out
    }

    static func leg(from d: [String: Any], _ s: Store) throws -> (LegKind, Int, Double, Date, Double?, Double?) {
        let a = CommandArgs(raw: d)
        let t = (a.optString("type") ?? "call").lowercased()
        let kind: LegKind = t.hasPrefix("c") ? .call : t.hasPrefix("p") ? .put : .underlying
        let q = a.int("quantity") ?? 1
        let k = a.double("strike") ?? s.options.spot
        let e = try expiry(a.optString("expiry"), in: s.options.chain) ?? s.options.chain?.expiry ?? Date().addingTimeInterval(30 * 86400)
        return (kind, q, k, e, a.double("price"), a.double("iv").map { $0 > 3 ? $0 / 100 : $0 })
    }

    static func add(_ c: inout [AppCommand]) {
        c.append(AppCommand(name: "get_option_expiries", summary: "Listed option expiries for a symbol (default: the chart's). Stocks, ETFs and indices from Yahoo; BTC and ETH from Deribit.",
                            params: [.opt("symbol", .string, "Symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let ch = try await ensureChain(s, a)
            return ["symbol": ch.symbol, "source": ch.source, "expiries": ch.expiries.map { ["date": day($0), "days": dte($0)] }]
        })
        c.append(AppCommand(name: "get_option_chain", summary: "Option chain for one expiry: per strike, call and put bid/ask/last/volume/open interest, implied volatility and greeks (computed from the mid).",
                            params: [.opt("symbol", .string, "Symbol"), .opt("expiry", .string, "YYYY-MM-DD (default: nearest)"),
                                     .opt("strikes", .integer, "Strikes on each side of the money (default 10)"),
                                     .opt("all_strikes", .boolean, "Every listed strike")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let ch = try await ensureChain(s, a)
            let n = a.bool("all_strikes") == true ? ch.strikes.count : (a.int("strikes") ?? 10)
            let ks = ch.strikes, atm = ch.atmStrike ?? ch.underlying
            let i = ks.firstIndex(of: atm) ?? 0
            let shown = Array(ks[max(i - n, 0)..<min(i + n + 1, ks.count)])
            return ["symbol": ch.symbol, "underlying": r(ch.underlying, 2), "expiry": day(ch.expiry), "days": dte(ch.expiry),
                    "source": ch.source, "as_of": ISO8601DateFormatter().string(from: ch.asOf), "rate": r(ch.rate), "dividend_yield": r(ch.yield),
                    "multiplier": ch.multiplier, "atm_iv": r(ch.atmIV),
                    "strikes": shown.map { k in ["strike": k, "call": contractInfo(ch.call(k)), "put": contractInfo(ch.put(k))] as [String: Any] }]
        })
        c.append(AppCommand(name: "get_greeks", summary: "Price, implied volatility and greeks of one option from inputs (Black-Scholes; Black-76 with model 'black76'). Give iv, or price to solve for it.",
                            params: [.req("type", .string, "call or put"), .req("strike", .number, "Strike"), .req("spot", .number, "Underlying price"),
                                     .opt("days", .number, "Days to expiry"), .opt("expiry", .string, "YYYY-MM-DD instead of days"),
                                     .opt("iv", .number, "Volatility, e.g. 0.25 or 25"), .opt("price", .number, "Option price (solves for iv)"),
                                     .opt("rate", .number, "Risk-free rate (default: 13-week T-bill)"), .opt("dividend_yield", .number, "Dividend yield"),
                                     .opt("model", .string, "bsm or black76", choices: ["bsm", "black76"])], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let right: OptionRight = (try a.string("type")).lowercased().hasPrefix("p") ? .put : .call
            guard let k = a.double("strike"), let spot = a.double("spot") else { throw ControlError("strike and spot are required") }
            let t: Double
            if let d = a.double("days") { t = d / 365 } else if let e = try expiry(a.optString("expiry"), in: nil) { t = OptionMath.years(e) } else { throw ControlError("Give days or expiry") }
            var rate = Defaults.optionRate
            if let v = a.double("rate") { rate = v } else { rate = await s.riskFreeRate() }
            let q = a.optString("model") == "black76" ? rate : (a.double("dividend_yield") ?? 0)
            var vol = a.double("iv").map { $0 > 3 ? $0 / 100 : $0 }
            if vol == nil, let p = a.double("price") { vol = OptionMath.impliedVol(right, price: p, s: spot, k: k, t: t, r: rate, q: q) }
            guard let v = vol else { throw ControlError("Give iv, or a price within what any volatility gives") }
            let g = OptionMath.greeks(right, s: spot, k: k, t: t, r: rate, q: q, vol: v)
            return ["price": r(OptionMath.price(right, s: spot, k: k, t: t, r: rate, q: q, vol: v), 4), "iv": r(v), "delta": r(g.delta),
                    "gamma": r(g.gamma, 5), "theta_per_day": r(g.theta), "vega_per_vol_point": r(g.vega), "rho_per_point": r(g.rho), "rate": r(rate)]
        })
        c.append(AppCommand(name: "build_strategy", summary: "Set the strategy in the options builder: a preset around the money (long call, bull call spread, iron condor, straddle, calendar…) or explicit legs. Returns the payoff analysis. Opens the Options panel unless open is false.",
                            params: [.opt("symbol", .string, "Symbol (default: the chart's)"), .opt("preset", .string, "Preset", choices: StrategyPreset.allCases.map(\.rawValue)),
                                     .opt("expiry", .string, "YYYY-MM-DD for the preset (default: nearest)"), .opt("width", .integer, "Strike steps between preset legs (default 1)"),
                                     .opt("legs", .array, "Legs: {type: call|put|shares, quantity (+ buy, − sell), strike, expiry YYYY-MM-DD, price?, iv?}", items: .object),
                                     .opt("open", .boolean, "Show the Options panel (default true)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            if let e = a.optString("expiry") {
                await s.loadOptionChain(symbol: sym)
                await s.loadOptionChain(symbol: sym, expiry: try expiry(e, in: s.options.chain))
            } else { await s.loadOptionChain(symbol: sym) }
            guard s.options.spot > 0 else { throw ControlError(s.options.error ?? "No price for \(sym)") }
            if let p = a.optString("preset") {
                guard let preset = StrategyPreset.named(p) else { throw ControlError("Unknown preset \(p)") }
                await s.applyPreset(preset, width: max(a.int("width") ?? 1, 1))
            } else if let legs = a.array("legs") as? [[String: Any]] {
                s.options.strategy.legs = []; s.options.strategy.name = "Custom"
                for d in legs {
                    let (kind, q, k, e, px, iv) = try leg(from: d, s)
                    s.addTheoreticalLeg(kind, quantity: q, strike: k, expiry: e, iv: iv)
                    if let px, let i = s.options.strategy.legs.indices.last { s.options.strategy.legs[i].price = px }
                }
            } else { throw ControlError("Give a preset or legs") }
            if a.bool("open") ?? true { s.panelRequest = PanelRequest(name: "options") }
            return analysisInfo(s)
        })
        c.append(AppCommand(name: "add_option_leg", summary: "Add a leg to the current strategy (buys at the ask, sells at the bid when the chain has it; otherwise priced from iv).",
                            params: [.req("type", .string, "call, put or shares"), .opt("quantity", .integer, "+ buy, − sell (default 1)"),
                                     .opt("strike", .number, "Strike (shares: entry price)"), .opt("expiry", .string, "YYYY-MM-DD"),
                                     .opt("price", .number, "Fill price override"), .opt("iv", .number, "Volatility override")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if s.options.strategy.symbol.isEmpty { await s.loadOptionChain() }
            let (kind, q, k, e, px, iv) = try leg(from: a.raw, s)
            s.addTheoreticalLeg(kind, quantity: q, strike: k, expiry: e, iv: iv)
            if let px, let i = s.options.strategy.legs.indices.last { s.options.strategy.legs[i].price = px }
            return analysisInfo(s)
        })
        c.append(AppCommand(name: "remove_option_leg", summary: "Remove a leg (1-based) from the current strategy, or every leg with all.",
                            params: [.opt("leg", .integer, "Leg number"), .opt("all", .boolean, "Clear the strategy")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("all") == true { s.options.strategy.legs = [] }
            else if let n = a.int("leg"), s.options.strategy.legs.indices.contains(n - 1) { s.options.strategy.legs.remove(at: n - 1) }
            else { throw ControlError("No such leg") }
            return analysisInfo(s)
        })
        c.append(AppCommand(name: "get_payoff", summary: "The current strategy's analysis: net debit/credit, max profit and loss, breakevens, probability of profit, position greeks, and the P&L curve at expiry and on a date (days_forward) with an IV change.",
                            params: [.opt("days_forward", .number, "Value the 'now' curve this many days ahead"), .opt("iv_change", .number, "Relative IV change, e.g. -0.2 for 20% lower"),
                                     .opt("points", .integer, "Curve points (default 25)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            if let d = a.double("days_forward") { s.options.daysForward = max(d, 0) }
            if let v = a.double("iv_change") { s.options.ivShift = min(max(v, -0.9), 2) }
            return analysisInfo(s, points: a.int("points") ?? 25)
        })
        c.append(AppCommand(name: "set_option_columns", summary: "Columns of the options chain, each side (puts mirror calls), saved on this Mac. reset: back to the default (volume, open interest, IV, delta, gamma, theta, vega, bid, ask).",
                            params: [.opt("columns", .array, "Column ids in order: \(OptionColumn.allCases.map(\.rawValue).joined(separator: ", "))", items: .string),
                                     .opt("reset", .boolean, "Back to the default columns")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("reset") == true {
                s.options.columns = OptionsState.defaultColumns; LocalPrefs.shared.set(nil, forKey: OptionsState.columnsKey)
            } else if let list = a.array("columns") as? [String] {
                let cols = try list.map { id in
                    guard let c = OptionColumn(rawValue: id) else { throw ControlError("Unknown column \(id)") }
                    return c
                }
                guard !cols.isEmpty else { throw ControlError("At least one column") }
                s.options.columns = cols
            }
            return s.options.columns.map(\.rawValue)
        })
        c.append(AppCommand(name: "set_option_strikes", summary: "How many strikes the options chain shows: count on each side of the money, or all (every listed strike). Saved on this Mac. reset: ±15.",
                            params: [.opt("count", .integer, "Strikes each side, 3–60"), .opt("all", .boolean, "Show every listed strike"),
                                     .opt("reset", .boolean, "Back to the default (±15, not all)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let o = s.options
            if a.bool("reset") == true { o.strikeCount = Defaults.optionStrikes; o.allStrikes = Defaults.optionAllStrikes }
            if let n = a.int("count") { o.strikeCount = min(max(n, 3), 60); if a.bool("all") == nil { o.allStrikes = false } }
            if let v = a.bool("all") { o.allStrikes = v }
            return ["count": o.strikeCount, "all": o.allStrikes]
        })
        c.append(AppCommand(name: "list_strategy_presets", summary: "Ready-made option strategies by group, with what each is for and its legs (offsets in strike steps from the money; target delta when strikes are picked by delta).",
                            params: [], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            StrategyPreset.groups.map { g, items in
                ["group": g, "presets": items.map { p in
                    ["name": p.rawValue, "description": p.blurb,
                     "legs": p.legs.map { l in
                         var d: [String: Any] = ["type": l.0 == .underlying ? "shares" : (l.0 == .call ? "call" : "put"), "quantity": l.1, "strike_offset": l.2]
                         if l.3 { d["later_expiry"] = true }
                         if let t = l.4 { d["target_delta"] = t }
                         return d
                     }] as [String: Any]
                }] as [String: Any]
            }
        })
        c.append(AppCommand(name: "apply_preset", summary: "Build a ready-made strategy (see list_strategy_presets) around the money of the chart's symbol, or symbol. Same as build_strategy with preset.",
                            params: [.req("preset", .string, "Preset name, e.g. 'Iron condor', 'Jade lizard'"), .opt("symbol", .string, "Symbol"),
                                     .opt("expiry", .string, "YYYY-MM-DD (default: nearest)"), .opt("width", .integer, "Strike steps between legs; above 1 skips delta picking"),
                                     .opt("open", .boolean, "Show the Options panel (default true)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let p = try a.string("preset")
            guard let preset = StrategyPreset.named(p) else { throw ControlError("Unknown preset \(p). See list_strategy_presets.") }
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            await s.loadOptionChain(symbol: sym)
            if let e = a.optString("expiry") { await s.loadOptionChain(symbol: sym, expiry: try expiry(e, in: s.options.chain)) }
            guard s.options.spot > 0 else { throw ControlError(s.options.error ?? "No price for \(sym)") }
            await s.applyPreset(preset, width: max(a.int("width") ?? 1, 1))
            if a.bool("open") ?? true { s.panelRequest = PanelRequest(name: "options") }
            return analysisInfo(s)
        })
        c.append(AppCommand(name: "set_payoff_range", summary: "Zoom the payoff chart: the price range shown (min/max) and optionally the P&L range (pnl_min/pnl_max; left out, it fits the curves). Saved with the strategy. reset: back to the default fit.",
                            params: [.opt("min", .number, "Lowest price shown"), .opt("max", .number, "Highest price shown"),
                                     .opt("pnl_min", .number, "Lowest P&L shown (dollars)"), .opt("pnl_max", .number, "Highest P&L shown (dollars)"),
                                     .opt("reset", .boolean, "Back to the default range")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let o = s.options
            if a.bool("reset") == true { o.setPayoffView(nil); return payoffRange(s) }
            guard let an = o.analysis() else { throw ControlError("No strategy: add legs first") }
            let lo = a.double("min") ?? an.prices.first ?? 0, hi = a.double("max") ?? an.prices.last ?? 1
            guard hi > lo else { throw ControlError("max must be above min") }
            var pl = a.double("pnl_min") ?? o.strategy.view?.pnlLo, ph = a.double("pnl_max") ?? o.strategy.view?.pnlHi
            if (pl == nil) != (ph == nil) {      // one end given: take the other from the fitted range
                let ys = an.atExpiry + an.atDate
                pl = pl ?? min(ys.min() ?? 0, 0); ph = ph ?? max(ys.max() ?? 0, 0)
            }
            if let l = pl, let h = ph, h <= l { throw ControlError("pnl_max must be above pnl_min") }
            o.setPayoffView(PayoffView.clamped(lo, hi, spot: o.spot, pnlLo: pl, pnlHi: ph))
            return payoffRange(s)
        })
        c.append(AppCommand(name: "save_strategy", summary: "Save the current strategy under a name (strategies.json, on this Mac).",
                            params: [.req("name", .string, "Name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            s.saveStrategy(name: try a.string("name")); return s.options.saved.map(\.name)
        })
        c.append(AppCommand(name: "list_strategies", summary: "Saved strategies.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            s.options.saved.map { ["name": $0.name, "symbol": $0.symbol, "legs": $0.legs.enumerated().map { legInfo($1, $0) }] as [String: Any] }
        })
        c.append(AppCommand(name: "load_strategy", summary: "Load a saved strategy into the builder (and its symbol on the chart).",
                            params: [.req("name", .string, "Name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let n = try a.string("name")
            guard let st = s.options.saved.first(where: { $0.name.lowercased() == n.lowercased() }) else { throw ControlError("No strategy named \(n)") }
            await s.loadStrategy(st)
            s.panelRequest = PanelRequest(name: "options")
            return analysisInfo(s)
        })
        c.append(AppCommand(name: "delete_strategy", summary: "Delete a saved strategy.", params: [.req("name", .string, "Name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let n = try a.string("name")
            guard let st = s.options.saved.first(where: { $0.name.lowercased() == n.lowercased() }) else { throw ControlError("No strategy named \(n)") }
            s.deleteStrategy(st.id); return s.options.saved.map(\.name)
        })
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
