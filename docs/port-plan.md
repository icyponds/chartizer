# History: the port to one Rust core (finished 2026-12-14)

Chartizer began as a SwiftUI app for the Mac and the iPhone. On the branch `port/rust-core` its platform-neutral
logic moved into a Rust core (`core/`), and native apps for Linux (GTK 4 / libadwaita), Windows (WinUI 3) and
Android (Jetpack Compose) were built on it. Every step was checked against the Swift app's own answers: golden
files (`core/golden`), recorded digests (`apps/apple/Tests/ChartizerTests/fixtures`), pixel comparisons of the
chart (`scripts/chart-compare.sh`) and of the AI-control answers (`scripts/control-compare.py`). The Swift copies
of the logic are gone; the Swift code is the Apple shells.

Code comments refer to these steps:

1. Pure functions with an existing bridge (bars, indicators, VWAP, symbols, option math, formulas …); then the
   Swift fallbacks were deleted.
2. File models (watchlists, layouts, portfolios, strategies, custom themes) and the sync merge.
3. Preferences and settings (prefs.json, settings.json, first-run report).
4. View logic (options chain and builder, payoff chart, financials, futures curve, net volume, event markers).
5. Feeds onto chartizer-data (Yahoo, crypto exchanges, Hyperliquid, CNBC, Deribit, FRED, SEC, the cache, logos).
6. Brokers (requests, answers, sign-in steps, the hub and brokers-first routing).
7. The chart onto the core's session and draw list (viewport, axes, crosshair, legend values, drawings, panes).
8. AI control: the tool registry, argument checks and most commands in the core (`cz_control`), served by the
   Mac, Linux and Windows.
9. Finish: the run-time switches (`CHARTIZER_RUST_CORE_OFF`, `CHARTIZER_RUST_DATA`) and every Swift fallback removed.

What is still open is in `docs/parity.md` ("Open items": differences between the platforms) and
`docs/follow-ups.md` (technical follow-ups). The full step-by-step log is in git history (this file before
2026-12-14).
