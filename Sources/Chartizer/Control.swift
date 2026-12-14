import SwiftUI
import Darwin

// AI control: every app feature as a named command with typed parameters. The same registry is served to the
// `chartizer-mcp` bridge (MCP over stdio) through a Unix socket that only this user can open, and only while
// Settings > "Allow AI control (MCP)" is on (off by default). Each change an agent makes shows a toast with Undo.

// MARK: - Command registry

struct CommandParam {
    enum Kind: String { case string, number, integer, boolean, array, object }
    let name: String
    let kind: Kind
    let summary: String
    var required = true
    var choices: [String]? = nil
    var items: Kind? = nil

    static func req(_ n: String, _ k: Kind, _ s: String, choices: [String]? = nil, items: Kind? = nil) -> CommandParam {
        CommandParam(name: n, kind: k, summary: s, required: true, choices: choices, items: items)
    }
    static func opt(_ n: String, _ k: Kind, _ s: String, choices: [String]? = nil, items: Kind? = nil) -> CommandParam {
        CommandParam(name: n, kind: k, summary: s, required: false, choices: choices, items: items)
    }
}

struct CommandArgs {
    let raw: [String: Any]
    func has(_ k: String) -> Bool { raw[k] != nil && !(raw[k] is NSNull) }
    func string(_ k: String) throws -> String {
        guard let v = optString(k) else { throw ControlError("Missing parameter \(k)") }
        return v
    }
    func optString(_ k: String) -> String? { (raw[k] as? String) ?? (raw[k] as? NSNumber).map { $0.stringValue } }
    func double(_ k: String) -> Double? { (raw[k] as? NSNumber)?.doubleValue ?? (raw[k] as? String).flatMap(Double.init) }
    func int(_ k: String) -> Int? { double(k).map { Int($0) } }
    func bool(_ k: String) -> Bool? { (raw[k] as? Bool) ?? (raw[k] as? NSNumber)?.boolValue }
    func array(_ k: String) -> [Any]? { raw[k] as? [Any] }
    func object(_ k: String) -> [String: Any]? { raw[k] as? [String: Any] }
}

struct ControlError: Error, CustomStringConvertible { let description: String; init(_ s: String) { description = s } }

struct AppCommand {
    let name: String
    let summary: String
    var params: [CommandParam] = []
    /// Changes app state (shows the agent toast and can be undone).
    var mutates = true
    let run: @MainActor (Store, CommandArgs) async throws -> Any

    /// JSON Schema for the parameters (MCP inputSchema).
    var schema: [String: Any] {
        var props: [String: Any] = [:]
        for p in params {
            var s: [String: Any] = ["type": p.kind.rawValue, "description": p.summary]
            if let c = p.choices { s["enum"] = c }
            if let i = p.items { s["items"] = ["type": i.rawValue] }
            props[p.name] = s
        }
        return ["type": "object", "properties": props, "required": params.filter(\.required).map(\.name)]
    }
}

/// Encodable value -> JSON object, for results.
private func json<T: Encodable>(_ v: T) -> Any {
    let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
    return (try? enc.encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) } ?? NSNull()
}
private let isoOut: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
private func iso(_ d: Date?) -> Any { d.map { isoOut.string(from: $0) } ?? NSNull() }
private func num(_ v: Double?) -> Any { v.map { $0.isFinite ? $0 as Any : NSNull() } ?? NSNull() }

/// Timeframe from what an agent is likely to write: "5m", "1h", "D", "1D", "daily", "W", "1W", "M" (month).
/// The chart (cell id) and timeframe a zoom command is about.
/// Panes top to bottom: {id, name}; the price chart is id "price".
@MainActor func paneList(_ s: Store) -> [[String: Any]] {
    Store.paneStack(s.studies).map { id in
        guard let id, let st = s.studies.first(where: { $0.id == id }) else { return ["id": "price", "name": "Price chart"] }
        return ["id": id.uuidString, "name": st.title, "height": st.paneHeight ?? NSNull()]
    }
}

@MainActor func zoomTarget(_ s: Store, _ a: CommandArgs) throws -> (UUID, Interval) {
    guard let w = s.windowIndex(s.liveWindow) else { throw ControlError("No chart window") }
    let st = s.chartWindows[w]
    let i = (a.int("chart") ?? (st.active + 1)) - 1
    guard st.cellIDs.indices.contains(i) else { throw ControlError("No chart \(i + 1); the window has \(st.cellIDs.count)") }
    var iv = i == st.active ? s.interval : (st.cells.indices.contains(i) ? st.cells[i].interval : s.interval)
    if let t = a.optString("timeframe") {
        guard let p = parseInterval(t) else { throw ControlError("Unknown timeframe \(t)") }
        iv = p
    }
    return (st.cellIDs[i], iv)
}

func parseInterval(_ s: String) -> Interval? {
    if let i = Interval(rawValue: s) { return i }
    let aliases: [String: Interval] = ["1d": .d1, "d1": .d1, "daily": .d1, "day": .d1, "1w": .w1, "weekly": .w1, "week": .w1,
                                       "1mo": .mo1, "monthly": .mo1, "month": .mo1, "60m": .h1, "240m": .h4, "1min": .m1, "5min": .m5]
    if let i = aliases[s.lowercased()] { return i }
    return Interval.allCases.first { $0.rawValue.lowercased() == s.lowercased() }
}

private func studyKind(_ s: String) -> StudyKind? {
    let l = s.lowercased()
    return StudyKind.allCases.first { $0.rawValue.lowercased() == l || $0.short.lowercased() == l }
        ?? StudyKind.allCases.first { $0.rawValue.lowercased().contains(l) || $0.keywords.contains(l) }
}

private func parseDate(_ v: Any?) -> Date? {
    if let n = v as? NSNumber { let t = n.doubleValue; return Date(timeIntervalSince1970: t > 1e11 ? t / 1000 : t) }
    guard let s = v as? String else { return nil }
    if let d = isoOut.date(from: s) { return d }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
    for fmt in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] { f.dateFormat = fmt; if let d = f.date(from: s) { return d } }
    return nil
}

extension Study {
    var info: [String: Any] {
        ["id": id.uuidString, "name": kind.rawValue, "short": kind.short, "pane": kind.overlay ? "price" : "below",
         "params": Dictionary(uniqueKeysWithValues: kind.params.enumerated().map { ($1.0, p($0)) }), "color": colorHex]
            .merging(kind == .vpFixed || kind == .vpVisible ? profileInfo : [:]) { a, _ in a }
            .merging(kind == .vwap ? vwapInfo : [:]) { a, _ in a }
            .merging(kind == .netVolume ? ["mode": netVolumeOptions.mode.rawValue, "all_venues": netVolumeOptions.allVenues, "perps": netVolumeOptions.perps,
                                           "filter_outliers": netVolumeOptions.dropOutliers, "exclude_venues": netVolumeOptions.excluded] : [:]) { a, _ in a }
            .merging(styleInfo) { a, _ in a }
    }
    /// Source, average type, offset, lines, levels and decimals, as the settings sheet shows them.
    private var styleInfo: [String: Any] {
        guard kind != .vpFixed && kind != .vpVisible else { return [:] }
        var d: [String: Any] = [:]
        if let s = source { d["source"] = s.rawValue }
        if let m = maType { d["ma_type"] = m.rawValue }
        if kind.takesOffset { d["offset"] = style?.offset ?? 0 }
        d["precision"] = style?.precision.map { $0 as Any } ?? "auto"
        let out = styled(compute([], intraday: false))
        d["lines"] = out.lines.map { ["name": $0.name, "color": $0.colorHex, "width": Double($0.width),
                                      "dashed": $0.style == .dashed, "visible": !$0.hidden] as [String: Any] }
        let base = compute([], intraday: false)
        if !base.levels.isEmpty {
            d["levels"] = style?.levels ?? base.levels; d["show_levels"] = style?.showLevels != false
            d["level_fill"] = style?.levelFill ?? (base.range != nil)
        }
        d["has_my_default"] = IndicatorDefaults.template(kind) != nil
        return d
    }

    /// Settings-sheet options from MCP arguments.
    mutating func applyStyleArgs(_ a: CommandArgs) throws {
        var s = style ?? StudyStyle()
        if let v = a.optString("source") {
            guard kind.defaultSource != nil else { throw ControlError("\(kind.rawValue) has no price source") }
            guard let p = PriceSource(rawValue: v.lowercased()) else { throw ControlError("Source: \(PriceSource.allCases.map(\.rawValue).joined(separator: ", "))") }
            s.source = p == kind.defaultSource ? nil : p
        }
        if let v = a.optString("ma_type") {
            guard let def = kind.defaultMA else { throw ControlError("\(kind.rawValue) has no moving-average type") }
            guard let m = MovingAverage.Kind(rawValue: v.uppercased()) else { throw ControlError("ma_type: \(MovingAverage.Kind.allCases.map(\.rawValue).joined(separator: ", "))") }
            s.maType = m == def ? nil : m
        }
        if let v = a.double("offset") {
            guard kind.takesOffset else { throw ControlError("\(kind.rawValue) takes no offset") }
            s.offset = Int(v.rounded())
        }
        if let v = a.optString("precision") { s.precision = v == "auto" ? nil : Int(v) }
        else if let v = a.double("precision") { s.precision = Int(v) }
        if let ls = a.object("lines") {
            var map = s.lines ?? [:]
            for (name, val) in ls {
                guard let o = val as? [String: Any] else { continue }
                var l = map[name] ?? LineStyle()
                if let c = o["color"] as? String { l.color = c }
                if let w = (o["width"] as? NSNumber)?.doubleValue { l.width = min(max(w, 0.5), 6) }
                if let d = o["dashed"] as? Bool { l.dashed = d }
                if let v = o["visible"] as? Bool { l.hidden = v ? nil : true }
                map[name] = l == LineStyle() ? nil : l
            }
            s.lines = map.isEmpty ? nil : map
        }
        if let lv = a.array("levels") { let v = lv.compactMap { ($0 as? NSNumber)?.doubleValue }; s.levels = v.isEmpty ? nil : v }
        if let v = a.bool("show_levels") { s.showLevels = v ? nil : false }
        if let v = a.bool("level_fill") { s.levelFill = v }
        style = s.isEmpty ? nil : s
        self = validated
    }
    private var vwapInfo: [String: Any] {
        let o = vwapOptions
        var anchor: Any = o.anchor ?? "auto (session intraday, year on daily and longer)"
        if case .date(let d) = VWAPAnchor(o.anchor, intraday: false) { anchor = isoOut.string(from: d) }
        return ["anchor": anchor, "bands": (0..<3).filter { $0 < o.bands.count && o.bands[$0] }.map { p($0) }, "band_fill": o.fill]
    }

    /// VWAP settings from MCP arguments: anchor and bands.
    mutating func applyVWAPArgs(_ a: CommandArgs) throws {
        guard kind == .vwap else { return }
        var o = vwapOptions
        if let v = a.optString("anchor") {
            let names = ["session": "D", "day": "D", "week": "W", "month": "M", "quarter": "3M", "half": "6M", "year": "12M"]
            if v == "auto" { o.anchor = nil }
            else if v == "visible" { o.anchor = "visible" }
            else if let iv = Interval(rawValue: names[v.lowercased()] ?? v), [.d1, .w1, .mo1, .mo3, .mo6, .mo12].contains(iv) { o.anchor = iv.rawValue }
            else if let d = parseDate(v) { o.anchor = VWAPAnchor.date(d).raw }
            else { throw ControlError("Unknown anchor \(v): use session, week, month, quarter, half, year, visible, auto or a date (2026-03-02 or 2026-03-02T14:30)") }
        }
        if let b = a.array("bands") {
            let on = Set(b.compactMap { ($0 as? NSNumber)?.intValue })
            o.bands = [1, 2, 3].map { on.contains($0) }
        }
        if let v = a.bool("band_fill") { o.fill = v }
        vw = o
    }
    private var profileInfo: [String: Any] {
        let o = vpOptions
        var d: [String: Any] = ["placement": o.left ? "left" : "right", "split_up_down": o.split, "poc": o.poc,
                                "value_area_lines": o.valueArea, "extend_poc": o.extendPOC, "outline": o.outline, "labels": o.labels,
                                "style": o.drawStyle.rawValue, "outline_width": o.lineWidth]
        if kind == .vpFixed {
            d["extend_value_area"] = o.extendsVA; d["prior_levels"] = o.showsPriorLevels
            d["open_lines"] = o.showsOpenLines; d["stats"] = o.showsStats
        }
        if kind == .vpFixed { d["period"] = period ?? "auto (next timeframe up)" }
        return d
    }

    /// Volume profile settings from MCP arguments (period, placement and the on / off options).
    mutating func applyProfileArgs(_ a: CommandArgs) throws {
        guard kind == .vpFixed || kind == .vpVisible else { return }
        if let p = a.optString("period") {
            if p == "auto" { period = nil }
            else {
                guard let iv = Interval(rawValue: p) ?? Interval.allCases.first(where: { $0.rawValue.lowercased() == p.lowercased() }) else {
                    throw ControlError("Unknown period \(p): use a timeframe such as 1h, D, W, M, 3M or 'auto'")
                }
                period = iv.rawValue
            }
        }
        var o = vpOptions
        if let v = a.optString("placement") { o.left = v == "left" }
        if let v = a.bool("split_up_down") { o.split = v }
        if let v = a.bool("poc") { o.poc = v }
        if let v = a.bool("value_area_lines") { o.valueArea = v }
        if let v = a.bool("extend_poc") { o.extendPOC = v }
        if let v = a.bool("outline") { o.outline = v; o.style = nil }
        if let v = a.optString("style") {
            guard let s = VPStyle(rawValue: v) else { throw ControlError("Unknown style \(v): use filled, outline or both") }
            o.style = s; o.outline = s != .filled
        }
        if let v = a.double("outline_width") { o.outlineWidth = min(max(v, 0.5), 4) }
        if let v = a.bool("labels") { o.labels = v }
        if let v = a.bool("extend_value_area") { o.extendVA = v }
        if let v = a.bool("prior_levels") { o.priorLevels = v }
        if let v = a.bool("open_lines") { o.openLines = v }
        if let v = a.bool("stats") { o.stats = v }
        vp = o
    }
}

/// MCP parameters of the volume profile indicators.
let profileParams: [CommandParam] = [
    .opt("period", .string, "Volume Profile (Fixed Period): one profile per this timeframe (15m, 1h, 4h, D, W, M, 3M, 6M, 12M) or 'auto' (next timeframe up from the chart's)"),
    .opt("placement", .string, "Volume profiles: rows grow from the left or right edge", choices: ["left", "right"]),
    .opt("split_up_down", .boolean, "Volume profiles: up and down volume in two colors"),
    .opt("poc", .boolean, "Volume profiles: point of control line"), .opt("value_area_lines", .boolean, "Volume profiles: VAH / VAL lines"),
    .opt("extend_poc", .boolean, "Fixed period profiles: extend each POC until price returns to it"),
    .opt("outline", .boolean, "Volume profiles: outline"),
    .opt("style", .string, "Volume profiles: filled rows, outline only (no fill), or outline and fill", choices: VPStyle.allCases.map(\.rawValue)),
    .opt("outline_width", .number, "Volume profiles: outline width in points (0.5–4)"), .opt("labels", .boolean, "Volume profiles: price labels"),
    .opt("extend_value_area", .boolean, "Fixed period profiles: extend VAH / VAL until price returns to them"),
    .opt("prior_levels", .boolean, "Fixed period profiles: previous period's high and low across each period, labelled on the price axis (pDH / pDL, pWH…)"),
    .opt("open_lines", .boolean, "Fixed period profiles: a dotted line where each period opens"),
    .opt("stats", .boolean, "Fixed period profiles: volume and high–low range under each profile"),
    .opt("anchor", .string, "VWAP: where it starts again: session, week, month, quarter, half, year (each period), visible (the bars in view), a date or time (UTC, 2026-03-02 or 2026-03-02T14:30), or auto"),
    .opt("bands", .array, "VWAP: standard deviation bands shown, e.g. [1, 2, 3] (their multiples are the 'Band n ×' params)", items: .integer),
    .opt("band_fill", .boolean, "VWAP: shade inside the innermost band")]

@MainActor
enum AppCommands {
    static func find(_ name: String) -> AppCommand? { all.first { $0.name == name } }

    static func listInfo(_ w: Watchlist) -> [String: Any] {
        var sections: [[String: Any]] = [], cur: [String: Any] = ["name": NSNull(), "symbols": [String]()]
        for s in w.symbols {
            if Watchlist.isHeader(s) { sections.append(cur); cur = ["name": String(s.dropFirst(3)), "symbols": [String]()] }
            else { cur["symbols"] = (cur["symbols"] as! [String]) + [s] }
        }
        sections.append(cur)
        let names = Dictionary(w.symbols.filter { !Watchlist.isHeader($0) }.compactMap { s in SymbolNames.shared.legendLabel(s).map { (s, $0) } },
                               uniquingKeysWith: { a, _ in a })
        return ["id": w.id.uuidString, "name": w.name, "names": names,
                "sections": sections.filter { ($0["name"] is String) || !($0["symbols"] as! [String]).isEmpty }]
    }

    /// Name, exchange, kind and (futures) contract month of a symbol.
    static func describe(_ sym: String) -> [String: Any] {
        var out: [String: Any] = ["symbol": sym, "display": SymbolMap.display(sym), "kind": instrumentKind(sym)]
        if let i = Instrument.parse(sym), let data = try? JSONEncoder().encode(i),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            out["instrument"] = obj
            // Each source's symbol for it, by its rules; "lookup" where the source needs its own id (IBKR conids).
            var ps: [String: Any] = [:]
            for t in SymbolTranslators.all { ps[t.provider] = t.symbol(for: i) ?? (t.needsLookup(i) ? "lookup" : NSNull()) }
            out["provider_symbols"] = ps
        }
        if let d = SymbolNames.shared.describe(sym) {
            out["name"] = d.name; out["exchange"] = d.exchange ?? NSNull(); out["contract_month"] = d.month ?? NSNull()
        }
        if SymbolMap.cryptoProduct(sym) != nil {
            let p = CryptoDirectory.shared.resolve(sym)
            out["crypto_market"] = p.map { ["symbol": $0.symbol, "exchange": $0.venue.title, "perpetual": $0.perp] as [String: Any] } ?? NSNull()
            out["crypto_feed_choice"] = CryptoDirectory.shared.feed(for: sym) ?? "default"
            if let i = CryptoSources.shared.info(sym) { out["bar_sources"] = i }
        }
        if let f = FuturesInfo.of(sym) {
            out["futures_root"] = f.root; out["contract_month"] = f.month ?? "front month"
            out["data_symbol"] = SymbolMap.yahoo(sym)      // the Yahoo contract its prices come from
        }
        return out
    }

    private static func list(_ store: Store, _ a: CommandArgs) throws -> Int {
        if let n = a.optString("list") {
            guard let i = store.watchlists.firstIndex(where: { $0.name.lowercased() == n.lowercased() }) else { throw ControlError("No watchlist named \(n)") }
            return i
        }
        guard let i = store.watchlists.firstIndex(where: { $0.id == store.currentList?.id }) else { throw ControlError("No watchlist") }
        return i
    }

    private static func study(_ store: Store, _ a: CommandArgs) throws -> Int {
        let key = try a.string("id")
        if let i = store.studies.firstIndex(where: { $0.id.uuidString == key.uppercased() }) { return i }
        if let k = studyKind(key), let i = store.studies.firstIndex(where: { $0.kind == k }) { return i }
        throw ControlError("No indicator \(key) on the chart")
    }

    private static func layout(_ store: Store, _ name: String) throws -> ChartLayout {
        guard let l = store.allLayouts.first(where: { $0.name.lowercased() == name.lowercased() }) else { throw ControlError("No layout named \(name)") }
        return l
    }

    /// A price-chart layer key from what an agent passes: price, volume, moving_averages / ma, drawings, an
    /// indicator's id or name, or a compare's symbol.
    private static func layerKey(_ s: Store, _ raw: String) throws -> String {
        let r = raw.lowercased().replacingOccurrences(of: "_", with: " ")
        switch r {
        case "price", "candles": return "price"
        case "volume", "vol": return "volume"
        case "ma", "mas", "moving averages", "averages": return "ma"
        case "drawings", "drawing": return "drawings"
        default: break
        }
        let present = s.presentLayers
        if present.contains(raw) { return raw }
        if let st = s.studies.first(where: { $0.id.uuidString == raw.uppercased() }) ?? studyKind(raw).flatMap({ k in s.studies.first { $0.kind == k } }),
           present.contains("st:\(st.id)") { return "st:\(st.id)" }
        if let c = s.compareSymbols.first(where: { $0.lowercased() == raw.lowercased() }) { return "cmp:\(c)" }
        throw ControlError("Nothing called \(raw) on the price chart (indicators in their own pane have no visual order)")
    }

    static func layerList(_ s: Store) -> [String: Any] {
        ["back_to_front": s.resolvedLayers.map { k -> [String: Any] in
            var d: [String: Any] = ["item": k, "name": Layers.title(k, studies: s.studies)]
            if k.hasPrefix("st:") { d["item"] = String(k.dropFirst(3)) }
            if k.hasPrefix("cmp:") { d["item"] = String(k.dropFirst(4)) }
            return d
         },
         "custom": !s.layerOrder.isEmpty]
    }

    static func timeZoneInfo(_ s: Store) -> [String: Any] {
        let sym = s.selectedSymbol ?? ""
        let tz = ChartTimeZone.zone(s.chartTimeZone, symbol: sym)
        return ["setting": s.chartTimeZone, "zone": tz.identifier, "offset": ChartTimeZone.offset(tz),
                "title": ChartTimeZone.title(s.chartTimeZone, symbol: sym), "exchange_zone": ChartTimeZone.exchangeZone(sym).identifier,
                "recents": ChartTimeZone.recents, "show_local": s.showLocalTime, "local_zone": TimeZone.current.identifier,
                "local_abbreviation": ChartTimeZone.abbr(.current), "zone_abbreviation": ChartTimeZone.abbr(tz)]
    }

    static func appearanceInfo(_ s: Store) -> [String: Any] {
        ["mode": s.appearance.rawValue, "light_theme": s.lightTheme, "dark_theme": s.darkTheme,
         "system_dark": ThemeState.shared.systemDark, "showing": s.chartTheme, "dark": s.showsDark]
    }

    static func state(_ s: Store) -> [String: Any] {
        [
            "symbol": s.selectedSymbol ?? NSNull(), "symbol_name": s.selectedSymbol.flatMap { SymbolNames.shared.legendLabel($0) } ?? NSNull(),
            "timeframe": s.interval.rawValue, "chart_type": s.chartStyle.type.rawValue,
            "magnet_mode": MagnetState.shared.mode,
            "visual_order": layerList(s)["back_to_front"] ?? [], "time_zone": s.chartTimeZone,
            "theme": s.chartTheme, "appearance": s.appearance.rawValue, "light_theme": s.lightTheme, "dark_theme": s.darkTheme,
            "chart_style": json(s.chartStyle),
            "indicators": s.studies.map { var i = $0.info; i["visible"] = !s.hiddenSeries.contains("st:\($0.id)"); return i },
            "moving_averages": s.movingAverages.map { ["id": $0.id.uuidString, "kind": $0.kind.rawValue, "length": $0.length, "color": $0.colorHex,
                                                       "source": ($0.source ?? .close).rawValue, "offset": $0.offset ?? 0, "width": $0.width ?? 1.2,
                                                       "dashed": $0.dashed == true, "visible": !s.hiddenSeries.contains("ma:\($0.id)")] as [String: Any] },
            "hidden": Array(s.hiddenSeries).sorted(),
            "compares": s.compareSymbols,
            "toggles": ["log": s.logScale, "percent": s.percentScale, "invert": s.inverted, "auto": s.autoScale,
                        "eth": s.extendedHours, "locked": s.locked],
            "layout": s.currentLayout.name, "layout_modified": s.layoutModified, "layouts": s.allLayouts.map(\.name),
            "watchlist": s.currentList?.name ?? NSNull(), "watchlists": s.watchlists.map(\.name),
            "drawings": (s.drawings[s.selectedSymbol ?? ""] ?? []).count,
            "grid": gridInfo(s, s.liveWindow),
            "event_card": s.eventCardShown ?? NSNull(),
            "windows": s.chartWindows.count,
            "zoom_bars": s.activeCellID.flatMap { s.zoom($0, s.interval) } as Any? ?? NSNull(),
            "options": ["symbol": s.options.strategy.symbol, "expiry": s.options.chain.map { OptionDays.day($0.expiry) } ?? NSNull(),
                        "strategy_legs": s.options.strategy.legs.count, "saved_strategies": s.options.saved.count,
                        "payoff_range": OptionsCommands.payoffRange(s)],
            "last_bar": s.bars.last.map { ["time": iso($0.time), "open": $0.open, "high": $0.high, "low": $0.low, "close": $0.close, "volume": $0.volume] } ?? NSNull(),
        ]
    }

    static func gridInfo(_ s: Store, _ id: UUID) -> Any {
        s.captureLiveCell()
        guard let w = s.chartWindows.first(where: { $0.id == id }), let wi = s.chartWindows.firstIndex(where: { $0.id == id }) else { return NSNull() }
        return ["window": wi + 1, "layout": w.preset.name, "rows_or_columns": w.preset.groups, "columns": w.preset.columns,
                "active_chart": w.active + 1,
                "shared_timeframe": w.shared.rawValue,
                "charts": w.cells.enumerated().map { k, c in ["chart": k + 1, "symbol": c.symbol ?? NSNull(), "timeframe": c.interval.rawValue,
                                                             "own_timeframe": w.hasOwnInterval(k),
                                                             "chart_type": c.chartStyle.type.rawValue, "indicators": c.studies.map(\.kind.short)] as [String: Any] },
                "sync": ["symbol": w.sync.symbol, "timeframe": w.sync.interval, "crosshair": w.sync.crosshair, "time": w.sync.time],
                "watchlist_shown": w.showWatchlist]
    }

    private static func window(_ s: Store, _ a: CommandArgs) throws -> UUID {
        guard let n = a.int("window") else { return s.liveWindow }
        guard s.chartWindows.indices.contains(n - 1) else { throw ControlError("No window \(n); there are \(s.chartWindows.count)") }
        return s.chartWindows[n - 1].id
    }

    static let all: [AppCommand] = {
        var c: [AppCommand] = []
        // Grid and windows
        c.append(AppCommand(name: "set_grid", summary: "How many charts a window shows. Either rows and columns (up to 32 charts), or 'groups': charts per row, e.g. [1,2] = one on top, two below; with 'columns': true the groups are columns, e.g. [1,2] = one big left, two stacked right.",
                            params: [.opt("rows", .integer, "Rows"), .opt("cols", .integer, "Columns"), .opt("groups", .array, "Charts per row (or column)", items: .integer),
                                     .opt("columns", .boolean, "Groups are columns"), .opt("window", .integer, "Window number (default: the active one)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            let p: GridPreset
            if let g = a.array("groups") as? [NSNumber], !g.isEmpty { p = GridPreset(groups: g.map { max(1, $0.intValue) }, columns: a.bool("columns") ?? false) }
            else { p = .custom(rows: a.int("rows") ?? 1, cols: a.int("cols") ?? 1) }
            guard p.count <= GridPreset.maxCells else { throw ControlError("Up to \(GridPreset.maxCells) charts") }
            s.setPreset(p, window: id)
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "select_chart", summary: "Make a chart of the grid the active one (the one other tools change). Charts are numbered left to right, top to bottom, from 1.",
                            params: [.req("chart", .integer, "Chart number"), .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard let n = a.int("chart"), let w = s.windowIndex(id), s.chartWindows[w].cells.indices.contains(n - 1) else { throw ControlError("No such chart") }
            s.activate(window: id, cell: n - 1)
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "set_chart_sync", summary: "What the charts of a window share: symbol, timeframe, crosshair, time range.",
                            params: [.opt("symbol", .boolean, "Same symbol"), .opt("timeframe", .boolean, "Same timeframe"), .opt("crosshair", .boolean, "Crosshair"),
                                     .opt("time", .boolean, "Scroll and zoom together"), .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            var y = s.chartWindows.first { $0.id == id }?.sync ?? GridSync()
            if let v = a.bool("symbol") { y.symbol = v }; if let v = a.bool("timeframe") { y.interval = v }
            if let v = a.bool("crosshair") { y.crosshair = v }; if let v = a.bool("time") { y.time = v }
            s.setSync(y, window: id)
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "set_pane_symbol", summary: "Put a symbol on one chart of the grid without making it the active chart.",
                            params: [.req("chart", .integer, "Chart number"), .req("symbol", .string, "Symbol, e.g. AAPL, BTCUSD, ES1!"),
                                     .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard let sym = a.optString("symbol"), !sym.isEmpty else { throw ControlError("symbol is required") }
            guard let n = a.int("chart"), let w = s.windowIndex(id), s.chartWindows[w].cells.indices.contains(n - 1) else { throw ControlError("No such chart") }
            s.setPaneSymbol(sym.trimmingCharacters(in: .whitespaces), window: id, cell: n - 1)
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "set_pane_interval", summary: "Give one chart of the grid its own timeframe; the others keep the shared one.",
                            params: [.req("chart", .integer, "Chart number"), .req("timeframe", .string, "Timeframe, e.g. 5m, 1h, D, W, 3M"),
                                     .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard let t = a.optString("timeframe"), let iv = parseInterval(t) else { throw ControlError("Unknown timeframe") }
            guard let n = a.int("chart"), let w = s.windowIndex(id), s.chartWindows[w].cells.indices.contains(n - 1) else { throw ControlError("No such chart") }
            s.setPaneInterval(iv, window: id, cell: n - 1)
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "clear_pane_interval", summary: "Put a chart back on the window's shared timeframe (without 'chart': every chart).",
                            params: [.opt("chart", .integer, "Chart number"), .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            if let n = a.int("chart") {
                guard let w = s.windowIndex(id), s.chartWindows[w].cells.indices.contains(n - 1) else { throw ControlError("No such chart") }
                s.setPaneInterval(nil, window: id, cell: n - 1)
            } else { s.clearPaneIntervals(window: id) }
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "set_shared_timeframe", summary: "The timeframe every chart of a window follows (charts with their own timeframe keep it).",
                            params: [.req("timeframe", .string, "Timeframe"), .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard let t = a.optString("timeframe"), let iv = parseInterval(t) else { throw ControlError("Unknown timeframe") }
            s.setSharedInterval(iv, window: id)
            return gridInfo(s, id)
        })
        c.append(AppCommand(name: "list_windows", summary: "Open windows with their chart grids.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            s.chartWindows.map { gridInfo(s, $0.id) }
        })
        c.append(AppCommand(name: "new_window", summary: "Open another window (starts with a copy of the active chart).") { (s: Store, _: CommandArgs) async throws -> Any in
            guard let open = s.openWindowAction else { throw ControlError("No window to open from") }
            let id = s.newWindowState(); open(id)
            return ["window": s.chartWindows.count]
        })
        c.append(AppCommand(name: "sync_status", summary: "iCloud Drive sync: on or off, the folder, last sync, what changed last, errors, and the files that sync.", mutates: false) { (_: Store, _: CommandArgs) async throws -> Any in
            CloudSync.shared.status
        })
        c.append(AppCommand(name: "sync_now", summary: "Sync with iCloud Drive now (when sync is on). Returns what moved.") { (_: Store, _: CommandArgs) async throws -> Any in
            guard CloudSync.shared.enabled else { throw ControlError("Sync is off (set_sync_enabled)") }
            let c = CloudSync.shared.syncNow()
            var st = CloudSync.shared.status; st["changed"] = c
            return st
        })
        c.append(AppCommand(name: "set_sync_enabled", summary: "Turn iCloud Drive sync of watchlists, layouts, strategies and settings on or off (default off). The first sync merges this Mac's files with the folder's; nothing is dropped.",
                            params: [.req("enabled", .boolean, "On or off")]) { (_: Store, a: CommandArgs) async throws -> Any in
            CloudSync.shared.setEnabled(a.bool("enabled") ?? false)
            return CloudSync.shared.status
        })
        c.append(AppCommand(name: "export_settings", summary: "Write watchlists, layouts, strategies and settings to one JSON file (the sync fallback).",
                            params: [.req("path", .string, "File to write")], mutates: false) { (_: Store, a: CommandArgs) async throws -> Any in
            let u = URL(fileURLWithPath: (try a.string("path") as NSString).expandingTildeInPath)
            try CloudSync.shared.exportBundle().write(to: u, options: .atomic)
            return ["path": u.path]
        })
        c.append(AppCommand(name: "import_settings", summary: "Merge a file from export_settings into this Mac's settings (item by item; nothing here is dropped).",
                            params: [.req("path", .string, "File to read")]) { (_: Store, a: CommandArgs) async throws -> Any in
            let u = URL(fileURLWithPath: (try a.string("path") as NSString).expandingTildeInPath)
            return ["changed": try CloudSync.shared.importBundle(Data(contentsOf: u))]
        })
        c.append(AppCommand(name: "list_tabs", summary: "Windows grouped by tab bar: each group lists its tabs (window numbers, title, active chart) and which tab is showing.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            WindowTracker.syncTabGroups(s)
            var groups: [[String: Any]] = [], seen = Set<UUID>()
            for (n, w) in s.chartWindows.enumerated() where !seen.contains(w.id) {
                let mates = s.chartWindows.enumerated().filter { $0.element.id == w.id || (w.tabGroup != nil && $0.element.tabGroup == w.tabGroup) }
                mates.forEach { seen.insert($0.element.id) }
                let shown = mates.first { WindowTracker.nsWindow($0.element.id)?.tabGroup?.selectedWindow === WindowTracker.nsWindow($0.element.id) }
                groups.append(["tabs": mates.map { m -> [String: Any] in
                    let ns = WindowTracker.nsWindow(m.element.id)
                    return ["window": m.offset + 1, "title": ns?.title ?? "", "key": ns?.isKeyWindow ?? false] },
                               "showing": (shown ?? mates.first).map { $0.offset + 1 } ?? n + 1])
            }
            return groups
        })
        c.append(AppCommand(name: "new_tab", summary: "Open a new tab (its own charts, starting with a copy of the active chart) next to a window's tabs.",
                            params: [.opt("window", .integer, "Window whose tab bar gets the tab (default: the active one)"),
                                     .opt("symbol", .string, "Symbol for the new tab")]) { (s: Store, a: CommandArgs) async throws -> Any in
            guard let open = s.openWindowAction else { throw ControlError("No window to open from") }
            let parent = try window(s, a)
            let id = s.newTabState(parent: parent)
            if let sym = a.optString("symbol"), let i = s.windowIndex(id) {
                for k in s.chartWindows[i].cells.indices { s.chartWindows[i].cells[k].symbol = sym.uppercased() }
            }
            open(id)
            try? await Task.sleep(for: .milliseconds(400))
            if let i = s.windowIndex(id) { s.activate(window: id, cell: s.chartWindows[i].active) }
            return ["window": (s.windowIndex(id) ?? 0) + 1]
        })
        c.append(AppCommand(name: "select_tab", summary: "Show a tab (by window number) and make it the active window.",
                            params: [.req("window", .integer, "Window number (see list_tabs)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard let ns = WindowTracker.nsWindow(id) else { throw ControlError("That window isn't open") }
            ns.tabGroup?.selectedWindow = ns
            ns.makeKeyAndOrderFront(nil)
            if let i = s.windowIndex(id) { s.activate(window: id, cell: s.chartWindows[i].active) }
            return ["window": a.int("window") ?? 0]
        })
        c.append(AppCommand(name: "close_tab", summary: "Close a tab (by window number); the main window's first tab stays.",
                            params: [.req("window", .integer, "Window number (see list_tabs)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard id != Store.mainWindowID else { throw ControlError("The main window stays open") }
            WindowTracker.nsWindow(id)?.close()
            s.windowClosed(id)
            return ["windows": s.chartWindows.count]
        })
        c.append(AppCommand(name: "close_window", summary: "Close a window (not the main one, window 1).",
                            params: [.req("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            guard id != Store.mainWindowID else { throw ControlError("The main window stays open") }
            (WindowTracker.nsWindow(id) ?? NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains(id.uuidString) == true })?.close()
            s.windowClosed(id)
            return ["windows": s.chartWindows.count]
        })
        c.append(AppCommand(name: "show_watchlist", summary: "Show or hide the watchlist panel in a window.",
                            params: [.req("shown", .boolean, "Shown"), .opt("window", .integer, "Window number")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let id = try window(s, a)
            if let w = s.windowIndex(id) { s.chartWindows[w].showWatchlist = a.bool("shown") ?? true; s.scheduleGridSave() }
            return gridInfo(s, id)
        })
        // State and data
        c.append(AppCommand(name: "get_state", summary: "Everything on screen: symbol, timeframe, chart type and style, indicators, moving averages, compares, toggles, layout, watchlists.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in state(s) })
        c.append(AppCommand(name: "search", summary: "Search symbols (stocks, ETFs, futures, crypto on each exchange, indices, FX, crypto market caps).",
                   params: [.req("query", .string, "Ticker or name, e.g. 'nvda', '2330', 'crude'")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let hits = await searchSymbols(try a.string("query"), watchlistSymbols: s.watchlists.flatMap(\.symbols))
            return hits.prefix(25).map { ["symbol": $0.symbol, "name": $0.name, "exchange": $0.exchange, "type": $0.kind] }
        })
        c.append(AppCommand(name: "get_quotes", summary: "Latest price and change for symbols.",
                   params: [.req("symbols", .array, "Symbols", items: .string)], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let syms = (a.array("symbols") as? [String]) ?? []
            let q = try await s.dataProvider.quotes(symbols: syms)
            return Dictionary(uniqueKeysWithValues: q.map { ($0.key, ["price": $0.value.price, "previous_close": $0.value.previousClose,
                                                                   "change": $0.value.change, "change_percent": $0.value.changePercent] as [String: Any]) })
        })
        c.append(AppCommand(name: "get_bars", summary: "OHLCV bars, newest last, as parallel arrays (t = unix seconds).",
                   params: [.opt("symbol", .string, "Defaults to the chart's symbol"), .opt("timeframe", .string, "e.g. 1m 5m 15m 1h 4h D W M; defaults to the chart's"),
                            .opt("count", .integer, "How many recent bars (default 200, max 5000)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            var iv = s.interval
            if let t = a.optString("timeframe") { guard let p = parseInterval(t) else { throw ControlError("Unknown timeframe \(t)") }; iv = p }
            let b = Array(try await s.dataProvider.bars(symbol: sym, interval: iv).suffix(min(max(a.int("count") ?? 200, 1), 5000)))
            return ["symbol": sym, "timeframe": iv.rawValue, "t": b.map { Int($0.time.timeIntervalSince1970) }, "o": b.map(\.open), "h": b.map(\.high),
                    "l": b.map(\.low), "c": b.map(\.close), "v": b.map(\.volume)]
        })
        c.append(AppCommand(name: "get_events", summary: "Earnings and dividend events for a stock (dates, EPS actual vs estimate, dividend amounts).",
                   params: [.opt("symbol", .string, "Defaults to the chart's symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            let ev = try await s.dataProvider.events(symbol: sym)
            return ev.map { ["time": iso($0.time), "kind": $0.kind == .earnings ? "earnings" : "dividend", "value": num($0.value), "estimate": num($0.estimate)] }
        })
        c.append(AppCommand(name: "get_financials", summary: "Company financials: valuation, earnings (EPS/revenue actual and estimates by quarter and year), dividends, income statement.",
                   params: [.opt("symbol", .string, "Defaults to the chart's symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            let f = try await FinancialsProvider.shared.load(sym)
            let divs = ((try? await s.dataProvider.events(symbol: sym)) ?? []).filter { $0.kind == .dividend && ($0.value ?? 0) > 0 }.sorted { $0.time < $1.time }
            let splits = (try? await YahooProvider().splits(symbol: sym)) ?? []
            func period(_ p: FinPeriod) -> [String: Any] {
                ["period_end": iso(p.end), "estimate": p.isEstimate, "eps_adjusted": num(p.epsActual), "eps_gaap": num(p.epsGAAP),
                 "eps_estimate": num(p.epsEst?.avg), "eps_high": num(p.epsEst?.high), "eps_low": num(p.epsEst?.low), "analysts": p.epsEst?.count ?? NSNull(),
                 "revenue": num(p.revenue), "revenue_estimate": num(p.revEst?.avg), "revenue_from_release": p.revenueFromRelease]
            }
            // Built in parts so older compilers (Xcode 26) type-check it in time.
            func perShare(_ g: [BarGroup]) -> [[String: Any]] { g.map { ["period": $0.label, "per_share": num($0.reported)] } }
            var out: [String: Any] = ["symbol": sym, "name": f.name ?? NSNull(), "currency": f.currency ?? NSNull(), "market_cap": num(f.marketCap)]
            out["pe_trailing"] = num(f.trailingPE); out["pe_forward"] = num(f.forwardPE)
            out["eps_trailing"] = num(f.trailingEPS); out["eps_forward"] = num(f.forwardEPS)
            out["next_earnings"] = iso(f.nextEarnings); out["next_earnings_estimated"] = f.nextEarningsIsEstimate
            out["dividend_yield"] = num(f.dividendYield); out["dividend_annual"] = num(f.dividendRate); out["ex_dividend"] = iso(f.exDividendDate)
            out["dividend_pay_date"] = iso(f.dividendPayDate); out["payout_ratio"] = num(f.payoutRatio)
            out["quarterly"] = f.quarterly.map(period); out["annual"] = f.annual.map(period)
            out["dividends_by_quarter"] = perShare(FinancialsView.dividendGroups(divs, annual: false))
            out["dividends_by_year"] = perShare(FinancialsView.dividendGroups(divs, annual: true))
            out["special_dividends"] = FinancialsView.specials(divs).map { e -> [String: Any] in ["ex_date": iso(e.time), "per_share": num(e.value)] }
            out["dividends_by_year_as_paid"] = perShare(FinancialsView.dividendGroups(FinancialsView.asPaid(divs, splits: splits), annual: true))
            out["splits"] = splits.map { sp -> [String: Any] in ["date": iso(sp.date), "ratio": sp.ratio] }
            out["statements"] = f.statements.mapValues { rows in rows.map { r -> [String: Any] in ["date": iso(r.date), "value": r.value] } }
            return out
        })
        c.append(AppCommand(name: "get_estimates", summary: "Analyst consensus for the coming quarters and fiscal years: EPS (avg/high/low, analysts) and revenue, with the sources used (Yahoo for the next 2 quarters and years with revenue, Nasdaq for EPS further out).",
                   params: [.opt("symbol", .string, "Defaults to the chart's symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            let f = try await FinancialsProvider.shared.load(sym)
            func period(_ p: FinPeriod, annual: Bool) -> [String: Any] {
                ["period": periodLabel(p.end, annual: annual), "period_end": iso(p.end),
                 "eps": num(p.epsEst?.avg), "eps_high": num(p.epsEst?.high), "eps_low": num(p.epsEst?.low), "analysts": p.epsEst?.count ?? NSNull(),
                 "revenue": num(p.revEst?.avg), "revenue_high": num(p.revEst?.high), "revenue_low": num(p.revEst?.low)]
            }
            return ["symbol": sym, "sources": f.estimateSources,
                    "quarters": f.quarterly.filter(\.isEstimate).map { period($0, annual: false) },
                    "years": f.annual.filter(\.isEstimate).map { period($0, annual: true) }]
        })
        c.append(AppCommand(name: "get_futures_curve", summary: "Futures curve: every listed contract's price, with the curve 1 week, 1/3 months and 1 year ago.",
                   params: [.opt("symbol", .string, "e.g. CL1!, USOIL, GC1!, ES1!; defaults to the chart's symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            guard let spec = CurveSpec.of(sym) else { throw ControlError("No futures curve for \(sym)") }
            let cs = await CurveProvider.shared.load(spec)
            let model = CurveModel.make(cs, shown: [], now: Date())
            let shape = CurveStructure(cs.map(\.last))
            return ["name": spec.name, "root": spec.root,
                    "structure": ["label": shape.label, "steps_up": shape.up, "steps_down": shape.down, "steps_flat": shape.flat,
                                  "method": "Adjacent spreads over the first 12 contracts; flat within ±0.1% of price; contango/backwardation when ≥75% of non-flat steps agree, flat when ≥75% of steps are flat, else mixed"],
                    "contracts": cs.indices.map { (i: Int) -> [String: Any] in
                var r: [String: Any] = ["symbol": cs[i].symbol, "month": model.labels[i], "last": cs[i].last]
                for (k, o) in FuturesCurveView.Overlay.allCases.enumerated() { r["close_" + o.rawValue] = num(model.past[k][i]) }
                return r
            }]
        })
        c.append(AppCommand(name: "screenshot", summary: "PNG of the app window (chart, indicators, watchlist), or of the open panel (options, financials, curve).", mutates: false) { (_: Store, _: CommandArgs) async throws -> Any in
            guard let png = windowPNG() else { throw ControlError("No window to capture") }
            return ["image_png_base64": png.base64EncodedString()]
        })
        c.append(AppCommand(name: "list_indicator_types", summary: "Every indicator in the library with its parameters and defaults.", mutates: false) { (_: Store, _: CommandArgs) async throws -> Any in
            StudyKind.allCases.map { ["name": $0.rawValue, "short": $0.short, "pane": $0.overlay ? "price" : "below",
                                      "params": $0.params.map { ["name": $0.0, "default": $0.1] }] }
        })
        c.append(AppCommand(name: "list_chart_types", summary: "Chart types and drawing tools available.", mutates: false) { (_: Store, _: CommandArgs) async throws -> Any in
            ["chart_types": ChartType.allCases.map(\.rawValue), "drawing_tools": DrawingTool.allCases.map(\.rawValue),
             "timeframes": Interval.allCases.map(\.rawValue)]
        })

        // Chart
        c.append(AppCommand(name: "set_symbol", summary: "Open a symbol or formula on the chart (e.g. AAPL, COINBASE:BTCUSD, CRYPTOCAP:BTC.D, 'NVDA/AMD').",
                   params: [.req("symbol", .string, "Symbol or formula")]) { (s: Store, a: CommandArgs) async throws -> Any in
            s.selectedSymbol = try a.string("symbol").trimmingCharacters(in: .whitespaces); return "ok"
        })
        c.append(AppCommand(name: "set_timeframe", summary: "Chart timeframe.",
                   params: [.req("timeframe", .string, "One of the timeframes", choices: Interval.allCases.map(\.rawValue))]) { (s: Store, a: CommandArgs) async throws -> Any in
            let t = try a.string("timeframe")
            guard let i = parseInterval(t) else { throw ControlError("Unknown timeframe \(t)") }
            s.interval = i; return i.rawValue
        })
        c.append(AppCommand(name: "pan_chart", summary: "Scroll the live chart sideways: by a number of bars (positive shows older bars, and past the first bar leaves empty space on the left; negative leaves empty space after the latest bar), or back to the latest bar.",
                   params: [.opt("bars", .number, "Bars to scroll; positive = back in time"), .opt("latest", .boolean, "Back to the latest bar")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            s.panRequest = PanRequest(bars: a.double("bars") ?? 0, latest: a.bool("latest") == true)
            try? await Task.sleep(for: .milliseconds(150))
            return ["bars_hidden_right": s.panOffset, "bars": s.bars.count]
        })
        c.append(AppCommand(name: "get_price_scale", summary: "The price axis: auto-fit on or off, and with it off the saved stretch (range height relative to the auto-fitted range: 2 = twice the span, flatter candles; 0.5 = taller) and shift (middle moved by that fraction of the fitted span). Also each indicator pane's stretch.",
                   params: [.opt("chart", .integer, "Chart number in the window's grid (default: the active one)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let (cell, _) = try zoomTarget(s, a)
            let ps = s.priceScale(cell)
            return ["auto": s.autoScale, "stretch": ps?.stretch as Any? ?? NSNull(), "shift": ps?.shift as Any? ?? NSNull(),
                    "panes": s.studies.filter { !$0.kind.overlay }.map { ["id": $0.id.uuidString, "name": $0.title, "stretch": $0.paneScale ?? 1] }]
        })
        c.append(AppCommand(name: "set_price_scale", summary: "Stretch or squeeze the price axis, as dragging it does. auto: true fits prices again (like double-clicking the axis). stretch (0.05-20; >1 squeezes candles, <1 stretches them) and shift turn auto off. With indicator (an id from list_panes) it sets that pane's stretch instead (1 = fitted).",
                   params: [.opt("auto", .boolean, "Fit prices automatically"), .opt("stretch", .number, "Range height / fitted height"),
                            .opt("shift", .number, "Middle shift, fraction of the fitted height (up is positive)"),
                            .opt("indicator", .string, "Indicator pane id"),
                            .opt("chart", .integer, "Chart number (default: the active one)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let idS = a.optString("indicator") {
                guard let id = UUID(uuidString: idS), let i = s.studies.firstIndex(where: { $0.id == id && !$0.kind.overlay }) else { throw ControlError("No indicator pane \(idS)") }
                let k = a.bool("auto") == true ? nil : a.double("stretch").map { min(max($0, 0.05), 20) }
                s.studies[i].paneScale = k.flatMap { abs($0 - 1) < 0.001 ? nil : $0 }
                return ["id": idS, "stretch": s.studies[i].paneScale ?? 1]
            }
            let (cell, _) = try zoomTarget(s, a)
            if a.bool("auto") == true {
                s.setPriceScale(nil, cell: cell); s.autoScale = true
            } else if let k = a.double("stretch") {
                s.setPriceScale(PriceScale(stretch: k, shift: a.double("shift") ?? 0), cell: cell); s.autoScale = false
            } else { throw ControlError("Give auto: true, or a stretch") }
            s.priceScaleVersion += 1
            let ps = s.priceScale(cell)
            return ["auto": s.autoScale, "stretch": ps?.stretch as Any? ?? NSNull(), "shift": ps?.shift as Any? ?? NSNull()]
        })
        c.append(AppCommand(name: "get_zoom", summary: "Chart zoom as candle width (points per bar, anchored to the latest bar), saved per chart and the same on every timeframe. Null means the default (150 bars across on a Mac).",
                   params: [.opt("chart", .integer, "Chart number in the window's grid (default: the active one)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let (cell, _) = try zoomTarget(s, a)
            return ["candle_width": s.zoomWidth(cell) as Any? ?? NSNull(), "right_margin": s.rightMargin]
        })
        c.append(AppCommand(name: "set_zoom", summary: "Set the chart zoom as candle width in points per bar (0.2 to 80; 6 is about 150 bars on a wide chart). It holds when the timeframe changes. reset: back to the default.",
                   params: [.opt("width", .number, "Points per bar"), .opt("reset", .boolean, "Forget the saved zoom"),
                            .opt("right_margin", .integer, "Empty bars between the last candle and the price axis (0–50, default 6), on every chart"),
                            .opt("chart", .integer, "Chart number (default: the active one)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let (cell, _) = try zoomTarget(s, a)
            if let m = a.int("right_margin") {
                s.rightMargin = m
                s.panRequest = PanRequest(bars: 0, latest: true)
                if a.double("width") == nil && a.bool("reset") != true { return ["candle_width": s.zoomWidth(cell) as Any? ?? NSNull(), "right_margin": s.rightMargin] }
            }
            if a.bool("reset") == true {
                s.zoomBars = s.zoomBars.filter { ($0.key.hasSuffix("|ps") || $0.key.hasSuffix("|pc")) || (!$0.key.hasPrefix("\(cell)|") && !$0.key.hasPrefix("*|")) }
                return ["candle_width": NSNull()]
            }
            guard let w = a.double("width"), w > 0 else { throw ControlError("width: points per bar, e.g. 6") }
            s.setZoomWidth(w, cell: cell)
            return ["candle_width": s.zoomWidth(cell) ?? w]
        })
        c.append(AppCommand(name: "set_chart_type", summary: "Chart type (candles, Heikin-Ashi, line, area…).",
                   params: [.req("type", .string, "Chart type", choices: ChartType.allCases.map(\.rawValue))]) { (s: Store, a: CommandArgs) async throws -> Any in
            let t = try a.string("type")
            guard let c = ChartType.allCases.first(where: { $0.rawValue.lowercased() == t.lowercased() }) else { throw ControlError("Unknown chart type \(t)") }
            s.chartStyle.type = c; return c.rawValue
        })
        c.append(AppCommand(name: "set_chart_style", summary: "Candle/line colors and sizes. Pass only the fields to change; 'reset': true restores defaults.",
                   params: [.opt("style", .object, "Fields of chart_style from get_state, e.g. {\"upBody\":\"#26A69A\",\"thickness\":0.6}"),
                            .opt("reset", .boolean, "Back to the default style (keeps the chart type)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("reset") == true { let t = s.chartStyle.type; s.chartStyle = Defaults.chartStyle; s.chartStyle.type = t }
            if let o = a.object("style") {
                var cur = (json(s.chartStyle) as? [String: Any]) ?? [:]
                for (k, v) in o { cur[k] = v }
                let d = try JSONSerialization.data(withJSONObject: cur)
                s.chartStyle = try JSONDecoder().decode(ChartStyle.self, from: d)
            }
            return json(s.chartStyle)
        })
        c.append(AppCommand(name: "set_toggles", summary: "Scale and session switches; pass only those to change.",
                   params: [.opt("log", .boolean, "Log scale"), .opt("percent", .boolean, "Percent scale"), .opt("invert", .boolean, "Inverted scale"),
                            .opt("auto", .boolean, "Auto-fit the price scale"), .opt("eth", .boolean, "Show extended hours (US stocks)"),
                            .opt("locked", .boolean, "Lock drawings")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let v = a.bool("log") { s.logScale = v }; if let v = a.bool("percent") { s.percentScale = v }
            if let v = a.bool("invert") { s.inverted = v }; if let v = a.bool("auto") { s.autoScale = v }
            if let v = a.bool("eth") { s.extendedHours = v }; if let v = a.bool("locked") { s.locked = v }
            return state(s)["toggles"]!
        })
        c.append(AppCommand(name: "set_visibility", summary: "Show or hide a series: 'volume', 'ma' (all moving averages), 'ma:<id>', 'st:<indicator id>', 'cmp:<symbol>'.",
                   params: [.req("key", .string, "Series key"), .req("visible", .boolean, "Show (true) or hide (false)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let k = try a.string("key"), v = a.bool("visible") ?? true
            if s.hiddenSeries.contains(k) == v { s.toggleHidden(k) }
            return ["key": k, "visible": v]
        })

        // Indicators
        c.append(AppCommand(name: "add_indicator", summary: "Add an indicator from the library (see list_indicator_types). Returns its id.",
                   params: [.req("name", .string, "e.g. 'RSI', 'Bollinger Bands', 'VWAP', 'MACD'"),
                            .opt("params", .object, "Parameter values by name, e.g. {\"Length\": 7}"), .opt("color", .string, "Hex color")] + profileParams + PortfolioCommands.netVolumeParams) { (s: Store, a: CommandArgs) async throws -> Any in
            let n = try a.string("name")
            guard let k = studyKind(n) else { throw ControlError("No indicator called \(n)") }
            var st = s.newStudy(k)
            if let p = a.object("params") {
                for (i, d) in k.params.enumerated() { if let v = (p[d.0] as? NSNumber)?.doubleValue ?? (p[d.0.lowercased()] as? NSNumber)?.doubleValue { st.params[i] = v } }
            }
            if let c = a.optString("color") { st.colorHex = c }
            try st.applyProfileArgs(a)
            try st.applyVWAPArgs(a)
            if k == .netVolume { st.nv = try PortfolioCommands.netVolumeOptions(a, base: st.netVolumeOptions) }
            s.studies.append(st)
            return st.info
        })
        c.append(AppCommand(name: "update_indicator", summary: "Change an indicator's parameters, color or visibility.",
                   params: [.req("id", .string, "Indicator id (or its name)"), .opt("params", .object, "Parameter values by name"),
                            .opt("color", .string, "Hex color"), .opt("visible", .boolean, "Show or hide"),
                            .opt("reset", .string, "Back to 'mine' (your saved default for this indicator, else shipped) or 'shipped' (also forgets your saved default)", choices: ["mine", "shipped"]),
                            .opt("source", .string, "Price source, for indicators that take one", choices: PriceSource.allCases.map(\.rawValue)),
                            .opt("ma_type", .string, "Moving average it's built on (Bollinger, envelope, Keltner, MACD)", choices: MovingAverage.Kind.allCases.map(\.rawValue)),
                            .opt("offset", .integer, "Bars to shift the lines (overlays such as Bollinger, Keltner, Donchian, the averages)"),
                            .opt("precision", .string, "Decimals in the legend and axis: 0–8 or 'auto'"),
                            .opt("lines", .object, "Per output line, by name: {color, width, dashed, visible}"),
                            .opt("levels", .array, "Guide levels, e.g. [20, 50, 80]", items: .number),
                            .opt("show_levels", .boolean, "Show the guide levels"), .opt("level_fill", .boolean, "Shade between the outer levels"),
                            .opt("save_as_default", .boolean, "Save this indicator's settings as your default for new ones")] + profileParams + PortfolioCommands.netVolumeParams) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try study(s, a)
            var st = s.studies[i]
            if let r = a.optString("reset") ?? (a.bool("reset") == true ? "mine" : nil) {
                if r == "shipped" { IndicatorDefaults.clear(st.kind) }
                let old = st; st = s.newStudy(st.kind); st.id = old.id; st.paneHeight = old.paneHeight; st.abovePrice = old.abovePrice
            }
            if let p = a.object("params") {
                for (k, d) in st.kind.params.enumerated() { if let v = (p[d.0] as? NSNumber)?.doubleValue { while st.params.count <= k { st.params.append(st.kind.params[st.params.count].1) }; st.params[k] = v } }
            }
            if let c = a.optString("color") { st.colorHex = c }
            try st.applyProfileArgs(a)
            try st.applyVWAPArgs(a)
            try st.applyStyleArgs(a)
            if st.kind == .netVolume { st.nv = try PortfolioCommands.netVolumeOptions(a, base: st.netVolumeOptions) }
            s.studies[i] = st
            if a.bool("save_as_default") == true { IndicatorDefaults.save(st) }
            if let v = a.bool("visible"), s.hiddenSeries.contains("st:\(st.id)") == v { s.toggleHidden("st:\(st.id)") }
            return st.info
        })
        c.append(AppCommand(name: "get_volume_profile", summary: "Rows, POC, value area high / low of a volume profile indicator on the chart. Fixed period: the latest profiles; visible range: the bars between from and to (default: the last 150 bars).",
                   params: [.req("id", .string, "Volume profile indicator id or name"), .opt("count", .integer, "Fixed period: how many of the latest profiles (default 1)"),
                            .opt("from", .string, "Visible range: ISO date"), .opt("to", .string, "Visible range: ISO date"),
                            .opt("rows", .boolean, "Include every row's up / down volume (default true)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let st = s.studies[try study(s, a)]
            guard st.kind == .vpFixed || st.kind == .vpVisible else { throw ControlError("\(st.kind.rawValue) is not a volume profile") }
            let bars = s.bars, iv = s.interval, sym = s.barsSymbol ?? ""
            guard !bars.isEmpty else { throw ControlError("No bars on the chart yet") }
            let utc = SymbolMap.cryptoProduct(sym) != nil
            func date(_ k: String) -> Date? { a.optString(k).flatMap { ISO8601DateFormatter().date(from: $0) ?? { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.date(from: $0) }($0) } }
            let srcPeriod = st.kind == .vpFixed ? st.profilePeriod(chart: iv) : (VolumeProfile.periods.last { VolumeProfile.span($0) <= VolumeProfile.span(iv) * 150 } ?? .d1)
            let srcIv = VolumeProfile.source(period: srcPeriod, chart: iv)
            let fine = srcIv == nil ? nil : try? await BarCache.shared.bars(sym, srcIv!, maxAge: 300, provider: s.dataProvider)
            var profiles: [VPProfile] = []
            if st.kind == .vpFixed {
                profiles = Array(VolumeProfile.fixed(chart: bars, fine: fine, chartInterval: iv, period: st.profilePeriod(chart: iv),
                                                     rows: st.n(0), valueArea: st.p(1), utc: utc).suffix(max(1, a.int("count") ?? 1)))
            } else {
                let from = date("from") ?? bars[max(0, bars.count - 150)].time, to = date("to")
                let src: [Bar] = fine.flatMap { f in f.first.map { $0.time <= from } == true ? f : nil } ?? bars
                if let p = VolumeProfile.build(ArraySlice(src), rows: st.n(0), valueArea: st.p(1), from: from, to: to) { profiles = [p] }
            }
            let iso = ISO8601DateFormatter()
            return ["source": srcIv.map { fine == nil ? "chart bars (\($0.rawValue) not available)" : "\($0.rawValue) bars" } ?? "chart bars (\(iv.rawValue))",
                    "profiles": profiles.map { p -> [String: Any] in
                        var d: [String: Any] = ["start": iso.string(from: p.start), "end": iso.string(from: p.end), "poc": p.pocPrice,
                                                "value_area_high": p.vah, "value_area_low": p.val, "total_volume": p.total]
                        if a.bool("rows") != false {
                            d["rows"] = p.rows.enumerated().map { k, r in ["low": p.price(row: Double(k)), "high": p.price(row: Double(k + 1)), "up": r.up, "down": r.down] }
                        }
                        return d
                    }]
        })
        c.append(AppCommand(name: "remove_indicator", summary: "Remove an indicator (by id or name). 'all': true removes every indicator.",
                   params: [.opt("id", .string, "Indicator id or name"), .opt("all", .boolean, "Remove all")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("all") == true { s.studies = []; return "removed all" }
            let i = try study(s, a); s.removeStudy(s.studies[i].id); return "removed"
        })
        c.append(AppCommand(name: "move_indicator_pane", summary: "Move an indicator's pane up or down, or set its height in points.",
                   params: [.req("id", .string, "Indicator id or name"), .opt("direction", .string, "up or down", choices: ["up", "down"]),
                            .opt("height", .number, "Pane height in points (40–600)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try study(s, a), id = s.studies[i].id
            if let d = a.optString("direction") { s.movePane(id, by: d == "up" ? -1 : 1) }
            if let h = a.double("height") { s.setPaneHeight(id, min(max(h, 40), 600)) }
            return paneList(s)
        })
        c.append(AppCommand(name: "list_themes", summary: "Chart themes: one palette for the chart, volume, moving averages, every indicator, drawings and volume profiles.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            ChartTheme.families.map { f in
                ["family": f.id, "name": f.name, "light": f.light.id, "dark": f.dark.id,
                 "picked_light": s.lightTheme == f.light.id, "picked_dark": s.darkTheme == f.dark.id,
                 "showing": s.chartTheme == f.light.id || s.chartTheme == f.dark.id, "custom": f.isCustom] as [String: Any]
            }
        })
        let colorKeysDoc = "Color keys: " + CustomTheme.colorKeys.map(\.key).joined(separator: ", ") + ", ma1…ma8, series1…series15. Values are hex (#RRGGBB)."
        func themeInfo(_ t: CustomTheme) -> [String: Any] {
            ["id": t.id, "name": t.name, "light": CustomTheme.colors(of: t.light), "dark": CustomTheme.colors(of: t.dark),
             "monospaced": t.light.monospaced]
        }
        func customTheme(_ a: CommandArgs) throws -> CustomTheme {
            let k = try a.string("theme")
            guard let t = CustomThemes.shared.theme(k) else { throw ControlError("No custom theme \(k); list_themes shows them (custom: true)") }
            return t
        }
        c.append(AppCommand(name: "create_theme", summary: "Make a custom theme (light and dark variants) from a built-in or custom family, optionally with colors set, and pick it. " + colorKeysDoc,
                   params: [.opt("name", .string, "Name (default: My theme)"),
                            .opt("from", .string, "Family to start from (default: the current one)"),
                            .opt("light", .object, "Colors for the light variant, {key: hex}"),
                            .opt("dark", .object, "Colors for the dark variant, {key: hex}")]) { (s: Store, a: CommandArgs) async throws -> Any in
            var t = s.createCustomTheme(name: a.optString("name") ?? "My theme", from: a.optString("from"))
            var unknown = CustomTheme.apply((a.object("light") as? [String: String]) ?? [:], to: &t.light)
            unknown += CustomTheme.apply((a.object("dark") as? [String: String]) ?? [:], to: &t.dark)
            CustomThemes.shared.update(t)
            var out = themeInfo(CustomThemes.shared.theme(t.id) ?? t)
            if !unknown.isEmpty { out["ignored"] = unknown }
            return out
        })
        c.append(AppCommand(name: "get_theme", summary: "A custom theme's colors (light and dark). " + colorKeysDoc,
                   params: [.req("theme", .string, "Custom theme id or name")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            themeInfo(try customTheme(a))
        })
        c.append(AppCommand(name: "update_theme", summary: "Change a custom theme: rename it, set colors in either variant, monospaced labels. Charts using it update at once. " + colorKeysDoc,
                   params: [.req("theme", .string, "Custom theme id or name"), .opt("name", .string, "New name"),
                            .opt("light", .object, "Colors for the light variant, {key: hex}"),
                            .opt("dark", .object, "Colors for the dark variant, {key: hex}"),
                            .opt("monospaced", .boolean, "Monospaced numbers and labels")]) { (s: Store, a: CommandArgs) async throws -> Any in
            var t = try customTheme(a)
            if let n = a.optString("name"), !n.isEmpty { t.name = n }
            var unknown = CustomTheme.apply((a.object("light") as? [String: String]) ?? [:], to: &t.light)
            unknown += CustomTheme.apply((a.object("dark") as? [String: String]) ?? [:], to: &t.dark)
            if let m = a.bool("monospaced") { t.light.monospaced = m; t.dark.monospaced = m }
            CustomThemes.shared.update(t)
            var out = themeInfo(CustomThemes.shared.theme(t.id) ?? t)
            if !unknown.isEmpty { out["ignored"] = unknown }
            return out
        })
        c.append(AppCommand(name: "delete_theme", summary: "Delete a custom theme; charts using it go back to Paper.",
                   params: [.req("theme", .string, "Custom theme id or name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let t = try customTheme(a)
            s.deleteCustomTheme(t.id)
            return CustomThemes.shared.families.map(\.name)
        })
        c.append(AppCommand(name: "export_theme", summary: "A custom theme as JSON text, the same as the editor's Export… file (import_theme reads it back).",
                   params: [.req("theme", .string, "Custom theme id or name")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            String(decoding: CustomThemes.shared.export(try customTheme(a)), as: UTF8.self)
        })
        c.append(AppCommand(name: "import_theme", summary: "Add a theme from exported JSON ({name, light: {key: hex}, dark: {key: hex}}); missing colors come from Paper. Picks it.",
                   params: [.req("json", .string, "The theme's JSON text")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let t = try CustomThemes.shared.importTheme(Data(try a.string("json").utf8))
            s.pickFamily(t.id)
            return themeInfo(t)
        })
        c.append(AppCommand(name: "get_time_zone", summary: "Time zone of the chart's times (axis and crosshair, intraday): the setting (exchange, utc, local or a zone id), the zone it means for the current symbol, and recent picks.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            timeZoneInfo(s)
        })
        c.append(AppCommand(name: "set_time_zone", summary: "Set the chart's time zone: exchange (the symbol's exchange; crypto in UTC), utc, local (this Mac's) or any IANA zone id such as Europe/London. Daily and longer bars keep their session's date.",
                   params: [.opt("zone", .string, "exchange, utc, local or an IANA zone id (America/Chicago, Asia/Tokyo…)"),
                            .opt("show_local", .boolean, "Also show this device's zone in a second row on the time axis and crosshair (intraday; default on)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let v = a.bool("show_local") { s.showLocalTime = v }
            guard let raw = a.optString("zone") else { return timeZoneInfo(s) }
            let z = [ChartTimeZone.exchange, ChartTimeZone.utc, ChartTimeZone.local].first { $0 == raw.lowercased() }
                ?? TimeZone.knownTimeZoneIdentifiers.first { $0.lowercased() == raw.lowercased() } ?? (TimeZone(identifier: raw) != nil ? raw : nil)
            guard let z else { throw ControlError("Unknown time zone \(raw): use exchange, utc, local or an IANA id like Europe/London") }
            s.chartTimeZone = z
            ChartTimeZone.noteRecent(z)
            return timeZoneInfo(s)
        })
        c.append(AppCommand(name: "get_visual_order", summary: "What's drawn on the price chart, back to front: price, volume, moving averages, overlay indicators, compares, drawings.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            layerList(s)
        })
        c.append(AppCommand(name: "set_visual_order", summary: "Bring something on the price chart forward or send it back (front / forward / backward / back), set the whole order back to front, or reset to the shipped order.",
                   params: [.opt("item", .string, "price, volume, moving_averages, drawings, an indicator id or name, or a compare symbol"),
                            .opt("move", .string, "Where to move the item", choices: LayerMove.allCases.map(\.rawValue)),
                            .opt("order", .array, "Items back to front (those left out keep their place after them)", items: .string),
                            .opt("reset", .boolean, "Back to the shipped order")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("reset") == true { s.layerOrder = [] }
            if let o = a.array("order")?.compactMap({ $0 as? String }) {
                let keys = try o.map { try layerKey(s, $0) }
                s.layerOrder = Layers.resolve(keys, present: s.presentLayers, studies: s.studies)
            }
            if let item = a.optString("item") {
                guard let m = a.optString("move").flatMap(LayerMove.init(rawValue:)) else { throw ControlError("move: front, forward, backward or back") }
                let k = try layerKey(s, item)
                if !s.moveLayer(k, m) { throw ControlError("\(Layers.title(k, studies: s.studies)) is already at the \(m == .front || m == .forward ? "front" : "back")") }
            }
            return layerList(s)
        })
        c.append(AppCommand(name: "get_appearance", summary: "Light / dark: the mode (system = Match system, light, dark), the light and dark chart themes, whether the system is dark, and the theme showing.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            appearanceInfo(s)
        })
        c.append(AppCommand(name: "set_appearance", summary: "Set light / dark: mode system (follow the system's light and dark mode), light or dark; and the theme used in light mode and in dark mode.",
                   params: [.opt("mode", .string, "Match system, always light or always dark", choices: AppearanceMode.allCases.map(\.rawValue)),
                            .opt("light_theme", .string, "Theme for light mode (a light theme)", choices: ChartTheme.all.filter { !$0.dark }.map(\.id)),
                            .opt("dark_theme", .string, "Theme for dark mode (a dark theme)", choices: ChartTheme.all.filter(\.dark).map(\.id))]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let t = a.optString("light_theme") {
                guard let th = ChartTheme.named(t), !th.dark else { throw ControlError("\(t) isn't a light theme") }
                s.lightTheme = th.id
            }
            if let t = a.optString("dark_theme") {
                guard let th = ChartTheme.named(t), th.dark else { throw ControlError("\(t) isn't a dark theme") }
                s.darkTheme = th.id
            }
            if let m = a.optString("mode") {
                guard let v = AppearanceMode(rawValue: m) else { throw ControlError("Unknown mode \(m)") }
                s.appearance = v
            }
            return appearanceInfo(s)
        })
        c.append(AppCommand(name: "set_theme", summary: "Pick a chart theme family (8: each has a light and a dark variant, used by light / dark mode), or with variant only its light or dark one (a variant id such as paper-dark also works) to mix families (see set_appearance). Under always light / dark, a theme of the other kind switches the mode. Colors picked by hand stay; reset_colors puts every color back to the theme's.",
                   params: [.opt("theme", .string, "A family (both its light and dark variants), or one variant's id", choices: ChartTheme.families.map(\.id) + ChartTheme.all.map(\.id).filter { id in !ChartTheme.families.contains { $0.id == id } }),
                            .opt("variant", .string, "Only this variant of the family (light or dark)", choices: ["light", "dark"]),
                            .opt("reset_colors", .boolean, "Drop hand-picked candle, moving average and indicator colors")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let t = a.optString("theme") {
                if let v = a.optString("variant") {
                    guard let f = ChartTheme.family(t) else { throw ControlError("Unknown theme \(t)") }
                    s.pickTheme(v == "dark" ? f.dark.id : f.light.id)
                } else if let f = ChartTheme.families.first(where: { $0.id == t.lowercased() || $0.name.lowercased() == t.lowercased() }) {
                    s.pickFamily(f.id)
                } else if let th = ChartTheme.named(t) {
                    s.pickTheme(th.id)
                } else { throw ControlError("Unknown theme \(t)") }
            }
            if a.bool("reset_colors") == true { s.resetColorsToTheme() }
            return appearanceInfo(s)
        })
        c.append(AppCommand(name: "list_panes", summary: "The chart's panes top to bottom, the price chart included (id \"price\").", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            paneList(s)
        })
        c.append(AppCommand(name: "move_pane", summary: "Move a pane (an indicator id or name, or \"price\" for the price chart) to a position in the stack, 0 = top, or one step up/down.",
                   params: [.req("id", .string, "Indicator id or name, or price"), .opt("index", .integer, "New position, 0 = top"),
                            .opt("direction", .string, "up or down", choices: ["up", "down"])]) { (s: Store, a: CommandArgs) async throws -> Any in
            let key = try a.string("id")
            let id: UUID? = key.lowercased() == "price" ? nil : s.studies[try study(s, a)].id
            if let d = a.optString("direction") { s.movePane(id, by: d == "up" ? -1 : 1) }
            if let to = a.int("index") {
                var stack = Store.paneStack(s.studies)
                if let from = stack.firstIndex(of: id) {
                    stack.remove(at: from); stack.insert(id, at: min(max(to, 0), stack.count)); s.setPaneStack(stack)
                }
            }
            return paneList(s)
        })
        c.append(AppCommand(name: "set_moving_averages", summary: "Replace the moving averages: list of {kind: \(MovingAverage.Kind.allCases.map(\.rawValue).joined(separator: "|")), length, color, source (close, open, high, low, hl2, hlc3, ohlc4), offset (bars, + right), width (pt), dashed, visible}. Empty list removes all. 'reset': 'mine' (your saved set, else shipped) or 'shipped'. 'save_as_default' saves the resulting set as yours for new charts.",
                   params: [.opt("averages", .array, "Moving averages", items: .object),
                            .opt("reset", .string, "Back to your saved set ('mine') or the shipped one ('shipped', also forgets yours)", choices: ["mine", "shipped"]),
                            .opt("save_as_default", .boolean, "Save the set as your default")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let r = a.optString("reset") ?? (a.bool("reset") == true ? "shipped" : nil) {
                if r == "shipped" { IndicatorDefaults.clearAverages(); s.movingAverages = Defaults.movingAverages }
                else { s.movingAverages = IndicatorDefaults.startingAverages }
            } else if let list = a.array("averages") as? [[String: Any]] {
                var hide: [UUID] = [], show: [UUID] = []
                s.movingAverages = try list.map { m in
                    guard let l = (m["length"] as? NSNumber)?.intValue else { throw ControlError("Each average needs a length") }
                    let ks = (m["kind"] as? String)?.uppercased() ?? "EMA"
                    guard let k = MovingAverage.Kind(rawValue: ks) else { throw ControlError("kind: \(MovingAverage.Kind.allCases.map(\.rawValue).joined(separator: ", "))") }
                    var ma = MovingAverage(kind: k, length: l, colorHex: (m["color"] as? String) ?? "#2962FF")
                    if let src = m["source"] as? String {
                        guard let p = PriceSource(rawValue: src.lowercased()) else { throw ControlError("source: \(PriceSource.allCases.map(\.rawValue).joined(separator: ", "))") }
                        ma.source = p == .close ? nil : p
                    }
                    ma.offset = (m["offset"] as? NSNumber)?.intValue
                    ma.width = (m["width"] as? NSNumber)?.doubleValue
                    ma.dashed = (m["dashed"] as? Bool) == true ? true : nil
                    if let v = m["visible"] as? Bool { if v { show.append(ma.id) } else { hide.append(ma.id) } }
                    return ma.validated
                }
                for id in hide where !s.hiddenSeries.contains("ma:\(id)") { s.toggleHidden("ma:\(id)") }
                _ = show
            }
            if a.bool("save_as_default") == true { IndicatorDefaults.saveAverages(s.movingAverages) }
            return state(s)["moving_averages"]!
        })

        // Compares
        c.append(AppCommand(name: "add_compare", summary: "Overlay another symbol for comparison (switches to % scale).",
                   params: [.req("symbol", .string, "Symbol")]) { (s: Store, a: CommandArgs) async throws -> Any in s.addCompare(try a.string("symbol")); return s.compareSymbols })
        c.append(AppCommand(name: "remove_compare", summary: "Remove a compare symbol, or all with 'all': true.",
                   params: [.opt("symbol", .string, "Symbol"), .opt("all", .boolean, "Remove all")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("all") == true { s.compareSymbols = []; s.compareBars = [:] }
            else { let x = try a.string("symbol").uppercased(); s.compareSymbols.removeAll { $0 == x }; s.compareBars[x] = nil }
            return s.compareSymbols
        })

        // Drawings
        c.append(AppCommand(name: "list_drawings", summary: "Drawings on a symbol's chart.", params: [.opt("symbol", .string, "Defaults to the chart's symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            (s.drawings[a.optString("symbol") ?? s.selectedSymbol ?? ""] ?? []).map { (d: Drawing) -> [String: Any] in
                let lo = min(d.a.time, d.b.time), hi = max(d.a.time, d.b.time)
                let pts: [ChartPoint] = [d.a, d.b] + (d.c.map { [$0] } ?? [])
                var out: [String: Any] = ["id": d.id.uuidString, "tool": d.tool.rawValue, "color": d.colorHex]
                out["points"] = pts.map { ["time": iso($0.time), "price": $0.price] as [String: Any] }
                if d.tool == .priceRange {
                    // Date & price range: what its label shows.
                    let secs = d.b.time.timeIntervalSince(d.a.time)
                    var m: [String: Any] = ["change": d.b.price - d.a.price, "change_pct": (d.b.price / d.a.price - 1) * 100]
                    m["bars"] = s.bars.filter { $0.time > lo && $0.time <= hi }.count
                    m["elapsed"] = Elapsed.format(secs, intraday: s.interval.isIntraday)
                    m["elapsed_seconds"] = abs(secs)
                    out["measure"] = m
                }
                return out
            }
        })
        c.append(AppCommand(name: "add_drawing", summary: "Draw on the chart. Points are {time (ISO 8601 or unix seconds), price}: 1 point for horizontal/vertical lines and horizontal rays, 3 for a parallel channel (third sets the width) or position (third is the stop), 2 otherwise.",
                   params: [.req("tool", .string, "Drawing tool", choices: DrawingTool.allCases.map(\.rawValue)),
                            .req("points", .array, "Points", items: .object), .opt("color", .string, "Hex color")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let t = try a.string("tool")
            guard let tool = DrawingTool.allCases.first(where: { $0.rawValue.lowercased() == t.lowercased() }) else { throw ControlError("Unknown tool \(t)") }
            let pts: [ChartPoint] = ((a.array("points") as? [[String: Any]]) ?? []).compactMap { p in
                guard let price = (p["price"] as? NSNumber)?.doubleValue else { return nil }
                return ChartPoint(time: parseDate(p["time"]) ?? s.bars.last?.time ?? Date(), price: price)
            }
            guard let first = pts.first else { throw ControlError("Need at least one point with a price") }
            let d = Drawing(tool: tool, a: first, b: pts.count > 1 ? pts[1] : first, c: pts.count > 2 ? pts[2] : nil,
                            colorHex: a.optString("color") ?? "#2962FF")
            s.addDrawing(d)
            return ["id": d.id.uuidString]
        })
        c.append(AppCommand(name: "remove_drawing", summary: "Remove a drawing by id, or all drawings on the chart with 'all': true.",
                   params: [.opt("id", .string, "Drawing id"), .opt("all", .boolean, "Clear the chart's drawings")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("all") == true { if let sym = s.selectedSymbol { s.drawings[sym] = [] }; return "cleared" }
            guard let id = UUID(uuidString: try a.string("id")) else { throw ControlError("Bad id") }
            s.removeDrawing(id); return "removed"
        })

        // Layouts
        c.append(AppCommand(name: "list_layouts", summary: "Saved layouts.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            s.allLayouts.map { ["name": $0.name, "current": $0.id == s.currentLayoutID, "timeframe": $0.interval.rawValue,
                                "chart_type": $0.chartStyle.type.rawValue, "indicators": $0.studies.map(\.kind.short), "symbol": $0.symbol ?? NSNull()] }
        })
        c.append(AppCommand(name: "load_layout", summary: "Switch to a saved layout.", params: [.req("name", .string, "Layout name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            s.applyLayout(try layout(s, try a.string("name"))); return s.currentLayout.name
        })
        c.append(AppCommand(name: "save_layout", summary: "Save the current chart setup: with 'name', as a new layout (or overwrite that name); without, update the current layout.",
                   params: [.opt("name", .string, "Layout name"), .opt("include_symbol", .boolean, "Also save the symbol and compares")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let b = a.bool("include_symbol") { s.layoutIncludesSymbol = b }
            if let n = a.optString("name") {
                if let l = s.layouts.first(where: { $0.name.lowercased() == n.lowercased() }) { s.currentLayoutID = l.id; s.saveCurrentLayout() }
                else { s.saveLayoutAs(n) }
            } else {
                guard s.currentLayoutID != ChartLayout.defaultID else { throw ControlError("The built-in Default can't be overwritten; pass a name") }
                s.saveCurrentLayout()
            }
            return s.currentLayout.name
        })
        c.append(AppCommand(name: "rename_layout", summary: "Rename a saved layout.", params: [.req("name", .string, "Current name"), .req("new_name", .string, "New name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let l = try layout(s, try a.string("name"))
            guard l.id != ChartLayout.defaultID else { throw ControlError("The built-in Default can't be renamed") }
            s.renameLayout(l.id, to: try a.string("new_name")); return "renamed"
        })
        c.append(AppCommand(name: "delete_layout", summary: "Delete a saved layout.", params: [.req("name", .string, "Layout name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let l = try layout(s, try a.string("name"))
            guard l.id != ChartLayout.defaultID else { throw ControlError("The built-in Default can't be deleted") }
            s.deleteLayout(l.id); return "deleted"
        })

        // Watchlists
        c.append(AppCommand(name: "list_watchlists", summary: "All watchlists with their sections and symbols.", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            s.watchlists.map(listInfo)
        })
        c.append(AppCommand(name: "select_watchlist", summary: "Show a watchlist.", params: [.req("list", .string, "Watchlist name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a); s.selectedListID = s.watchlists[i].id; return s.watchlists[i].name
        })
        c.append(AppCommand(name: "create_watchlist", summary: "New watchlist, empty or with symbols (\"###NAME\" starts a section).",
                            params: [.req("name", .string, "Name"), .opt("symbols", .array, "Symbols to start with", items: .string)]) { (s: Store, a: CommandArgs) async throws -> Any in
            s.addList(try a.string("name"))
            let syms = (a.raw["symbols"] as? [Any] ?? []).compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            if !syms.isEmpty, let i = s.watchlists.indices.last {
                s.watchlists[i].symbols = syms.map { $0.hasPrefix("###") ? $0 : $0.uppercased() }
            }
            return s.watchlists.map(\.name)
        })
        c.append(AppCommand(name: "rename_watchlist", summary: "Rename a watchlist.", params: [.req("list", .string, "Current name"), .req("new_name", .string, "New name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a); s.renameList(s.watchlists[i].id, to: try a.string("new_name")); return s.watchlists.map(\.name)
        })
        c.append(AppCommand(name: "delete_watchlist", summary: "Delete a watchlist (not the last one).", params: [.req("list", .string, "Name")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a)
            guard s.watchlists.count > 1 else { throw ControlError("Can't delete the only watchlist") }
            s.deleteList(s.watchlists[i].id); return s.watchlists.map(\.name)
        })
        c.append(AppCommand(name: "move_watchlist", summary: "Move a watchlist's tab left or right.",
                   params: [.req("list", .string, "Name"), .req("direction", .string, "left or right", choices: ["left", "right"])]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a); s.moveList(s.watchlists[i].id, by: try a.string("direction") == "left" ? -1 : 1); return s.watchlists.map(\.name)
        })
        c.append(AppCommand(name: "watchlist_add", summary: "Add a symbol to a watchlist, optionally into a section.",
                   params: [.req("symbol", .string, "Symbol or formula"), .opt("section", .string, "Section name"), .opt("after", .string, "Put it right below this symbol instead"),
                            .opt("list", .string, "Watchlist (default: the one shown)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a), sym = try a.string("symbol").uppercased().replacingOccurrences(of: " ", with: "")
            guard !s.watchlists[i].symbols.contains(sym) else { return "already there" }
            if let after = a.optString("after")?.uppercased(), let k = s.watchlists[i].symbols.firstIndex(of: after) {
                s.watchlists[i].symbols.insert(sym, at: k + 1)
            } else {
                s.watchlists[i].add(sym, toSection: a.optString("section"))
            }
            Task { await s.refreshQuotes() }
            return listInfo(s.watchlists[i])
        })
        c.append(AppCommand(name: "watchlist_remove", summary: "Remove a symbol from a watchlist.",
                   params: [.req("symbol", .string, "Symbol"), .opt("list", .string, "Watchlist")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a), sym = try a.string("symbol").uppercased()
            s.watchlists[i].symbols.removeAll { $0.uppercased() == sym }; return listInfo(s.watchlists[i])
        })
        c.append(AppCommand(name: "watchlist_move_symbol", summary: "Move a symbol to another section (or the end of the list without a section).",
                   params: [.req("symbol", .string, "Symbol"), .opt("section", .string, "Section name"), .opt("list", .string, "Watchlist")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a); s.watchlists[i].move(try a.string("symbol").uppercased(), toSection: a.optString("section")); return listInfo(s.watchlists[i])
        })
        c.append(AppCommand(name: "add_section", summary: "Add a section header to a watchlist, at the end or above a symbol.",
                   params: [.req("name", .string, "Section name"), .opt("before", .string, "Put it above this symbol"), .opt("list", .string, "Watchlist")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a); s.watchlists[i].addSection(try a.string("name"), before: a.optString("before")?.uppercased()); return listInfo(s.watchlists[i])
        })
        c.append(AppCommand(name: "rename_section", summary: "Rename a section.",
                   params: [.req("name", .string, "Section"), .req("new_name", .string, "New name"), .opt("list", .string, "Watchlist")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a); s.watchlists[i].renameSection(try a.string("name").uppercased(), to: try a.string("new_name")); return listInfo(s.watchlists[i])
        })
        c.append(AppCommand(name: "remove_section", summary: "Remove a section header (its symbols stay), or with 'with_symbols': true remove its symbols too.",
                   params: [.req("name", .string, "Section"), .opt("with_symbols", .boolean, "Also remove its symbols"), .opt("list", .string, "Watchlist")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let i = try list(s, a), n = try a.string("name").uppercased()
            if a.bool("with_symbols") == true { s.watchlists[i].deleteSectionAndTickers(n) } else { s.watchlists[i].removeSection(n) }
            return listInfo(s.watchlists[i])
        })
        c.append(AppCommand(name: "collapse_section", summary: "Collapse or expand a section in the shown watchlist.",
                   params: [.req("name", .string, "Section"), .req("collapsed", .boolean, "Collapsed")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let n = try a.string("name").uppercased()
            if s.isCollapsed(n) != (a.bool("collapsed") ?? true) { s.toggleCollapsed(n) }
            return "ok"
        })

        // Panels and settings
        c.append(AppCommand(name: "open_panel", summary: "Open a panel for the chart's symbol: financials, curve (futures curve), search, settings; or 'none' to close.",
                   params: [.req("panel", .string, "Panel", choices: ["financials", "curve", "options", "portfolio", "search", "settings", "none"]),
                            .opt("tab", .string, "Financials tab", choices: ["Overview", "Earnings", "Estimates", "Dividends", "Statements"]),
                            .opt("query", .string, "Search: text to put in the search field"),
                            .opt("symbol", .string, "Open it for this symbol (an open panel switches to it in place; the chart follows)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let p = try a.string("panel")
            if let sym = a.optString("symbol")?.uppercased(), !sym.isEmpty, s.selectedSymbol != sym { s.selectedSymbol = sym }
            if p == "search", let q = a.optString("query") { s.searchText = q.uppercased() }
            if let t = a.optString("tab") { LocalPrefs.shared.set(t, forKey: "fin.tab") }
            if p == "search" { s.showSearch = true } else if p == "settings" { s.settingsOpenRequest += 1 }
            s.panelRequest = PanelRequest(name: p)
            return p
        })
        c.append(AppCommand(name: "describe_symbol", summary: "What a symbol is: name, exchange, kind and, for futures, the contract month (ZC1! front month, ZC2! 2nd month, ZCZ6 Dec 2026).",
                   params: [.req("symbol", .string, "Symbol")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = try a.string("symbol")
            if SymbolNames.shared.describe(sym) == nil { _ = try? await s.dataProvider.quotes(symbols: [sym]) }   // fetches the name
            return describe(sym)
        })
        c.append(AppCommand(name: "show_event_card", summary: "Open the card of an earnings or dividend bubble on the active chart (it must be in view), or close it with hide.",
                   params: [.opt("date", .string, "Event date, YYYY-MM-DD (nearest bubble within a few days)"),
                            .opt("type", .string, "Event type", choices: ["earnings", "dividend", "next_earnings"]),
                            .opt("hide", .boolean, "Close the card")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if a.bool("hide") == true { s.eventCardRequest = EventCardRequest(date: Date(), kind: nil, hide: true); return "closed" }
            let kind: EventDetailView.Kind? = switch a.optString("type") { case "earnings": .earnings; case "dividend": .dividend; case "next_earnings": .upcoming; default: nil }
            var date = Date()
            if let d = a.optString("date") {
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone(identifier: "UTC")
                guard let p = f.date(from: d) else { throw ControlError("Date as YYYY-MM-DD") }
                date = p
            } else if kind != .upcoming { throw ControlError("Give a date (or type next_earnings)") }
            s.eventCardShown = nil
            s.eventCardRequest = EventCardRequest(date: date, kind: kind)
            try await Task.sleep(for: .milliseconds(300))
            return s.eventCardShown ?? "not found on screen"
        })
        c.append(AppCommand(name: "set_preferences", summary: "App preferences: flash prices on ticks, starred timeframes, futures names in the watchlist.",
                   params: [.opt("flash_ticks", .boolean, "Flash watchlist/top-bar prices green or red on each tick"),
                            .opt("favorite_timeframes", .array, "Timeframes shown in the top bar", items: .string),
                            .opt("show_futures_names", .boolean, "Name line under futures symbols in the watchlist"),
                            .opt("drawing_tools_folded", .boolean, "Fold the drawing-tools strip to one button"),
                            .opt("extended_hours_color", .string, "Pre/post-market and overnight shading color as hex, or 'theme' for the theme's warm gray"),
                            .opt("extended_hours_opacity", .number, "Extended-hours shading opacity in percent (0–40; overnight is 1.5× this)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            if let v = a.optString("extended_hours_color") { s.extHoursColor = v == "theme" ? "" : v }
            if let v = a.double("extended_hours_opacity") { s.extHoursOpacity = min(max(v, 0), 40) }
            if let v = a.bool("show_futures_names") { s.showFuturesNames = v }
            if let v = a.bool("drawing_tools_folded") { s.toolRailCollapsed = v }
            if let v = a.bool("flash_ticks") { LocalPrefs.shared.set(v, forKey: "flashTicks") }
            if let f = a.array("favorite_timeframes") as? [String] {
                s.favoriteIntervals = f.compactMap(parseInterval)
                LocalPrefs.shared.set(s.favoriteIntervals.map(\.rawValue), forKey: "tf.favorites")
            }
            return ["flash_ticks": LocalPrefs.shared.bool("flashTicks"), "favorite_timeframes": s.favoriteIntervals.map(\.rawValue),
                    "extended_hours_color": s.extHoursColor.isEmpty ? "theme" : s.extHoursColor, "extended_hours_opacity": s.extHoursOpacity]
        })
        c.append(AppCommand(name: "reset_to_defaults", summary: "Reset chart options, indicators, moving averages, timeframe and preferences to the shipped defaults (watchlists, drawings and layouts are kept).") { (s: Store, _: CommandArgs) async throws -> Any in
            s.resetToDefaults(); return "reset"
        })
        c.append(AppCommand(name: "undo", summary: "Undo the last change made by an AI agent.") { (s: Store, _: CommandArgs) async throws -> Any in
            guard s.undoAgentChange() else { throw ControlError("Nothing to undo") }
            return "undone"
        })
        OptionsCommands.add(&c)
        PortfolioCommands.add(&c)
        SettingsCommands.add(&c)
        c.append(AppCommand(name: "set_magnet_mode", summary: "Magnet mode for drawing: points snap to the nearest high, low, open or close of the bar (on the Mac, holding ⌘ flips it while held).",
                            params: [.req("on", .boolean, "On or off")]) { (s: Store, a: CommandArgs) async throws -> Any in
            MagnetState.shared.mode = a.bool("on") ?? false
            return ["magnet_mode": MagnetState.shared.mode]
        })
        c.append(AppCommand(name: "undo_edit", summary: "Undo the last change made in the app (by the person or an agent): watchlists, indicators, drawings, compares, moving averages, chart style. Same as ⌘Z.",
                            mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            guard s.canUndo else { throw ControlError("Nothing to undo") }
            s.undoUserChange()
            return ["can_undo": s.canUndo, "can_redo": s.canRedo]
        })
        c.append(AppCommand(name: "redo_edit", summary: "Redo the last undone change (⇧⌘Z).", mutates: false) { (s: Store, _: CommandArgs) async throws -> Any in
            guard s.canRedo else { throw ControlError("Nothing to redo") }
            s.redoUserChange()
            return ["can_undo": s.canUndo, "can_redo": s.canRedo]
        })
        c.append(AppCommand(name: "list_data_sources", summary: "Brokerage accounts used for stock, ETF and index data (Interactive Brokers, Schwab, E*TRADE, tastytrade, Tradier, Alpaca): their order, whether each is on and connected, what each offers, and for a symbol which source served its quotes, chart history and options (Yahoo when no broker did). Connecting a broker needs the person's own keys and sign-in, in Settings → Data Sources; it can't be done here.",
                            params: [.opt("symbol", .string, "Symbol (default: the chart's)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let hub = BrokerHub.shared, sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            let list: [[String: Any]] = hub.order.enumerated().map { i, b in
                ["broker": b.rawValue, "name": b.title, "position": i + 1, "on": !hub.disabled.contains(b), "status": hub.status(b).label,
                 "connected": hub.status(b).isConnected, "offers": b.capabilities.map(\.title).sorted(), "tested_with_live_account": b.testedLive,
                 "symbol_here": BrokerHub.brokerSymbol(sym, b) ?? NSNull()]
            }
            let used = hub.sources(sym)
            return ["sources": list, "symbol": sym,
                    "served": Dictionary(uniqueKeysWithValues: BrokerCapability.allCases.map { ($0.title, used[$0] ?? "Yahoo") }),
                    "fallback": "Yahoo"]
        })
        c.append(AppCommand(name: "set_data_sources", summary: "Change the order brokers are tried in, or switch one on or off. Not connected brokers are skipped.",
                            params: [.opt("order", .array, "Brokers first to last (ibkr, schwab, etrade, tastytrade, tradier, alpaca); missing ones go last", items: .string),
                                     .opt("on", .array, "Brokers to switch on", items: .string), .opt("off", .array, "Brokers to switch off", items: .string)]) { (_: Store, a: CommandArgs) async throws -> Any in
            let hub = BrokerHub.shared
            func ids(_ k: String) throws -> [BrokerID] {
                try ((a.array(k) as? [String]) ?? []).map { n in
                    guard let b = BrokerID(rawValue: n.lowercased().replacingOccurrences(of: "*", with: "")) else { throw ControlError("Unknown broker \(n): use ibkr, schwab, etrade, tastytrade, tradier or alpaca") }
                    return b
                }
            }
            let o = try ids("order")
            if !o.isEmpty { hub.order = o + BrokerID.allCases.filter { !o.contains($0) } }
            var d = hub.disabled
            for b in try ids("on") { d.remove(b) }
            for b in try ids("off") { d.insert(b) }
            if d != hub.disabled { hub.disabled = d }
            return ["order": hub.order.map(\.rawValue), "off": hub.disabled.map(\.rawValue).sorted()]
        })
        c.append(AppCommand(name: "disconnect_broker", summary: "Forget a broker's keys and sign-in on this device (deleted from the Keychain; reconnecting needs the person's keys again). Not undoable.",
                            params: [.req("broker", .string, "etrade, tastytrade, schwab, tradier or alpaca")], mutates: false) { (_: Store, a: CommandArgs) async throws -> Any in
            guard let b = BrokerID(rawValue: try a.string("broker").lowercased().replacingOccurrences(of: "*", with: "")) else { throw ControlError("Unknown broker") }
            BrokerHub.shared.disconnect(b)
            return ["broker": b.rawValue, "status": BrokerHub.shared.status(b).label]
        })
        c.append(AppCommand(name: "list_crypto_feeds", summary: "Every market a crypto symbol trades on (spot USD/USDC/USDT and perpetuals on Coinbase, Kraken, Binance, OKX, Hyperliquid), and which one the chart uses.",
                            params: [.opt("symbol", .string, "Symbol (default: the chart's)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            guard SymbolMap.cryptoProduct(sym) != nil else { throw ControlError("\(sym) isn't a crypto symbol") }
            await CryptoDirectory.shared.ensureLoaded()
            let cur = CryptoDirectory.shared.resolve(sym)
            return ["symbol": sym, "choice": CryptoDirectory.shared.feed(for: sym) ?? "default",
                    "in_use": cur?.symbol ?? NSNull(),
                    "default": CryptoDirectory.shared.resolve(sym, override: false)?.symbol ?? NSNull(),
                    "feeds": CryptoDirectory.shared.feeds(for: sym).map { ["feed": $0.symbol, "exchange": $0.venue.title, "pair": "\($0.base)/\($0.quote)", "perpetual": $0.perp] }]
        })
        c.append(AppCommand(name: "set_crypto_feed", summary: "Choose where a crypto symbol's prices come from: a feed from list_crypto_feeds (e.g. HYPERLIQUID:HYPEUSD.P, KRAKEN:BTCUSD), or 'default' (its own exchange, with older daily history joined from the exchange that goes back furthest).",
                            params: [.req("feed", .string, "Feed symbol or 'default'"), .opt("symbol", .string, "Symbol (default: the chart's)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            guard SymbolMap.cryptoProduct(sym) != nil else { throw ControlError("\(sym) isn't a crypto symbol") }
            let f = try a.string("feed")
            if f.lowercased() == "default" { s.setCryptoFeed(nil, for: sym); return ["symbol": sym, "feed": "default"] }
            await CryptoDirectory.shared.ensureLoaded()
            guard CryptoDirectory.shared.feeds(for: sym).contains(where: { $0.symbol == f.uppercased() }) else {
                throw ControlError("\(f) isn't one of \(sym)'s feeds; see list_crypto_feeds")
            }
            s.setCryptoFeed(f.uppercased(), for: sym)
            return ["symbol": sym, "feed": f.uppercased()]
        })
        c.append(AppCommand(name: "list_index_feeds", summary: "For a CFD-style index name (NAS100, US100, US500, SPX500, US30, US2000; any broker prefix such as CAPITALCOM:), the markets it can show (Hyperliquid perpetual, CME futures, cash index) with their symbols and freshness, and which one the chart uses.",
                            params: [.opt("symbol", .string, "Symbol (default: the chart's)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            guard let f = IndexCFD.family(sym), let k = IndexCFD.kind(sym) else {
                throw ControlError("\(sym) isn't an index name with sources (\(IndexCFD.families.flatMap(\.aliases).joined(separator: ", ")))")
            }
            return ["symbol": sym, "index": f.name, "choice": IndexCFD.choice(sym)?.rawValue ?? "automatic",
                    "automatic": IndexCFD.automatic(f).rawValue, "in_use": k.rawValue, "in_use_symbol": f.symbol(k) ?? NSNull(),
                    "feeds": f.kinds.map { ["feed": $0.rawValue, "symbol": f.symbol($0) ?? "", "source": IndexCFD.sourceTitle(f, $0),
                                            "freshness": IndexCFD.freshness(f, $0)] }]
        })
        c.append(AppCommand(name: "set_index_feed", summary: "Choose which market an index name (NAS100, US500 …) shows: 'perp' (Hyperliquid, live, history from late 2025), 'futures' (CME front month: live from a connected broker, else Yahoo 10 min late), 'cash' (the index itself, Yahoo) or 'automatic'.",
                            params: [.req("feed", .string, "perp, futures, cash or automatic"), .opt("symbol", .string, "Symbol (default: the chart's)")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            guard let f = IndexCFD.family(sym) else { throw ControlError("\(sym) isn't an index name with sources; see list_index_feeds") }
            let v = try a.string("feed").lowercased()
            if v == "automatic" || v == "default" { s.setIndexFeed(nil, for: sym); return ["symbol": sym, "feed": "automatic"] }
            guard let k = IndexCFD.Kind(rawValue: v), f.symbol(k) != nil else {
                throw ControlError("\(f.name) has \(f.kinds.map(\.rawValue).joined(separator: ", "))")
            }
            s.setIndexFeed(k, for: sym)
            return ["symbol": sym, "feed": k.rawValue, "shows": f.symbol(k) ?? ""]
        })
        c.append(AppCommand(name: "get_perp_stats", summary: "Funding rate (and its period), open interest in USD and mark price of a perpetual (Hyperliquid, OKX), e.g. HYPERLIQUID:BTCUSD.P.",
                            params: [.opt("symbol", .string, "Perpetual symbol (default: the chart's)")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let sym = a.optString("symbol") ?? s.selectedSymbol ?? ""
            await CryptoDirectory.shared.ensureLoaded()
            guard let p = CryptoDirectory.shared.resolveLive(sym), p.perp else { throw ControlError("\(sym) isn't a perpetual (add .P, e.g. HYPERLIQUID:BTCUSD.P)") }
            guard let st = await MultiCryptoProvider().perpStats(p) else { throw ControlError("No data from \(p.venue.title)") }
            var out = st; out["symbol"] = p.symbol; return out
        })
        return c
    }()

    /// Runs a command for an agent: toast and undo snapshot for changes.
    static func run(_ name: String, _ args: [String: Any], store: Store) async throws -> Any {
        guard let c = find(name) else { throw ControlError("Unknown command \(name)") }
        // A parameter the command doesn't take was silently ignored (create_watchlist with symbols made an empty
        // list): say so instead, with what it does take.
        let unknown = args.keys.filter { k in !k.hasPrefix("_") && !c.params.contains { $0.name == k } }.sorted()
        if !unknown.isEmpty {
            let takes = c.params.map(\.name)
            throw ControlError("\(name) doesn't take \(unknown.joined(separator: ", ")); "
                + (takes.isEmpty ? "it takes no parameters" : "it takes: \(takes.joined(separator: ", "))"))
        }
        if c.mutates && name != "undo" { store.snapshotForAgent() }
        let r = try await c.run(store, CommandArgs(raw: args))
        if c.mutates && name != "undo" { store.agentToast = AgentToast(text: "Changed by AI agent: " + name.replacingOccurrences(of: "_", with: " ")) }
        return r
    }
}

/// PNG of the main window's content.
@MainActor func windowPNG() -> Data? {
    guard let main = NSApp.windows.filter({ ($0.isVisible || $0.level.rawValue < 0) && $0.contentView != nil && $0.sheetParent == nil }).max(by: { $0.frame.width < $1.frame.width }) else { return nil }
    // An open panel (Financials, Options, curve) is what's on screen: capture it instead.
    // Otherwise the window's layer tree, which also holds the chart's canvas (cacheDisplay leaves it blank).
    // A sheet attached to the window, else another window of the app in front of it (the portfolio panel).
    let w = main.attachedSheet
        ?? NSApp.orderedWindows.first { $0 !== main && $0.contentView != nil && ($0.isSheet || ($0.frame.width > 600 && $0.frame.height > 400)) }
        ?? main
    // A sheet: render its layer tree (content and title bar), which keeps materials and layer-drawn text
    // that cacheDisplay drops; works while the screen is locked, unlike a window-server capture.
    guard let v = w.contentView?.superview ?? w.contentView, let layer = v.layer else { return nil }
    let scale = w.backingScaleFactor, size = v.bounds.size
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0),
          let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
    ctx.setFillColor(NSColor.windowBackgroundColor.cgColor); ctx.fill(CGRect(origin: .zero, size: CGSize(width: size.width * scale, height: size.height * scale)))
    ctx.scaleBy(x: scale, y: scale)
    layer.render(in: ctx)
    // The chart canvases don't show in the layer tree: drawn offscreen and painted where they sit (main window only).
    if w === main {
        for c in ChartCaptures.shared.images(scale: scale) {
            ctx.draw(c.image, in: CGRect(x: c.frame.minX, y: size.height - c.frame.maxY, width: c.frame.width, height: c.frame.height))
        }
    }
    return rep.representation(using: .png, properties: [:])
}

// MARK: - Local socket server

/// Newline-delimited JSON over a Unix socket in the app's settings folder (owner-only permissions):
/// {"command": "list"} -> {"ok": true, "result": [tools]}, {"command": "<name>", "args": {...}} -> {"ok": …, "result"|"error"}.
final class ControlServer: @unchecked Sendable {
    static let shared = ControlServer()
    static let socketPath: String = Platform.socketPath(env: ProcessInfo.processInfo.environment, bundleID: Bundle.main.bundleIdentifier)
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    weak var store: Store?

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return listenFD >= 0 }

    func setEnabled(_ on: Bool) { on ? start() : stop() }

    func start() {
        lock.lock(); defer { lock.unlock() }
        guard listenFD < 0 else { return }
        let path = Self.socketPath
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return }
        withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b }; p[bytes.count] = 0 }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        guard ok == 0 else { close(fd); return }
        chmod(path, 0o600)
        guard listen(fd, 4) == 0 else { close(fd); unlink(path); return }
        listenFD = fd
        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    func stop() {
        lock.lock(); defer { lock.unlock() }
        guard listenFD >= 0 else { return }
        close(listenFD); listenFD = -1
        unlink(Self.socketPath)
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let c = accept(fd, nil, nil)
            if c < 0 { if isRunning { continue } else { return } }
            Thread.detachNewThread { [weak self] in self?.serve(c) }
        }
    }

    private func serve(_ c: Int32) {
        defer { close(c) }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while isRunning {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            buf.append(contentsOf: chunk[0..<n])
            while let nl = buf.firstIndex(of: 10) {
                let line = buf[buf.startIndex..<nl]
                buf.removeSubrange(buf.startIndex...nl)
                var out = respond(Data(line))
                out.append(10)
                out.withUnsafeBytes { p in
                    var off = 0
                    while off < out.count { let w = write(c, p.baseAddress! + off, out.count - off); if w <= 0 { return }; off += w }
                }
            }
        }
    }

    private func respond(_ line: Data) -> Data {
        func encode(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{\"ok\":false}".utf8) }
        guard let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let cmd = req["command"] as? String else {
            return encode(["ok": false, "error": "Bad request"])
        }
        let args = req["args"] as? [String: Any] ?? [:]
        let sem = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: [String: Any] = [:]
        Task { @MainActor in
            if cmd == "list" {
                result = ["ok": true, "result": AppCommands.all.map { ["name": $0.name, "description": $0.summary, "inputSchema": $0.schema, "mutates": $0.mutates] }]
            } else if let store = ControlServer.shared.store {
                do {
                    let r = try await AppCommands.run(cmd, args, store: store)
                    result = JSONSerialization.isValidJSONObject(["r": r]) ? ["ok": true, "result": r] : ["ok": true, "result": String(describing: r)]
                } catch { result = ["ok": false, "error": String(describing: error)] }
            } else { result = ["ok": false, "error": "App not ready"] }
            sem.signal()
        }
        if sem.wait(timeout: .now() + 60) == .timedOut { return encode(["ok": false, "error": "Timed out"]) }
        return encode(result)
    }
}
