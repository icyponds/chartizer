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
    ]

    /// When an agent's command last changed something (uptime seconds).
    @MainActor static var changedAt: TimeInterval = 0

    /// Runs one of `runOnChart` on the live chart's session, once it has taken the last change (its next draw).
    @MainActor static func runOnChart(_ name: String, _ args: [String: Any], store: Store) async throws -> Any {
        let until: TimeInterval = ProcessInfo.processInfo.systemUptime + 0.3
        while let c = CoreChart.live, c.mirroredAt < changedAt, ProcessInfo.processInfo.systemUptime < until {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard let chart = CoreChart.live else { throw ControlError("No chart window") }
        var st: [String: Any] = state(store)
        // The Store's settings as they are now (the session takes them at the chart's next draw).
        let sym: String = store.selectedSymbol ?? ""
        let setting: String = store.chartTimeZone
        let exchange: TimeZone = ChartTimeZone.exchangeZone(sym)
        let zone: TimeZone = ChartTimeZone.zone(setting, symbol: sym)
        st["exchangeZone"] = exchange.identifier
        st["zone"] = zone.identifier
        let req: [String: Any] = ["command": name, "args": args, "state": st]
        guard let d = try? JSONSerialization.data(withJSONObject: req), let text = String(data: d, encoding: .utf8),
              let reply = chart.control(text),
              let r = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] else { throw ControlError("Bad answer") }
        guard r["ok"] as? Bool == true else { throw ControlError(r["error"] as? String ?? "Failed") }
        return r["result"] ?? NSNull()
    }

    /// The arguments of a command the app runs, checked by the core (parameters it doesn't take; for the window and
    /// tab commands also required ones, types, choices and their own rules, normalized).
    static func check(_ name: String, _ args: [String: Any]) throws -> [String: Any] {
        let r = call(["command": name, "args": args, "check": true])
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
