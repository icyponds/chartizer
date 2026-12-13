import SwiftUI

/// How fresh a symbol's feed is, decided by exchange with a "D" badge.
enum FeedDelay: Equatable {
    case delayed(minutes: Int, source: String)
    case endOfDay(source: String)

    var tooltip: String {
        switch self {
        case let .delayed(m, s): return "Delayed \(m) min (\(s))"
        case let .endOfDay(s): return "End of day (\(s))"
        }
    }

    /// nil = real-time (or as close as the free feed gets): US stocks/ETFs, US indices, FX, crypto, CNBC bond yields.
    static func of(_ raw: String) -> FeedDelay? {
        if let e = IndexCFD.effective(raw) { return of(e) }
        if Expr.parse(raw) != nil || SymbolMap.cryptoProduct(raw) != nil || SymbolMap.dvolCurrency(raw) != nil { return nil }
        if SymbolMap.fredSeries(raw) != nil { return .endOfDay(source: "FRED") }
        if let c = CapSeries.of(raw) {
            switch c {
            case .usdt, .usdc, .usdtD, .usdcD, .others, .othersD: return .delayed(minutes: 1, source: "CoinGecko / DefiLlama")
            default: return .delayed(minutes: 5, source: "CoinMarketCap")
            }
        }
        if SymbolMap.cnbcSymbol(raw) != nil { return nil }
        let y = SymbolMap.yahoo(raw)
        if y.hasSuffix("=F") || raw.hasSuffix("!") || FuturesInfo.of(raw) != nil {
            let ice = ["BZ=F", "KC=F", "CC=F", "SB=F", "CT=F", "OJ=F", "DX=F"]
            return .delayed(minutes: 10, source: ice.contains(y) || y.hasSuffix(".NYB") ? "Yahoo/ICE" : "Yahoo/CME")
        }
        if y.hasPrefix("^") {
            let idx: [String: (Int, String)] = [
                "^N225": (20, "Osaka"), "^FTSE": (15, "LSE"), "^GDAXI": (15, "Xetra"), "^FCHI": (15, "Euronext"),
                "^STOXX50E": (15, "Stoxx"), "^HSI": (15, "HKEX"), "^KS11": (20, "KRX"), "^AXJO": (20, "ASX"),
                "^BSESN": (15, "BSE"), "^NSEI": (15, "NSE"), "^GSPTSE": (15, "TSX"), "^TWII": (20, "TWSE"),
                "000001.SS": (30, "SSE"), "^MOVE": (15, "ICE"),
            ]
            return idx[y].map { .delayed(minutes: $0.0, source: "Yahoo/\($0.1)") }
        }
        if let dot = y.lastIndex(of: "."), y.distance(from: dot, to: y.endIndex) > 2 {
            let suffix = String(y[y.index(after: dot)...])
            let ex: [String: (Int, String)] = [
                "T": (20, "Tokyo"), "HK": (15, "HKEX"), "KS": (20, "KRX"), "KQ": (20, "KOSDAQ"), "TW": (20, "TWSE"),
                "SS": (30, "Shanghai"), "SZ": (30, "Shenzhen"), "AX": (20, "ASX"), "L": (15, "LSE"), "DE": (15, "Xetra"),
                "F": (15, "Frankfurt"), "PA": (15, "Euronext Paris"), "AS": (15, "Euronext Amsterdam"), "MI": (15, "Milan"),
                "MC": (15, "Madrid"), "SW": (15, "SIX"), "ST": (15, "Stockholm"), "CO": (15, "Copenhagen"), "OL": (15, "Oslo"),
                "TO": (15, "TSX"), "V": (15, "TSXV"), "NS": (15, "NSE"), "BO": (15, "BSE"), "SA": (15, "B3"), "MX": (20, "BMV"),
            ]
            return ex[suffix].map { .delayed(minutes: $0.0, source: "Yahoo/\($0.1)") }
        }
        return nil
    }
}

/// Small orange superscript "D" (or grey "EOD") right of a symbol name.
struct DelayBadge: View {
    let symbol: String
    var body: some View {
        if let d = FeedDelay.of(symbol) {
            Group {
                switch d {
                case .delayed: Text("D").foregroundStyle(Color(hex: "#FF9800"))
                case .endOfDay: Text("EOD").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 8, weight: .bold))
            .baselineOffset(6)
            .lineLimit(1).fixedSize()
            .help(d.tooltip)
        }
    }
}
