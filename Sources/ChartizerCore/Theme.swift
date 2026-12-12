import SwiftUI

// Chart themes: one palette for everything drawn in a chart (background, axes, candles, volume, moving averages,
// every indicator's lines and fills, compare lines, drawings, volume profiles).
//
// Indicator and default colors are written in Paper's palette (`Palette`). A theme maps each Paper color to its
// own, so a color the user picked themselves (any color not in Paper's palette) is theirs and stays as it is under
// every theme. "Reset colors to theme" puts the defaults back.

/// Paper's colors, the keys every theme maps. Indicator code uses these, never literal colors.
enum Palette {
    static let blue = "#2962FF", orange = "#FF6D00", purple = "#7E57C2", teal = "#00897B", sky = "#2196F3"
    static let magenta = "#9C27B0", darkRed = "#B71C1C", green = "#43A047", coral = "#FF5252", pink = "#EC407A"
    static let violet = "#7B1FA2", cyan = "#0091EA", rose = "#C51162", aqua = "#00BFA5", brown = "#6D4C41"
    /// Up / down for bars, signals and trend lines.
    static let up = "#089981", down = "#F23645"
    /// Up / down for histograms (volume, MACD) and their faded variants.
    static let histUp = "#26A69A", histDown = "#EF5350", histUpSoft = "#B2DFDB", histDownSoft = "#FFCDD2"
    static let gray = "#787B86"

    static let series = [blue, orange, purple, teal, sky, magenta, darkRed, green, coral, pink, violet, cyan, rose, aqua, brown]
    /// Default moving average colors (EMA 20/50/100/200, SMA 20/50/100/200).
    static let movingAverages = ["#7FE85A", "#EE8E3C", "#80EFF2", "#8E8E8E", "#3A8A26", "#DD3333", "#14147F", "#111111"]
}

struct ChartTheme: Identifiable, Sendable {
    let id: String
    let name: String
    let dark: Bool
    var monospaced = false
    /// Extended-hours shading: a quiet warm gray, lighter on dark themes.
    var sessionTint: String { dark ? "#C9BBA8" : "#8A7A66" }

    // Chrome
    let background: String, text: String, axis: String, separator: String, guide: String, tag: String, hover: String
    // Price
    let upBody: String, downBody: String, upBorder: String, downBorder: String, upWick: String, downWick: String
    let line: String
    let up: String, down: String
    // Volume (and other histograms)
    let volUp: String, volDown: String, volOpacity: Double
    let histUpSoft: String, histDownSoft: String
    // Change text in legends (+1.2% / −0.8%)
    let changeUp: String, changeDown: String
    // Series colors, in Palette.series order, and the 8 moving averages
    let series: [String]
    let movingAverages: [String]
    // Volume profile
    let profileUp: String, profileDown: String, profileOutline: String, poc: String, valueArea: String

    /// This theme's color for a Paper color; any other color (the user's own) passes through.
    func resolve(_ hex: String) -> String {
        if id == "paper" { return hex }
        let h = hex.uppercased()
        if let m = map[h] { return m }
        return hex
    }
    func color(_ hex: String) -> Color { Color(hex: resolve(hex)) }

    private var map: [String: String] {
        var m: [String: String] = [:]
        for (k, v) in zip(Palette.series, series.cycled(Palette.series.count)) { m[k] = v }
        for (k, v) in zip(Palette.movingAverages, movingAverages.cycled(8)) { m[k] = v }
        m[Palette.up] = up; m[Palette.down] = down
        m[Palette.histUp] = volUp; m[Palette.histDown] = volDown
        m[Palette.histUpSoft] = histUpSoft; m[Palette.histDownSoft] = histDownSoft
        m[Palette.gray] = guide
        return m
    }

    /// The candle colors to draw with: a style field still at its shipped default takes the theme's color.
    func apply(_ s: ChartStyle) -> ChartStyle {
        let d = ChartStyle()
        var o = s
        func pick(_ kp: WritableKeyPath<ChartStyle, String>, _ v: String) { if s[keyPath: kp].uppercased() == d[keyPath: kp].uppercased() { o[keyPath: kp] = v } }
        pick(\.upBody, upBody); pick(\.downBody, downBody); pick(\.upBorder, upBorder); pick(\.downBorder, downBorder)
        pick(\.upWick, upWick); pick(\.downWick, downWick); pick(\.lineColor, line)
        pick(\.upColor, up); pick(\.downColor, down)
        return o
    }

    var bg: Color { Color(hex: background) }
    var textColor: Color { Color(hex: text) }

    static let paper = ChartTheme(
        id: "paper", name: "Paper", dark: false,
        background: "#FFFFFF", text: "#333333", axis: "#D9D9D9", separator: "#D1D1D1", guide: "#999999", tag: "#4D4D4D", hover: "#EDEDED",
        upBody: "#FFFFFF", downBody: "#000000", upBorder: "#000000", downBorder: "#000000", upWick: "#000000", downWick: "#000000",
        line: "#000000", up: Palette.up, down: Palette.down,
        volUp: "#B4B8BF", volDown: "#5F636B", volOpacity: 0.55, histUpSoft: Palette.histUpSoft, histDownSoft: Palette.histDownSoft,
        changeUp: Palette.histUp, changeDown: Palette.histDown,
        series: Palette.series, movingAverages: Palette.movingAverages,
        profileUp: "#9AA0A8", profileDown: "#4A4E55", profileOutline: "#B0B4BA", poc: "#E8590C", valueArea: "#000000")

    static let classic = ChartTheme(
        id: "classic", name: "Classic", dark: false,
        background: "#FFFFFF", text: "#333333", axis: "#D9D9D9", separator: "#D1D1D1", guide: "#999999", tag: "#4D4D4D", hover: "#EDEDED",
        upBody: "#089981", downBody: "#F23645", upBorder: "#089981", downBorder: "#F23645", upWick: "#089981", downWick: "#F23645",
        line: "#2962FF", up: "#089981", down: "#F23645",
        volUp: "#26A69A", volDown: "#EF5350", volOpacity: 0.5, histUpSoft: "#B2DFDB", histDownSoft: "#FFCDD2",
        changeUp: "#089981", changeDown: "#F23645",
        series: Palette.series, movingAverages: ["#2962FF", "#FF6D00", "#7E57C2", "#787B86", "#00897B", "#E91E63", "#795548", "#212121"],
        profileUp: "#26A69A", profileDown: "#EF5350", profileOutline: "#9E9E9E", poc: "#FF6D00", valueArea: "#2962FF")

    static let midnight = ChartTheme(
        id: "midnight", name: "Midnight", dark: true,
        background: "#15171C", text: "#B6BAC3", axis: "#2B2F37", separator: "#2B2F37", guide: "#5C616B", tag: "#3A3F48", hover: "#23262D",
        upBody: "#D6D8DC", downBody: "#4B4F57", upBorder: "#D6D8DC", downBorder: "#7A7F88", upWick: "#9EA2AA", downWick: "#7A7F88",
        line: "#E4E6EA", up: "#D6D8DC", down: "#E5484D",
        volUp: "#4B4F57", volDown: "#8E2F34", volOpacity: 0.75, histUpSoft: "#33363D", histDownSoft: "#5A2427",
        changeUp: "#9FD7A8", changeDown: "#F0787C",
        series: ["#6E9BFF", "#FF9F43", "#B39DFF", "#4FD1C5", "#5CC8FF", "#E27BF0", "#FF6B6B", "#8BD36B", "#FF8A8A", "#F778BA",
                 "#C792EA", "#4FC3F7", "#FF5C8A", "#64FFDA", "#C8A27C"],
        movingAverages: ["#9BE15D", "#F5A04A", "#7FD8E8", "#A0A4AC", "#4FB33A", "#FF5A5A", "#8C92FF", "#F2F2F2"],
        profileUp: "#C9CCD1", profileDown: "#E5484D", profileOutline: "#6B7079", poc: "#FF9F1C", valueArea: "#E5484D")

    static let terminal = ChartTheme(
        id: "terminal", name: "Terminal", dark: true, monospaced: true,
        background: "#050906", text: "#3DFF7A", axis: "#123A1E", separator: "#123A1E", guide: "#1F6B37", tag: "#0F3D1E", hover: "#0B1A0F",
        upBody: "#050906", downBody: "#FFB000", upBorder: "#3DFF7A", downBorder: "#FFB000", upWick: "#3DFF7A", downWick: "#FFB000",
        line: "#3DFF7A", up: "#3DFF7A", down: "#FFB000",
        volUp: "#1E7A3C", volDown: "#8A6000", volOpacity: 0.8, histUpSoft: "#10401F", histDownSoft: "#4A3400",
        changeUp: "#3DFF7A", changeDown: "#FFB000",
        series: ["#3DFF7A", "#FFB000", "#7CFFC4", "#2BD9A0", "#9DFF57", "#FFD166", "#FF7A45", "#57FF9A", "#FFC145", "#E6FF6E",
                 "#B8FF8A", "#4FFFE0", "#FF9E3D", "#00FFA3", "#C9A227"],
        movingAverages: ["#9DFF57", "#FFB000", "#7CFFC4", "#5E8F6A", "#2BD9A0", "#FF7A45", "#4FFFE0", "#E8FFE8"],
        profileUp: "#2BBF5C", profileDown: "#C98800", profileOutline: "#1F6B37", poc: "#FFE066", valueArea: "#3DFF7A")

    static let solar = ChartTheme(
        id: "solar", name: "Solar", dark: false,
        background: "#FBF6EC", text: "#5B4E3A", axis: "#E6DCC8", separator: "#E1D6C0", guide: "#A89A80", tag: "#6E604A", hover: "#F1E9D8",
        upBody: "#FBF6EC", downBody: "#5B4E3A", upBorder: "#5B4E3A", downBorder: "#5B4E3A", upWick: "#5B4E3A", downWick: "#5B4E3A",
        line: "#5B4E3A", up: "#5E8C31", down: "#C0533A",
        volUp: "#B9C99B", volDown: "#E2A995", volOpacity: 0.7, histUpSoft: "#DCE5CB", histDownSoft: "#F2D3C8",
        changeUp: "#5E8C31", changeDown: "#C0533A",
        series: ["#2F6F9F", "#D98A2B", "#8A6FB0", "#3E8E7E", "#4E9AC7", "#A35C8F", "#9C3D2E", "#6C9A3A", "#D06A55", "#C76A8E",
                 "#7D5BA6", "#3A87B8", "#B04A6A", "#4AA393", "#8A6A4A"],
        movingAverages: ["#8DB360", "#D98A2B", "#6FB3C0", "#A89A80", "#4F7A2A", "#C0533A", "#2F4F7F", "#3B3226"],
        profileUp: "#A8B98A", profileDown: "#D9957F", profileOutline: "#BFB096", poc: "#C0533A", valueArea: "#5B4E3A")

    /// Okabe–Ito blue and orange: distinguishable with the common kinds of color blindness.
    static let ocean = ChartTheme(
        id: "ocean", name: "Ocean (colorblind)", dark: false,
        background: "#FFFFFF", text: "#2B3440", axis: "#D8DEE6", separator: "#D3D9E1", guide: "#94A0AE", tag: "#3D4855", hover: "#EEF2F6",
        upBody: "#0072B2", downBody: "#E69F00", upBorder: "#0072B2", downBorder: "#E69F00", upWick: "#0072B2", downWick: "#E69F00",
        line: "#0072B2", up: "#0072B2", down: "#E69F00",
        volUp: "#56B4E9", volDown: "#F0C27A", volOpacity: 0.7, histUpSoft: "#BFE0F3", histDownSoft: "#F8E3BF",
        changeUp: "#0072B2", changeDown: "#D55E00",
        series: ["#0072B2", "#E69F00", "#CC79A7", "#009E73", "#56B4E9", "#D55E00", "#000000", "#009E73", "#E69F00", "#CC79A7",
                 "#0072B2", "#56B4E9", "#D55E00", "#009E73", "#999999"],
        movingAverages: ["#56B4E9", "#E69F00", "#009E73", "#999999", "#0072B2", "#D55E00", "#CC79A7", "#000000"],
        profileUp: "#56B4E9", profileDown: "#E69F00", profileOutline: "#A0AAB4", poc: "#D55E00", valueArea: "#0072B2")

    /// Blue and magenta at high contrast, for color blindness and low vision.
    static let contrast = ChartTheme(
        id: "contrast", name: "High contrast (colorblind)", dark: false,
        background: "#FFFFFF", text: "#000000", axis: "#8C8C8C", separator: "#8C8C8C", guide: "#6E6E6E", tag: "#000000", hover: "#E6E6E6",
        upBody: "#1640D6", downBody: "#C2007A", upBorder: "#0B2A99", downBorder: "#7A004D", upWick: "#0B2A99", downWick: "#7A004D",
        line: "#000000", up: "#1640D6", down: "#C2007A",
        volUp: "#1640D6", volDown: "#C2007A", volOpacity: 0.45, histUpSoft: "#9DB0F0", histDownSoft: "#E89CCB",
        changeUp: "#1640D6", changeDown: "#C2007A",
        series: ["#1640D6", "#E8A800", "#C2007A", "#00866B", "#0096D6", "#8A00C2", "#000000", "#00866B", "#C2007A", "#E8A800",
                 "#8A00C2", "#0096D6", "#C2007A", "#00866B", "#5C5C5C"],
        movingAverages: ["#0096D6", "#E8A800", "#00866B", "#6E6E6E", "#1640D6", "#C2007A", "#8A00C2", "#000000"],
        profileUp: "#1640D6", profileDown: "#C2007A", profileOutline: "#6E6E6E", poc: "#E8A800", valueArea: "#000000")

    static let synthwave = ChartTheme(
        id: "synthwave", name: "Synthwave", dark: true,
        background: "#1A1029", text: "#D9C9FF", axis: "#3A2958", separator: "#3A2958", guide: "#6B55A0", tag: "#3D2A63", hover: "#2A1C40",
        upBody: "#2DE2E6", downBody: "#FF3CAC", upBorder: "#2DE2E6", downBorder: "#FF3CAC", upWick: "#2DE2E6", downWick: "#FF3CAC",
        line: "#2DE2E6", up: "#2DE2E6", down: "#FF3CAC",
        volUp: "#1D8A91", volDown: "#9E2470", volOpacity: 0.75, histUpSoft: "#174E57", histDownSoft: "#5A1A45",
        changeUp: "#2DE2E6", changeDown: "#FF3CAC",
        series: ["#2DE2E6", "#FF9F45", "#B967FF", "#05FFA1", "#01CDFE", "#FF71CE", "#FF4365", "#9DFF6B", "#FF6B9A", "#F9F871",
                 "#C792EA", "#4FC3F7", "#FF3CAC", "#64FFDA", "#FFB86C"],
        movingAverages: ["#05FFA1", "#FF9F45", "#01CDFE", "#8A7BAA", "#9DFF6B", "#FF4365", "#B967FF", "#F4ECFF"],
        profileUp: "#2DE2E6", profileDown: "#FF3CAC", profileOutline: "#6B55A0", poc: "#F9F871", valueArea: "#B967FF")

    static let all: [ChartTheme] = [.paper, .classic, .midnight, .terminal, .solar, .ocean, .contrast, .synthwave]
    static func named(_ id: String) -> ChartTheme? {
        all.first { $0.id == id.lowercased() || $0.name.lowercased() == id.lowercased() }
    }
}

private extension Array {
    func cycled(_ n: Int) -> [Element] { isEmpty ? [] : (0..<n).map { self[$0 % count] } }
}

/// The current chart theme, shared by every chart.
@Observable final class ThemeState: @unchecked Sendable {
    nonisolated(unsafe) static let shared = ThemeState()
    var id: String = Defaults.chartTheme
    var current: ChartTheme { ChartTheme.named(id) ?? .paper }
    /// The system is in dark mode (read by SystemAppearance).
    var systemDark = SystemAppearance.isDark
    /// Match system is on: the app's windows follow the system rather than being forced light or dark.
    var followsSystem = Defaults.appearance == .system
}

/// Light / dark: follow the system, or keep one.
enum AppearanceMode: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Match system"
        case .light: "Always light"
        case .dark: "Always dark"
        }
    }
}

/// The system's light / dark mode, and its changes (also those of "Auto", at sunset and sunrise).
enum SystemAppearance {
    static var isDark: Bool {
        // Debug hook for tests: a file holding "dark" or "light" stands in for the system setting.
        if let p = ProcessInfo.processInfo.environment["CHARTIZER_FAKE_APPEARANCE"] {
            return (try? String(contentsOfFile: p, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) == "dark"
        }
        #if os(macOS)
        // The global preference, not NSApp.effectiveAppearance: the app sets its own appearance from the theme.
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        return (CFPreferencesCopyAppValue("AppleInterfaceStyle" as CFString, kCFPreferencesAnyApplication) as? String) == "Dark"
        #else
        return UIScreen.main.traitCollection.userInterfaceStyle == .dark
        #endif
    }

    #if os(macOS)
    nonisolated(unsafe) private static var observers: [NSObjectProtocol] = []
    /// Calls `changed` on the main actor whenever the system switches (and when the app comes to the front).
    @MainActor static func observe(_ changed: @escaping @MainActor (Bool) -> Void) {
        guard observers.isEmpty else { return }
        let fire: @Sendable (Notification) -> Void = { _ in
            // The preference is written just before the notification; read it a moment later.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { MainActor.assumeIsolated { changed(isDark) } }
        }
        observers.append(DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main, using: fire))
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: fire))
    }
    #endif
}

#if os(iOS)
/// Reads the system's light / dark mode on the phone: the root view's color scheme while Match system leaves it unforced.
struct SystemAppearanceReader: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let store: Store
    func body(content: Content) -> some View {
        content.onChange(of: scheme, initial: true) { _, s in
            if store.appearance == .system { store.systemAppearanceChanged(s == .dark) }
        }
    }
}
#endif

// MARK: - Picker

/// A small chart in a theme's colors: candles, volume, two moving averages.
struct ThemePreview: View {
    let theme: ChartTheme
    private static let closes: [Double] = [10, 11, 10.5, 12, 13, 12.4, 14, 13.2, 12.5, 13.6, 15, 14.2, 15.6, 16.4]
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.bg))
            let c = Self.closes, n = c.count
            let lo = 8.5, hi = 17.5
            func y(_ v: Double) -> CGFloat { size.height * 0.78 * CGFloat(1 - (v - lo) / (hi - lo)) + 2 }
            let w = size.width / CGFloat(n + 1)
            let st = theme.apply(ChartStyle())
            var ma1 = Path(), ma2 = Path()
            for i in 0..<n {
                let o = i > 0 ? c[i - 1] : c[0] - 0.5, cl = c[i]
                let up = cl >= o, x = w * CGFloat(i + 1)
                let top = y(max(o, cl)), bot = y(min(o, cl))
                var wick = Path(); wick.move(to: CGPoint(x: x, y: top - 3)); wick.addLine(to: CGPoint(x: x, y: bot + 3))
                ctx.stroke(wick, with: .color(Color(hex: up ? st.upWick : st.downWick)), lineWidth: 1)
                let body = CGRect(x: x - w * 0.3, y: top, width: w * 0.6, height: max(bot - top, 1))
                ctx.fill(Path(body), with: .color(Color(hex: up ? st.upBody : st.downBody)))
                ctx.stroke(Path(body), with: .color(Color(hex: up ? st.upBorder : st.downBorder)), lineWidth: 0.8)
                let vh = size.height * 0.16 * CGFloat(0.4 + Double((i * 37) % 10) / 16)
                ctx.fill(Path(CGRect(x: x - w * 0.3, y: size.height - vh, width: w * 0.6, height: vh)),
                         with: .color(Color(hex: up ? theme.volUp : theme.volDown).opacity(theme.volOpacity)))
                let m1 = CGPoint(x: x, y: y(c[max(0, i - 2)...i].reduce(0, +) / Double(min(i, 2) + 1)))
                let m2 = CGPoint(x: x, y: y(c[max(0, i - 5)...i].reduce(0, +) / Double(min(i, 5) + 1)))
                if i == 0 { ma1.move(to: m1); ma2.move(to: m2) } else { ma1.addLine(to: m1); ma2.addLine(to: m2) }
            }
            ctx.stroke(ma1, with: .color(theme.color(Palette.movingAverages[0])), lineWidth: 1.2)
            ctx.stroke(ma2, with: .color(theme.color(Palette.movingAverages[5])), lineWidth: 1.2)
        }
    }
}

/// Grid of themes with previews; the chosen one is outlined.
struct ThemePicker: View {
    @Environment(Store.self) private var store
    var columns = 2
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Appearance", selection: Binding(get: { store.appearance }, set: { store.appearance = $0 })) {
                ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize(horizontal: false, vertical: true)
            Text(store.appearance == .system
                 ? "Pick a light theme and a dark theme: the app switches with the system's light and dark mode."
                 : "The app stays \(store.appearance == .dark ? "dark" : "light"), whatever the system's mode.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(ChartTheme.all) { t in
                    let picked = t.id == (t.dark ? store.darkTheme : store.lightTheme)
                    let showing = store.chartTheme == t.id
                    Button { store.pickTheme(t.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            ThemePreview(theme: t)
                                .frame(height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(showing ? Color.accentColor : picked ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.25),
                                                  lineWidth: picked ? 2 : 1))
                                // The light or dark pick: a small badge in the thumbnail's corner.
                                .overlay(alignment: .topTrailing) {
                                    if picked {
                                        Text(t.dark ? "Dark" : "Light")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                                            .background(Capsule().fill(Color.accentColor))
                                            .padding(4)
                                    }
                                }
                            Text(t.name).font(.caption).lineLimit(1).truncationMode(.tail)
                                .foregroundStyle(showing ? Color.accentColor : Color.primary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(t.name) theme, \(t.dark ? "dark" : "light")")
                    .accessibilityAddTraits(picked ? .isSelected : [])
                }
            }
            Button("Reset colors to theme") { store.resetColorsToTheme() }
                .font(.caption)
                .help("Candle, moving average and indicator colors you picked go back to the theme's")
        }
    }
}

extension Color {
    /// Light enough that black text reads better on it than white.
    var isLight: Bool {
        #if os(macOS)
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return false }
        let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.62
    }
}

/// Settings rows: appearance, and the theme for light and for dark mode.
struct AppearanceSettings: View {
    @Environment(Store.self) private var store
    var body: some View {
        Picker("Appearance", selection: Binding(get: { store.appearance }, set: { store.appearance = $0 })) {
            ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
        }
        Picker("Light theme", selection: Binding(get: { store.lightTheme }, set: { store.lightTheme = $0 })) {
            ForEach(ChartTheme.all.filter { !$0.dark }) { Text($0.name).tag($0.id) }
        }
        .disabled(store.appearance == .dark)
        Picker("Dark theme", selection: Binding(get: { store.darkTheme }, set: { store.darkTheme = $0 })) {
            ForEach(ChartTheme.all.filter(\.dark)) { Text($0.name).tag($0.id) }
        }
        .disabled(store.appearance == .light)
    }
}
