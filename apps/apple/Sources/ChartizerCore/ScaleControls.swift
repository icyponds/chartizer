import SwiftUI

/// The chart's scale switches (% log invert ETH auto), floating over its bottom-right corner as small glass capsules
/// that blend into each other (Liquid Glass on macOS 26 / iOS 26; a material before). Shared by the Mac and iPhone.
struct ScaleControls: View {
    @Environment(Store.self) private var store
    var compact = false

    var body: some View {
        GlassGroup(spacing: 6) {
            HStack(spacing: 4) {
                button("%", on: store.percentScale, help: "Percentage price scale (great for comparing)") { store.percentScale.toggle() }
                button("log", on: store.logScale, help: "Logarithmic price scale") { store.logScale.toggle() }
                if !compact {
                    button("invert", on: store.inverted, help: "Invert the chart") { store.inverted.toggle() }
                }
                button("ETH", on: store.extendedHours, help: "Extended trading hours: pre-market and after-hours on intraday stock charts") { store.extendedHours.toggle() }
                button("auto", on: store.autoScale, help: "Auto-fit the price scale to the visible bars. Dragging the chart up/down or the price axis turns it off.") { store.autoScale.toggle() }
            }
        }
    }

    private func button(_ title: String, on: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: compact ? 12 : 11, weight: .semibold))
                .foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, compact ? 10 : 9).padding(.vertical, compact ? 6 : 4)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassCapsule(interactive: true, tint: on ? .accentColor : nil)
        .help(help)
        .accessibilityLabel(title == "%" ? "Percent scale" : title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
