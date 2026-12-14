import AppKit
import Foundation

// MCP tools for the Settings window (SettingsSections.swift): open it on a section, read every setting by section,
// change one by section and key. Registered in AppCommands.all. Keys and sign-ins are never readable or settable.

@MainActor
enum SettingsCommands {
    /// One setting: its section, how to read it, and how to set it from an agent's value (nil = read-only here).
    private struct Entry {
        let section: SettingsSection
        let key: String
        let summary: String
        let get: (Store) -> Any
        let set: ((Store, CommandArgs) throws -> Void)?
    }

    private static func bool(_ a: CommandArgs) throws -> Bool {
        if let b = a.bool("value") { return b }
        switch a.optString("value")?.lowercased() {
        case "true", "on", "yes", "1": return true
        case "false", "off", "no", "0": return false
        default: throw ControlError("value: true or false")
        }
    }
    private static func list(_ a: CommandArgs) -> [String] {
        if let v = a.array("value") as? [String] { return v }
        return (a.optString("value") ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private static func brokers(_ names: [String]) throws -> [BrokerID] {
        try names.map { n in
            guard let b = BrokerID(rawValue: n.lowercased().replacingOccurrences(of: "*", with: "")) else {
                throw ControlError("Unknown broker \(n): use \(BrokerID.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            return b
        }
    }

    private static let entries: [Entry] = [
        Entry(section: .general, key: "flash_ticks", summary: "Flash prices green or red when they tick (true/false)",
              get: { _ in LocalPrefs.shared.bool("flashTicks") },
              set: { _, a in LocalPrefs.shared.set(try bool(a), forKey: "flashTicks") }),
        Entry(section: .general, key: "show_futures_names", summary: "Name line under futures symbols in the watchlist (true/false)",
              get: { $0.showFuturesNames }, set: { s, a in s.showFuturesNames = try bool(a) }),
        Entry(section: .appearance, key: "mode", summary: "system (match the system), light or dark",
              get: { $0.appearance.rawValue },
              set: { s, a in
                  guard let v = a.optString("value").flatMap({ AppearanceMode(rawValue: $0.lowercased()) }) else { throw ControlError("value: system, light or dark") }
                  s.appearance = v
              }),
        Entry(section: .appearance, key: "light_theme", summary: "Theme used in light mode (\(ChartTheme.all.filter { !$0.dark }.map(\.id).joined(separator: ", ")))",
              get: { $0.lightTheme },
              set: { s, a in
                  guard let t = a.optString("value").flatMap(ChartTheme.named), !t.dark else { throw ControlError("value: a light theme id") }
                  s.lightTheme = t.id
              }),
        Entry(section: .appearance, key: "dark_theme", summary: "Theme used in dark mode (\(ChartTheme.all.filter(\.dark).map(\.id).joined(separator: ", ")))",
              get: { $0.darkTheme },
              set: { s, a in
                  guard let t = a.optString("value").flatMap(ChartTheme.named), t.dark else { throw ControlError("value: a dark theme id") }
                  s.darkTheme = t.id
              }),
        Entry(section: .chart, key: "time_zone", summary: "exchange, utc, local or an IANA zone id",
              get: { $0.chartTimeZone },
              set: { s, a in
                  let raw = try a.string("value")
                  let z = [ChartTimeZone.exchange, ChartTimeZone.utc, ChartTimeZone.local].first { $0 == raw.lowercased() }
                      ?? TimeZone.knownTimeZoneIdentifiers.first { $0.lowercased() == raw.lowercased() }
                  guard let z else { throw ControlError("value: exchange, utc, local or an IANA id like Europe/London") }
                  s.chartTimeZone = z; ChartTimeZone.noteRecent(z)
              }),
        Entry(section: .chart, key: "show_local_time", summary: "Also show this device's time zone on the time axis (true/false)",
              get: { $0.showLocalTime }, set: { s, a in s.showLocalTime = try bool(a) }),
        Entry(section: .chart, key: "right_margin", summary: "Empty bars between the last candle and the price axis (0–50)",
              get: { $0.rightMargin },
              set: { s, a in
                  guard let n = a.int("value"), (0...50).contains(n) else { throw ControlError("value: 0 to 50") }
                  s.rightMargin = n
              }),
        Entry(section: .data, key: "broker_order", summary: "Brokers first to last (list); missing ones go last",
              get: { _ in BrokerHub.shared.order.map(\.rawValue) },
              set: { _, a in
                  let o = try brokers(list(a))
                  guard !o.isEmpty else { throw ControlError("value: a list of brokers") }
                  BrokerHub.shared.order = o + BrokerID.allCases.filter { !o.contains($0) }
              }),
        Entry(section: .data, key: "brokers_off", summary: "Brokers switched off (list; empty = all on)",
              get: { _ in BrokerHub.shared.disabled.map(\.rawValue).sorted() },
              set: { _, a in BrokerHub.shared.disabled = Set(try brokers(list(a))) }),
        Entry(section: .data, key: "broker_status", summary: "Each broker's connection (read-only: connecting needs the person's own keys, in Settings)",
              get: { _ in Dictionary(uniqueKeysWithValues: BrokerID.allCases.map { ($0.rawValue, BrokerHub.shared.status($0).label) }) },
              set: nil),
        Entry(section: .data, key: "sec_contact_set", summary: "Whether an email for SEC is filled in (read-only; the person types it)",
              get: { _ in !LocalPrefs.shared.string("secContact").isEmpty }, set: nil),
        Entry(section: .data, key: "fred_key_set", summary: "Whether a FRED API key is set (read-only; only the person adds it, in Settings)",
              get: { _ in FREDKey.isSet }, set: nil),
        Entry(section: .sync, key: "icloud_sync", summary: "Sync via iCloud Drive (true/false)",
              get: { _ in CloudSync.shared.enabled }, set: { _, a in CloudSync.shared.setEnabled(try bool(a)) }),
        Entry(section: .ai, key: "ai_control", summary: "Allow AI control (read-only here: only the person turns it on or off)",
              get: { _ in LocalPrefs.shared.bool("aiControl") }, set: nil),
    ]

    private static func section(_ raw: String) throws -> SettingsSection {
        let r = raw.lowercased().replacingOccurrences(of: " ", with: "_")
        if let s = SettingsSection.allCases.first(where: { $0.rawValue == r || $0.title.lowercased().replacingOccurrences(of: " ", with: "_") == r }) { return s }
        if r == "data_sources" || r == "brokers" { return .data }
        throw ControlError("Unknown section \(raw): use \(SettingsSection.allCases.map(\.rawValue).joined(separator: ", "))")
    }

    private static func values(_ s: Store, _ sec: SettingsSection?) -> [String: Any] {
        var out: [String: Any] = [:]
        for k in SettingsSection.allCases where sec == nil || sec == k {
            var d: [String: Any] = [:]
            for e in entries where e.section == k {
                d[e.key] = ["value": e.get(s), "summary": e.summary, "settable": e.set != nil] as [String: Any]
            }
            out[k.rawValue] = ["title": k.title, "settings": d] as [String: Any]
        }
        return out
    }

    static func add(_ c: inout [AppCommand]) {
        let names = SettingsSection.allCases.map(\.rawValue)
        c.append(AppCommand(name: "open_settings", summary: "Open the Settings window on a section (general, appearance, chart, data, sync, ai), or close it.",
                            params: [.opt("section", .string, "Section to show (default: the last one shown)", choices: names),
                                     .opt("close", .boolean, "Close the Settings window")], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            let win = NSApp.windows.first { $0.identifier?.rawValue == "chartizer.settings" }
            if a.bool("close") == true { win?.performClose(nil); return "closed" }
            if let r = a.optString("section") { s.settingsSection = try section(r) }
            if let win, win.isVisible { win.makeKeyAndOrderFront(nil) } else { s.settingsOpenRequest += 1 }
            return ["section": s.settingsSection.rawValue, "sections": names]
        })
        c.append(AppCommand(name: "get_settings", summary: "Every setting in the Settings window by section, with its value, what it means and whether set_setting can change it. Keys and sign-ins are never included.",
                            params: [.opt("section", .string, "Only this section", choices: names)], mutates: false) { (s: Store, a: CommandArgs) async throws -> Any in
            values(s, try a.optString("section").map(section))
        })
        c.append(AppCommand(name: "set_setting", summary: "Change one setting by section and key (see get_settings). Undoable with undo.",
                            params: [.req("section", .string, "Section", choices: names),
                                     .req("key", .string, "Setting key from get_settings"),
                                     .req("value", .string, "true/false, a number, a name, or a comma-separated list")]) { (s: Store, a: CommandArgs) async throws -> Any in
            let sec = try section(try a.string("section"))
            let key = try a.string("key").lowercased()
            guard let e = entries.first(where: { $0.section == sec && $0.key == key }) else {
                throw ControlError("No setting \(key) in \(sec.rawValue): \(entries.filter { $0.section == sec }.map(\.key).joined(separator: ", "))")
            }
            guard let set = e.set else { throw ControlError("\(key) can only be changed by the person in Settings") }
            try set(s, a)
            return values(s, sec)
        })
    }
}
