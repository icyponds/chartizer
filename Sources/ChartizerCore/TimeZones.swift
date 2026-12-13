import SwiftUI

/// The chart's time zone setting: "exchange" (the symbol's exchange; crypto, FX and macro series in UTC), "utc",
/// "local" (this device's), or any IANA zone id ("Europe/London"). Used for intraday times on the time axis and the
/// crosshair; daily and longer bars keep their session's date (exchange time). Session shading stays exchange-based.
enum ChartTimeZone {
    static let exchange = "exchange", utc = "utc", local = "local"

    /// The exchange's zone for a symbol.
    static func exchangeZone(_ symbol: String) -> TimeZone {
        let utcZone = TimeZone(identifier: "UTC")!
        guard !symbol.isEmpty else { return TimeZone(identifier: "America/New_York")! }
        if SymbolMap.cryptoProduct(symbol) != nil || IndexCFD.perpBacked(symbol) || SymbolMap.dvolCurrency(symbol) != nil || SymbolMap.fredSeries(symbol) != nil
            || CapSeries.of(symbol) != nil || symbol.uppercased().hasPrefix("CRYPTOCAP:") { return utcZone }
        if Expr.parse(symbol) != nil {
            // A formula: the zone of its first symbol.
            let first = symbol.split(whereSeparator: { "+-*/() ".contains($0) }).first.map(String.init) ?? ""
            return first.isEmpty || first == symbol ? TimeZone(identifier: "America/New_York")! : exchangeZone(first)
        }
        let y = SymbolMap.yahoo(symbol)
        if y.hasSuffix("=X") { return utcZone }
        if y.hasSuffix("=F") || FuturesInfo.of(symbol) != nil { return TimeZone(identifier: "America/Chicago")! }
        let indexZones = ["^N225": "Asia/Tokyo", "^KS11": "Asia/Seoul", "^FTSE": "Europe/London", "^GDAXI": "Europe/Berlin",
                          "^FCHI": "Europe/Paris", "^HSI": "Asia/Hong_Kong", "^STOXX50E": "Europe/Berlin", "^AXJO": "Australia/Sydney"]
        if let z = indexZones[y] { return TimeZone(identifier: z)! }
        if let dot = y.lastIndex(of: ".") {
            let suffixes = ["L": "Europe/London", "TO": "America/Toronto", "V": "America/Toronto", "DE": "Europe/Berlin",
                            "F": "Europe/Berlin", "PA": "Europe/Paris", "AS": "Europe/Amsterdam", "BR": "Europe/Brussels",
                            "MI": "Europe/Rome", "MC": "Europe/Madrid", "SW": "Europe/Zurich", "ST": "Europe/Stockholm",
                            "OL": "Europe/Oslo", "CO": "Europe/Copenhagen", "HE": "Europe/Helsinki", "T": "Asia/Tokyo",
                            "HK": "Asia/Hong_Kong", "SS": "Asia/Shanghai", "SZ": "Asia/Shanghai", "KS": "Asia/Seoul",
                            "KQ": "Asia/Seoul", "TW": "Asia/Taipei", "SI": "Asia/Singapore", "AX": "Australia/Sydney",
                            "NZ": "Pacific/Auckland", "NS": "Asia/Kolkata", "BO": "Asia/Kolkata", "SA": "America/Sao_Paulo",
                            "MX": "America/Mexico_City", "JO": "Africa/Johannesburg", "TA": "Asia/Jerusalem"]
            if let z = suffixes[String(y[y.index(after: dot)...])] { return TimeZone(identifier: z)! }
        }
        return TimeZone(identifier: "America/New_York")!
    }

    /// The zone a setting means for a symbol.
    static func zone(_ setting: String, symbol: String) -> TimeZone {
        switch setting {
        case exchange: exchangeZone(symbol)
        case utc: TimeZone(identifier: "UTC")!
        case local: .current
        default: TimeZone(identifier: setting) ?? exchangeZone(symbol)
        }
    }

    static func isValid(_ setting: String) -> Bool {
        [exchange, utc, local].contains(setting) || TimeZone(identifier: setting) != nil
    }

    /// "UTC−5", "UTC+5:30", "UTC".
    static func offset(_ tz: TimeZone, at d: Date = Date()) -> String {
        let s = tz.secondsFromGMT(for: d)
        guard s != 0 else { return "UTC" }
        let h = abs(s) / 3600, m = abs(s) % 3600 / 60
        return "UTC" + (s < 0 ? "−" : "+") + "\(h)" + (m > 0 ? String(format: ":%02d", m) : "")
    }

    /// A zone id's city: "America/New_York" -> "New York".
    static func city(_ id: String) -> String {
        (id.split(separator: "/").last.map(String.init) ?? id).replacingOccurrences(of: "_", with: " ")
    }

    /// Short label for the time axis corner: "UTC", "UTC−5", or the zone's abbreviation where it has a common one (EST).
    static func short(_ setting: String, symbol: String) -> String {
        let tz = zone(setting, symbol: symbol)
        if tz.identifier == "UTC" || tz.identifier == "GMT" { return "UTC" }
        if let a = tz.abbreviation(), !a.hasPrefix("GMT") { return a }
        return offset(tz)
    }

    /// A legible abbreviation for axis labels: ET, CT, PT, GMT/BST, CET/CEST, JST, …; else "UTC+9".
    static func abbr(_ tz: TimeZone, at d: Date = Date()) -> String {
        if tz.secondsFromGMT(for: d) == 0, ["UTC", "GMT"].contains(tz.identifier) { return "UTC" }
        let dst = tz.isDaylightSavingTime(for: d)
        let central = ["Europe/Berlin", "Europe/Paris", "Europe/Amsterdam", "Europe/Brussels", "Europe/Rome", "Europe/Madrid",
                       "Europe/Zurich", "Europe/Stockholm", "Europe/Oslo", "Europe/Copenhagen", "Europe/Vienna", "Europe/Prague",
                       "Europe/Warsaw", "Europe/Budapest", "Europe/Luxembourg"]
        if central.contains(tz.identifier) { return dst ? "CEST" : "CET" }
        let fixed = ["Europe/London": dst ? "BST" : "GMT", "Europe/Dublin": dst ? "IST" : "GMT", "Europe/Lisbon": dst ? "WEST" : "WET",
                     "Europe/Helsinki": dst ? "EEST" : "EET", "Europe/Athens": dst ? "EEST" : "EET", "Asia/Tokyo": "JST",
                     "Asia/Seoul": "KST", "Asia/Hong_Kong": "HKT", "Asia/Singapore": "SGT", "Asia/Kolkata": "IST",
                     "Asia/Shanghai": "CST", "Asia/Taipei": "CST", "Australia/Sydney": dst ? "AEDT" : "AEST",
                     "Pacific/Auckland": dst ? "NZDT" : "NZST", "Asia/Dubai": "GST"]
        if let f = fixed[tz.identifier] { return f }
        if let g = tz.localizedName(for: .shortGeneric, locale: Locale(identifier: "en_US")), g.count <= 4, !g.contains(" "),
           !g.hasPrefix("GMT") { return g }
        return offset(tz, at: d)
    }

    /// The second zone shown under the chart's own: this device's, when "Also show my time zone" is on and it
    /// differs from the chart's zone (intraday only). Nil when there's nothing extra to show.
    static func second(_ setting: String, symbol: String, showLocal: Bool, intraday: Bool) -> TimeZone? {
        guard showLocal, intraday else { return nil }
        let primary = zone(setting, symbol: symbol), mine = TimeZone.current
        return primary.secondsFromGMT() == mine.secondsFromGMT() && primary.nextDaylightSavingTimeTransition == mine.nextDaylightSavingTimeTransition
            ? nil : mine
    }

    /// The setting's name in menus: "Exchange (New York, UTC−5)", "UTC", "Local (Berlin, UTC+1)", "Tokyo (UTC+9)".
    static func title(_ setting: String, symbol: String) -> String {
        let tz = zone(setting, symbol: symbol)
        switch setting {
        case exchange: return "Exchange (\(tz.identifier == "UTC" ? "UTC" : "\(city(tz.identifier)), \(offset(tz))"))"
        case utc: return "UTC"
        case local: return "Local (\(city(tz.identifier)), \(offset(tz)))"
        default: return "\(city(tz.identifier)) (\(offset(tz)))"
        }
    }

    /// Zones picked from the list lately, newest first (prefs "chart.timeZoneRecents").
    static var recents: [String] { LocalPrefs.shared.stringArray(forKey: "chart.timeZoneRecents") ?? [] }
    static func noteRecent(_ id: String) {
        guard ![exchange, utc, local].contains(id) else { return }
        LocalPrefs.shared.set(Array(([id] + recents.filter { $0 != id }).prefix(6)), forKey: "chart.timeZoneRecents")
    }
}

/// Exchange, UTC, Local, recent zones, and every zone with a search field.
struct TimeZonePicker: View {
    @Environment(Store.self) private var store
    var symbol: String
    var onDone: () -> Void = {}
    @StateVar private var query = ""

    private var matches: [String] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let all = TimeZone.knownTimeZoneIdentifiers
        guard !q.isEmpty else { return all }
        return all.filter { id in
            id.lowercased().replacingOccurrences(of: "_", with: " ").contains(q)
                || (TimeZone(identifier: id)?.abbreviation()?.lowercased() == q)
                || ChartTimeZone.offset(TimeZone(identifier: id)!).lowercased().replacingOccurrences(of: "−", with: "-").contains(q)
        }
    }

    private func row(_ setting: String, _ title: String) -> some View {
        Button {
            store.chartTimeZone = setting
            ChartTimeZone.noteRecent(setting)
            onDone()
        } label: {
            HStack {
                Text(title).foregroundStyle(Color.primary)
                Spacer()
                if store.chartTimeZone == setting { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search time zones", text: $query)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                #endif
            List {
                if query.isEmpty {
                    Section {
                        row(ChartTimeZone.exchange, ChartTimeZone.title(ChartTimeZone.exchange, symbol: symbol))
                        row(ChartTimeZone.utc, "UTC")
                        row(ChartTimeZone.local, ChartTimeZone.title(ChartTimeZone.local, symbol: symbol))
                    }
                    let rec = ChartTimeZone.recents.filter { TimeZone(identifier: $0) != nil }
                    if !rec.isEmpty {
                        Section("Recent") { ForEach(rec, id: \.self) { row($0, ChartTimeZone.title($0, symbol: symbol)) } }
                    }
                }
                Section(query.isEmpty ? "All time zones" : "Matches") {
                    ForEach(matches, id: \.self) { id in row(id, "\(id.replacingOccurrences(of: "_", with: " ")) (\(ChartTimeZone.offset(TimeZone(identifier: id)!)))") }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            #endif
            Toggle("Also show my time zone (\(ChartTimeZone.abbr(.current)))", isOn: Binding(get: { store.showLocalTime }, set: { store.showLocalTime = $0 }))
            Text("Times on the axis and crosshair, for intraday charts. With your own zone on, a second row shows the same times where you are. Daily and longer bars keep their session's date; extended-hours shading follows the exchange.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(Platform.isMac ? 12 : 0)
    }
}

/// The chart's time zone in the time axis corner; a click (tap) opens the picker.
struct TimeZoneCornerButton: View {
    @Environment(Store.self) private var store
    var symbol: String
    var color: Color
    var second: TimeZone? = nil
    @StateVar private var show = false
    var body: some View {
        Button { show = true } label: {
            VStack(spacing: 1) {
                Text(second == nil ? ChartTimeZone.short(store.chartTimeZone, symbol: symbol)
                     : ChartTimeZone.abbr(ChartTimeZone.zone(store.chartTimeZone, symbol: symbol)))
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(color)
                if let second {
                    Text(ChartTimeZone.abbr(second)).font(.system(size: 9)).foregroundStyle(color.opacity(0.6))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Time zone: \(ChartTimeZone.title(store.chartTimeZone, symbol: symbol))")
        .accessibilityLabel("Time zone, \(ChartTimeZone.title(store.chartTimeZone, symbol: symbol))")
        .popover(isPresented: $show) {
            #if os(iOS)
            NavigationStack {
                TimeZonePicker(symbol: symbol, onDone: { show = false }).padding(.horizontal)
                    .navigationTitle("Time zone").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Done") { show = false } }
            }
            .environment(store)
            #else
            TimeZonePicker(symbol: symbol, onDone: { show = false }).frame(width: 340, height: 440).environment(store)
            #endif
        }
    }
}

/// Settings row: the time zone, opening the picker.
struct TimeZoneSettingRow: View {
    @Environment(Store.self) private var store
    @StateVar private var show = false
    var body: some View {
        let sym = store.selectedSymbol ?? ""
        #if os(iOS)
        NavigationLink {
            TimeZonePicker(symbol: sym).padding(.horizontal).navigationTitle("Time zone")
        } label: {
            LabeledContent("Time zone", value: ChartTimeZone.title(store.chartTimeZone, symbol: sym))
        }
        Toggle("Also show my time zone", isOn: Binding(get: { store.showLocalTime }, set: { store.showLocalTime = $0 }))
        #else
        LabeledContent("Time zone") {
            Button(ChartTimeZone.title(store.chartTimeZone, symbol: sym)) { show = true }
                .popover(isPresented: $show) {
                    TimeZonePicker(symbol: sym, onDone: { show = false }).frame(width: 340, height: 440).environment(store)
                }
        }
        Toggle("Also show my time zone", isOn: Binding(get: { store.showLocalTime }, set: { store.showLocalTime = $0 }))
            .help("A second row on the time axis and crosshair with the same times in this device's zone (intraday)")
        #endif
    }
}
