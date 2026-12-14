import XCTest
@testable import Chartizer

// The strategy builder's logic (StrategyBuild, StrategyPreset) against the answers the Swift code gave before it moved
// to the Rust core (fixtures/rust-core/testStrategyBuilder.json).
extension RustCoreTests {
    static func legPrint(_ legs: [OptionLeg], from old: [OptionLeg] = []) -> String {
        let rows: [String] = legs.map { (l: OptionLeg) -> String in
            let src = old.firstIndex { $0.id == l.id }.map { "\($0)" } ?? "new"
            return "\(l.kind.rawValue) \(l.quantity) \(l.strike) \(l.expiry.timeIntervalSince1970) \(l.price) \(l.iv) \(src)"
        }
        return rows.joined(separator: "; ")
    }

    /// Priced chains with greeks (the valid generated Yahoo and Deribit answers), a few dozen.
    static func builderChains() -> [OptionChain] {
        var out: [OptionChain] = []
        for (i, d) in optYahooBodies().enumerated() {
            let rate: Double = [0.04, 0, 0.0525][i % 3]
            guard var c = try? OptionsProvider.parseYahoo(d, symbol: "SYM", rate: rate, now: optNow), !c.strikes.isEmpty else { continue }
            c.price(now: optNow)
            if i % 4 == 0 || out.count < 6 { out.append(c) }
        }
        for (i, (d, cur, e)) in optDeribitBodies().enumerated() {
            guard var c = try? OptionsProvider.parseDeribit(d, symbol: cur + "USD", cur: cur, expiry: e, now: optNow), !c.strikes.isEmpty else { continue }
            c.price(now: optNow)
            if i % 5 == 0 { out.append(c) }
        }
        return out
    }

    func testStrategyBuilder() {
        let savedZone = NSTimeZone.default
        NSTimeZone.default = TimeZone(identifier: "America/New_York")!
        defer { NSTimeZone.default = savedZone }
        let now = Self.optNow
        var g = FinGen(s: 0x5EED_0B71_0A5E_0001)

        // Presets
        check("strat.groups", "all", rust: { () -> String in
            StrategyPreset.groups.map { "\($0.0): \($0.1.map(\.rawValue).joined(separator: ","))" }.joined(separator: " | ")
        })
        for p in StrategyPreset.allCases {
            check("strat.preset", p.rawValue, rust: { () -> String in
                let legs: [String] = p.legs.map { "\($0.0.rawValue) \($0.1) \($0.2) \($0.3) \($0.4.map { "\($0)" } ?? "-")" }
                return "\(p.group) | \(p.icon) | \(p.blurb) | \(legs.joined(separator: "; ")) | \(p.shape.count)"
            })
        }
        var names: [String] = StrategyPreset.allCases.map(\.rawValue)
        names += StrategyPreset.allCases.map { $0.rawValue.lowercased().replacingOccurrences(of: " ", with: "_") }
        names += StrategyPreset.allCases.map { $0.rawValue.uppercased().replacingOccurrences(of: " ", with: "-") }
        names += StrategyPreset.allCases.map { String($0.rawValue.prefix(5)) }
        names += ["", " ", "x", "iron", "long", "short", "call", "put", "straddle", "strangle", "put cal", "bull-call", "Long_Call",
                  "jade", "covered", "Butterfly", "butterfly", "calendar", "Calendar spread", "condor", "ratio", "back", "synthetic",
                  "risk", "strip", "strap", "collar", "protective", "diagonal", "short put", "cash-secured", "broken", "reverse",
                  "LONG STRADDLE", "long  call", "long-", "-", "_", "long put (cash-secured)", "short put (cash secured)", "Iron Condor ",
                  "call butterfly", "put butterfly", "bear", "bull", "spread", "credit", "ÿ", "long call\n"]
        for n in names {
            check("strat.named", n, rust: { () -> String in StrategyPreset.named(n)?.rawValue ?? "-" })
        }

        // Numbers
        var xs: [Double] = [0, -0.0, -1, 1, 0.001, 0.1, 0.2, 0.25, 0.5, 0.7, 1.5, 2, 2.5, 3, 5, 7.5, 10, 12.5, 99.99, 100, 250, 1e-300, 5e-324,
                            1e300, .greatestFiniteMagnitude, .infinity, -.infinity, .nan, 2.0000000001, 4.999999999, 0.30000000000000004]
        for _ in 0..<400 { xs.append(pow(10, g.unit() * 12 - 5) * (g.chance(0.1) ? -1 : 1)) }
        for (i, x) in xs.enumerated() {
            check("strat.niceStep", "\(i)", rust: { () -> String in "\(StrategyBuild.niceStep(x))" })
        }
        for i in 0..<300 {
            let n = g.int(50)
            var closes: [Double] = []
            var v = 50 + g.unit() * 500
            for _ in 0..<n {
                v *= 1 + (g.unit() - 0.5) * [0.001, 0.02, 0.1, 0.5][i % 4]
                closes.append(g.chance(0.05) ? [0, -1, .nan, .infinity][g.int(4)] : v)
            }
            if i % 37 == 0 { closes = Array(repeating: 100, count: n) }
            check("strat.realizedVol", "\(i)", rust: { () -> String in StrategyBuild.realizedVol(closes).map { "\($0)" } ?? "-" })
        }
        for i in 0..<300 {
            let k = g.chance(0.1) ? [0, -5, .nan, 1e-9][g.int(4)] : pow(10, g.unit() * 6 - 1)
            let spot = g.chance(0.2) ? [0, -1, k, k * 2][g.int(4)] : pow(10, g.unit() * 6 - 1)
            check("strat.roundStrikes", "\(i)", rust: { () -> String in
                StrategyBuild.roundStrikes(around: k, spot: spot).map { "\($0)" }.joined(separator: ",")
            })
        }
        for q in [-301, -201, -200, -101, -100, -99, -2, -1, 0, 1, 2, 99, 100, 101, 200, 5000] {
            for kind in [LegKind.call, .put, .underlying] {
                for d in [-1, 1] {
                    check("strat.bump", "\(q)|\(kind.rawValue)|\(d)", rust: { () -> String in "\(StrategyBuild.bumped(q, kind, by: d))" })
                }
            }
        }

        // Legs
        let chains = Self.builderChains()
        let kinds: [LegKind] = [.call, .put, .underlying]
        for (ci, c) in chains.enumerated() {
            let base: OptionStrategy = {
                var s = OptionStrategy(symbol: c.symbol)
                s.model = c.model; s.multiplier = c.multiplier; s.rate = c.rate; s.yield = c.yield
                return s
            }()
            let contracts: [OptionContract] = c.calls + c.puts
            // addingOptionLeg: onto nothing, then onto what that gave (merges, removals)
            var legs: [OptionLeg] = []
            for j in 0..<min(contracts.count, 12) {
                let k = contracts[(j * 7) % contracts.count]
                let q: Int = [1, -1, 2, -2, 1, -1][j % 6]
                let iv: Double = [0.3, 0.55][j % 2]
                let before = legs
                legs = StrategyBuild.addingOptionLeg(before, k, quantity: q, defaultIV: iv)
                check("strat.addLeg", "\(ci)|\(j)", rust: { Self.legPrint(legs, from: before) })
            }
            // addingTheoreticalLeg
            var s = base
            s.legs = legs
            let strikes = c.strikes
            for j in 0..<10 {
                let kind = kinds[j % 3]
                let k: Double = j % 4 == 3 ? strikes[0] * 1.013 : strikes[(j * 5) % strikes.count]
                let dts: [Double] = [0, 3 * 3600, -5 * 3600, 86400, 9 * 86400]
                let e = c.expiry.addingTimeInterval(dts[j % 5])
                let iv: Double? = j % 3 == 1 ? 0.42 : nil
                let spots: [Double] = [c.underlying, c.underlying * 1.1, 0]
                let spot = spots[j % 3]
                let useChain = j % 7 != 6
                check("strat.theoLeg", "\(ci)|\(j)", rust: { () -> String in
                    let out = StrategyBuild.addingTheoreticalLeg(s, chain: useChain ? c : nil, kind, quantity: [1, -3, 100][j % 3], strike: k,
                                                                 expiry: e, iv: iv, spot: spot, defaultIV: 0.31, now: now)
                    return Self.legPrint(out, from: s.legs)
                })
            }
            // settingStrike, atmTarget
            for (j, l) in s.legs.enumerated() {
                let k = strikes[(j * 3 + 1) % strikes.count] + (j % 4 == 2 ? 0.5 : 0)
                check("strat.setStrike", "\(ci)|\(j)", rust: { () -> String in
                    Self.legPrint([StrategyBuild.settingStrike(l, k, s, chain: j % 5 == 4 ? nil : c, spot: c.underlying, now: now)], from: [l])
                })
            }
            for kind in kinds {
                for (j, st) in [base, s].enumerated() {
                    check("strat.atm", "\(ci)|\(kind.rawValue)|\(j)", rust: { () -> String in
                        let t = StrategyBuild.atmTarget(kind, chain: j == 0 ? c : nil, st, spot: c.underlying, now: now)
                        return "\(t.strike) \(t.expiry.timeIntervalSince1970)"
                    })
                }
            }
            // Presets
            let next: OptionChain? = chains[(ci + 1) % chains.count]
            for p in StrategyPreset.allCases {
                check("strat.later", "\(ci)|\(p.rawValue)", rust: { () -> String in
                    StrategyBuild.laterExpiry(p, c).map { "\($0.timeIntervalSince1970)" } ?? "-"
                })
                for width in [1, 2] {
                    let nc: OptionChain? = width == 1 ? next : nil
                    var b = base
                    b.name = p.rawValue
                    let spot = ci % 3 == 2 ? c.underlying * 0.97 : c.underlying
                    check("strat.preset.legs", "\(ci)|\(p.rawValue)|\(width)", rust: { () -> String in
                        Self.legPrint(StrategyBuild.presetLegs(p, b, chain: c, next: nc, spot: spot, defaultIV: 0.27, width: width, now: now))
                    })
                }
            }
        }
        // Futures: no chain
        for (i, spot) in [0, -3, 0.07, 1.2345, 98.6, 4321.5, 64_250, 1e7, .nan].enumerated() {
            var b = OptionStrategy(symbol: "ES1!")
            b.model = .black76; b.multiplier = [50, 1, 0.5][i % 3]; b.rate = 0.043
            for p in StrategyPreset.allCases {
                check("strat.futures.legs", "\(i)|\(p.rawValue)", rust: { () -> String in
                    Self.legPrint(StrategyBuild.presetLegs(p, b, chain: nil, next: nil, spot: spot, defaultIV: 0.2, width: 1 + i % 2, now: now))
                })
            }
            for kind in kinds {
                check("strat.futures.atm", "\(i)|\(kind.rawValue)", rust: { () -> String in
                    let t = StrategyBuild.atmTarget(kind, chain: nil, b, spot: spot, now: now)
                    return "\(t.strike) \(t.expiry.timeIntervalSince1970)"
                })
            }
        }
        report()
    }
}
