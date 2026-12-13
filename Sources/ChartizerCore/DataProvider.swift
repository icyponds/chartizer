import Foundation

protocol DataProvider: Sendable {
    func bars(symbol: String, interval: Interval) async throws -> [Bar]
    func quotes(symbols: [String]) async throws -> [String: Quote]
    func events(symbol: String) async throws -> [ChartEvent]
}

extension DataProvider {
    func events(symbol: String) async throws -> [ChartEvent] { [] }
}

enum DataError: LocalizedError {
    case badResponse(String)
    var errorDescription: String? {
        switch self { case .badResponse(let s): return s }
    }
}

private let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral   // no disk cache
    c.timeoutIntervalForRequest = 15
    c.httpMaximumConnectionsPerHost = 6
    c.urlCache = nil
    return URLSession(configuration: c)
}()

private func getJSON(_ url: URL, headers: [String: String] = [:]) async throws -> [String: Any] {
    let data = try await getData(url, headers: headers)
    guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw DataError.badResponse("Unexpected response")
    }
    return obj
}

private func getData(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
    var req = URLRequest(url: url)
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    let (data, resp) = try await session.data(for: req)
    if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
        throw DataError.badResponse("HTTP \(http.statusCode) from \(url.host ?? "")")
    }
    return data
}

private func num(_ any: Any?) -> Double? {
    if let d = any as? Double { return d }
    if let n = any as? NSNumber { return n.doubleValue }
    if let s = any as? String { return Double(s) }
    return nil
}

/// Tradier returns a single object instead of a one-element array; normalise.
private func list(_ any: Any?) -> [[String: Any]] {
    if let a = any as? [[String: Any]] { return a }
    if let o = any as? [String: Any] { return [o] }
    return []
}

// MARK: - Yahoo Finance (same feed openbb-yfinance uses). Free, unofficial, usually near real-time for US stocks.

struct YahooProvider: DataProvider {
    private let headers = ["User-Agent": "Mozilla/5.0 (Macintosh)"]

    private func chart(_ symbol: String, range: String, interval: String, events: String? = nil, prePost: Bool = false) async throws -> [String: Any] {
        let obj = try await getJSON(chartURL(symbol, range: range, interval: interval, events: events, prePost: prePost), headers: headers)
        guard let chart = obj["chart"] as? [String: Any],
              let result = (chart["result"] as? [[String: Any]])?.first else {
            let msg = ((obj["chart"] as? [String: Any])?["error"] as? [String: Any])?["description"] as? String
            throw DataError.badResponse(msg ?? "No data for \(symbol)")
        }
        return result
    }

    private func chartURL(_ symbol: String, range: String, interval: String, events: String? = nil, prePost: Bool = false) -> URL {
        var c = URLComponents(string: "https://query1.finance.yahoo.com/v8/finance/chart/")!
        c.path += SymbolMap.yahoo(symbol)
        // Yahoo silently downsamples range=max (e.g. 1wk comes back as ~3-month bars), so full history is
        // requested with explicit period1/period2 instead, which returns the interval actually asked for.
        if range == "max" {
            c.queryItems = [.init(name: "period1", value: "-2208988800"),
                            .init(name: "period2", value: String(Int(Date().timeIntervalSince1970) + 86400))]
        } else {
            c.queryItems = [.init(name: "range", value: range)]
        }
        c.queryItems! += [.init(name: "interval", value: interval), .init(name: "includePrePost", value: prePost ? "true" : "false")]
        if let events { c.queryItems!.append(.init(name: "events", value: events)) }
        return c.url!
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        let range: String, iv: String
        switch interval.minutes.map({ _ in interval.base(from: [1, 2, 5, 15, 30, 60]) }) {
        case 2: (range, iv) = ("7d", "2m")
        case 1: (range, iv) = ("7d", "1m")
        case 5: (range, iv) = ("60d", "5m")
        case 15: (range, iv) = ("60d", "15m")
        case 30: (range, iv) = ("60d", "30m")
        case 60: (range, iv) = ("730d", "60m")
        default:
            switch interval {
            case .w1, .w2: (range, iv) = ("max", "1wk")
            // Yahoo's 1mo series is shorter than its daily one (^GSPC: 1985 vs 1927), so months are built from days.
            case .mo1, .mo3, .mo6, .mo12: (range, iv) = ("max", "1d")
            default: (range, iv) = ("max", "1d")
            }
        }
        // Extended hours (pre/post-market) on intraday charts unless the "ETH" toggle is off.
        let eth = interval.isIntraday && (LocalPrefs.shared.object(forKey: "chart.eth") as? Bool ?? true)
        #if RUST_CORE
        // The response read by the Rust core (chartizer-data's Yahoo parser); the request stays here (URLSession).
        if RustCore.enabled, RustCore.dataFeeds {
            let body = try await getData(chartURL(symbol, range: range, interval: iv, prePost: eth), headers: headers)
            if let r = RustCore.yahooBars(body, symbol: symbol, fxFix: iv == "1d" && SymbolMap.yahoo(symbol).hasSuffix("=X")) {
                let (out, currency) = try r.get()
                SymbolNames.shared.noteCurrency(symbol, currency)
                return resample(out, to: interval)
            }
        }
        #endif
        let r = try await chart(symbol, range: range, interval: iv, prePost: eth)
        SymbolNames.shared.noteCurrency(symbol, (r["meta"] as? [String: Any])?["currency"] as? String)
        return resample(Self.parseBars(r, fxFix: iv == "1d" && SymbolMap.yahoo(symbol).hasSuffix("=X")), to: interval)
    }

    /// Bars from a chart result (`chart.result[0]`): rows with a missing price are skipped. `fxFix`: daily FX bars.
    static func parseBars(_ r: [String: Any], fxFix: Bool) -> [Bar] {
        let ts = r["timestamp"] as? [Any] ?? []
        guard let q = ((r["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first else { return [] }
        let o = q["open"] as? [Any] ?? [], h = q["high"] as? [Any] ?? [], l = q["low"] as? [Any] ?? []
        let c = q["close"] as? [Any] ?? [], v = q["volume"] as? [Any] ?? []
        var out: [Bar] = []
        out.reserveCapacity(ts.count)
        for i in ts.indices where i < c.count {
            guard let t = num(ts[i]), let oo = num(o[i]), let hh = num(h[i]),
                  let ll = num(l[i]), let cc = num(c[i]) else { continue }
            out.append(Bar(time: Date(timeIntervalSince1970: t), open: oo, high: hh, low: ll, close: cc,
                           volume: i < v.count ? (num(v[i]) ?? 0) : 0))
        }
        if fxFix {
            out = Self.fixFXDailyCloses(out, last: num((r["meta"] as? [String: Any])?["regularMarketPrice"]))
        }
        return out
    }

    /// Yahoo's daily FX bars carry the day's open as their close (every candle a doji, all the way back); the open,
    /// high and low are right. A day closes where the next one opens; the last day at the live price.
    static func fixFXDailyCloses(_ bars: [Bar], last: Double?) -> [Bar] {
        guard bars.count > 1 else { return bars }
        return bars.indices.map { i in
            let b = bars[i]
            guard let c = i + 1 < bars.count ? bars[i + 1].open : last, c > 0 else { return b }
            return Bar(time: b.time, open: b.open, high: max(b.high, c), low: min(b.low, c), close: c, volume: b.volume)
        }
    }

    /// Dividends (and earnings, where Yahoo includes them) for the D / E markers under the chart.
    func events(symbol: String) async throws -> [ChartEvent] {
        // Weekly bars: with 3-month bars Yahoo keeps only one dividend per bar (COST lost a year of payments).
        let r = try await chart(symbol, range: "max", interval: "1wk", events: "div")
        guard let ev = r["events"] as? [String: Any] else { return [] }
        var out: [ChartEvent] = []
        for case let d as [String: Any] in Array((ev["dividends"] as? [String: Any] ?? [:]).values) {
            guard let t = num(d["date"]) else { continue }
            out.append(ChartEvent(time: Date(timeIntervalSince1970: t), kind: .dividend, value: num(d["amount"]), estimate: nil))
        }
        for case let e as [String: Any] in Array((ev["earnings"] as? [String: Any] ?? [:]).values) {
            guard let t = num(e["date"]) else { continue }
            out.append(ChartEvent(time: Date(timeIntervalSince1970: t), kind: .earnings,
                                  value: num(e["epsActual"]) ?? num(e["actual"]),
                                  estimate: num(e["epsEstimate"]) ?? num(e["estimate"])))
        }
        return out.sorted { $0.time < $1.time }
    }

    /// Share splits, oldest first, as (date, factor): 2 for a 2-for-1, 0.125 for a 1-for-8 reverse split. Yahoo also
    /// books some spinoffs as splits with an odd ratio (GE: 1281:1000 for GE HealthCare); they're returned too.
    func splits(symbol: String) async throws -> [(date: Date, factor: Double, ratio: String)] {
        let r = try await chart(symbol, range: "max", interval: "1wk", events: "split")
        let raw = ((r["events"] as? [String: Any])?["splits"] as? [String: Any]) ?? [:]
        return raw.values.compactMap { v -> (Date, Double, String)? in
            guard let d = v as? [String: Any], let t = num(d["date"]), let n = num(d["numerator"]), let m = num(d["denominator"]), n > 0, m > 0
            else { return nil }
            return (Date(timeIntervalSince1970: t), n / m, (d["splitRatio"] as? String) ?? "\(Int(n)):\(Int(m))")
        }.sorted { $0.0 < $1.0 }
    }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        try await withThrowingTaskGroup(of: (String, Quote?).self) { group in
            for s in symbols {
                group.addTask {
                    let ext = SymbolMap.hasExtendedSession(s)
                    guard let r = try? await (ext ? chart(s, range: "1d", interval: "15m", prePost: true)
                                                   : chart(s, range: "1d", interval: "1d")),
                          let meta = r["meta"] as? [String: Any],
                          let price = num(meta["regularMarketPrice"]) else { return (s, nil) }
                    let prev = num(meta["chartPreviousClose"]) ?? num(meta["previousClose"]) ?? price
                    SymbolNames.shared.note(s, name: (meta["longName"] as? String) ?? (meta["shortName"] as? String),
                                            exchange: meta["fullExchangeName"] as? String)
                    SymbolNames.shared.noteCurrency(s, meta["currency"] as? String)
                    var q = Quote(price: price, previousClose: prev)
                    // Latest pre/post-market trade: the last 15m bar outside the regular session.
                    if ext, let ts = r["timestamp"] as? [Any], let lastT = ts.last.flatMap(num),
                       let closes = ((r["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any],
                       let lastC = closes.reversed().lazy.compactMap(num).first {
                        let s = USSession.of(Date(timeIntervalSince1970: lastT))
                        if s == .pre || s == .post { q.ext = lastC; q.extLabel = s == .pre ? "pre" : "post" }
                    }
                    return (s, q)
                }
            }
            var out: [String: Quote] = [:]
            for try await (s, q) in group { if let q { out[s] = q } }
            return out
        }
    }
}

// MARK: - Tradier. Official real-time with a (free) Tradier brokerage account token.

struct TradierProvider: DataProvider {
    let token: String
    private var base: String { "https://api.tradier.com/v1" }
    private var headers: [String: String] { ["Authorization": "Bearer \(token)", "Accept": "application/json"] }

    private func url(_ path: String, _ items: [String: String]) -> URL {
        var c = URLComponents(string: base + path)!
        c.queryItems = items.map { .init(name: $0.key, value: $0.value) }
        return c.url!
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(identifier: "America/New_York")
        df.dateFormat = "yyyy-MM-dd"
        if interval.isIntraday {
            let base = interval.base(from: [1, 5, 15])
            let start = Calendar.current.date(byAdding: .day, value: base == 1 ? -10 : -40, to: Date())!
            let obj = try await getJSON(url("/markets/timesales", [
                "symbol": SymbolMap.yahoo(symbol), "interval": "\(base)min",
                "start": df.string(from: start) + " 09:30", "session_filter": "open"
            ]), headers: headers)
            let bars: [Bar] = list((obj["series"] as? [String: Any])?["data"]).compactMap { d in
                guard let ts = num(d["timestamp"]), let o = num(d["open"]), let h = num(d["high"]),
                      let l = num(d["low"]), let c = num(d["close"]) else { return nil }
                return Bar(time: Date(timeIntervalSince1970: ts), open: o, high: h, low: l, close: c,
                           volume: num(d["volume"]) ?? 0)
            }
            return resample(bars, to: interval)
        }
        let start = Calendar.current.date(byAdding: .year, value: -30, to: Date())!
        let iv = interval.days != nil ? "daily" : interval.weeks != nil ? "weekly" : "monthly"
        let obj = try await getJSON(url("/markets/history", [
            "symbol": SymbolMap.yahoo(symbol), "interval": iv, "start": df.string(from: start)
        ]), headers: headers)
        let bars: [Bar] = list((obj["history"] as? [String: Any])?["day"]).compactMap { d in
            guard let ds = d["date"] as? String, let t = df.date(from: ds),
                  let o = num(d["open"]), let h = num(d["high"]), let l = num(d["low"]), let c = num(d["close"])
            else { return nil }
            return Bar(time: t, open: o, high: h, low: l, close: c, volume: num(d["volume"]) ?? 0)
        }
        return resample(bars, to: interval)
    }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        guard !symbols.isEmpty else { return [:] }
        let obj = try await getJSON(url("/markets/quotes", ["symbols": symbols.joined(separator: ",")]), headers: headers)
        var out: [String: Quote] = [:]
        for q in list((obj["quotes"] as? [String: Any])?["quote"]) {
            guard let s = q["symbol"] as? String, let last = num(q["last"]) else { continue }
            out[s] = Quote(price: last, previousClose: num(q["prevclose"]) ?? last)
        }
        return out
    }
}


// MARK: - Coinbase Exchange public API (crypto). Free, no key, real-time.

struct CoinbaseProvider: DataProvider {
    private let base = "https://api.exchange.coinbase.com"
    private let headers = ["User-Agent": "Chartizer/0.1", "Accept": "application/json"]

    private func getArray(_ url: URL) async throws -> [Any] {
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw DataError.badResponse("HTTP \(http.statusCode) from Coinbase")
        }
        return (try JSONSerialization.jsonObject(with: data) as? [Any]) ?? []
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        guard let product = SymbolMap.cryptoProduct(symbol) else { return [] }
        return try await bars(product: product, interval: interval)
    }

    func bars(product: String, interval: Interval) async throws -> [Bar] {
        // Coinbase granularities: 60, 300, 900, 3600, 21600, 86400. Everything else is resampled.
        let gran = interval.isIntraday ? interval.base(from: [1, 5, 15, 60, 360]) * 60 : 86400
        let pages: Int = switch gran {
            case 60: 7          // ~35 hours
            case 300: 10        // ~10 days
            case 900: 10        // ~31 days
            case 3600: 15       // ~6 months
            case 21600: 12      // ~2.5 years
            default: 14         // ~11 years
        }
        let iso = ISO8601DateFormatter()
        var end = Date()
        var rows: [[Double]] = []
        var urls: [URL] = []
        for _ in 0..<pages {
            let start = end.addingTimeInterval(-Double(gran * 300))
            var c = URLComponents(string: "\(base)/products/\(product)/candles")!
            c.queryItems = [.init(name: "granularity", value: String(gran)),
                            .init(name: "start", value: iso.string(from: start)),
                            .init(name: "end", value: iso.string(from: end))]
            urls.append(c.url!)
            end = start
        }
        // Three pages at a time (Coinbase rate-limits bursts), each retried; newest first, and history stops at the
        // first page that can't be loaded so there's never a hole in the middle.
        var k = 0
        fetch: while k < urls.count {
            let batch = Array(urls[k..<min(k + 3, urls.count)])
            let pagesData: [[[Double]]?] = await withTaskGroup(of: (Int, [[Double]]?).self) { group in
                for (j, url) in batch.enumerated() {
                    group.addTask {
                        for attempt in 0..<3 {
                            if let arr = try? await getArray(url) {
                                return (j, arr.compactMap { ($0 as? [Any])?.compactMap(num) }.filter { $0.count >= 6 })
                            }
                            try? await Task.sleep(for: .milliseconds(400 * (attempt + 1)))
                        }
                        return (j, nil)
                    }
                }
                var out = [[[Double]]?](repeating: nil, count: batch.count)
                for await (j, r) in group { out[j] = r }
                return out
            }
            for (j, page) in pagesData.enumerated() {
                guard let page else {
                    if k + j == 0 { throw DataError.badResponse("Coinbase didn't answer") }
                    break fetch
                }
                if page.isEmpty && k + j > 0 { break fetch }   // before the market existed
                rows += page
            }
            k += batch.count
        }
        // rows: [time, low, high, open, close, volume]
        var seen = Set<Double>()
        let bars = rows.filter { seen.insert($0[0]).inserted }.sorted { $0[0] < $1[0] }.map {
            Bar(time: Date(timeIntervalSince1970: $0[0]), open: $0[3], high: $0[2], low: $0[1], close: $0[4], volume: $0[5])
        }
        return resample(bars, to: interval, timeZone: TimeZone(identifier: "UTC")!)
    }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        try await quotes(products: symbols.compactMap { s in SymbolMap.cryptoProduct(s).map { (s, $0) } })
    }

    func quotes(products: [(String, String)]) async throws -> [String: Quote] {
        try await withThrowingTaskGroup(of: (String, Quote?).self) { group in
            for (s, product) in products {
                group.addTask {
                    // 24h stats: "last" is the live price; daily change measured from today's UTC open.
                    guard let stats = try? await getJSON(URL(string: "\(base)/products/\(product)/stats")!, headers: headers),
                          let last = num(stats["last"]) else { return (s, nil) }
                    var open = num(stats["open"]) ?? last
                    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
                    let today = utc.startOfDay(for: Date())     // daily change is vs the 00:00 UTC open
                    var c = URLComponents(string: "\(base)/products/\(product)/candles")!
                    c.queryItems = [.init(name: "granularity", value: "86400")]
                    if let arr = try? await getArray(c.url!),
                       let first = arr.first as? [Any], first.count >= 4,
                       let t = num(first[0]), Date(timeIntervalSince1970: t) >= today,
                       let o = num(first[3]) { open = o }
                    return (s, Quote(price: last, previousClose: open))
                }
            }
            var out: [String: Quote] = [:]
            for try await (s, q) in group { if let q { out[s] = q } }
            return out
        }
    }
}

// MARK: - FRED (St. Louis Fed) economic series. Free, official, no key for the CSV download. Daily at best.

actor FREDProvider: DataProvider {
    static let shared = FREDProvider()
    private var cache: [String: (Date, [Bar])] = [:]

    private func series(_ id: String) async throws -> [Bar] {
        if let (t, b) = cache[id], Date().timeIntervalSince(t) < 15 * 60 { return b }
        let url = URL(string: "https://fred.stlouisfed.org/graph/fredgraph.csv?id=\(id)")!
        var req = URLRequest(url: url)
        req.setValue("Chartizer personal charting app", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw DataError.badResponse("HTTP \(http.statusCode) from FRED")
        }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "America/New_York")
        f.locale = Locale(identifier: "en_US_POSIX")
        var bars: [Bar] = []
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).dropFirst() {
            let cols = line.split(separator: ",")
            guard cols.count >= 2, let d = f.date(from: String(cols[0])), let v = Double(cols[1]) else { continue }  // "." = missing
            bars.append(Bar(time: d, open: v, high: v, low: v, close: v, volume: 0))
        }
        cache[id] = (Date(), bars)
        return bars
    }

    nonisolated func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        guard let id = SymbolMap.fredSeries(symbol) else { return [] }
        let b = try await series(id)
        return interval.isIntraday ? b : resample(b, to: interval)
    }

    nonisolated func quotes(symbols: [String]) async throws -> [String: Quote] {
        var out: [String: Quote] = [:]
        for s in symbols {
            guard let id = SymbolMap.fredSeries(s), let b = try? await series(id), let last = b.last else { continue }
            out[s] = Quote(price: last.close, previousClose: b.count > 1 ? b[b.count - 2].close : last.close)
        }
        return out
    }
}

// MARK: - Deribit DVOL (bitcoin implied volatility index). Free public API.

struct DeribitDVOLProvider: DataProvider {
    private func candles(_ cur: String, resolution: String, seconds: Double) async throws -> [Bar] {
        let now = Date()
        let startMs = Int(now.addingTimeInterval(-seconds).timeIntervalSince1970 * 1000)
        var endMs = Int(now.timeIntervalSince1970 * 1000)
        var out: [Bar] = []
        for _ in 0..<8 {
            var c = URLComponents(string: "https://www.deribit.com/api/v2/public/get_volatility_index_data")!
            c.queryItems = [.init(name: "currency", value: cur), .init(name: "start_timestamp", value: String(startMs)),
                            .init(name: "end_timestamp", value: String(endMs)), .init(name: "resolution", value: resolution)]
            let obj = try await getJSON(c.url!, headers: ["User-Agent": "Chartizer/0.1"])
            let res = obj["result"] as? [String: Any]
            let rows = (res?["data"] as? [[Any]]) ?? []
            out += rows.compactMap { r in
                let v = r.compactMap(num)
                guard v.count >= 5 else { return nil }
                return Bar(time: Date(timeIntervalSince1970: v[0] / 1000), open: v[1], high: v[2], low: v[3], close: v[4], volume: 0)
            }
            guard let cont = num(res?["continuation"]), Int(cont) > startMs, Int(cont) < endMs else { break }
            endMs = Int(cont)
        }
        return out.sorted { $0.time < $1.time }
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        guard let cur = SymbolMap.dvolCurrency(symbol) else { return [] }
        // Deribit returns at most ~1,000 points per call; pick a resolution that covers a useful window.
        // Deribit resolutions are 1 minute, 1 hour, 12 hours and 1 day (in seconds, or "1D").
        let (res, span): (String, Double) = switch interval.minutes ?? 1440 {
            case ..<60: ("60", 86400 * (interval.minutes! < 5 ? 1.5 : 5))
            case ..<1440: ("3600", 86400 * 180)
            default: ("1D", 86400 * 2000)
        }
        return resample(try await candles(cur, resolution: res, seconds: span), to: interval)
    }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        var out: [String: Quote] = [:]
        for s in symbols {
            guard let cur = SymbolMap.dvolCurrency(s), let b = try? await candles(cur, resolution: "1D", seconds: 86400 * 3),
                  let last = b.last else { continue }
            let live = (try? await candles(cur, resolution: "60", seconds: 600))?.last?.close ?? last.close
            out[s] = Quote(price: live, previousClose: b.count > 1 ? b[b.count - 2].close : last.open)
        }
        return out
    }
}

// MARK: - Earnings dates from SEC EDGAR (8-K item 2.02 "Results of Operations"). Free, official.

actor SECEarnings {
    static let shared = SECEarnings()
    private var cik: [String: Int]?
    private var cache: [String: [ChartEvent]] = [:]
    // SEC only serves clients that identify themselves with a contact email. The person enters theirs in
    // Settings; it is sent to SEC only.
    private var headers: [String: String] {
        let contact = LocalPrefs.shared.string(forKey: "secContact")?.trimmingCharacters(in: .whitespaces) ?? ""
        return ["User-Agent": contact.isEmpty ? "Chartizer personal charting app" : "Chartizer \(contact)",
                "Accept": "application/json"]
    }

    /// SEC Central Index Key for a ticker (from company_tickers.json, loaded once).
    func cikNumber(_ symbol: String) async -> Int? {
        let ticker = SymbolMap.yahoo(symbol)
        if cik == nil {
            if let obj = try? await getJSON(URL(string: "https://www.sec.gov/files/company_tickers.json")!, headers: headers) {
                var m: [String: Int] = [:]
                for case let v as [String: Any] in obj.values {
                    if let t = v["ticker"] as? String, let c = num(v["cik_str"]) { m[t.uppercased()] = Int(c) }
                }
                cik = m
            } else { return nil }      // try again next time
        }
        return cik?[ticker] ?? cik?[ticker.replacingOccurrences(of: "-", with: ".")]
    }

    var requestHeaders: [String: String] { headers }

    func events(_ symbol: String) async -> [ChartEvent] {
        let ticker = SymbolMap.yahoo(symbol)
        if let c = cache[ticker] { return c }
        if cik == nil {
            if let obj = try? await getJSON(URL(string: "https://www.sec.gov/files/company_tickers.json")!, headers: headers) {
                var m: [String: Int] = [:]
                for case let v as [String: Any] in obj.values {
                    if let t = v["ticker"] as? String, let c = num(v["cik_str"]) { m[t.uppercased()] = Int(c) }
                }
                cik = m
            } else { cik = [:] }
        }
        guard let id = cik?[ticker] ?? cik?[ticker.replacingOccurrences(of: "-", with: ".")] else { return [] }
        let url = URL(string: String(format: "https://data.sec.gov/submissions/CIK%010d.json", id))!
        guard let obj = try? await getJSON(url, headers: headers),
              let recent = (obj["filings"] as? [String: Any])?["recent"] as? [String: Any],
              let forms = recent["form"] as? [String], let items = recent["items"] as? [String],
              let dates = recent["filingDate"] as? [String] else { return [] }
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd"
        df.timeZone = TimeZone(identifier: "America/New_York")
        var out: [ChartEvent] = []
        for i in forms.indices where i < items.count && i < dates.count {
            guard forms[i] == "8-K", items[i].contains("2.02"), let d = df.date(from: dates[i]) else { continue }
            out.append(ChartEvent(time: d, kind: .earnings, value: nil, estimate: nil))
        }
        out.sort { $0.time < $1.time }
        cache[ticker] = out
        return out
    }
}

// MARK: - Router: crypto -> Coinbase/Kraken/Binance/OKX, everything else -> Yahoo (or Tradier when chosen).

enum BarCleaner {
    static func clean(_ input: [Bar], despike: Bool, snapshots: Bool = false) -> [Bar] {
        #if RUST_CORE
        if RustCore.enabled, let r = RustCore.clean(input, despike: despike, snapshots: snapshots) { return r }
        #endif
        var b = input.filter { $0.open.isFinite && $0.high.isFinite && $0.low.isFinite && $0.close.isFinite }
        if zip(b, b.dropFirst()).contains(where: { $0.time >= $1.time }) {
            var seen = Set<Date>()
            b = b.sorted { $0.time < $1.time }.reversed().filter { seen.insert($0.time).inserted }.reversed()  // keep the latest copy
        }
        // Snapshot feeds (Yahoo's 1-minute FX: every bar open = high = low = close): candles from consecutive values.
        if snapshots, b.count > 20, Double(b.filter { $0.open == $0.high && $0.high == $0.low && $0.low == $0.close }.count) / Double(b.count) > 0.8 {
            b = candlesFromSamples(b.map { ($0.time, $0.close) })
        }
        if despike, b.count > 20 {
            // Typical bar-to-bar move; a zero-volume bar that strays 20x past it and snaps back is a bad print.
            let moves = zip(b, b.dropFirst()).map { abs($1.close - $0.close) }.filter { $0 > 0 }.sorted()
            let s = moves.isEmpty ? 0 : moves[moves.count / 2]
            if s > 0 {
                for i in 1..<(b.count - 1) where b[i].volume == 0 {
                    let x = b[i], prev = b[i - 1].close, next = b[i + 1].open
                    var c = x.close, o = x.open
                    let nextClose = b[i + 1].close
                    // "Snaps back": the bars on both sides agree within a quarter of the jump.
                    let jumpC = abs(c - prev)
                    if jumpC > 20 * s {
                        if abs(next - prev) < max(5 * s, jumpC / 4) { c = next }
                        else if abs(nextClose - prev) < max(5 * s, jumpC / 4) { c = prev }
                    }
                    let jumpO = abs(o - prev)
                    if jumpO > 20 * s, abs(c - prev) < max(5 * s, jumpO / 4) || abs(nextClose - prev) < max(5 * s, jumpO / 4) { o = prev }
                    let top = max(o, c), bottom = min(o, c)
                    let h = x.high - top > 20 * s ? top : x.high
                    let l = bottom - x.low > 20 * s ? bottom : x.low
                    if o != x.open || c != x.close || h != x.high || l != x.low {
                        b[i] = Bar(time: x.time, open: o, high: h, low: l, close: c, volume: x.volume)
                    }
                }
            }
        }
        return b.map { x in
            let h = max(x.high, x.open, x.close), l = min(x.low, x.open, x.close)
            return h == x.high && l == x.low ? x : Bar(time: x.time, open: x.open, high: h, low: l, close: x.close, volume: x.volume)
        }
    }
}

struct RoutedProvider: DataProvider {
    let stocks: DataProvider
    let crypto = MultiCryptoProvider()

    private enum Source { case crypto, cnbc, fred, dvol, cap, none, yahoo }
    private func source(_ s: String) -> Source {
        if CapSeries.of(s) != nil { return .cap }
        if SymbolMap.cryptoProduct(s) != nil { return .crypto }
        if SymbolMap.cnbcSymbol(s) != nil { return .cnbc }
        if SymbolMap.fredSeries(s) != nil { return .fred }
        if SymbolMap.dvolCurrency(s) != nil { return .dvol }
        if SymbolMap.unsupported(s) { return .none }
        return .yahoo
    }

    /// Every leaf series passes through here: times in order without duplicates, candles whose high and low contain
    /// open and close, and, for Yahoo intraday, stray zero-volume extended-hours prints pulled back into line.
    private func leafBars(_ symbol: String, _ interval: Interval) async throws -> [Bar] {
        // An index name (NAS100, US500) shows the market picked for it: a perpetual, the future or the cash index.
        if let e = IndexCFD.effective(symbol) { return try await leafBars(e, interval) }
        let raw = try await rawLeafBars(symbol, interval)
        // Spike repair for market feeds; not for FRED rates, stablecoin supply or DVOL, where one-day jumps are real.
        let src = source(symbol)
        let stable = [CapSeries.usdt, .usdc].contains(CapSeries.of(symbol))
        return BarCleaner.clean(raw, despike: src == .yahoo || src == .cnbc || (src == .cap && !stable),
                                snapshots: src == .yahoo && interval.isIntraday)
    }

    private func rawLeafBars(_ symbol: String, _ interval: Interval) async throws -> [Bar] {
        switch source(symbol) {
        case .crypto: return try await crypto.bars(symbol: symbol, interval: interval)
        case .cnbc:
            // Fall back to Yahoo (^TNX etc.) or FRED if CNBC is down.
            if let b = try? await CNBCProvider.shared.bars(symbol: symbol, interval: interval), !b.isEmpty { return b }
            if SymbolMap.fredSeries(symbol) != nil { return try await FREDProvider.shared.bars(symbol: symbol, interval: interval) }
            return try await stocks.bars(symbol: symbol, interval: interval)
        case .fred: return try await FREDProvider.shared.bars(symbol: symbol, interval: interval)
        case .dvol: return try await DeribitDVOLProvider().bars(symbol: symbol, interval: interval)
        case .cap: return try await CryptoCapProvider.shared.bars(CapSeries.of(symbol)!, interval: interval)
        case .none: throw DataError.badResponse("No free data source for \(SymbolMap.display(symbol)) yet")
        case .yahoo:
            if WTIRoll.applies(symbol), !interval.isIntraday {
                let daily = try await stocks.bars(symbol: symbol, interval: .d1)
                let fixed = await WTIRoll.shared.fix(daily)
                return interval == .d1 ? fixed : resample(fixed, to: interval)
            }
            return try await stocks.bars(symbol: symbol, interval: interval)
        }
    }

    func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        if Portfolio.isPortfolio(symbol) {
            guard let p = PortfolioBook.shared.portfolio(symbol) else { throw DataError.badResponse("No portfolio called \(SymbolMap.display(symbol))") }
            if let why = p.problems.first { throw DataError.badResponse(why) }
            let r = try await PortfolioEngine.run(p, interval: interval, leaf: LeafRouter(router: self)) { s in
                (try? await self.events(symbol: s)) ?? []
            }
            return symbol.uppercased().hasPrefix(Portfolio.geoPrefix) ? r.geometric : r.bars
        }
        if let e = Expr.parse(symbol) {
            return try await ExpressionProvider(leaf: LeafRouter(router: self)).bars(e, interval: interval)
        }
        return try await leafBars(symbol, interval)
    }

    private func leafQuotes(_ symbols0: [String]) async throws -> [String: Quote] {
        let index = Dictionary(symbols0.compactMap { s in IndexCFD.effective(s).map { (s, $0) } }, uniquingKeysWith: { a, _ in a })
        if !index.isEmpty {
            var out = try await leafQuotes(Array(Set(symbols0.filter { index[$0] == nil } + index.values)))
            for (s, e) in index { if let q = out[e] { out[s] = q } }
            return out
        }
        let symbols = symbols0
        let by = Dictionary(grouping: symbols, by: source)
        async let cq = (try? await crypto.quotes(symbols: by[.crypto] ?? [])) ?? [:]
        async let fq = (try? await FREDProvider.shared.quotes(symbols: by[.fred] ?? [])) ?? [:]
        async let bq = (try? await CNBCProvider.shared.quotes(symbols: by[.cnbc] ?? [])) ?? [:]
        async let dq = (try? await DeribitDVOLProvider().quotes(symbols: by[.dvol] ?? [])) ?? [:]
        async let kq: [String: Quote] = {
            var o: [String: Quote] = [:]
            for s in by[.cap] ?? [] { if let c = CapSeries.of(s), let q = try? await CryptoCapProvider.shared.quote(c) { o[s] = q } }
            return o
        }()
        async let sq = (by[.yahoo] ?? []).isEmpty ? [:] : stocks.quotes(symbols: by[.yahoo]!)
        var out = try await sq
        for part in await [cq, fq, dq, bq, kq] { out.merge(part) { a, _ in a } }
        return out
    }

    func quotes(symbols: [String]) async throws -> [String: Quote] {
        let pfs = symbols.filter(Portfolio.isPortfolio).compactMap { s in PortfolioBook.shared.portfolio(s).map { (s, $0) } }
        let rest = symbols.filter { !Portfolio.isPortfolio($0) }
        let exprs = rest.compactMap { s in Expr.parse(s).map { (s, $0) } }
        var leaves = Set(rest.filter { Expr.parse($0) == nil })
        for (_, e) in exprs { leaves.formUnion(e.symbols) }
        for (_, p) in pfs { leaves.formUnion(p.holdings.map(\.symbol)) }
        var out = try await leafQuotes(Array(leaves))
        for (s, e) in exprs { out[s] = ExpressionProvider(leaf: LeafRouter(router: self)).quote(e, quotes: out) }
        for (s, p) in pfs where !s.uppercased().hasPrefix(Portfolio.geoPrefix) {
            // The holdings' share counts come from the series; build it once if nothing has charted it yet.
            if PortfolioBook.shared.result(p.id) == nil, p.problems.isEmpty { _ = try? await bars(symbol: s, interval: .d1) }
            out[s] = PortfolioEngine.quote(p, quotes: out)
        }
        return out
    }

    func events(symbol: String) async throws -> [ChartEvent] {
        guard !Portfolio.isPortfolio(symbol), Expr.parse(symbol) == nil, source(symbol) == .yahoo else { return [] }
        async let div = (try? YahooProvider().events(symbol: symbol)) ?? []
        async let earn = SECEarnings.shared.events(symbol)
        return (await div + earn).sorted { $0.time < $1.time }
    }

    /// Plain-ticker view of the router, used by expressions for their leaves.
    struct LeafRouter: DataProvider {
        let router: RoutedProvider
        func bars(symbol: String, interval: Interval) async throws -> [Bar] { try await router.leafBars(symbol, interval) }
        func quotes(symbols: [String]) async throws -> [String: Quote] { try await router.leafQuotes(symbols) }
    }
}


// MARK: - CNBC (government bond yields with real OHLC: every US tenor, foreign 10Ys, China 10Y). Free, no key.

actor CNBCProvider: DataProvider {
    static let shared = CNBCProvider()
    private var cache: [String: (Date, [Bar])] = [:]
    private let headers = ["User-Agent": "Mozilla/5.0 (Macintosh) Chartizer", "Accept": "application/json"]

    private func fetch(_ sym: String, _ tf: String, from start: Date) async throws -> [Bar] {
        let key = sym + "|" + tf
        if let (t, b) = cache[key], Date().timeIntervalSince(t) < 60 { return b }
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyyMMddHHmmss"
        df.timeZone = TimeZone(identifier: "America/New_York")
        let end = df.string(from: Date().addingTimeInterval(86400))
        let url = URL(string: "https://ts-api.cnbc.com/harmony/app/bars/\(sym)/\(tf)/\(df.string(from: start))/\(end)/adjusted/EST5EDT.json")!
        let obj = try await getJSON(url, headers: headers)
        let rows = ((obj["barData"] as? [String: Any])?["priceBars"] as? [[String: Any]]) ?? []
        let bars: [Bar] = rows.compactMap { r in
            guard let t = num(r["tradeTimeinMills"]), let o = num(r["open"]), let h = num(r["high"]),
                  let l = num(r["low"]), let c = num(r["close"]) else { return nil }
            return Bar(time: Date(timeIntervalSince1970: t / 1000), open: o, high: max(h, o, c), low: min(l, o, c), close: c, volume: 0)
        }
        guard !bars.isEmpty else { throw DataError.badResponse("No CNBC data for \(sym)") }
        cache[key] = (Date(), bars)
        return bars
    }

    nonisolated func bars(symbol: String, interval: Interval) async throws -> [Bar] {
        guard let sym = SymbolMap.cnbcSymbol(symbol) else { return [] }
        if let m = interval.minutes {
            // CNBC intraday history is ~3 months, at 5-minute or hourly resolution.
            let tf = m % 60 == 0 ? "1H" : "5M"
            let b = try await fetch(sym, tf, from: Date().addingTimeInterval(-95 * 86400))
            return resample(b, to: interval)
        }
        let tf = interval.weeks != nil ? "1W" : "1D"
        let b = try await fetch(sym, tf, from: Date(timeIntervalSince1970: 315_532_800))   // 1980-01-01
        return resample(b, to: interval)
    }

    nonisolated func quotes(symbols: [String]) async throws -> [String: Quote] {
        let pairs = symbols.compactMap { s in SymbolMap.cnbcSymbol(s).map { (s, $0) } }
        guard !pairs.isEmpty else { return [:] }
        var c = URLComponents(string: "https://quote.cnbc.com/quote-html-webservice/restQuote/symbolType/symbol")!
        c.queryItems = [.init(name: "symbols", value: pairs.map(\.1).joined(separator: "|")),
                        .init(name: "requestMethod", value: "itv"), .init(name: "noform", value: "1"),
                        .init(name: "partnerId", value: "2"), .init(name: "fund", value: "1"),
                        .init(name: "exthrs", value: "1"), .init(name: "output", value: "json")]
        let obj = try await getJSON(c.url!, headers: ["User-Agent": "Mozilla/5.0 (Macintosh) Chartizer"])
        let fq = (obj["FormattedQuoteResult"] as? [String: Any])?["FormattedQuote"]
        let list = (fq as? [[String: Any]]) ?? ((fq as? [String: Any]).map { [$0] } ?? [])
        func pct(_ v: Any?) -> Double? { (v as? String).flatMap { Double($0.replacingOccurrences(of: "%", with: "")) } ?? num(v) }
        var bySym: [String: Quote] = [:]
        for q in list {
            guard let s = q["symbol"] as? String, let last = pct(q["last"]) else { continue }
            bySym[s.uppercased()] = Quote(price: last, previousClose: pct(q["previous_day_closing"]) ?? last)
        }
        var out: [String: Quote] = [:]
        for (s, cs) in pairs { if let q = bySym[cs.uppercased()] { out[s] = q } }
        return out
    }
}

// MARK: - WTI roll fix

/// Yahoo's CL=F is the raw front month, so on the expiring contract's last days it shows things like the May 2020
/// contract's −37 settlement, which a rolled USOIL/CL1! series never shows. On roll days where the front month
/// dislocates from the second month, use the second month's settlement (EIA "Cushing, OK Crude Oil Future Contract 2",
/// free, daily since 1985).
actor WTIRoll {
    static let shared = WTIRoll()
    private var c2: [String: Double]?
    private var fetched = Date.distantPast

    static func applies(_ symbol: String) -> Bool { SymbolMap.yahoo(symbol) == "CL=F" }

    private static let dayKey: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "America/New_York")
        f.dateFormat = "yyyy-MM-dd"; return f
    }()

    private func contract2() async -> [String: Double] {
        if let c2, Date().timeIntervalSince(fetched) < 86400 { return c2 }
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Chartizer/eia-rclc2.json")
        if c2 == nil, let d = try? Data(contentsOf: cache), let m = try? JSONDecoder().decode([String: Double].self, from: d) {
            c2 = m
            if let a = try? FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate] as? Date { fetched = a }
            if Date().timeIntervalSince(fetched) < 86400 { return m }
        }
        var req = URLRequest(url: URL(string: "https://www.eia.gov/dnav/pet/hist/RCLC2D.htm")!, timeoutInterval: 20)
        req.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 else { return c2 ?? [:] }
        let html = String(decoding: d, as: UTF8.self)
        // Rows: "2020 Apr-20 to Apr-24" then five cells Mon…Fri (blank on holidays).
        var out: [String: Double] = [:]
        let mon = DateFormatter(); mon.locale = Locale(identifier: "en_US_POSIX"); mon.timeZone = TimeZone(identifier: "America/New_York")
        mon.dateFormat = "yyyy MMM-d"
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        let rowRe = try! NSRegularExpression(pattern: #"(\d{4} \w{3}-\s?\d+) to[^<]*</td>((?:\s*<td class='B3'>[^<]*</td>){5})"#)
        let cellRe = try! NSRegularExpression(pattern: #"<td class='B3'>([^<]*)</td>"#)
        let ns = html as NSString
        for m in rowRe.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let label = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "- ", with: "-")
            guard let monday = mon.date(from: label) else { continue }
            let cellsStr = ns.substring(with: m.range(at: 2))
            for (k, c) in cellRe.matches(in: cellsStr, range: NSRange(location: 0, length: (cellsStr as NSString).length)).enumerated() {
                let v = (cellsStr as NSString).substring(with: c.range(at: 1)).trimmingCharacters(in: .whitespaces)
                if let x = Double(v), let day = cal.date(byAdding: .day, value: k, to: monday) { out[Self.dayKey.string(from: day)] = x }
            }
        }
        guard out.count > 1000 else { return c2 ?? [:] }
        c2 = out; fetched = Date()
        try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(out) { try? d.write(to: cache, options: .atomic) }
        return out
    }

    /// Daily bars in, daily bars out.
    func fix(_ bars: [Bar]) async -> [Bar] {
        let c2 = await contract2()
        guard !c2.isEmpty, bars.count > 1 else { return bars }
        var out = bars
        for i in 1..<out.count {
            let b = out[i]
            guard let s = c2[Self.dayKey.string(from: b.time)], s > 0, Self.nearExpiry(b.time) else { continue }
            // A normal front/second spread is a few %; only a dislocated expiry gets replaced.
            guard b.close <= 0 || abs(b.close - s) / s > 0.06 || b.low <= 0 else { continue }
            let open = out[i - 1].close
            out[i] = Bar(time: b.time, open: open, high: max(open, s), low: min(open, s), close: s, volume: b.volume)
        }
        return out
    }

    /// Within the last 3 business days before CL's expiry (3 business days before the 25th of the prior month).
    static func nearExpiry(_ d: Date) -> Bool {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        let c = cal.dateComponents([.year, .month], from: d)
        guard var anchor = cal.date(from: DateComponents(year: c.year, month: c.month, day: 25)) else { return false }
        func isBiz(_ x: Date) -> Bool { !cal.isDateInWeekend(x) }
        while !isBiz(anchor) { anchor = cal.date(byAdding: .day, value: -1, to: anchor)! }
        var exp = anchor, n = 0
        while n < 3 { exp = cal.date(byAdding: .day, value: -1, to: exp)!; if isBiz(exp) { n += 1 } }
        let day = cal.startOfDay(for: d)
        guard let from = cal.date(byAdding: .day, value: -4, to: exp) else { return false }
        return day >= from && day <= exp
    }
}
