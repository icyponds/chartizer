import SwiftUI

/// Magnet mode: drawing points snap to the nearest high, low, open or close of the bar under the pointer.
/// On the Mac, holding ⌘ turns it on for as long as the key is down (or off, when magnet mode is switched on);
/// the magnet button in the drawing tools switches it on for good. Saved in prefs.json ("draw.magnet").
@Observable @MainActor final class MagnetState {
    static let shared = MagnetState()
    /// ⌘ is down (fed by the Mac app's modifier-key monitor).
    var held = false
    /// Switched on with the magnet button (or set_magnet_mode).
    var mode: Bool = LocalPrefs.shared.bool("draw.magnet", default: Defaults.magnetMode) {
        didSet { if mode != oldValue { LocalPrefs.shared.set(mode, forKey: "draw.magnet") } }
    }
    /// Snapping right now: the mode, flipped while ⌘ is held.
    var active: Bool { mode != held }

    func reload() { let m = LocalPrefs.shared.bool("draw.magnet", default: Defaults.magnetMode); if m != mode { mode = m } }
}

enum Magnet {
    /// The bar whose slot contains x (bars are centred on their index, so this rounds to the nearest index).
    static func barIndex(fIndex: Double, count: Int) -> Int {
        guard count > 0, fIndex.isFinite else { return 0 }
        return max(0, min(count - 1, Int(fIndex.rounded())))
    }

    /// The price a magnet picks on a bar for a pointer height: the high, low, open or close drawn closest to it.
    static func snapPrice(_ b: Bar, pointerY: CGFloat, y: (Double) -> CGFloat) -> Double {
        [b.high, b.low, b.open, b.close].min { abs(y($0) - pointerY) < abs(y($1) - pointerY) }!
    }

    /// Where a click lands: the pointer position the preview was drawn for, when the click is within a few points
    /// of it. The click event can report a slightly different spot (or arrive after the mouse moved on release),
    /// and the point placed must be the one that was shown.
    static func clickLocation(_ click: CGPoint, hover: CGPoint?) -> CGPoint {
        guard let h = hover, hypot(h.x - click.x, h.y - click.y) <= 6 else { return click }
        return h
    }
}

/// A horseshoe magnet glyph (SF Symbols has none): two poles at the top, drawn in the current foreground style.
struct MagnetGlyph: View {
    var size: CGFloat = 15
    var body: some View {
        ZStack(alignment: .top) {
            MagnetShape().fill(.foreground)
            // The poles: a lighter band at each tip.
            HStack(spacing: 0) {
                Rectangle().frame(width: size * 0.3)
                Spacer(minLength: 0)
                Rectangle().frame(width: size * 0.3)
            }
            .frame(height: size * 0.2)
            .foregroundStyle(.background.opacity(0.55))
        }
        .frame(width: size * 0.8, height: size)
        .accessibilityHidden(true)
    }
}

private struct MagnetShape: Shape {
    func path(in r: CGRect) -> Path {
        let w = r.width, h = r.height, t = w * 0.3, rad = w / 2
        let c = CGPoint(x: r.minX + rad, y: r.maxY - rad)
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        p.addLine(to: CGPoint(x: r.minX, y: c.y))
        p.addRelativeArc(center: c, radius: rad, startAngle: .degrees(180), delta: .degrees(-180))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - t, y: c.y))
        p.addRelativeArc(center: c, radius: rad - t, startAngle: .degrees(0), delta: .degrees(180))
        p.addLine(to: CGPoint(x: r.minX + t, y: r.minY))
        p.closeSubpath()
        _ = h
        return p
    }
}
