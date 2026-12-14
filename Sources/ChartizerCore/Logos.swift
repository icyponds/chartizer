import SwiftUI
import Combine
import ImageIO

// ticker logos: company logos for stocks/ETFs, coin icons for crypto, flags for bonds and
// country indices, and SF Symbols for commodities. Images are downsampled to 36px and cached on disk by the core
// (chartizer-data logos.rs): a cached logo shows at once and is checked again in the background after a week
// (If-Modified-Since, else the source's bytes compared by hash); only a changed logo is replaced and redrawn
// (`Notification.Name.logoChanged`), and a failed check keeps the old one.

extension Notification.Name {
    /// A logo changed at its source and was replaced: `userInfo["key"]` is its key.
    static let logoChanged = Notification.Name("ChartizerLogoChanged")
}

enum LogoKind: Equatable {
    case remote(key: String, urls: [URL])
    case flag(String)                         // emoji
    case symbol(String, Color)                // SF Symbol on a tinted circle
    case metal(String, Color)                 // "Au" on a metal-colored circle
    case letter(String)
    indirect case pair(LogoKind, LogoKind)    // formulas: first leg, half-overlapped by the second
}

enum LogoResolver {
    private static func flag(_ cc: String) -> String {
        String(String.UnicodeScalarView(cc.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
    }

    private static let usIndices: Set<String> = ["SPX", "NDX", "DJI", "RUT", "IXIC", "SPX500", "NAS100", "US30", "ES1!", "NQ1!",
                                                  "YM1!", "RTY1!", "DXY", "ZT1!", "ZF1!", "ZN1!", "ZB1!", "UB1!", "TNX"]
    private static let countryIndices: [String: String] = ["NIKKEI": "JP", "NI225": "JP", "KOSPI": "KR", "DAX": "DE", "UKX": "GB",
                                                            "CAC40": "FR", "HSI": "HK", "SX5E": "EU", "STOXX50E": "EU"]
    private static let bondPrefix: [String: String] = ["US": "US", "DE": "DE", "JP": "JP", "GB": "GB", "IT": "IT", "FR": "FR",
                                                       "CN": "CN", "ES": "ES", "CA": "CA", "AU": "AU", "KR": "KR", "IN": "IN", "BR": "BR", "CH": "CH"]

    static func kind(_ raw: String) -> LogoKind {
        let u = raw.uppercased().trimmingCharacters(in: .whitespaces)
        if let e = Expr.parse(u) {
            let legs = e.orderedSymbols
            let a = legs.first.map(kind) ?? .letter("?")
            return legs.count > 1 ? .pair(a, kind(legs[1])) : a
        }
        let parts = u.split(separator: ":").map(String.init)
        let exch = parts.count > 1 ? parts[0] : ""
        let sym = parts.last ?? u

        // Volatility indices
        if ["VIX", "VX1!", "MOVE"].contains(sym) || SymbolMap.dvolCurrency(u) != nil {
            return .symbol("waveform.path.ecg", Color(hex: "#7E57C2"))
        }
        // Crypto
        if let c = CapSeries.of(u) {
            switch c {
            case .total, .total2, .total3, .others, .othersD: return .symbol("globe", Color(hex: "#2962FF"))
            default: return coin(String(c.rawValue.split(separator: ".")[0]))
            }
        }
        if let p = SymbolMap.cryptoProduct(u), let base = p.split(separator: "-").first { return coin(String(base)) }

        // Bonds, yields, rates, US economic series
        if let series = SymbolMap.fredSeries(u) {
            if series.hasPrefix("IRLTLT01"), series.count >= 10 {
                let cc = String(series.dropFirst(8).prefix(2))
                return .flag(flag(cc == "EA" ? "EU" : cc))
            }
            return .flag(flag("US"))
        }
        if sym.range(of: "^[A-Z]{2}[0-9]{2}M?Y$", options: .regularExpression) != nil, let cc = bondPrefix[String(sym.prefix(2))] {
            return .flag(flag(cc))
        }
        if usIndices.contains(sym) || IndexCFD.family(u) != nil { return .flag(flag("US")) }
        if let cc = countryIndices[sym] { return .flag(flag(cc)) }
        if (exch == "SSE" || exch == "SZSE") && sym.hasPrefix("000") && exch == "SSE" { return .flag(flag("CN")) }
        if exch == "SZSE" && sym.hasPrefix("399") { return .flag(flag("CN")) }

        // Commodities (by Yahoo futures root)
        let y = SymbolMap.yahoo(u)
        if y.hasSuffix("=F") || FuturesInfo.of(u) != nil {
            // Any contract of a root (ZC1!, ZC2!, ZCZ6) gets the root's icon.
            let root = FuturesInfo.of(u)?.root ?? String(y.dropLast(2))
            switch root {
            case "CL", "BZ", "RB", "HO": return .symbol("drop.fill", Color(hex: "#3E2723"))
            case "NG": return .symbol("flame.fill", Color(hex: "#FF6D00"))
            case "GC", "MGC": return .metal("Au", Color(hex: "#D4AF37"))
            case "SI", "SIL": return .metal("Ag", Color(hex: "#A8A9AD"))
            case "HG": return .metal("Cu", Color(hex: "#B87333"))
            case "PL": return .metal("Pt", Color(hex: "#8E9AA6"))
            case "PA": return .metal("Pd", Color(hex: "#9FA8B3"))
            case "ZC", "ZW", "ZS", "ZM", "ZL", "ZO", "KE": return .symbol("leaf.fill", Color(hex: "#7CB342"))
            case "KC": return .symbol("cup.and.saucer.fill", Color(hex: "#6D4C41"))
            case "CC": return .symbol("takeoutbag.and.cup.and.straw.fill", Color(hex: "#5D4037"))
            case "SB": return .symbol("cube.fill", Color(hex: "#90A4AE"))
            case "CT": return .symbol("cloud.fill", Color(hex: "#B0BEC5"))
            case "LE", "GF", "HE": return .symbol("pawprint.fill", Color(hex: "#8D6E63"))
            default: return .symbol("shippingbox.fill", Color(hex: "#78909C"))
            }
        }
        if y.hasPrefix("^") { return .letter(String(sym.prefix(1))) }
        if SymbolMap.unsupported(u) { return .letter(String(sym.prefix(1))) }

        // Stocks / ETFs
        let enc = y.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? y
        var urls = [URL(string: "https://financialmodelingprep.com/image-stock/\(enc).png")!]
        if !y.contains(".") { urls.append(URL(string: "https://assets.parqet.com/logos/symbol/\(enc)?format=png")!) }
        return .remote(key: y, urls: urls)
    }

    private static func coin(_ base: String) -> LogoKind {
        let b = base.lowercased()
        return .remote(key: "coin-" + b, urls: [URL(string: "https://assets.coincap.io/assets/icons/\(b)@2x.png")!])
    }
}

extension Expr {
    /// Symbols in the order they appear (first leg first).
    var orderedSymbols: [String] {
        switch self {
        case .num: return []
        case .sym(let s): return [s]
        case .unary(_, let e): return e.orderedSymbols
        case .bin(_, let a, let b):
            var out = a.orderedSymbols
            for s in b.orderedSymbols where !out.contains(s) { out.append(s) }
            return out
        }
    }
}

/// Fetches, downsamples and caches logos. At most 4 downloads run at a time.
actor LogoStore {
    static let shared = LogoStore()
    private let dir: URL = {
        let d = Platform.cacheDir.appendingPathComponent("logos", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private let maxAge: TimeInterval = 30 * 86400
    private let memory = NSCache<NSString, PlatformImage>()
    private var misses: Set<String> = []
    private var inFlight: [String: Task<PlatformImage?, Never>] = [:]
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func fileName(_ key: String) -> String {
        key.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    }

    nonisolated func cached(_ key: String) -> PlatformImage? { LogoMemory.shared.object(forKey: key as NSString) }

    func image(key: String, urls: [URL]) async -> PlatformImage? {
        if let m = memory.object(forKey: key as NSString) { return m }
        if misses.contains(key) { return nil }
        if let t = inFlight[key] { return await t.value }
        let t = Task { await self.loadUncached(key: key, urls: urls) }
        inFlight[key] = t
        let img = await t.value
        inFlight[key] = nil
        if let img { memory.setObject(img, forKey: key as NSString); LogoMemory.shared.setObject(img, forKey: key as NSString) }
        else { misses.insert(key) }
        return img
    }

    private func fresh(_ url: URL) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), let d = a[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(d) < maxAge
    }

    /// "Clear cache": the logos no source had are asked again.
    func forget() { misses.removeAll() }

    private func loadUncached(key: String, urls: [URL]) async -> PlatformImage? {
        guard RustCore.enabled, RustCore.dataFeeds else { return await loadSwift(key: key, urls: urls) }
        let l = (try? await RustData.call("logoLookup", ["key": key])) ?? [:]
        if let p = l["png"] as? String, let d = FileManager.default.contents(atPath: p), let img = PlatformImage(data: d) {
            if (l["due"] as? Bool) == true { Task { await self.recheck(key: key, urls: urls) } }
            return img
        }
        if (l["miss"] as? Bool) == true { return nil }
        await acquire()
        defer { release() }
        if case .new(let img) = await fetch(key: key, urls: urls, check: false) { return img }
        return nil
    }

    private enum Outcome { case new(PlatformImage), unchanged, failed }

    /// The core fetches (from `start`, the next source when an image doesn't decode) and decides; this downsamples
    /// and hands the image back to keep.
    private func fetch(key: String, urls: [URL], check: Bool) async -> Outcome {
        let list = urls.map { (u: URL) -> String in u.absoluteString }
        var start = 0
        while start < list.count {
            let args: [String: Any] = ["key": key, "urls": list, "start": start, "check": check]
            guard let r = try? await RustData.call("logoFetch", args) else { return .failed }
            if r["unchanged"] != nil { return .unchanged }
            guard let b64 = r["new"] as? String, let raw = Data(base64Encoded: b64), let i = (r["index"] as? NSNumber)?.intValue,
                  i < list.count else { return .failed }
            if let small = Self.downsample(raw, px: 36), let img = PlatformImage(data: small) {
                let keep: [String: Any] = ["key": key, "png": small.base64EncodedString(), "hash": (r["hash"] as? String) ?? "", "url": list[i]]
                _ = try? await RustData.call("logoStore", keep)
                return .new(img)
            }
            start = i + 1
        }
        if !check { _ = try? await RustData.call("logoMiss", ["key": key]) }
        return .failed
    }

    /// The background check of a cached logo: a changed one replaces it in memory and on screen.
    private func recheck(key: String, urls: [URL]) async {
        await acquire()
        defer { release() }
        guard case .new(let img) = await fetch(key: key, urls: urls, check: true) else { return }
        memory.setObject(img, forKey: key as NSString)
        LogoInk.forget(key)
        await MainActor.run {
            LogoMemory.shared.setObject(img, forKey: key as NSString)
            NotificationCenter.default.post(name: .logoChanged, object: nil, userInfo: ["key": key])
        }
    }

    /// CHARTIZER_RUST_CORE_OFF / CHARTIZER_RUST_DATA=0: the Swift cache (refetched after 30 days).
    private func loadSwift(key: String, urls: [URL]) async -> PlatformImage? {
        let png = dir.appendingPathComponent(fileName(key) + ".png")
        let miss = dir.appendingPathComponent(fileName(key) + ".miss")
        if fresh(png), let d = try? Data(contentsOf: png), let img = PlatformImage(data: d) { return img }
        if fresh(miss) { return nil }
        await acquire()
        defer { release() }
        for url in urls {
            var r = URLRequest(url: url, timeoutInterval: 12)
            r.setValue("Mozilla/5.0 (Macintosh) Chartizer", forHTTPHeaderField: "User-Agent")
            guard let (d, resp) = try? await Platform.session.data(for: r),
                  (resp as? HTTPURLResponse)?.statusCode == 200, d.count > 100,
                  let small = Self.downsample(d, px: 36) else { continue }
            try? small.write(to: png)
            try? FileManager.default.removeItem(at: miss)
            return PlatformImage(data: small)
        }
        FileManager.default.createFile(atPath: miss.path, contents: Data())
        return nil
    }

    private func acquire() async {
        if running < 4 { running += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    private func release() {
        if waiters.isEmpty { running -= 1 } else { waiters.removeFirst().resume() }
    }

    /// Downsamples to `px` on the long side and re-encodes as PNG.
    static func downsample(_ data: Data, px: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceThumbnailMaxPixelSize: px,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, cg, nil)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }
}

/// Main-thread-readable copy of the in-memory cache, so rows that scroll back into view draw immediately.
enum LogoMemory {
    static let shared: NSCache<NSString, PlatformImage> = { let c = NSCache<NSString, PlatformImage>(); c.countLimit = 600; return c }()
}

struct TickerLogo: View {
    let symbol: String
    var size: CGFloat = 18

    var body: some View {
        LogoView(kind: LogoResolver.kind(symbol), size: size).id(symbol)
    }
}

private struct LogoView: View {
    let kind: LogoKind
    let size: CGFloat

    var body: some View {
        switch kind {
        case .pair(let a, let b):
            // Two smaller logos overlapping diagonally, in the space of one, so spreads line up with the other rows.
            ZStack(alignment: .topLeading) {
                LogoView(kind: a, size: size * 0.68)
                LogoView(kind: b, size: size * 0.68)
                    .overlay(Circle().stroke(Color.windowBackground, lineWidth: 1))
                    .offset(x: size * 0.32, y: size * 0.32)
            }
            .frame(width: size, height: size, alignment: .topLeading)
        default:
            single.frame(width: size, height: size).clipShape(Circle())
        }
    }

    @ViewBuilder private var single: some View {
        switch kind {
        case .remote(let key, let urls): RemoteLogo(key: key, urls: urls, size: size)
        case .flag(let e):
            ZStack {
                Circle().fill(Color.secondary.opacity(0.12))
                Text(e).font(.system(size: size * 0.95)).fixedSize().scaleEffect(1.25)
            }
        case .symbol(let name, let tint):
            ZStack {
                Circle().fill(tint)
                Image(systemName: name).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
            }
        case .metal(let text, let tint):
            ZStack {
                Circle().fill(LinearGradient(colors: [tint.opacity(0.75), tint], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text(text).font(.system(size: size * 0.42, weight: .bold)).foregroundStyle(.white)
            }
        case .letter(let l): LetterLogo(letter: l, size: size)
        case .pair: EmptyView()
        }
    }
}

private struct LetterLogo: View {
    let letter: String
    let size: CGFloat
    var body: some View {
        ZStack {
            Circle().fill(Color.secondary.opacity(0.3))
            Text(letter.uppercased()).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white)
        }
    }
}

private struct RemoteLogo: View {
    let key: String
    let urls: [URL]
    let size: CGFloat
    /// The image together with the key it was loaded for, so a view reused for another symbol never shows the old logo.
    @StateVar private var loaded: (key: String, image: PlatformImage)?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if let img = LogoMemory.shared.object(forKey: key as NSString) ?? (loaded?.key == key ? loaded?.image : nil) {
                ZStack {
                    // Dark themes: no white disc, unless the logo itself is dark ink on transparency (Apple, Uber…),
                    // which would vanish; that keeps a softer light disc.
                    if scheme == .dark {
                        Circle().fill(LogoInk.isDark(img, key: key) ? Color.white.opacity(0.85) : Color.white.opacity(0.08))
                    } else {
                        Circle().fill(.white)
                    }
                    Image(platformImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                }
            } else {
                LetterLogo(letter: String(key.replacingOccurrences(of: "coin-", with: "").prefix(1)), size: size)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .logoChanged)) { (n: Notification) in
            // The logo changed at its source: draw the new one.
            if (n.userInfo?["key"] as? String) == key, let m = LogoMemory.shared.object(forKey: key as NSString) { loaded = (key, m) }
        }
        .task(id: key) {
            // Even when the image is already in memory, set it: this view may have drawn its placeholder before another
            // view's load finished, and nothing else would draw it again (the selected symbol showed its letter).
            let k = key
            if let m = LogoMemory.shared.object(forKey: k as NSString) { if loaded?.key != k { loaded = (k, m) }; return }
            if let img = await LogoStore.shared.image(key: k, urls: urls), !Task.isCancelled, k == key { loaded = (k, img) }
        }
    }
}

/// Whether a logo is mostly dark ink on a transparent background (it then needs a light disc behind it on dark themes).
enum LogoInk {
    nonisolated(unsafe) private static var cache: [String: Bool] = [:]
    private static let lock = NSLock()

    /// A replaced logo is measured again.
    static func forget(_ key: String) { _ = lock.withLock { cache.removeValue(forKey: key) } }

    static func isDark(_ img: PlatformImage, key: String) -> Bool {
        if let v = lock.withLock({ cache[key] }) { return v }
        let v = measure(img)
        lock.withLock { cache[key] = v }
        return v
    }

    private static func measure(_ img: PlatformImage) -> Bool {
        #if os(macOS)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return true }
        #else
        guard let cg = img.cgImage else { return true }
        #endif
        let n = 24
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var lum = 0.0, weight = 0.0, transparent = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = Double(px[i + 3]) / 255
            if a < 0.1 { transparent += 1; continue }
            let r = Double(px[i]) / 255 / a, g = Double(px[i + 1]) / 255 / a, b = Double(px[i + 2]) / 255 / a
            lum += (0.2126 * r + 0.7152 * g + 0.0722 * b) * a; weight += a
        }
        // An opaque logo (its own background) looks fine on any disc; keep the light one for it too.
        if transparent < n * n / 10 { return true }
        return weight > 0 && lum / weight < 0.4
    }
}
