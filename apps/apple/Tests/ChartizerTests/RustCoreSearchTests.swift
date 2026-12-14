import XCTest
@testable import Chartizer

/// Symbol search (search.rs): exchange names, instrument kinds, built-in names, the instant search and the assembly
/// of what was fetched (continuous futures, crypto directory, Yahoo's search answer), against the Swift answers
/// recorded before the Swift copy went (fixtures/rust-core/testSearch.json).
extension RustCoreTests {
    static let searchQueries = ["crude", "CL1!", "cl1!", "6E2!", "ABCDE1!", "us10", "US10Y", "ms", "msft", " a ", "", "  ", "e", "eu",
                                "gold", "btc", "eth", "s&p", "dow", "2 year", "vix", "ZC", "zcz", "CL1!\n", "ß", "ÉCU", "1!", "GC2!",
                                "X1!", "spx", "crypto", "^gspc", "aapl", "nvda", "brent", "sol", "kas", "\tcl1!", "es1! ", "NVDA/AMD",
                                "usdt", "7203", "日経", "e\u{301}"]
    static let searchWatchlists: [[String]] = [
        [],
        ["###Tech", "AAPL", "MSFT", "msft", "CL1!", "ZCZ26", "COINBASE:BTCUSD", "US10Y", "KRAKEN:KASUSD", "CRYPTOCAP:TOTAL", "GC2!",
         "7203.T", "^GSPC", "EURUSD=X", "PF:X", "AAPL", "###Crypto", "BINANCE:BTCUSDT.P", "ESZ26", "FRED:SOFR", "NVDA/AMD", "ABCDE1!",
         "DERIBIT:DVOL", "6E2!", "X1!", "SOLUSD", "BRK.B", "SAP.DE", "ß", "ETH"],
    ]
    static func searchName(_ s: String) -> String { s.hasPrefix("A") || s.hasPrefix("C") ? "" : "N:" + s }

    static func searchYahooBodies() -> [Data?] {
        let quotes: [[String: Any]] = [
            ["symbol": "7203.T", "quoteType": "EQUITY", "shortname": "TOYOTA MOTOR CORP", "exchange": "JPX"],
            ["symbol": "BTC-USD", "quoteType": "CRYPTOCURRENCY", "shortname": "Bitcoin USD", "exchange": "CCC", "exchDisp": "CCC"],
            ["symbol": "MGC=F", "quoteType": "FUTURE", "shortname": "Micro Gold Futures,Feb-2027", "exchange": "CMX"],
            ["symbol": "AAPL250117C00150000", "quoteType": "OPTION"],
            ["symbol": "SPY", "quoteType": "ETF", "longname": "SPDR S&P 500"],
            ["symbol": "AAPL", "quoteType": "EQUITY", "shortname": "Apple Inc.", "exchange": "NMS", "exchDisp": "NASDAQ"],
            ["symbol": "MSFT", "quoteType": "EQUITY", "longname": "Microsoft Corporation", "exchange": "nms"],
            ["symbol": "^GSPC", "quoteType": "INDEX", "shortname": "S&P 500", "exchange": "SNP"],
            ["symbol": "EURUSD=X", "quoteType": "CURRENCY", "shortname": "EUR/USD", "exchange": "CCY", "exchDisp": "CCY"],
            ["symbol": "VFIAX", "quoteType": "MUTUALFUND", "shortname": "Vanguard 500", "exchange": "NAS"],
            ["symbol": "XYZ", "quoteType": "MONEYMARKET", "shortname": "Money", "exchange": "zzz", "exchDisp": "Somewhere"],
            ["symbol": "ESZ26.CME", "quoteType": "FUTURE", "shortname": "E-Mini S&P 500,Dec-26", "exchange": "CME"],
            ["symbol": "CL=F", "quoteType": "FUTURE", "shortname": "Crude Oil, Jan-2027", "exchange": "NYM"],
            ["symbol": "GC=F", "quoteType": "FUTURE", "shortname": "Gold,Feb-20270", "exchange": "CMX"],
            ["symbol": "SI=F", "quoteType": "FUTURE", "shortname": "Silver,feb-27", "exchange": "CMX"],
            ["symbol": "HG=F", "quoteType": "FUTURE", "shortname": "Copper,Mar-27 ", "exchange": "CMX"],
            ["symbol": "PL=F", "quoteType": "FUTURE", "shortname": "Platinum,Apr-27\n", "exchange": "NYM"],
            ["symbol": "PA=F", "quoteType": "FUTURE", "shortname": "Palladium,\tMay-2", "exchange": "NYM"],
            ["symbol": "ZC=F", "quoteType": "FUTURE", "shortname": "Corn, Jul-٢٠٢٧", "exchange": "CBT"],
            ["symbol": "ZS=F", "quoteType": "FUTURE", "shortname": "Soy,Aug-27,Sep-27", "exchange": "CBT"],
            ["symbol": "ZW=F", "quoteType": "FUTURE", "shortname": "Wheat,Ser-2027\r\n", "exchange": "CBT"],
            ["symbol": "KC=F", "quoteType": "FUTURE", "exchange": "NYB"],
            ["symbol": "NOTYPE", "shortname": "No type"],
            ["symbol": 42, "quoteType": "EQUITY", "shortname": "number symbol"],
            ["quoteType": "EQUITY", "shortname": "no symbol"],
            ["symbol": "AAPL", "quoteType": "EQUITY", "shortname": "", "exchange": "NMS"],
            ["symbol": "DUP", "quoteType": "EQUITY", "shortname": "", "exchange": "NYQ"],
            ["symbol": "DUP", "quoteType": "ETF", "shortname": "Dup second", "exchange": "PCX"],
            ["symbol": "ETH-USD", "quoteType": "CRYPTOCURRENCY", "shortname": "Ethereum USD", "exchange": "CCC", "exchDisp": "Crypto"],
            ["symbol": "SAP.DE", "quoteType": "EQUITY", "shortname": "SAP SE", "exchange": "GER"],
            ["symbol": "RY.TO", "quoteType": "EQUITY", "shortname": "Royal Bank", "exchange": "XXX"],
            ["symbol": "Ünï", "quoteType": "équity", "shortname": "Unicode", "exchange": "ß"],
            ["symbol": "MSFT", "quoteType": 7, "shortname": 3, "longname": "Long MS"],
        ]
        func body(_ o: Any) -> Data? { try? JSONSerialization.data(withJSONObject: o) }
        var out: [Data?] = [nil, Data(), Data("not json".utf8), Data("[]".utf8), Data("{\"quotes\": 3}".utf8),
                            Data("{\"quotes\": [{\"symbol\":\"A\"}, 3]}".utf8), Data("{\"quotes\": []}".utf8),
                            Data("{\"quotes\": [{\"symbol\":\"AAPL\",\"quoteType\":\"EQUITY\",\"shortname\":\"First\"},{\"symbol\":\"AAPL\",\"shortname\":\"Second\"}], \"quotes\": []}".utf8),
                            Data("{\"quotes\": [{\"symbol\":\"T\",\"symbol\":\"TT\",\"quoteType\":\"EQUITY\",\"shortname\":\"dup keys\",\"exchange\":\"NYQ\"},],}".utf8)]
        out.append(body(["quotes": quotes]))
        out.append(body(["quotes": Array(quotes.reversed())]))
        out.append(body(["quotes": Array(quotes.prefix(6)), "count": 6]))
        return out
    }

    static func searchContinuousBodies() -> [Data?] {
        func body(_ o: Any) -> Data? { try? JSONSerialization.data(withJSONObject: o) }
        return [nil,
                body(["chart": ["result": [["meta": ["shortName": "Crude Oil Jan 27", "exchangeName": "NYM"]]]]]),
                body(["chart": ["result": [["meta": ["exchangeName": "CME"]]]]]),
                body(["chart": ["result": [["timestamp": [1]]]]]),
                body(["chart": ["result": [] as [Any]]]),
                body(["chart": ["result": [["meta": ["shortName": "x"]], 3] as [Any]]]),
                body(["chart": ["result": NSNull()]]),
                Data("garbage".utf8),
                body(["chart": ["result": [["meta": ["shortName": 5, "exchangeName": 3]]]]])]
    }

    static let searchCrypto: [[CryptoPair]] = [
        [],
        [CryptoPair(venue: .coinbase, base: "BTC", quote: "USD", rest: "BTC-USD", ws: "BTC-USD"),
         CryptoPair(venue: .kraken, base: "BTC", quote: "USD", rest: "XXBTZUSD", ws: "BTC/USD"),
         CryptoPair(venue: .okx, base: "BTC", quote: "USDT", rest: "BTC-USDT-SWAP", ws: "BTC-USDT-SWAP", perp: true),
         CryptoPair(venue: .hyperliquid, base: "HYPE", quote: "USD", rest: "HYPE", ws: "HYPE", perp: true)],
        [CryptoPair(venue: .kraken, base: "KAS", quote: "USD", rest: "KASUSD", ws: "KAS/USD"),
         CryptoPair(venue: .binance, base: "SOL", quote: "USDT", rest: "SOLUSDT", ws: "solusdt"),
         CryptoPair(venue: .coinbase, base: "SOL", quote: "USD", rest: "SOL-USD", ws: "SOL-USD")],
    ]

    func testSearch() {
        let now = refNow
        let codes: [String?] = [nil, "NMS", "nms", "CCC", "CCY", "XXX", "", "cbt"]
        let displays: [String?] = [nil, "", "NYSE", "Crypto"]
        for raw in Self.allSymbols + Self.searchWatchlists[1] + ["CL=F", "ZC=F", "XYZ=F", "RY.TO", "^N225", "X.ZZ"] {
            check("search.kind", raw, rust: { instrumentKind(raw, now: now) })
            check("search.builtInName", raw, rust: { () -> String?? in .some(builtInName(raw)) })
            for c in codes {
                for d in displays {
                    check("search.exchange", "\(raw)|\(c ?? "-")|\(d ?? "-")", rust: { ExchangeName.of(raw, code: c, display: d, now: now) })
                }
            }
        }
        let yahoo = Self.searchYahooBodies(), cont = Self.searchContinuousBodies()
        for q in Self.searchQueries {
            check("search.continuous", q, rust: { () -> String?? in .some(searchContinuousCandidate(q, now: now)) })
            for (wi, wl) in Self.searchWatchlists.enumerated() {
                check("search.local", "\(q)|\(wi)", rust: { searchSymbolsLocal(q, watchlistSymbols: wl, name: Self.searchName, now: now) })
                check("search.localNoNames", "\(q)|\(wi)", rust: { searchSymbolsLocal(q, watchlistSymbols: wl, name: { _ in "" }, now: now) })
                for (ci, crypto) in Self.searchCrypto.enumerated() {
                    for (yi, y) in yahoo.enumerated() {
                        let c = cont[(yi + ci + wi) % cont.count]
                        check("search.assemble", "\(q)|\(wi)|\(ci)|\(yi)", rust: {
                            searchAssemble(q, watchlistSymbols: wl, name: Self.searchName, continuous: c, crypto: crypto, yahoo: y, now: now)
                        })
                    }
                    for c in cont.indices {
                        check("search.assembleCont", "\(q)|\(wi)|\(ci)|\(c)", rust: {
                            searchAssemble(q, watchlistSymbols: wl, name: { _ in "" }, continuous: cont[c], crypto: crypto, yahoo: yahoo[9], now: now)
                        })
                    }
                }
            }
        }
        report()
    }
}
