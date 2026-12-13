import SwiftUI

// Futures curve (term structure): price of each listed contract month, today and 1W / 1M / 3M / 1Y ago.
// Data: Yahoo Finance per-contract tickers such as CLF27.NYM, GCG27.CMX, ZCH27.CBT, ESH27.CME (free, delayed).

struct CurveSpec: Sendable {
    let root: String
    let exchange: String      // Yahoo suffix: NYM, CMX, CBT, CME, NYB
    let name: String
    let months: [Int]         // listed contract months (1…12)
    let count: Int            // how many contracts to show

    static let monthCodes = ["F", "G", "H", "J", "K", "M", "N", "Q", "U", "V", "X", "Z"]
    private static let all = Array(1...12), quarterly = [3, 6, 9, 12]

    private static let table: [String: CurveSpec] = {
        let specs = [
            CurveSpec(root: "CL", exchange: "NYM", name: "WTI crude oil", months: all, count: 24),
            CurveSpec(root: "BZ", exchange: "NYM", name: "Brent crude oil", months: all, count: 24),
            CurveSpec(root: "NG", exchange: "NYM", name: "Natural gas", months: all, count: 24),
            CurveSpec(root: "RB", exchange: "NYM", name: "RBOB gasoline", months: all, count: 18),
            CurveSpec(root: "HO", exchange: "NYM", name: "Heating oil", months: all, count: 18),
            CurveSpec(root: "GC", exchange: "CMX", name: "Gold", months: [2, 4, 6, 8, 10, 12], count: 12),
            CurveSpec(root: "SI", exchange: "CMX", name: "Silver", months: [3, 5, 7, 9, 12], count: 10),
            CurveSpec(root: "HG", exchange: "CMX", name: "Copper", months: [3, 5, 7, 9, 12], count: 10),
            CurveSpec(root: "PL", exchange: "NYM", name: "Platinum", months: [1, 4, 7, 10], count: 6),
            CurveSpec(root: "PA", exchange: "NYM", name: "Palladium", months: quarterly, count: 5),
            CurveSpec(root: "ZC", exchange: "CBT", name: "Corn", months: [3, 5, 7, 9, 12], count: 10),
            CurveSpec(root: "ZW", exchange: "CBT", name: "Wheat", months: [3, 5, 7, 9, 12], count: 10),
            CurveSpec(root: "ZS", exchange: "CBT", name: "Soybeans", months: [1, 3, 5, 7, 8, 9, 11], count: 12),
            CurveSpec(root: "ZL", exchange: "CBT", name: "Soybean oil", months: [1, 3, 5, 7, 8, 9, 10, 12], count: 12),
            CurveSpec(root: "ZM", exchange: "CBT", name: "Soybean meal", months: [1, 3, 5, 7, 8, 9, 10, 12], count: 12),
            CurveSpec(root: "KC", exchange: "NYB", name: "Coffee", months: [3, 5, 7, 9, 12], count: 10),
            CurveSpec(root: "SB", exchange: "NYB", name: "Sugar", months: [3, 5, 7, 10], count: 8),
            CurveSpec(root: "CC", exchange: "NYB", name: "Cocoa", months: [3, 5, 7, 9, 12], count: 10),
            CurveSpec(root: "CT", exchange: "NYB", name: "Cotton", months: [3, 5, 7, 10, 12], count: 8),
            CurveSpec(root: "LE", exchange: "CME", name: "Live cattle", months: [2, 4, 6, 8, 10, 12], count: 8),
            CurveSpec(root: "HE", exchange: "CME", name: "Lean hogs", months: [2, 4, 5, 6, 7, 8, 10, 12], count: 10),
            CurveSpec(root: "ES", exchange: "CME", name: "S&P 500 E-mini", months: quarterly, count: 6),
            CurveSpec(root: "NQ", exchange: "CME", name: "Nasdaq-100 E-mini", months: quarterly, count: 6),
            CurveSpec(root: "RTY", exchange: "CME", name: "Russell 2000 E-mini", months: quarterly, count: 5),
            CurveSpec(root: "YM", exchange: "CBT", name: "Dow E-mini", months: quarterly, count: 5),
            CurveSpec(root: "ZN", exchange: "CBT", name: "10-year T-note", months: quarterly, count: 4),
            CurveSpec(root: "ZB", exchange: "CBT", name: "30-year T-bond", months: quarterly, count: 4),
            CurveSpec(root: "ZF", exchange: "CBT", name: "5-year T-note", months: quarterly, count: 4),
            CurveSpec(root: "ZT", exchange: "CBT", name: "2-year T-note", months: quarterly, count: 4),
            CurveSpec(root: "6E", exchange: "CME", name: "Euro FX", months: quarterly, count: 6),
            CurveSpec(root: "6J", exchange: "CME", name: "Japanese yen", months: quarterly, count: 6),
            CurveSpec(root: "6B", exchange: "CME", name: "British pound", months: quarterly, count: 6),
        ]
        return Dictionary(uniqueKeysWithValues: specs.map { ($0.root, $0) })
    }()

    /// Spot / CFD names that map onto a futures curve.
    private static let aliases = ["USOIL": "CL", "WTI": "CL", "UKOIL": "BZ", "BRENT": "BZ", "NATGAS": "NG", "NGAS": "NG",
                                  "XAUUSD": "GC", "GOLD": "GC", "XAGUSD": "SI", "SILVER": "SI", "COPPER": "HG",
                                  "XPTUSD": "PL", "XPDUSD": "PA", "SPX": "ES", "NDX": "NQ", "EURUSD": "6E"]

    static func of(_ raw: String) -> CurveSpec? {
        let sym = raw.uppercased().split(separator: ":").last.map(String.init) ?? ""
        if let a = aliases[sym] { return table[a] }
        if let r = sym.range(of: #"^([A-Z0-9]{1,3}?)[12]!$"#, options: .regularExpression) {
            return table[String(sym[r].dropLast(2))]
        }
        let y = SymbolMap.yahoo(raw)
        if y.hasSuffix("=F") { return table[String(y.dropLast(2))] }
        return nil
    }

    /// Contract months from the current month forward, e.g. CLF27.NYM.
    func contracts(from now: Date = Date()) -> [(symbol: String, month: Date)] {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        var c = cal.dateComponents([.year, .month], from: now)
        var out: [(String, Date)] = []
        for _ in 0..<60 where out.count < count + 2 {       // +2: the nearest may have just expired
            let m = c.month!, y = c.year!
            if months.contains(m) {
                let sym = "\(root)\(Self.monthCodes[m - 1])\(String(format: "%02d", y % 100)).\(exchange)"
                out.append((sym, cal.date(from: DateComponents(year: y, month: m, day: 1))!))
            }
            c.month! += 1
            if c.month! > 12 { c.month = 1; c.year! += 1 }
        }
        return out
    }
}

/// The curve's shape over its first 12 contracts, step by step: each adjacent spread (M1→M2, M2→M3, …) is up, down
/// or flat (within ±0.1% of price). Contango or backwardation when at least 75% of the non-flat steps agree, flat when
/// at least 75% of all steps are flat, otherwise mixed (humps, seasonal zig-zags).
struct CurveStructure {
    static let flatBand = 0.001
    static let agree = 0.75
    let label: String
    let up: Int, down: Int, flat: Int

    init(_ prices: [Double]) {
        if RustCore.enabled, let r = RustCore.curveStructure(prices) { label = r.label; up = r.up; down = r.down; flat = r.flat; return }
        let p = Array(prices.prefix(12))
        var up = 0, down = 0, flat = 0
        for (a, b) in zip(p, p.dropFirst()) {
            if abs(b - a) <= Self.flatBand * max(abs(a), 1e-9) { flat += 1 } else if b > a { up += 1 } else { down += 1 }
        }
        self.up = up; self.down = down; self.flat = flat
        let steps = up + down + flat, moving = up + down
        if steps == 0 { label = "–" }
        else if Double(flat) >= Self.agree * Double(steps) || moving == 0 { label = "Flat" }
        else if Double(up) >= Self.agree * Double(moving) { label = "Contango" }
        else if Double(down) >= Self.agree * Double(moving) { label = "Backwardation" }
        else { label = "Mixed" }
    }
}

struct CurveContract: Identifiable, Sendable {
    var id: String { symbol }
    let symbol: String
    let month: Date
    let last: Double
    let closes: [(Date, Double)]      // daily, oldest first (about a year)

    func close(onOrBefore d: Date) -> Double? { closes.last { $0.0 <= d }?.1 }
    var label: String {
        var s = Date.FormatStyle().month(.abbreviated).year(.twoDigits)
        s.timeZone = TimeZone(identifier: "UTC")!
        return month.formatted(s).replacingOccurrences(of: " ", with: " '")
    }
}

actor CurveProvider {
    static let shared = CurveProvider()
    private var cache: [String: (Date, [CurveContract])] = [:]

    func load(_ spec: CurveSpec) async -> [CurveContract] {
        if let (t, c) = cache[spec.root], Date().timeIntervalSince(t) < 300 { return c }
        let list = spec.contracts()
        var out: [CurveContract] = []
        // At most 6 requests in flight.
        for batch in stride(from: 0, to: list.count, by: 6) {
            let part = list[batch..<min(batch + 6, list.count)]
            await withTaskGroup(of: CurveContract?.self) { g in
                for c in part { g.addTask { await Self.fetch(c.symbol, month: c.month) } }
                for await r in g { if let r { out.append(r) } }
            }
        }
        out.sort { $0.month < $1.month }
        out = Array(out.prefix(spec.count))
        cache[spec.root] = (Date(), out)
        return out
    }

    private static func fetch(_ symbol: String, month: Date) async -> CurveContract? {
        // Fetched and read by chartizer-data (curve_contract) when the data feeds run on the core.
        if RustCore.enabled, RustCore.dataFeeds {
            let r = try? await RustData.call("curveContract", ["symbol": symbol, "month": RustCore.hex(month.timeIntervalSince1970)])
            guard let o = r?["c"] as? [String: Any], let last = RustCore.num(o["last"]) else { return nil }
            let closes: [(Date, Double)] = ((o["closes"] as? [[Any]]) ?? []).compactMap { p in
                guard p.count == 2, let t = RustCore.num(p[0]), let v = RustCore.num(p[1]) else { return nil }
                return (Date(timeIntervalSince1970: t), v)
            }
            return CurveContract(symbol: symbol, month: month, last: last, closes: closes)
        }
        var c = URLComponents(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(symbol)")!
        c.queryItems = [.init(name: "range", value: "1y"), .init(name: "interval", value: "1d")]
        var req = URLRequest(url: c.url!)
        req.setValue("Mozilla/5.0 (Macintosh)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15
        guard let (d, r) = try? await Platform.session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
              let res = ((o["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
              let meta = res["meta"] as? [String: Any] else { return nil }
        let ts = (res["timestamp"] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
        let cl = (((res["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any]) ?? []
        var closes: [(Date, Double)] = []
        for (i, t) in ts.enumerated() where i < cl.count {
            if let v = (cl[i] as? NSNumber)?.doubleValue { closes.append((Date(timeIntervalSince1970: t), v)) }
        }
        // The daily bar's close (settlement, updated intraday) — not meta.regularMarketPrice, which for thinly
        // traded back months can be a stale odd-lot print (e.g. CLN28 showing 76 while it settled at 67).
        guard let last = closes.last?.1 ?? (meta["regularMarketPrice"] as? NSNumber)?.doubleValue, last.isFinite else { return nil }
        // Expired contracts come back without recent data.
        if let lt = closes.last?.0, Date().timeIntervalSince(lt) > 10 * 86400 { return nil }
        return CurveContract(symbol: symbol, month: month, last: last, closes: closes)
    }
}

// MARK: - View

struct FuturesCurveView: View {
    let symbol: String
    @Environment(\.dismiss) private var dismiss
    @StateVar private var contracts: [CurveContract]?
    @StateVar private var overlays: Set<Overlay> = Set((ProcessInfo.processInfo.environment["CHARTIZER_CURVE_OVERLAYS"] ?? LocalPrefs.shared.string("curve.overlays"))
        .split(separator: ",").compactMap { Overlay(rawValue: String($0)) })
    @StateVar private var hover: Int?

    enum Overlay: String, CaseIterable, Hashable {
        case w1 = "1W", m1 = "1M", m3 = "3M", y1 = "1Y"
        var days: Double { switch self { case .w1: 7; case .m1: 30; case .m3: 91; case .y1: 365 } }
        var color: Color {
            switch self {
            case .w1: Color(hex: "#9598A1"); case .m1: Color(hex: "#9C27B0"); case .m3: Color(hex: "#00897B"); case .y1: Color(hex: "#FF9800")
            }
        }
        var title: String { switch self { case .w1: "1 week ago"; case .m1: "1 month ago"; case .m3: "3 months ago"; case .y1: "1 year ago" } }
    }

    private var spec: CurveSpec? { CurveSpec.of(symbol) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                PanelCloseButton()
                PanelSymbolSwitcher(symbol: symbol) {
                    Text("\(spec?.name ?? SymbolMap.display(symbol)) futures curve").font(.title3.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Text(spec.map { "\($0.root) · \($0.exchange)" } ?? "").foregroundStyle(.secondary).lineLimit(1)
                Spacer()
            }
            if let contracts {
                if contracts.count < 2 {
                    Text("No contract prices available for this curve right now.").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    summary(contracts)
                    overlayPicker.font(.callout)
                    chart(contracts).frame(height: 300)
                    table(contracts)
                    Text("Source: Yahoo Finance contract prices (delayed). Past curves use each contract's own close on that date; contracts that have expired since aren't available, so older curves start at today's front month.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("Loading contracts…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .sheetSize(width: 900, height: 760)
        .task(id: symbol) {
            guard let spec else { contracts = []; return }
            contracts = await CurveProvider.shared.load(spec)
        }
    }

    private func past(_ c: CurveContract, _ o: Overlay) -> Double? {
        c.close(onOrBefore: Date().addingTimeInterval(-o.days * 86400))
    }

    private func summary(_ cs: [CurveContract]) -> some View {
        let m1 = cs[0].last, m2 = cs[1].last
        let far = cs.count >= 12 ? cs[11] : cs[cs.count - 1]
        let near = m2 - m1, whole = far.last - m1
        let shape = CurveStructure(cs.map(\.last))
        let items: [(String, String, Color?)] = [
            ("Front month (\(cs[0].label))", fmt(m1), nil),
            ("M1–M2 spread", String(format: "%+.2f", near), near >= 0 ? Color(hex: "#089981") : Color(hex: "#F23645")),
            ("M1–\(cs.count >= 12 ? "M12" : "M\(cs.count)") spread (\(far.label))", String(format: "%+.2f (%+.1f%%)", whole, whole / m1 * 100),
             whole >= 0 ? Color(hex: "#089981") : Color(hex: "#F23645")),
            ("Structure", shape.label, nil),
        ]
        let grid = Platform.isPhone ? [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)]
                                    : Array(repeating: GridItem(.fixed(190), spacing: 28, alignment: .topLeading), count: items.count)
        return LazyVGrid(columns: grid, alignment: .leading, spacing: 10) {
            ForEach(items, id: \.0) { i in
                VStack(alignment: .leading, spacing: 2) {
                    Text(i.0).font(.caption).foregroundStyle(.secondary)
                    Text(i.1).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundStyle(i.2 ?? .primary)
                }
                .help(i.0 == "Structure" ? "Of the \(shape.up + shape.down + shape.flat) month-to-month steps (first 12 contracts): \(shape.up) up, \(shape.down) down, \(shape.flat) flat (within ±0.1%). Contango or backwardation when 75% of the moves agree." : "")
            }
        }
    }

    private func chart(_ cs: [CurveContract]) -> some View {
        GeometryReader { geo in
            let axisW: CGFloat = 64, top: CGFloat = 10, bottom: CGFloat = 20
            let plot = CGRect(x: 24, y: top, width: max(10, geo.size.width - axisW - 24), height: max(10, geo.size.height - top - bottom))
            let shown = Overlay.allCases.filter { overlays.contains($0) }
            let vals = cs.map(\.last) + shown.flatMap { o in cs.compactMap { past($0, o) } }
            let span = max((vals.max() ?? 1) - (vals.min() ?? 0), (vals.max() ?? 1) * 0.002)
            let scale = AxisScale(lo: (vals.min() ?? 0) - span * 0.08, hi: (vals.max() ?? 1) + span * 0.08, count: 5)
            let n = cs.count
            let step = n > 1 ? plot.width / CGFloat(n - 1) : plot.width
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    func y(_ v: Double) -> CGFloat { plot.maxY - CGFloat((v - scale.lo) / (scale.hi - scale.lo)) * plot.height }
                    func x(_ i: Int) -> CGFloat { plot.minX + step * CGFloat(i) }
                    for t in scale.ticks where t >= scale.lo && t <= scale.hi {
                        var p = Path(); p.move(to: CGPoint(x: plot.minX, y: y(t))); p.addLine(to: CGPoint(x: plot.maxX, y: y(t)))
                        ctx.stroke(p, with: .color(Color.secondary.opacity(0.12)), lineWidth: 1)
                        ctx.draw(Text(fmt(t)).font(.system(size: 10).monospacedDigit()).foregroundColor(.secondary),
                                 at: CGPoint(x: plot.maxX + 8, y: y(t)), anchor: .leading)
                    }
                    func line(_ pts: [CGPoint], _ color: Color, width: CGFloat, dots: Bool) {
                        guard pts.count > 1 else { return }
                        var p = Path(); p.addLines(pts)
                        ctx.stroke(p, with: .color(color), lineWidth: width)
                        if dots { for pt in pts { ctx.fill(Path(ellipseIn: CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)), with: .color(color)) } }
                    }
                    for o in shown.reversed() {
                        line(cs.indices.compactMap { i in past(cs[i], o).map { CGPoint(x: x(i), y: y($0)) } }, o.color.opacity(0.85), width: 1.5, dots: true)
                    }
                    line(cs.indices.map { CGPoint(x: x($0), y: y(cs[$0].last)) }, Color(hex: "#2962FF"), width: 2.2, dots: true)
                    let every = max(1, Int(ceil(CGFloat(n) * 44 / plot.width)))
                    for i in cs.indices where i % every == 0 {
                        ctx.draw(Text(cs[i].label).font(.system(size: 10)).foregroundColor(.secondary), at: CGPoint(x: x(i), y: plot.maxY + 11))
                    }
                    if let h = hover, h < n {
                        var p = Path(); p.move(to: CGPoint(x: x(h), y: top)); p.addLine(to: CGPoint(x: x(h), y: plot.maxY))
                        ctx.stroke(p, with: .color(Color.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        ctx.fill(Path(ellipseIn: CGRect(x: x(h) - 5, y: y(cs[h].last) - 5, width: 10, height: 10)), with: .color(Color(hex: "#2962FF")))
                    }
                }
                if let h = hover, h < n {
                    let c = cs[h]
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(c.label) · \(c.symbol)").font(.caption.weight(.semibold))
                        Text("Last  \(fmt(c.last))")
                        ForEach(shown, id: \.self) { o in
                            if let p = past(c, o) {
                                let d = c.last - p
                                Text(String(format: "vs %@  %+.2f (%+.1f%%)", o.rawValue, d, d / p * 100))
                                    .foregroundStyle(d >= 0 ? Color(hex: "#089981") : Color(hex: "#F23645"))
                            } else {
                                Text("vs \(o.rawValue)  n/a").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .padding(6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .fixedSize()
                    .offset(x: min(max(0, plot.minX + step * CGFloat(h) + 10), plot.maxX - 170), y: top + 4)
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    let i = Int(((p.x - plot.minX) / step).rounded())
                    hover = (0..<n).contains(i) ? i : nil
                case .ended: hover = nil
                }
            }
        }
    }

    private func setOverlay(_ o: Overlay, _ on: Bool) {
        if on { overlays.insert(o) } else { overlays.remove(o) }
        LocalPrefs.shared.set(Overlay.allCases.filter(overlays.contains).map(\.rawValue).joined(separator: ","), forKey: "curve.overlays")
    }

    /// Checkboxes on the Mac; on iOS, chips that scroll sideways ("1W" "1M" …), tap to show or hide.
    @ViewBuilder private var overlayPicker: some View {
        #if os(macOS)
        HStack(spacing: 14) {
            HStack(spacing: 4) { Circle().fill(Color(hex: "#2962FF")).frame(width: 8, height: 8); Text("Today") }
            ForEach(Overlay.allCases, id: \.self) { o in
                Toggle(isOn: Binding(get: { overlays.contains(o) }, set: { setOverlay(o, $0) })) {
                    HStack(spacing: 4) { Circle().fill(o.color).frame(width: 8, height: 8); Text(o.title) }
                }
                .checkboxStyle()
            }
            Spacer()
        }
        #else
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                HStack(spacing: 4) { Circle().fill(Color(hex: "#2962FF")).frame(width: 8, height: 8); Text("Today") }.padding(.trailing, 4)
                ForEach(Overlay.allCases, id: \.self) { o in
                    let on = overlays.contains(o)
                    Button { setOverlay(o, !on) } label: {
                        HStack(spacing: 4) { Circle().fill(o.color).frame(width: 8, height: 8); Text(o.title) }
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(on ? o.color.opacity(0.18) : Color.secondary.opacity(0.08)))
                            .overlay(Capsule().stroke(on ? o.color : .clear))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        #endif
    }

    private func table(_ cs: [CurveContract]) -> some View {
        ScrollView(Platform.isPhone ? [.vertical, .horizontal] : .vertical) {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 3) {
                GridRow {
                    Text("Contract").gridColumnAlignment(.leading)
                    Text("Symbol").gridColumnAlignment(.leading)
                    Text("Last")
                    ForEach(Overlay.allCases, id: \.self) { o in Text("vs \(o.rawValue)") }
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(cs) { c in
                    GridRow {
                        Text(c.label).fontWeight(.medium).lineLimit(1)
                        Text(c.symbol).foregroundStyle(.secondary).lineLimit(1)
                        Text(fmt(c.last))
                        ForEach(Overlay.allCases, id: \.self) { o in
                            if let p = past(c, o) {
                                Text(String(format: "%+.1f%%", (c.last - p) / p * 100))
                                    .foregroundStyle(c.last >= p ? Color(hex: "#089981") : Color(hex: "#F23645"))
                            } else { Text("—").foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .font(.system(size: 11).monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
