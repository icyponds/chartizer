import Foundation

/// The first-run check: on a fresh install, the app's state must equal the shipped defaults on both platforms.
/// `scripts/ios-smoke.sh` launches a fresh iOS install with CHARTIZER_SELFTEST=1, which writes this report to the
/// app's Documents/selftest.json and fails the script when anything differs.
extension Store {
    @MainActor func firstRunReport() -> [String: Any] {
        var diffs: [String] = []
        func check(_ name: String, _ ok: Bool, _ got: Any) { if !ok { diffs.append("\(name): \(got)") } }
        check("symbol", selectedSymbol == Defaults.symbol, selectedSymbol ?? "nil")
        check("interval", interval == Defaults.interval, interval.rawValue)
        check("moving averages", movingAverages.map { "\($0.kind.rawValue)\($0.length)\($0.colorHex)" }
              == Defaults.movingAverages.map { "\($0.kind.rawValue)\($0.length)\($0.colorHex)" }, movingAverages.map(\.label))
        check("indicators", studies.map(\.kind) == Defaults.studies.map(\.kind), studies.map(\.kind.rawValue))
        check("watchlists", watchlists.map { [$0.name] + $0.symbols } == LocalWatchlists.defaults.map { [$0.name] + $0.symbols },
              watchlists.map(\.name))
        check("appearance", appearance == Defaults.appearance, appearance.rawValue)
        check("light theme", lightTheme == Defaults.lightTheme, lightTheme)
        check("dark theme", darkTheme == Defaults.darkTheme, darkTheme)
        check("chart style", chartStyle == Defaults.chartStyle, "changed")
        check("scales", (logScale, percentScale, inverted, autoScale, extendedHours)
              == (Defaults.logScale, Defaults.percentScale, Defaults.inverted, Defaults.autoScale, Defaults.extendedHours), "changed")
        check("time zone", chartTimeZone == Defaults.chartTimeZone, chartTimeZone)
        check("show local time", showLocalTime == Defaults.showLocalTime, showLocalTime)
        check("right margin", rightMargin == Defaults.rightMargin, rightMargin)
        check("visual order", layerOrder.isEmpty, layerOrder)
        return ["ok": diffs.isEmpty, "differences": diffs, "symbol": selectedSymbol ?? "", "interval": interval.rawValue,
                "theme": [lightTheme, darkTheme], "moving_averages": movingAverages.count, "watchlists": watchlists.map(\.name)]
    }

    /// Debug hook CHARTIZER_SELFTEST=1: writes firstRunReport() to Documents/selftest.json a few seconds after launch.
    @MainActor func writeSelfTestIfAsked() {
        guard ProcessInfo.processInfo.environment["CHARTIZER_SELFTEST"] == "1" else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            if let d = try? JSONSerialization.data(withJSONObject: self.firstRunReport(), options: [.prettyPrinted]) {
                try? d.write(to: dir.appendingPathComponent("selftest.json"))
            }
        }
    }
}
