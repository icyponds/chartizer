import Foundation

/// Spread / ratio symbols like "AAPL/COST", "(NVDA+AMD)/2" or "SPY*2-QQQ".
/// Supports + - * / parentheses, numbers and any number of tickers.
indirect enum Expr {
    case num(Double)
    case sym(String)
    case unary(Character, Expr)
    case bin(Character, Expr, Expr)

    var symbols: [String] {
        switch self {
        case .num: []
        case .sym(let s): [s]
        case .unary(_, let e): e.symbols
        case .bin(_, let a, let b): Array(Set(a.symbols + b.symbols))
        }
    }

    func eval(_ value: (String) -> Double?) -> Double? {
        switch self {
        case .num(let n): return n
        case .sym(let s): return value(s)
        case .unary(_, let e): return e.eval(value).map { -$0 }
        case .bin(let op, let a, let b):
            guard let x = a.eval(value), let y = b.eval(value) else { return nil }
            switch op {
            case "+": return x + y
            case "-": return x - y
            case "*": return x * y
            default: return y == 0 ? nil : x / y
            }
        }
    }

    /// Parses an expression; returns nil for a plain single ticker (so normal symbols take the fast path).
    static func parse(_ text: String) -> Expr? {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.parse(text) { return r }
        #endif
        var p = Parser(Array(text.uppercased()))
        guard let e = p.expr(), p.atEnd else { return nil }
        if case .sym = e { return nil }
        // A bare number ("2330", "7203") is a ticker being typed, not a formula: formulas need at least one symbol.
        if e.symbols.isEmpty { return nil }
        return e
    }

    private struct Parser {
        let c: [Character]
        var i = 0
        init(_ c: [Character]) { self.c = c }
        var atEnd: Bool { mutating get { skip(); return i >= c.count } }
        mutating func skip() { while i < c.count && c[i] == " " { i += 1 } }
        mutating func peek() -> Character? { skip(); return i < c.count ? c[i] : nil }

        mutating func expr() -> Expr? {
            guard var lhs = term() else { return nil }
            while let op = peek(), op == "+" || op == "-" {
                i += 1
                guard let rhs = term() else { return nil }
                lhs = .bin(op, lhs, rhs)
            }
            return lhs
        }
        mutating func term() -> Expr? {
            guard var lhs = factor() else { return nil }
            while let op = peek(), op == "*" || op == "/" {
                i += 1
                guard let rhs = factor() else { return nil }
                lhs = .bin(op, lhs, rhs)
            }
            return lhs
        }
        mutating func factor() -> Expr? {
            guard let ch = peek() else { return nil }
            if ch == "-" { i += 1; return factor().map { .unary("-", $0) } }
            if ch == "(" {
                i += 1
                let e = expr()
                guard peek() == ")" else { return nil }
                i += 1
                return e
            }
            if ch.isNumber || ch == "." {
                var s = ""
                while i < c.count, c[i].isNumber || c[i] == "." { s.append(c[i]); i += 1 }
                return Double(s).map { .num($0) }
            }
            // Ticker: letters, digits, '.', ':', '!', '^', '=', '_' and '-' when it joins two letters (BTC-USD, BRK-B).
            var s = ""
            while i < c.count {
                let x = c[i]
                if x.isLetter || x.isNumber || ".:!^=_".contains(x) { s.append(x); i += 1; continue }
                if x == "-", !s.isEmpty, s.last!.isLetter, i + 1 < c.count, c[i + 1].isLetter { s.append(x); i += 1; continue }
                break
            }
            return s.isEmpty ? nil : .sym(s)
        }
    }
}

/// Evaluates an expression over each leaf's bars, matched by bar time.
struct ExpressionProvider {
    let leaf: DataProvider

    func bars(_ e: Expr, interval: Interval) async throws -> [Bar] {
        let syms = e.symbols
        var series: [String: [Date: Bar]] = [:]
        var times: Set<Date>?
        try await withThrowingTaskGroup(of: (String, [Bar]).self) { group in
            for s in syms { group.addTask { (s, try await leaf.bars(symbol: s, interval: interval)) } }
            for try await (s, b) in group {
                var m: [Date: Bar] = [:]
                for bar in b { m[Self.bucket(bar.time, interval)] = bar }
                series[s] = m
                times = times.map { $0.intersection(m.keys) } ?? Set(m.keys)
            }
        }
        return Self.combine(e, series: series, times: times ?? [])
    }

    /// The formula's bars at each time every leaf has (`series`: each leaf's bars by bucketed time).
    static func combine(_ e: Expr, series: [String: [Date: Bar]], times: Set<Date>) -> [Bar] {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.combine(e, series: series, times: times) { return r }
        #endif
        return times.sorted().compactMap { t in
            func val(_ kp: KeyPath<Bar, Double>) -> Double? { e.eval { series[$0]?[t]?[keyPath: kp] } }
            guard let o = val(\.open), let h = val(\.high), let l = val(\.low), let c = val(\.close) else { return nil }
            return Bar(time: t, open: o, high: max(o, h, l, c), low: min(o, h, l, c), close: c, volume: 0)
        }
    }

    func quote(_ e: Expr, quotes: [String: Quote]) -> Quote? {
        guard let p = e.eval({ quotes[$0]?.price }), let prev = e.eval({ quotes[$0]?.previousClose }) else { return nil }
        return Quote(price: p, previousClose: prev)
    }

    /// Daily and longer bars from different markets carry different clock times; match them by date.
    /// (In the device's time zone.)
    static func bucket(_ t: Date, _ iv: Interval, timeZone: TimeZone = .current) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        return iv.isIntraday ? t : cal.startOfDay(for: t.addingTimeInterval(6 * 3600))
    }
}
