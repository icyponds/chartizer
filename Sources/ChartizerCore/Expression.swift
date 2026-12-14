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

    /// The value with each ticker's from `value` (nil when one has none, or on a division by zero): expr.rs.
    func eval(_ value: (String) -> Double?) -> Double? {
        var vals: [String: Double?] = [:]
        for s in Set(symbols) { vals[s] = value(s) }
        return RustCore.eval(self, vals) ?? nil
    }

    /// Parses an expression; returns nil for a plain single ticker (so normal symbols take the fast path).
    static func parse(_ text: String) -> Expr? { RustCore.parse(text) ?? nil }
}

/// Bar times matched across markets (formulas' bars and quotes are combined by the core's router).
enum ExpressionProvider {
    /// Daily and longer bars from different markets carry different clock times; match them by date.
    /// (In the device's time zone.)
    static func bucket(_ t: Date, _ iv: Interval, timeZone: TimeZone = .current) -> Date {
        iv.isIntraday ? t : RustCore.bucket(t, iv, timeZone: timeZone) ?? t
    }
}
