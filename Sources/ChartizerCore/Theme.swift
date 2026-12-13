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

struct ChartTheme: Identifiable, Sendable, Codable, Equatable {
    var id: String
    var name: String
    var dark: Bool
    /// The family's id: every family has a light and a dark variant (ThemeFamily).
    var family: String { dark ? (id.hasSuffix("-dark") ? String(id.dropLast(5)) : id) : (id.hasSuffix("-light") ? String(id.dropLast(6)) : id) }
    var monospaced = false
    /// Extended-hours shading: a quiet warm gray, lighter on dark themes.
    var sessionTint: String { dark ? "#C9BBA8" : "#8A7A66" }

    // Chrome
    var background: String, text: String, axis: String, separator: String, guide: String, tag: String, hover: String
    // Price
    var upBody: String, downBody: String, upBorder: String, downBorder: String, upWick: String, downWick: String
    var line: String
    var up: String, down: String
    // Volume (and other histograms)
    var volUp: String, volDown: String, volOpacity: Double
    var histUpSoft: String, histDownSoft: String
    // Change text in legends (+1.2% / −0.8%)
    var changeUp: String, changeDown: String
    // Series colors, in Palette.series order, and the 8 moving averages
    var series: [String]
    var movingAverages: [String]
    // Volume profile
    var profileUp: String, profileDown: String, profileOutline: String, poc: String, valueArea: String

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


    // MARK: Counterparts: each family's other variant.

    /// Paper at night: the same monochrome candles, inverted (hollow up, filled down) on near-black.
    static let paperDark = ChartTheme(
        id: "paper-dark", name: "Paper Dark", dark: true,
        background: "#121212", text: "#C8C8C8", axis: "#2C2C2C", separator: "#2E2E2E", guide: "#6E6E6E", tag: "#3A3A3A", hover: "#222222",
        upBody: "#121212", downBody: "#E6E6E6", upBorder: "#E6E6E6", downBorder: "#E6E6E6", upWick: "#E6E6E6", downWick: "#E6E6E6",
        line: "#E6E6E6", up: "#22AB94", down: "#F7525F",
        volUp: "#5F636B", volDown: "#A3A7AE", volOpacity: 0.55, histUpSoft: "#1F3D38", histDownSoft: "#4A2328",
        changeUp: "#4CC2A8", changeDown: "#F7707B",
        series: ["#6E9BFF", "#FF9F43", "#B39DFF", "#4FD1C5", "#5CC8FF", "#E27BF0", "#FF6B6B", "#8BD36B", "#FF8A8A", "#F778BA",
                 "#C792EA", "#4FC3F7", "#FF5C8A", "#64FFDA", "#C8A27C"],
        movingAverages: ["#9BE15D", "#F5A04A", "#80EFF2", "#A0A4AC", "#4FB33A", "#FF5A5A", "#8C92FF", "#F2F2F2"],
        profileUp: "#6A6E75", profileDown: "#B4B8BF", profileOutline: "#5A5E65", poc: "#FF7A2E", valueArea: "#E6E6E6")

    static let classicDark = ChartTheme(
        id: "classic-dark", name: "Classic Dark", dark: true,
        background: "#131722", text: "#B2B5BE", axis: "#2A2E39", separator: "#2A2E39", guide: "#5D606B", tag: "#363A45", hover: "#1E222D",
        upBody: "#089981", downBody: "#F23645", upBorder: "#089981", downBorder: "#F23645", upWick: "#089981", downWick: "#F23645",
        line: "#2962FF", up: "#089981", down: "#F23645",
        volUp: "#1B6B5F", volDown: "#8E2A33", volOpacity: 0.7, histUpSoft: "#16403A", histDownSoft: "#4D1F25",
        changeUp: "#22AB94", changeDown: "#F7525F",
        series: ["#5B8CFF", "#FF9F43", "#A68BFF", "#26C6B0", "#42A5F5", "#D670E6", "#FF6B6B", "#7BC96F", "#FF8A80", "#F06292",
                 "#BA68C8", "#4FC3F7", "#FF4F8B", "#4DE0C0", "#BC9A7A"],
        movingAverages: ["#5B8CFF", "#FF9F43", "#A68BFF", "#9598A1", "#26C6B0", "#F06292", "#BC9A7A", "#E0E3EB"],
        profileUp: "#1F8F7E", profileDown: "#C43C47", profileOutline: "#5D606B", poc: "#FF9F43", valueArea: "#5B8CFF")

    static let midnightLight = ChartTheme(
        id: "midnight-light", name: "Midnight Light", dark: false,
        background: "#F4F5F7", text: "#3A3F48", axis: "#D5D8DD", separator: "#D0D3D9", guide: "#8E939C", tag: "#4B4F57", hover: "#E6E8EC",
        upBody: "#F4F5F7", downBody: "#4B4F57", upBorder: "#4B4F57", downBorder: "#4B4F57", upWick: "#6B7079", downWick: "#4B4F57",
        line: "#2B2F37", up: "#4B4F57", down: "#D6363C",
        volUp: "#B8BCC3", volDown: "#E3A3A6", volOpacity: 0.7, histUpSoft: "#DCDFE3", histDownSoft: "#F3D0D1",
        changeUp: "#2E8B57", changeDown: "#D6363C",
        series: ["#3366E6", "#E07A1F", "#7A5CD6", "#1E9E8E", "#2A8FD6", "#B347C7", "#C62828", "#4C9A2A", "#E35D5D", "#D14D8F",
                 "#8E44AD", "#1E88C8", "#C2185B", "#00A389", "#8D6E63"],
        movingAverages: ["#4FA82A", "#E07A1F", "#2AA5B8", "#8E939C", "#2E7D32", "#D6363C", "#3F48C7", "#2B2F37"],
        profileUp: "#A5AAB2", profileDown: "#E08A8D", profileOutline: "#B4B8BF", poc: "#E07A1F", valueArea: "#D6363C")

    /// Terminal on paper: the same monospaced green and amber, darkened to read on light.
    static let terminalLight = ChartTheme(
        id: "terminal-light", name: "Terminal Light", dark: false, monospaced: true,
        background: "#F2F7F2", text: "#0B6B2E", axis: "#C9DDCD", separator: "#C9DDCD", guide: "#7FA88A", tag: "#0B6B2E", hover: "#E2EEE4",
        upBody: "#F2F7F2", downBody: "#B07800", upBorder: "#0B8A3A", downBorder: "#B07800", upWick: "#0B8A3A", downWick: "#B07800",
        line: "#0B8A3A", up: "#0B8A3A", down: "#B07800",
        volUp: "#7CC795", volDown: "#E3C27A", volOpacity: 0.7, histUpSoft: "#CFE8D6", histDownSoft: "#F2E3C0",
        changeUp: "#0B8A3A", changeDown: "#B07800",
        series: ["#0B8A3A", "#B07800", "#1F9E7A", "#16866A", "#4C8F1F", "#B58B00", "#C2551F", "#2E9E52", "#C98A12", "#7A9400",
                 "#5E9E2E", "#119E8A", "#C26A12", "#009E6E", "#8A6A1A"],
        movingAverages: ["#4C8F1F", "#B07800", "#1F9E7A", "#7FA88A", "#16866A", "#C2551F", "#119E8A", "#0A3D1C"],
        profileUp: "#5FB57D", profileDown: "#D9A93F", profileOutline: "#9CC2A6", poc: "#C2551F", valueArea: "#0B8A3A")

    /// Solar at night: Solarized dark, the same warm accents.
    static let solarDark = ChartTheme(
        id: "solar-dark", name: "Solar Dark", dark: true,
        background: "#002B36", text: "#93A1A1", axis: "#0D3A46", separator: "#0D3A46", guide: "#586E75", tag: "#174652", hover: "#073642",
        upBody: "#002B36", downBody: "#CBC2AE", upBorder: "#CBC2AE", downBorder: "#CBC2AE", upWick: "#CBC2AE", downWick: "#CBC2AE",
        line: "#EEE8D5", up: "#859900", down: "#DC322F",
        volUp: "#3E5A2A", volDown: "#7A3A2A", volOpacity: 0.75, histUpSoft: "#1F3D24", histDownSoft: "#4A2420",
        changeUp: "#A3B83A", changeDown: "#E8645A",
        series: ["#268BD2", "#CB4B16", "#6C71C4", "#2AA198", "#58A6E0", "#D33682", "#DC322F", "#859900", "#E8645A", "#E06A9E",
                 "#8E7FD6", "#4FB0E0", "#C2185B", "#3DBDB0", "#B58900"],
        movingAverages: ["#A3B83A", "#CB4B16", "#2AA198", "#839496", "#859900", "#DC322F", "#6C71C4", "#FDF6E3"],
        profileUp: "#586E75", profileDown: "#B0553E", profileOutline: "#3C5A63", poc: "#B58900", valueArea: "#EEE8D5")

    static let oceanDark = ChartTheme(
        id: "ocean-dark", name: "Ocean Dark (colorblind)", dark: true,
        background: "#0E1621", text: "#B9C6D3", axis: "#22303F", separator: "#22303F", guide: "#5B6B7C", tag: "#2E3E50", hover: "#18222F",
        upBody: "#56B4E9", downBody: "#E69F00", upBorder: "#56B4E9", downBorder: "#E69F00", upWick: "#56B4E9", downWick: "#E69F00",
        line: "#56B4E9", up: "#56B4E9", down: "#E69F00",
        volUp: "#2C6E94", volDown: "#8F6A1F", volOpacity: 0.75, histUpSoft: "#1C3A50", histDownSoft: "#4A3A1A",
        changeUp: "#56B4E9", changeDown: "#F08C3A",
        series: ["#56B4E9", "#E69F00", "#E08FC0", "#2EC4A0", "#8AD0F5", "#F07A2A", "#E6E6E6", "#2EC4A0", "#E69F00", "#E08FC0",
                 "#56B4E9", "#8AD0F5", "#F07A2A", "#2EC4A0", "#A0A8B0"],
        movingAverages: ["#8AD0F5", "#E69F00", "#2EC4A0", "#A0A8B0", "#56B4E9", "#F07A2A", "#E08FC0", "#F2F2F2"],
        profileUp: "#3E8FC0", profileDown: "#C08A20", profileOutline: "#4A5B6C", poc: "#F07A2A", valueArea: "#56B4E9")

    static let contrastDark = ChartTheme(
        id: "contrast-dark", name: "High contrast Dark (colorblind)", dark: true,
        background: "#000000", text: "#FFFFFF", axis: "#8C8C8C", separator: "#8C8C8C", guide: "#A6A6A6", tag: "#FFFFFF", hover: "#262626",
        upBody: "#5C8CFF", downBody: "#FF4FB8", upBorder: "#A8C0FF", downBorder: "#FF9AD6", upWick: "#A8C0FF", downWick: "#FF9AD6",
        line: "#FFFFFF", up: "#5C8CFF", down: "#FF4FB8",
        volUp: "#5C8CFF", volDown: "#FF4FB8", volOpacity: 0.5, histUpSoft: "#22356B", histDownSoft: "#6B1F4C",
        changeUp: "#7FA6FF", changeDown: "#FF6FC4",
        series: ["#5C8CFF", "#FFC400", "#FF4FB8", "#2EE0B0", "#33C2FF", "#C266FF", "#FFFFFF", "#2EE0B0", "#FF4FB8", "#FFC400",
                 "#C266FF", "#33C2FF", "#FF4FB8", "#2EE0B0", "#BDBDBD"],
        movingAverages: ["#33C2FF", "#FFC400", "#2EE0B0", "#BDBDBD", "#5C8CFF", "#FF4FB8", "#C266FF", "#FFFFFF"],
        profileUp: "#5C8CFF", profileDown: "#FF4FB8", profileOutline: "#A6A6A6", poc: "#FFC400", valueArea: "#FFFFFF")

    /// Synthwave by day: the neon pair deepened, on a pale lilac.
    static let synthwaveLight = ChartTheme(
        id: "synthwave-light", name: "Synthwave Light", dark: false,
        background: "#FBF6FF", text: "#4A2F7A", axis: "#E3D6F5", separator: "#E3D6F5", guide: "#9C88C6", tag: "#4A2F7A", hover: "#F1E8FC",
        upBody: "#0AAEB3", downBody: "#E0218A", upBorder: "#0AAEB3", downBorder: "#E0218A", upWick: "#0AAEB3", downWick: "#E0218A",
        line: "#0AAEB3", up: "#0AAEB3", down: "#E0218A",
        volUp: "#8FD9DC", volDown: "#F2A3CC", volOpacity: 0.75, histUpSoft: "#CDEFF0", histDownSoft: "#F9D3E7",
        changeUp: "#079499", changeDown: "#D01C7E",
        series: ["#0AAEB3", "#E8761F", "#8A3FD6", "#00B36E", "#0094C8", "#D63FA6", "#E0284B", "#5CB81F", "#E8507A", "#C9A800",
                 "#9B5CD6", "#1E9FD6", "#E0218A", "#00B39A", "#D98A3F"],
        movingAverages: ["#00B36E", "#E8761F", "#0094C8", "#9C88C6", "#5CB81F", "#E0284B", "#8A3FD6", "#2A1A45"],
        profileUp: "#0AAEB3", profileDown: "#E0218A", profileOutline: "#B8A6DC", poc: "#E8761F", valueArea: "#8A3FD6")

    /// Built-in themes and the user's own (CustomThemes), light and dark variants.
    static var all: [ChartTheme] { builtIn + CustomThemes.shared.families.flatMap { [$0.light, $0.dark] } }
    static let builtIn: [ChartTheme] = [.paper, .paperDark, .classic, .classicDark, .midnightLight, .midnight, .terminalLight, .terminal,
                                    .solar, .solarDark, .ocean, .oceanDark, .contrast, .contrastDark, .synthwaveLight, .synthwave]
    /// Families, each with a light and a dark variant, in the order the picker shows them.
    static var families: [ThemeFamily] { builtInFamilies + CustomThemes.shared.families.map(\.family) }
    static let builtInFamilies: [ThemeFamily] = [
        ThemeFamily(id: "paper", name: "Paper", light: .paper, dark: .paperDark),
        ThemeFamily(id: "classic", name: "Classic", light: .classic, dark: .classicDark),
        ThemeFamily(id: "midnight", name: "Midnight", light: .midnightLight, dark: .midnight),
        ThemeFamily(id: "terminal", name: "Terminal", light: .terminalLight, dark: .terminal),
        ThemeFamily(id: "solar", name: "Solar", light: .solar, dark: .solarDark),
        ThemeFamily(id: "ocean", name: "Ocean (colorblind)", light: .ocean, dark: .oceanDark),
        ThemeFamily(id: "contrast", name: "High contrast (colorblind)", light: .contrast, dark: .contrastDark),
        ThemeFamily(id: "synthwave", name: "Synthwave", light: .synthwaveLight, dark: .synthwave),
    ]
    static func family(_ id: String) -> ThemeFamily? {
        let k = id.lowercased()
        return families.first { $0.id == k || $0.name.lowercased() == k } ?? named(id).flatMap { t in families.first { $0.id == t.family } }
    }
    static func named(_ id: String) -> ChartTheme? {
        all.first { $0.id == id.lowercased() || $0.name.lowercased() == id.lowercased() }
    }
}

/// A theme in its light and dark variants.
struct ThemeFamily: Identifiable, Sendable {
    let id: String
    let name: String
    let light: ChartTheme
    let dark: ChartTheme
    var isCustom: Bool { id.hasPrefix(CustomThemes.prefix) }
}

// MARK: - Custom themes

/// A theme the user made: a light and a dark variant, started from a built-in or another custom theme.
struct CustomTheme: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var light: ChartTheme
    var dark: ChartTheme
    var family: ThemeFamily { ThemeFamily(id: id, name: name, light: light, dark: dark) }

    /// Variant ids follow the family id (<id>-light, <id>-dark) so ChartTheme.family finds the family.
    mutating func normalize() {
        guard let e = RustCore.encoded(self), let t = RustCore.call("themeNormalize", ["theme": e])?["theme"] as? String,
              let n = try? JSONDecoder().decode(CustomTheme.self, from: Data(t.utf8)) else { return }
        self = n
    }

    /// Editable colors, by key (also the MCP and export keys).
    static let colorKeys: [(key: String, title: String, group: String, path: WritableKeyPath<ChartTheme, String>)] = [
        ("background", "Background", "Chart", \.background), ("text", "Text", "Chart", \.text),
        ("axis", "Grid lines", "Chart", \.axis), ("separator", "Pane dividers", "Chart", \.separator),
        ("guide", "Crosshair and guides", "Chart", \.guide), ("tag", "Price tags", "Chart", \.tag), ("hover", "Hover", "Chart", \.hover),
        ("upBody", "Up candle body", "Candles", \.upBody), ("downBody", "Down candle body", "Candles", \.downBody),
        ("upBorder", "Up candle border", "Candles", \.upBorder), ("downBorder", "Down candle border", "Candles", \.downBorder),
        ("upWick", "Up wick", "Candles", \.upWick), ("downWick", "Down wick", "Candles", \.downWick),
        ("line", "Line chart", "Candles", \.line), ("up", "Up (signals, bars)", "Candles", \.up), ("down", "Down (signals, bars)", "Candles", \.down),
        ("volUp", "Volume up", "Volume", \.volUp), ("volDown", "Volume down", "Volume", \.volDown),
        ("histUpSoft", "Histogram up, faded", "Volume", \.histUpSoft), ("histDownSoft", "Histogram down, faded", "Volume", \.histDownSoft),
        ("changeUp", "Change up (legend)", "Volume", \.changeUp), ("changeDown", "Change down (legend)", "Volume", \.changeDown),
        ("profileUp", "Profile up", "Volume profile", \.profileUp), ("profileDown", "Profile down", "Volume profile", \.profileDown),
        ("profileOutline", "Profile outline", "Volume profile", \.profileOutline), ("poc", "Point of control", "Volume profile", \.poc),
        ("valueArea", "Value area", "Volume profile", \.valueArea),
    ]

    /// Sets colors by key ("background", "ma1"…"ma8", "series1"…"series15"); returns the keys it didn't know.
    static func apply(_ colors: [String: String], to t: inout ChartTheme) -> [String] {
        var unknown: [String] = []
        for (k, v) in colors {
            guard let hex = Color.normalizedHex(v) else { unknown.append(k); continue }
            if let e = colorKeys.first(where: { $0.key.lowercased() == k.lowercased() }) { t[keyPath: e.path] = hex }
            else if k.lowercased().hasPrefix("ma"), let i = Int(k.dropFirst(2)), (1...8).contains(i) {
                if t.movingAverages.count < 8 { t.movingAverages += Array(repeating: "#888888", count: 8 - t.movingAverages.count) }
                t.movingAverages[i - 1] = hex
            } else if k.lowercased().hasPrefix("series"), let i = Int(k.dropFirst(6)), (1...15).contains(i) {
                if t.series.count < 15 { t.series += Palette.series.suffix(15 - t.series.count) }
                t.series[i - 1] = hex
            } else { unknown.append(k) }
        }
        return unknown
    }

    static func colors(of t: ChartTheme) -> [String: String] {
        var d: [String: String] = [:]
        for e in colorKeys { d[e.key] = t[keyPath: e.path] }
        for (i, c) in t.movingAverages.enumerated() { d["ma\(i + 1)"] = c }
        for (i, c) in t.series.enumerated() { d["series\(i + 1)"] = c }
        return d
    }
}

/// The user's custom themes, in themes.json beside the watchlists (syncs like them; Reset to defaults keeps them).
@Observable final class CustomThemes: @unchecked Sendable {
    nonisolated(unsafe) static let shared = CustomThemes()
    static let prefix = "custom-"
    static var url: URL { LocalWatchlists.url.deletingLastPathComponent().appendingPathComponent("themes.json") }

    private(set) var families: [CustomTheme] = []

    private init() { families = Self.load() }

    static func load() -> [CustomTheme] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([CustomTheme].self, from: d)) ?? []
    }
    func reload() { let f = Self.load(); if f != families { families = f; ThemeState.shared.revision += 1 } }
    func set(_ f: [CustomTheme]) {
        families = f
        ThemeState.shared.revision += 1
        guard let t = Self.text(f) else { return }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(t.utf8).write(to: Self.url, options: .atomic)
    }

    /// themes.json's text (the Rust core writes it as Swift's encoder did).
    static func text(_ f: [CustomTheme]) -> String? {
        RustCore.encoded(f).flatMap { RustCore.call("themesText", ["list": $0])?["text"] as? String }
    }

    func theme(_ id: String) -> CustomTheme? {
        let k = id.lowercased()
        return families.first { $0.id == k || $0.name.lowercased() == k || $0.light.id == k || $0.dark.id == k }
    }

    /// A unique name: "My theme", "My theme 2"…
    func uniqueName(_ base: String) -> String { Self.uniqueName(base, among: families) }

    static func uniqueName(_ base: String, among families: [CustomTheme]) -> String {
        RustCore.call("themeUniqueName", ["names": families.map(\.name), "base": base])?["r"] as? String ?? base
    }

    /// A new theme copying a family's two variants.
    @discardableResult func create(name: String, from base: ThemeFamily) -> CustomTheme {
        var t = CustomTheme(id: Self.prefix + UUID().uuidString.prefix(8).lowercased(), name: uniqueName(name), light: base.light, dark: base.dark)
        t.light.monospaced = base.light.monospaced; t.dark.monospaced = base.dark.monospaced
        t.normalize()
        set(families + [t])
        return t
    }

    func update(_ t: CustomTheme) {
        var t = t; t.normalize()
        guard let i = families.firstIndex(where: { $0.id == t.id }) else { return }
        var f = families; f[i] = t; set(f)
    }

    func delete(_ id: String) { set(families.filter { $0.id != id }) }

    // Export / import: one theme as JSON ({"name", "light": {colors}, "dark": {colors}, "chartizerTheme": 1}).
    func export(_ t: CustomTheme) -> Data { Self.export(t) }

    static func export(_ t: CustomTheme) -> Data {
        guard let e = RustCore.encoded(t), let s = RustCore.call("themeExport", ["theme": e])?["text"] as? String else { return Data() }
        return Data(s.utf8)
    }

    /// Reads an exported theme; missing colors come from Paper. Returns the new theme.
    func importTheme(_ data: Data) throws -> CustomTheme {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let light = o["light"] as? [String: String], let dark = o["dark"] as? [String: String] else {
            throw ThemeImportError()
        }
        var t = create(name: (o["name"] as? String) ?? "Imported theme", from: ChartTheme.builtInFamilies[0])
        _ = CustomTheme.apply(light, to: &t.light)
        _ = CustomTheme.apply(dark, to: &t.dark)
        if let m = o["monospaced"] as? Bool { t.light.monospaced = m; t.dark.monospaced = m }
        update(t)
        return t
    }
}

struct ThemeImportError: LocalizedError {
    var errorDescription: String? { "That file isn't a Chartizer theme (it needs \"light\" and \"dark\" color sets)." }
}

private extension Array {
    func cycled(_ n: Int) -> [Element] { isEmpty ? [] : (0..<n).map { self[$0 % count] } }
}

/// The current chart theme, shared by every chart.
@Observable final class ThemeState: @unchecked Sendable {
    nonisolated(unsafe) static let shared = ThemeState()
    var id: String = Defaults.chartTheme
    /// Bumped when a custom theme's colors change, so charts redraw although the theme id stays the same.
    var revision = 0
    var current: ChartTheme { _ = revision; return ChartTheme.named(id) ?? .paper }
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
    @StateVar private var editing: String? = ProcessInfo.processInfo.environment["CHARTIZER_THEME_EDIT"]
    @StateVar private var importing = false
    @StateVar private var importError: String?

    var body: some View {
        if let e = editing {
            ThemeEditor(id: e) { editing = nil }
        } else {
            grid
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Appearance", selection: Binding(get: { store.appearance }, set: { store.appearance = $0 })) {
                ForEach(AppearanceMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize(horizontal: false, vertical: true)
            Text(store.appearance == .system
                 ? "Each theme has a light and a dark version; the chart switches with the system's light and dark mode."
                 : "The app stays \(store.appearance == .dark ? "dark" : "light"), whatever the system's mode.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                ForEach(ChartTheme.families) { f in
                    // Picked: both variants are this family's (light and dark from different families: each half).
                    let lightPicked = store.lightTheme == f.light.id, darkPicked = store.darkTheme == f.dark.id
                    let picked = lightPicked && darkPicked
                    Button { store.pickFamily(f.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            // Split tile: the light variant on the left, the dark one on the right.
                            HStack(spacing: 0) {
                                ThemePreview(theme: f.light)
                                    .overlay(RoundedRectangle(cornerRadius: 0).strokeBorder(lightPicked && !picked ? Color.accentColor : .clear, lineWidth: 2))
                                ThemePreview(theme: f.dark)
                                    .overlay(RoundedRectangle(cornerRadius: 0).strokeBorder(darkPicked && !picked ? Color.accentColor : .clear, lineWidth: 2))
                            }
                            .frame(height: 56)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .strokeBorder(picked ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: picked ? 2 : 1))
                            Text(f.name).font(.caption).lineLimit(2, reservesSpace: false).multilineTextAlignment(.leading)
                                .minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(picked ? Color.accentColor : Color.primary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .topTrailing) {
                        // Custom themes: a pencil opens the editor.
                        if f.isCustom {
                            Button { store.pickFamily(f.id); editing = f.id } label: {
                                Image(systemName: "pencil.circle.fill").font(.system(size: 16)).symbolRenderingMode(.palette)
                                    .foregroundStyle(.white, Color.accentColor)
                            }
                            .buttonStyle(.plain).padding(3).help("Edit \(f.name)")
                        }
                    }
                    .contextMenu {
                        if f.isCustom {
                            Button("Edit…") { store.pickFamily(f.id); editing = f.id }
                            Button("Duplicate") { editing = store.createCustomTheme(name: f.name, from: f.id).id }
                            Button("Delete", role: .destructive) { store.deleteCustomTheme(f.id) }
                        } else {
                            Button("Customize a copy…") { editing = store.createCustomTheme(name: f.name + " custom", from: f.id).id }
                        }
                    }
                    .accessibilityLabel("\(f.name) theme")
                    .accessibilityAddTraits(picked ? .isSelected : [])
                }
                // New theme: a copy of the current one, opened in the editor.
                Button { editing = store.createCustomTheme().id } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .frame(height: 56)
                            .overlay(Image(systemName: "plus").font(.title3).foregroundStyle(.secondary))
                        Text("New theme").font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Start a theme of your own from the current one")
            }
            HStack {
                Button("Reset colors to theme") { store.resetColorsToTheme() }
                    .help("Candle, moving average and indicator colors you picked go back to the theme's")
                Spacer()
                Button("Import theme…") { importing = true }
            }
            .font(.caption)
            if let importError { Text(importError).font(.caption).foregroundStyle(.red) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { r in
            guard case .success(let u) = r else { return }
            let ok = u.startAccessingSecurityScopedResource(); defer { if ok { u.stopAccessingSecurityScopedResource() } }
            do {
                let t = try CustomThemes.shared.importTheme(try Data(contentsOf: u))
                importError = nil
                store.pickFamily(t.id)
            } catch { importError = error.localizedDescription }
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
