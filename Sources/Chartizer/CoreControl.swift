import Foundation
import ChartizerFFI

/// The AI-control registry of the Rust core (core/chartizer-ffi/src/control.rs over `cz_control`): the tool list the
/// app serves (names, descriptions, parameters, which commands change something), the argument checks of the commands
/// the app runs itself (AppCommands), and the commands that need nothing of the app's own state, which the core runs.
/// The chart, studies, drawings, layouts, watchlists, windows, panels and the options builder stay here until the
/// Mac's chart runs on the core's session (docs/port-plan.md, step 8's open item).
enum CoreControl {
    /// One request, answered on this thread (the list and the checks: no network).
    static func call(_ req: [String: Any]) -> [String: Any] {
        guard let d = try? JSONSerialization.data(withJSONObject: req), let text = String(data: d, encoding: .utf8),
              let p = text.withCString({ cz_control(nil, $0) }) else { return ["ok": false, "error": "Bad request"] }
        defer { cz_free(p) }
        let reply = Data(bytesNoCopy: p, count: strlen(p), deallocator: .none)
        return ((try? JSONSerialization.jsonObject(with: reply)) as? [String: Any]) ?? ["ok": false, "error": "Bad answer"]
    }

    /// The MCP tools: `{name, description, inputSchema, mutates}`.
    nonisolated(unsafe) static let tools: [[String: Any]] = (call(["command": "list"])["result"] as? [[String: Any]]) ?? []

    private static let changing: Set<String> = Set(tools.filter { ($0["mutates"] as? Bool) == true }.compactMap { $0["name"] as? String })

    /// Whether a command changes something (agent toast and undo snapshot).
    static func mutates(_ name: String) -> Bool { changing.contains(name) }

    /// Commands the core runs: market data, symbol facts and option math, read through the same chartizer-data feeds
    /// and caches the app uses. None of them changes anything.
    static let runByCore: Set<String> = [
        "describe_symbol", "get_estimates", "get_events", "get_financials", "get_futures_curve", "get_greeks",
        "get_perp_stats", "list_crypto_feeds", "list_strategy_presets", "search",
    ]

    /// Commands the live chart's session runs (`CoreChart.live`, cz_control), with the app's state.
    static let runOnChart: Set<String> = [
        "get_time_zone", "get_timeframes", "get_visual_order", "list_chart_types", "list_drawings", "list_indicator_types", "list_panes",
        "add_compare", "remove_compare", "set_chart_style", "set_chart_type", "set_magnet_mode", "set_toggles",
        "add_drawing", "add_indicator", "remove_drawing", "remove_indicator", "set_moving_averages", "set_symbol", "set_time_zone",
        "set_timeframe", "set_visibility", "set_visual_order", "update_indicator",
        "get_price_scale", "get_zoom", "move_indicator_pane", "move_pane", "pan_chart", "set_price_scale", "set_zoom",
    ]

    /// The Store's chart settings in cz_mirror_state's keys: the session takes them before a command, so it acts on
    /// what the person sees now (its own mirror is from the chart's last draw).
    @MainActor static func chartState(_ s: Store) -> String {
        let sym: String = s.selectedSymbol ?? ""
        var t: String = "{\"symbol\":\(CoreChart.json(sym)),\"interval\":\(CoreChart.json(s.interval.rawValue)),"
        t += "\"prefs\":\(LocalPrefs.shared.fileText() ?? "{}"),"
        t += "\"settings\":{\"studies\":\(CoreChart.json(s.studies)),\"movingAverages\":\(CoreChart.json(s.movingAverages)),"
        t += "\"drawings\":\(CoreChart.json(s.drawings[sym] ?? [])),\"compareSymbols\":\(CoreChart.json(s.compareSymbols)),"
        let magnet: Bool = MagnetState.shared.mode, log: Bool = s.logScale, pct: Bool = s.percentScale
        t += "\"magnet\":\(magnet),\"logScale\":\(log),\"percentScale\":\(pct),"
        let inverted: Bool = s.inverted, auto: Bool = s.autoScale
        t += "\"inverted\":\(inverted),\"autoScale\":\(auto)},"
        t += "\"style\":\(CoreChart.json(s.chartStyle)),\"layers\":\(CoreChart.json(s.layerOrder)),"
        let hidden: String = CoreChart.json(s.hiddenSeries.sorted())
        let locked: Bool = s.locked, fromCompare: Bool = s.percentFromCompare
        t += "\"hidden\":\(hidden),\"locked\":\(locked),\"percentFromCompare\":\(fromCompare)}"
        return t
    }

    /// Takes what a command changed on the session (`before` → `after`, cz_control's snapshots) into the Store.
    @MainActor static func take(_ before: [String: Any], _ after: [String: Any], changes: [String: Any], into s: Store) {
        func at(_ v: [String: Any], _ path: [String]) -> Any? {
            var x: Any? = v
            for k in path { x = (x as? [String: Any])?[k] }
            return x
        }
        func changed(_ path: String...) -> Any? {
            guard let b = at(after, path) else { return nil }
            if let a = at(before, path), NSDictionary(dictionary: ["v": a]).isEqual(to: ["v": b]) { return nil }
            return b
        }
        func decode<T: Decodable>(_ v: Any, as _: T.Type) -> T? {
            guard let d = try? JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed) else { return nil }
            return try? JSONDecoder().decode(T.self, from: d)
        }
        if let v = changed("symbol") as? String { s.selectedSymbol = v }
        if let v = changed("interval") as? String, let i = Interval(rawValue: v) { s.interval = i }
        if let v = changed("settings", "studies"), let x = decode(v, as: [Study].self) { s.studies = x }
        if let v = changed("settings", "movingAverages"), let x = decode(v, as: [MovingAverage].self) { s.movingAverages = x }
        if let v = changed("settings", "compareSymbols") as? [String] { s.compareSymbols = v }
        if let v = changed("settings", "drawings") as? [String: Any], let sym = s.selectedSymbol {
            let x: [Drawing] = decode(v[sym] ?? [Any](), as: [Drawing].self) ?? []
            s.drawings[sym] = x.isEmpty ? nil : x
        }
        if let v = changed("settings", "magnet") as? Bool { MagnetState.shared.mode = v }
        if let v = changed("settings", "logScale") as? Bool { s.logScale = v }
        if let v = changed("settings", "percentScale") as? Bool { s.percentScale = v }
        if let v = changed("settings", "inverted") as? Bool { s.inverted = v }
        if let v = changed("settings", "autoScale") as? Bool { s.autoScale = v }
        if let v = changed("style"), let x = decode(v, as: ChartStyle.self) { s.chartStyle = x }
        if let v = changed("options", "locked") as? Bool { s.locked = v }
        if let v = changed("prefs", "chart.eth") as? Bool { s.extendedHours = v }
        if let v = changed("prefs", "chart.hidden") as? [String] { s.hiddenSeries = Set(v) }
        if let v = changed("prefs", "chart.timeZoneRecents") as? [String] { LocalPrefs.shared.set(v, forKey: "chart.timeZoneRecents") }
        if let v = changed("prefs", "chart.timeZone") as? String { s.chartTimeZone = v }
        if let v = changed("prefs", "chart.showLocalTime") as? Bool { s.showLocalTime = v }
        if let v = changed("prefs", "chart.rightMargin") as? Int { s.rightMargin = v }
        // What the core wrote into prefs.json beside the session's own settings (the visual order).
        if let text = changes["prefsFile"] as? String, let d = text.data(using: .utf8),
           let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
            let layers: [String] = m["chart.layers"] as? [String] ?? []
            if layers != s.layerOrder { s.layerOrder = layers }
            // Saved indicator and moving-average defaults (IndicatorDefaults), set or forgotten.
            let defaults: [String: String]? = m["indicator.defaults"] as? [String: String]
            if (defaults ?? [:]) != LocalPrefs.shared.stringMap("indicator.defaults") {
                LocalPrefs.shared.set(defaults, forKey: "indicator.defaults")
            }
            let averages: String? = m["indicator.movingAverages"] as? String
            if averages != LocalPrefs.shared.optionalString("indicator.movingAverages") {
                LocalPrefs.shared.set(averages, forKey: "indicator.movingAverages")
            }
        }
        // The grid's saved zoom and price scales; the live chart drops a dragged range, or scrolls to the latest bar.
        if let z = changes["zoomBars"] as? [String: Double], z != s.zoomBars { s.zoomBars = z }
        if changes["priceScale"] as? Bool == true { s.priceScaleVersion += 1 }
        if changes["panLatest"] as? Bool == true { s.panRequest = PanRequest(bars: 0, latest: true) }
        // Last: setting the % scale clears the Store's "comparing switched it" flag.
        if let v = at(after, ["options", "fromCompare"]) as? Bool { s.percentFromCompare = v }
    }

    /// Runs one of `runOnChart` on the live chart's session, after it took the Store's settings; a change comes back
    /// into the Store (the Store keeps the undo snapshots and edit history: `shellUndo`).
    @MainActor static func runOnChart(_ name: String, _ args: [String: Any], store: Store) async throws -> Any {
        guard let chart = CoreChart.live else { throw ControlError("No chart window") }
        chart.mirrorState(chartState(store))
        var st: [String: Any] = state(store)
        // The Store's settings as they are now (the session takes them at the chart's next draw).
        let sym: String = store.selectedSymbol ?? ""
        let setting: String = store.chartTimeZone
        let exchange: TimeZone = ChartTimeZone.exchangeZone(sym)
        let zone: TimeZone = ChartTimeZone.zone(setting, symbol: sym)
        st["exchangeZone"] = exchange.identifier
        st["zone"] = zone.identifier
        st["cells"] = cells(store)
        let changing: Bool = mutates(name)
        if changing { st["shellUndo"] = true; st["withSnapshot"] = true }
        let req: [String: Any] = ["command": name, "args": args, "state": st]
        guard let d = try? JSONSerialization.data(withJSONObject: req), let text = String(data: d, encoding: .utf8),
              let reply = chart.control(text),
              let r = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] else { throw ControlError("Bad answer") }
        if changing, let b = r["before"] as? [String: Any], let a = r["snapshot"] as? [String: Any] {
            take(b, a, changes: r["changes"] as? [String: Any] ?? [:], into: store)
        }
        // A scroll (pan_chart, not an undo step): the live chart's view follows the session's.
        let ch: [String: Any] = r["changes"] as? [String: Any] ?? [:]
        if ch["viewLatest"] as? Bool == true {
            store.panRequest = PanRequest(bars: 0, latest: true)
        } else if let o = ch["viewOffset"] as? Double, o != store.panOffset {
            store.panRequest = PanRequest(bars: o - store.panOffset)
        }
        guard r["ok"] as? Bool == true else { throw ControlError(r["error"] as? String ?? "Failed") }
        return r["result"] ?? NSNull()
    }

    /// The grid's saved zoom and price scales with the live window's chart ids (control/cells.rs).
    @MainActor static func cells(_ s: Store) -> [String: Any] {
        var ids: [String] = [], active = 0
        if let w = s.windowIndex(s.liveWindow) {
            let g = s.chartWindows[w]
            ids = g.cellIDs.map(\.uuidString)
            active = g.active
        }
        return ["zoom": s.zoomBars, "ids": ids, "active": active]
    }

    /// The arguments of a command the app runs, checked by the core (parameters it doesn't take; for the window and
    /// tab commands also required ones, types, choices and their own rules, normalized).
    /// `state`: what the checks read of the app (the grid's charts, `cells`).
    static func check(_ name: String, _ args: [String: Any], state: [String: Any] = [:]) throws -> [String: Any] {
        let r = call(["command": name, "args": args, "check": true, "state": state])
        guard r["ok"] as? Bool == true else { throw ControlError(r["error"] as? String ?? "Bad arguments") }
        return r["args"] as? [String: Any] ?? args
    }

    /// What the core reads of the app for the commands it runs: the chart's symbol and timeframe, the watchlists and
    /// prefs.json (the crypto and index feed picks).
    @MainActor static func state(_ s: Store) -> [String: Any] {
        var st: [String: Any] = ["symbol": s.selectedSymbol ?? "", "interval": s.interval.rawValue, "localDir": Platform.supportDir.path]
        if let w = LocalWatchlists.text(s.watchlists, selected: s.selectedListID) { st["watchlists"] = w }
        if let p = LocalPrefs.shared.fileText() { st["prefsFile"] = p }
        return st
    }

    /// Runs one of `runByCore` (blocking on the network, so off the main thread).
    @MainActor static func run(_ name: String, _ args: [String: Any], store: Store) async throws -> Any {
        let req: [String: Any] = ["command": name, "args": args, "state": state(store)]
        guard let d = try? JSONSerialization.data(withJSONObject: req), let text = String(data: d, encoding: .utf8),
              let reply = await RustData.control(text),
              let r = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] else { throw ControlError("Bad answer") }
        guard r["ok"] as? Bool == true else { throw ControlError(r["error"] as? String ?? "Failed") }
        // Where this app's bars for a crypto symbol came from is the app's own record.
        if name == "describe_symbol", var d = r["result"] as? [String: Any], let sym = d["symbol"] as? String,
           d["crypto_market"] != nil, let i = CryptoSources.shared.info(sym) {
            d["bar_sources"] = i
            return d
        }
        return r["result"] ?? NSNull()
    }
}
