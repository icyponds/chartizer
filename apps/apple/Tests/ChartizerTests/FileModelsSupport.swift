import Foundation
@testable import Chartizer

// Shared by FileModelTests: deterministic inputs and the recorded answers of the Swift code the Rust core replaced
// (Tests/ChartizerTests/fixtures/file-models/<area>.json: one digest per case, so a difference names its case).

struct SeededRNG: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E3779B97F4A7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

enum FileFixtures {
    static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("fixtures/file-models")

    static func fnv(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    static func load(_ area: String) -> [String: String]? {
        (try? Data(contentsOf: dir.appendingPathComponent("\(area).json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] }
    }

    /// The cases of `area` changed on purpose since the recording: case → ["h": digest now, "why", "commit"].
    static func changes(_ area: String) -> [String: [String: String]] {
        (try? Data(contentsOf: dir.appendingPathComponent("\(area).changed.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: [String: String]] } ?? [:]
    }

    static func save(_ area: String, _ d: [String: String]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("\(area).json"))
        }
    }

    // MARK: Inputs

    static let oddNames = ["", " ", "  padded  ", "Tech", "tech", "Ünïcødé", "ß straße", "emoji 😀📈", "quote \"q\"", "slash/back\\",
                           "tab\tname", "new\nline", "\u{301}", "e\u{301}", "  \u{A0}nbsp\u{3000}", "日本株", "a/b", "###", "#x", "<>&'",
                           "\u{1}ctrl", "long " + String(repeating: "x", count: 80), "123", "Ελληνικά", "ﬁ ligature", "ŉ"]
    static let tickers = ["SPY", "QQQ", "AAPL", "MSFT", "COINBASE:BTCUSD", "US10Y - US02Y", "SPY/QQQ", "^GSPC", "ES=F", "PF:GROWTH",
                          "###STOCKS", "###CRYPTO", "###MACRO", "brk.b", " lower ", "", "###", "###日本", "GC1!", "a b c"]

    static func uuid(_ r: inout SeededRNG) -> UUID {
        var b = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { b[i] = UInt8.random(in: 0...255, using: &r) }
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    static func watchlists(_ r: inout SeededRNG) -> [Watchlist] {
        let n = Int.random(in: 0...4, using: &r)
        return (0..<n).map { k in
            let id = k == 0 && Bool.random(using: &r) ? Watchlist.portfoliosID : uuid(&r)
            let syms = (0..<Int.random(in: 0...8, using: &r)).map { _ in tickers.randomElement(using: &r)! }
            return Watchlist(id: id, name: oddNames.randomElement(using: &r)!, symbols: syms)
        }
    }
}
