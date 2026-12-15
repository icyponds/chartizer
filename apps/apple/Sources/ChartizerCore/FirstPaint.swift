import Foundation

/// A chart switching symbol or timeframe paints once, from the final data. (The owner saw MU's chart jump after a
/// switch: older bars first, then fresh ones with another last price and a late volume row, then the view shifted to
/// make room for the next earnings date.) The previous chart stays up while the new one's bars load; the next
/// earnings date, the events and the live price back within `extrasLimit` of them go into the same paint, and what
/// comes later never moves the view. Only bars slower than `holdLimit` let an older copy in memory show meanwhile.
/// Used by the live chart (Store.loadBars) and the grid's other charts (CellFeed.load).
enum FirstPaint {
    static let holdLimit: Duration = .seconds(1)
    static let extrasLimit: Duration = .milliseconds(300)

    /// `task`'s answer, or nil if it isn't back by `deadline` (the task goes on; a later caller can still use it).
    @MainActor static func value<T: Sendable>(of task: Task<T?, Never>, by deadline: ContinuousClock.Instant) async -> T? {
        await withCheckedContinuation { (c: CheckedContinuation<T?, Never>) in
            let once = Once()
            Task { @MainActor in
                let v = await task.value
                if once.take() { c.resume(returning: v) }
            }
            Task { @MainActor in
                try? await Task.sleep(until: deadline, clock: .continuous)
                if once.take() { c.resume(returning: nil) }
            }
        }
    }

    @MainActor private final class Once {
        private var done = false
        func take() -> Bool {
            if done { return false }
            done = true
            return true
        }
    }

    /// The symbol's next earnings date: the one already known (in memory or the core's disk copy), else the
    /// financials' load, asked only for a symbol with events (as the chart's own financials load: crypto, futures and
    /// indexes have none). `events`: the symbol's events load, if one is under way.
    static func nextEarnings(_ sym: String, events: Task<[ChartEvent]?, Never>?) -> Task<Date?, Never> {
        Task {
            if let d = await FinancialsProvider.shared.knownNextEarnings(sym) { return d }
            if let events, (await events.value ?? []).isEmpty { return nil }
            return (try? await FinancialsProvider.shared.load(sym))?.nextEarnings
        }
    }
}
