import SwiftUI

/// Last price and change in the top bar; observes only the selected symbol's quote.
struct TopQuote: View {
    let cell: QuoteCell
    var body: some View {
        // Drop the extended-hours part, then the change, rather than squeezing the rest of the bar.
        ViewThatFits(in: .horizontal) {
            content(showChange: true, showExt: true)
            content(showChange: true, showExt: false)
            content(showChange: false, showExt: false)
        }
    }

    private func content(showChange: Bool, showExt: Bool) -> some View {
        HStack(spacing: 8) {
            if let q = cell.quote {
                Text(fmt(q.price)).monospacedDigit().fontWeight(.semibold).tickFlash(cell.flash)
                if showChange {
                    Text(fmtChange(q.change, price: q.price) + String(format: " (%+.2f%%)", q.changePercent)).monospacedDigit()
                        .foregroundStyle(q.change >= 0 ? Color(hex: "#089981") : Color(hex: "#F23645"))
                }
                if showExt, let e = q.ext, let l = q.extLabel, let p = q.extChangePercent {
                    Text(l).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .padding(.horizontal, 4).background(Capsule().fill(Color.secondary.opacity(0.15)))
                    Text(fmt(e)).monospacedDigit()
                    Text(String(format: "%+.2f%%", p)).monospacedDigit()
                        .foregroundStyle(p >= 0 ? Color(hex: "#089981") : Color(hex: "#F23645"))
                }
            }
        }
        .lineLimit(1).fixedSize()
    }
}
