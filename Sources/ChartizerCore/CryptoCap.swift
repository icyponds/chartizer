import Foundation

// Crypto market-cap series: TOTAL, TOTAL2, TOTAL3, OTHERS, dominance (BTC.D, ETH.D, USDT.D, USDC.D, OTHERS.D)
// and single-coin market caps (CRYPTOCAP:BTC, ETH, USDT, USDC).
// Sources (CoinMarketCap, DefiLlama, CoinGecko) and caching: core/chartizer-data/src/cap.rs.

enum CapSeries: String, CaseIterable {
    case total = "TOTAL", total2 = "TOTAL2", total3 = "TOTAL3", others = "OTHERS"
    case btcD = "BTC.D", ethD = "ETH.D", usdtD = "USDT.D", usdcD = "USDC.D", othersD = "OTHERS.D"
    case btc = "BTC", eth = "ETH", usdt = "USDT", usdc = "USDC"

    var isDominance: Bool { rawValue.hasSuffix(".D") }
    var name: String {
        switch self {
        case .total: "Crypto total market cap"; case .total2: "Crypto market cap excluding BTC"
        case .total3: "Crypto market cap excluding BTC and ETH"; case .others: "Crypto market cap excluding the top 10"
        case .btcD: "Bitcoin dominance, %"; case .ethD: "Ether dominance, %"; case .usdtD: "Tether dominance, %"
        case .usdcD: "USD Coin dominance, %"; case .othersD: "Dominance of coins outside the top 10, %"
        case .btc: "Bitcoin market cap"; case .eth: "Ether market cap"; case .usdt: "Tether market cap"; case .usdc: "USD Coin market cap"
        }
    }

    /// "CRYPTOCAP:TOTAL", "CRYPTOCAP:BTC.D", or the bare dominance / TOTAL names.
    static func of(_ raw: String) -> CapSeries? { (RustCore.optString("cap", raw) ?? nil).flatMap(CapSeries.init(rawValue:)) }
}

/// The series' fetching, caching (Platform.cacheDir/cryptocap) and arithmetic run in chartizer-data (cap.rs).
struct CryptoCapProvider {
    static let shared = CryptoCapProvider()

    func bars(_ s: CapSeries, interval: Interval) async throws -> [Bar] {
        try await RustData.bars("capBars", symbol: "CRYPTOCAP:" + s.rawValue, interval: interval)
    }

    /// Latest value with the change over 24 hours.
    func quote(_ s: CapSeries) async throws -> Quote {
        let symbol = "CRYPTOCAP:" + s.rawValue
        guard let q = await RustData.quotes("capQuotes", symbols: [symbol])[symbol] else {
            throw DataError.badResponse("No quote for \(symbol)")
        }
        return q
    }
}
