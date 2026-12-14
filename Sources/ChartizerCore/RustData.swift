import Foundation
import ChartizerFFI

/// The data feeds that run on chartizer-data (core/chartizer-ffi/src/swift_data.rs): the request plans, paging,
/// caches and parsing are the core's; the bytes travel through URLSession (`cz_set_http`: some sites, FRED among
/// them, drop connections whose TLS handshake isn't a browser's or Apple's, and URLSession follows the system's proxy,
/// VPN and cellular rules). Each call blocks on the network, so it runs on a background queue, never the main thread
/// or Swift's cooperative pool.
enum RustData {
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral   // no disk cache
        c.timeoutIntervalForRequest = 15
        c.httpMaximumConnectionsPerHost = 6
        c.urlCache = nil
        return URLSession(configuration: c)
    }()

    private static let queue = DispatchQueue(label: "chartizer.data", qos: .userInitiated, attributes: .concurrent)

    /// Named sessions that keep cookies (Yahoo's anonymous crumb session), each in its own in-memory jar; the core
    /// names one with the X-Chartizer-Session header and asks for a fresh one with X-Chartizer-Session-Reset.
    private static let sessionsLock = NSLock()
    nonisolated(unsafe) private static var sessions: [String: URLSession] = [:]

    private static func session(named name: String, reset: Bool) -> URLSession {
        sessionsLock.withLock {
            if !reset, let s = sessions[name] { return s }
            sessions[name]?.invalidateAndCancel()
            let c = URLSessionConfiguration.ephemeral          // cookies in memory only
            c.timeoutIntervalForRequest = 15
            c.httpCookieAcceptPolicy = .always
            c.urlCache = nil
            let s = URLSession(configuration: c)
            sessions[name] = s
            return s
        }
    }

    /// Installs the transport and the cache folder once (Platform.cacheDir: a hidden test copy keeps its own).
    static let ready: Bool = {
        cz_set_http { slot, request in RustData.perform(slot, request) }
        _ = RustCore.call("dataInit", ["cacheDir": Platform.cacheDir.path])
        return true
    }()

    private final class Reply: @unchecked Sendable {
        var status: Int32 = -1
        var data = Data()
        var error: String?
    }

    /// Tests: answers kept by request (clock values in the address set aside), so two code paths see the same data.
    final class Memo: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [String: (Int32, Data)] = [:]
        init() {}
        /// The request with its body decoded, a batch's symbols sorted and clock values (ISO times, Unix seconds or
        /// milliseconds) floored to 10 minutes, so the same request made a few seconds later finds the same answer.
        static func key(_ text: String) -> String {
            var t = text
            if let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
                let body = (o["body"] as? String).flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) } ?? ""
                t = "\(o["method"] ?? "") \(o["url"] ?? "") \(body)"
            }
            // A batch's symbol list in a set order (CNBC's "symbols=A|B": Swift built it from a Set).
            t = replace(t, #"symbols=[^&\s]+"#) { m in
                let sep = m.contains("%7C") ? "%7C" : "|"
                return "symbols=" + m.dropFirst("symbols=".count).components(separatedBy: sep).sorted().joined(separator: sep)
            }
            let iso = ISO8601DateFormatter()
            return replace(replace(t, #"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"#) { m in
                iso.date(from: m).map { iso.string(from: Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 600).rounded(.down) * 600)) } ?? m
            }, #"\b\d{10}(\d{3})?\b"#) { m in
                guard let v = Double(m) else { return m }
                let unit: Double = m.count == 13 ? 600_000 : 600
                return String(Int64((v / unit).rounded(.down) * unit))
            }
        }
        private static func replace(_ s: String, _ pattern: String, _ f: (String) -> String) -> String {
            let re = try! NSRegularExpression(pattern: pattern)
            var out = "", last = s.startIndex
            for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                guard let r = Range(m.range, in: s) else { continue }
                out += s[last..<r.lowerBound] + f(String(s[r]))
                last = r.upperBound
            }
            return out + s[last...]
        }
        func get(_ k: String) -> (Int32, Data)? { lock.withLock { answers[k] } }
        func put(_ k: String, _ v: (Int32, Data)) { lock.withLock { if answers[k] == nil { answers[k] = v } } }
    }
    nonisolated(unsafe) static var memo: Memo?

    /// One request from the core, performed synchronously (the core's calls run on `queue`).
    private static func perform(_ slot: UnsafeMutableRawPointer?, _ request: UnsafePointer<CChar>?) {
        let reply = Reply()
        let text = request.map { String(cString: $0) } ?? ""
        let memoKey = memo.map { _ in Memo.key(text) }
        if let m = memo, let k = memoKey, let (status, data) = m.get(k) {
            data.withUnsafeBytes { raw in cz_http_reply(slot, status, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count, nil) }
            return
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let urlText = obj["url"] as? String, let url = URL(string: urlText) else {
            cz_http_reply(slot, -1, nil, 0, "bad request")
            return
        }
        let timeout: Double = (obj["timeout"] as? NSNumber)?.doubleValue ?? 15
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = (obj["method"] as? String) ?? "GET"
        var headers = (obj["headers"] as? [String: String]) ?? [:]
        let named = headers.removeValue(forKey: "X-Chartizer-Session")
        let reset = headers.removeValue(forKey: "X-Chartizer-Session-Reset") != nil
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let session = named.map { Self.session(named: $0, reset: reset) } ?? Self.session
        if let b = obj["body"] as? String { req.httpBody = Data(base64Encoded: b) }
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: req) { data, resp, error in
            if let http = resp as? HTTPURLResponse {
                reply.status = Int32(http.statusCode)
                reply.data = data ?? Data()
            } else {
                reply.error = error?.localizedDescription ?? "No response"
            }
            done.signal()
        }.resume()
        done.wait()
        if reply.status < 0 {
            cz_http_reply(slot, -1, nil, 0, reply.error ?? "network error")
            return
        }
        if let m = memo, let k = memoKey { m.put(k, (reply.status, reply.data)) }
        reply.data.withUnsafeBytes { raw in
            cz_http_reply(slot, reply.status, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count, nil)
        }
    }

    /// A data call's reply text, made on the data queue.
    private static func text(_ fn: String, _ args: [String: Any]) async -> String? {
        _ = ready
        var req = args
        req["fn"] = "swift." + fn
        guard let data = try? JSONSerialization.data(withJSONObject: req), let json = String(data: data, encoding: .utf8) else { return nil }
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            queue.async {
                guard let p = json.withCString({ cz_swift_call($0) }) else { c.resume(returning: nil); return }
                let s = String(cString: p)
                cz_free(p)
                c.resume(returning: s)
            }
        }
    }

    /// An AI-control request run by the core (`cz_control` without a chart: its data commands), on the data queue.
    static func control(_ json: String) async -> String? {
        _ = ready
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            queue.async {
                guard let p = json.withCString({ cz_control(nil, $0) }) else { c.resume(returning: nil); return }
                let s = String(cString: p)
                cz_free(p)
                c.resume(returning: s)
            }
        }
    }

    /// A data call's whole reply, failures included (nil: no answer).
    static func reply(_ fn: String, _ args: [String: Any]) async -> [String: Any]? {
        guard let s = await text(fn, args) else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }

    /// A data call's reply; a source's own failure (`failed`) is thrown as it worded it.
    static func call(_ fn: String, _ args: [String: Any]) async throws -> [String: Any] {
        guard let s = await text(fn, args), let obj = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] else {
            throw DataError.badResponse("Unexpected response")
        }
        if let e = obj["error"] as? String { throw DataError.badResponse(e) }
        if let e = obj["failed"] as? String { throw DataError.badResponse(e) }
        return obj
    }

    /// A symbol's Yahoo bars as Yahoo sent them (daily FX closes repaired) and its currency, fetched and read by
    /// chartizer-data (cz_yahoo_fetch_bars, on the data queue). nil: Rust couldn't take the request.
    static func yahooBars(_ symbol: String, interval: Interval, extended: Bool) async -> Result<(bars: [Bar], currency: String?), DataError>? {
        _ = ready
        return await withCheckedContinuation { (c: CheckedContinuation<Result<(bars: [Bar], currency: String?), DataError>?, Never>) in
            queue.async {
                var out = CzF64s(ptr: nil, len: 0, cap: 0)
                var msg: UnsafeMutablePointer<CChar>?
                let rc = symbol.withCString { sp in
                    interval.rawValue.withCString { cz_yahoo_fetch_bars(sp, $0, extended ? 1 : 0, RustCore.refOffset, &out, &msg) }
                }
                let text = msg.map { String(cString: $0) }
                if let msg { cz_free(msg) }
                switch rc {
                case 1: c.resume(returning: .success((RustCore.bars(out), text)))
                case 0: c.resume(returning: .failure(.badResponse(text ?? "Unexpected response")))
                default: cz_f64s_free(out); c.resume(returning: nil)
                }
            }
        }
    }

    /// A source's bars for a symbol and timeframe.
    static func bars(_ fn: String, symbol: String, interval: Interval) async throws -> [Bar] {
        let r = try await call(fn, ["symbol": symbol, "interval": interval.rawValue])
        guard let b = RustCore.bars(r["bars"]) else { throw DataError.badResponse("Unexpected response") }
        return b
    }

    /// A source's quotes (the symbols without one are left out).
    static func quotes(_ fn: String, symbols: [String]) async -> [String: Quote] {
        guard !symbols.isEmpty, let r = try? await call(fn, ["symbols": symbols]) else { return [:] }
        return quotes(r["quotes"])
    }

    static func quotes(_ v: Any?) -> [String: Quote] {
        var out: [String: Quote] = [:]
        for (s, q) in (v as? [String: Any]) ?? [:] {
            guard let a = q as? [Any], a.count >= 2, let p = RustCore.num(a[0]), let c = RustCore.num(a[1]) else { continue }
            out[s] = Quote(price: p, previousClose: c)
        }
        return out
    }
}

extension RustCore {
    /// The bad-tick guard's decision for one price (chartizer-data stream.rs `tick_guard`): take it or not, whether it
    /// was out of line, and the prices held back after it.
    static func tickGuard(_ p: Double, reference: Double?, crypto: Bool, held: [Double]) -> (ok: Bool, outOfLine: Bool, held: [Double])? {
        var a: [String: Any] = ["p": hex(p), "crypto": crypto, "held": held.map(hex)]
        if let reference { a["ref"] = hex(reference) }
        guard let r = call("tickGuard", a), let ok = r["ok"] as? Bool, let out = r["out"] as? Bool else { return nil }
        return (ok, out, ((r["held"] as? [Any]) ?? []).compactMap { RustCore.num($0) })
    }
}
