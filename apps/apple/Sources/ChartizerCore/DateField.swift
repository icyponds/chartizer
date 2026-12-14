import SwiftUI

/// A date you can type ("1/15/2024", "2024-01-15", "Jan 15 2024", "15 Jan 24", in the user's locale or ISO), pick from a
/// calendar that opens on the field's month, or set from presets (start of the year, 1 / 3 / 5 / 10 years ago).
/// Return or leaving the field commits; text that isn't a date is shown in red and the date stays as it was.
/// On iPhone: the system's compact picker plus the presets.
struct DateField: View {
    @Binding var date: Date
    var time = false
    var range: ClosedRange<Date> = Date.distantPast...Date()
    var presets = true

    @StateVar private var text = ""
    @StateVar private var invalid = false
    @StateVar private var calendar = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            #if os(macOS)
            TextField("", text: $text, prompt: Text(time ? "date and time" : "date"))
                .textFieldStyle(.roundedBorder)
                .frame(width: time ? 170 : 120)
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .foregroundStyle(invalid ? Color.red : Color.primary)
                .onSubmit(commit)
                .onChange(of: focused) { _, f in if !f { commit() } }
                .onChange(of: text) { _, _ in invalid = false }
                // ↑ / ↓ step a day (an hour with time) while typing.
                .onKeyPress(keys: [.upArrow, .downArrow]) { k in
                    step(k.key == .upArrow ? 1 : -1); return .handled
                }
                .help(invalid ? "Not a date: try 1/15/2024, 2024-01-15 or Jan 15 2024" : "Type a date, or pick one from the calendar")
            Button { calendar.toggle() } label: { Image(systemName: "calendar") }
                .buttonStyle(.borderless)
                .help("Calendar")
                .popover(isPresented: $calendar, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        DatePicker("", selection: Binding(get: { date }, set: { set($0) }), in: range,
                                   displayedComponents: time ? [.date, .hourAndMinute] : [.date])
                            .datePickerStyle(.graphical).labelsHidden()
                        if presets { presetRow }
                    }
                    .padding(12)
                }
            #else
            DatePicker("", selection: Binding(get: { date }, set: { set($0) }), in: range,
                       displayedComponents: time ? [.date, .hourAndMinute] : [.date])
                .labelsHidden()
            #endif
            if presets {
                Menu {
                    presetButtons
                } label: { Image(systemName: "clock.arrow.circlepath") }
                .borderlessMenu()
                #if os(macOS)
                .fixedSize()
                #endif
                .help("Quick dates")
            }
        }
        .onAppear { text = Self.format(date, time: time) }
        .onChange(of: date) { _, d in if !focused { text = Self.format(d, time: time) } }
    }

    private var presetRow: some View {
        HStack(spacing: 6) {
            ForEach(Self.presetList(), id: \.0) { p in
                Button(p.0) { set(p.1) }.buttonStyle(.bordered).controlSize(.small)
            }
        }
    }

    @ViewBuilder private var presetButtons: some View {
        ForEach(Self.presetList(), id: \.0) { p in Button(p.2) { set(p.1) } }
    }

    private func set(_ d: Date) {
        let c = min(max(d, range.lowerBound), range.upperBound)
        date = time ? c : Calendar.current.startOfDay(for: c)
        text = Self.format(date, time: time)
        invalid = false
    }

    private func commit() {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { text = Self.format(date, time: time); return }
        if let d = Self.parse(t, time: time) { set(d) } else { invalid = true }
    }

    private func step(_ n: Int) {
        let base = Self.parse(text, time: time) ?? date
        set(Calendar.current.date(byAdding: time ? .hour : .day, value: n, to: base) ?? base)
    }

    // MARK: Presets, formatting and parsing

    /// (short label, date, menu title)
    static func presetList(now: Date = Date()) -> [(String, Date, String)] {
        let cal = Calendar.current
        let ytd = cal.date(from: cal.dateComponents([.year], from: now)) ?? now
        func ago(_ y: Int) -> Date { cal.date(byAdding: .year, value: -y, to: cal.startOfDay(for: now)) ?? now }
        return [("YTD", ytd, "Start of this year"), ("1Y", ago(1), "1 year ago"), ("3Y", ago(3), "3 years ago"),
                ("5Y", ago(5), "5 years ago"), ("10Y", ago(10), "10 years ago")]
    }

    static func format(_ d: Date, time: Bool) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = time ? .short : .none
        return f.string(from: d)
    }

    /// Dates in the user's locale (short, medium, long), ISO, and common written forms; two-digit years are 19xx/20xx
    /// as the system decides. nil when it isn't a date.
    /// A four-digit-year pattern also reads "24" as the year 24: skip such matches so the two-digit pattern gets it.
    private static func plausible(_ d: Date) -> Bool { (1900...2200).contains(Calendar.current.component(.year, from: d)) }

    static func parse(_ raw: String, time: Bool = false, locale: Locale = .current) -> Date? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "  ", with: " ")
        guard !s.isEmpty else { return nil }
        for style in [DateFormatter.Style.short, .medium, .long] {
            let f = DateFormatter(); f.locale = locale; f.dateStyle = style; f.isLenient = false
            for ts in time ? [DateFormatter.Style.short, .none] : [.none] {
                f.timeStyle = ts
                if let d = f.date(from: s), plausible(d) { return d }
            }
        }
        let patterns = ["yyyy-MM-dd", "yyyy/MM/dd", "yyyyMMdd", "M/d/yyyy", "M/d/yy", "d.M.yyyy", "d.M.yy", "MMM d yyyy", "MMM d, yyyy",
                        "MMMM d yyyy", "MMMM d, yyyy", "d MMM yyyy", "d MMM yy", "d MMMM yyyy", "MMM d yy", "MMM yyyy", "yyyy"]
        let times = time ? [" HH:mm", " h:mm a", "'T'HH:mm", ""] : [""]
        for p in patterns {
            for t in times {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = p + t; f.isLenient = false
                if let d = f.date(from: s), plausible(d) { return d }
            }
        }
        return nil
    }
}
