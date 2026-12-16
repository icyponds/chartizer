import SwiftUI

/// Last price and change in the top bar; observes only the selected symbol's quote.
struct TopQuote: View {
    let cell: QuoteCell
    /// 0 everything, 1 without extended hours, 2 the price only; nil picks what fits.
    var detail: Int? = nil
    var body: some View {
        if let d = detail { content(showChange: d < 2, showExt: d < 1) } else { fitting }
    }

    private var fitting: some View {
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
                Text(fmt(q.price)).monospacedDigit().fontWeight(.semibold).tickFlash(cell.flash, pill: true)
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

/// A TopQuote for measuring its width off screen: it is given the price only when the text's shape changes (digits
/// count, signs, the extended-hours part), not with every tick, so the copies don't lay out again with each price.
struct TopQuoteMeasure: View {
    let cell: QuoteCell
    let detail: Int
    @StateVar private var copy = QuoteCell()

    var body: some View {
        TopQuote(cell: copy, detail: detail)
            .onChange(of: Self.shape(cell.quote), initial: true) { copy.quote = cell.quote }
    }

    /// The quote's texts with every digit as 0: equal shapes have equal widths (the digits are monospaced).
    static func shape(_ q: Quote?) -> String {
        guard let q else { return "" }
        var t = fmt(q.price) + "|" + fmtChange(q.change, price: q.price) + String(format: " (%+.2f%%)", q.changePercent)
        if let e = q.ext, let l = q.extLabel, let p = q.extChangePercent { t += "|" + l + fmt(e) + String(format: "%+.2f%%", p) }
        return String(t.map { $0.isNumber ? "0" : $0 })
    }
}
