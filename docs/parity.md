# Feature parity: Mac, iPhone, Linux, Windows, Android

Rule (CLAUDE.md, "Five platforms"): every user-facing feature or behaviour change lands on all five platforms in the
same change: the logic in the Rust core, the UI on each shell. A platform is left out only for a reason recorded
here, as `n/a` with the reason in the row's notes.

Cells: `✓` the platform has it; `open` it doesn't yet and should (listed under "Open items" below, in the owner's
words); `n/a` it deliberately doesn't, with the reason in the notes ("n/a: …"). "Verified" is when it was last seen
working: in the Simulator for the iPhone (`sim`, `UI test`), in CI screenshots or tests for Linux, Windows and
Android (`CI`; workflows `linux.yml`, `windows.yml`, `android.yml`, artifacts `*-screenshots`).

`scripts/check-dod.sh` fails on a row without the eight columns, on a cell other than `✓` / `open` / `n/a`, on an
`n/a` row whose notes give no "n/a:" reason and on an `open` row whose notes don't say "Open:". The table was audited
against the code of each shell on 2026-12-14.

## Features

| Feature | Mac | iPhone | Linux | Windows | Android | Verified | Notes |
|---|---|---|---|---|---|---|---|
| Native look | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI; iOS 2026-12-12 sim | Liquid Glass on Mac and iPhone (material fallbacks before macOS / iOS 26), libadwaita on Linux, Fluent with Mica on Windows, Material 3 on Android |
| Shared logic: bars, indicators, VWAP, profiles, formulas, option math, portfolios, sync merge, symbols, chart draw list | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | One Rust core (`core/`); bit-identical on Apple, within 1e-9 elsewhere (goldens in core/golden) |
| Data: Yahoo (stocks, ETFs, indices, futures, FX, rates), Coinbase, Kraken, Binance, OKX, Hyperliquid, CNBC yields, Deribit DVOL, crypto market caps and dominance | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | chartizer-data |
| FRED series, optional FRED API key | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-14 tests | Mac / iPhone try FRED's free download first and use the key when it fails; Linux / Windows / Android need the key (FRED blocks the free download for them). The key stays in the OS secure store (Keychain, libsecret, Credential Manager, Android Keystore), never reachable through AI control |
| Crypto feed picker (venue, spot, perp) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | |
| Hyperliquid perp funding and open interest under the quote | ✓ | ✓ | ✓ | open | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI | Open: 1 |
| Index sources for NAS100 / US500 / US30 / US2000 (Hyperliquid perp, CME futures, cash index) | ✓ | ✓ | ✓ | open | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI | Open: 2 |
| Brokerage data sources (Schwab, E*TRADE, tastytrade, Tradier, Alpaca): order, on / off, sign in, test, status, setup help (ⓘ), Yahoo fallback | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI; iOS 2026-12-13 UI test | Core `chartizer_data::broker`; keys in the OS secure store; sign-ins per device. Not tested against live accounts |
| Interactive Brokers (Client Portal Gateway) | ✓ | n/a | ✓ | ✓ | n/a | 2026-12-13 CI | n/a: IBKR's gateway runs on a computer and is reached at localhost; a phone can't reach it (Android lists it as unavailable, with that reason) |
| Cache: last copy at once while refreshing, compact entries, 200 MB cap (least recently used out), Settings → Data Sources → Cache with Clear cache | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-14 sim, Linux build, Windows / Android CI | core cache.rs |
| Watchlists: several lists, sections, add / remove / reorder / move to a section, rename list or section | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI; iOS 2026-12-13 UI test | Core `WatchlistFile::apply` |
| Watchlist: collapse a section | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 3 |
| Watchlist tab strip (several lists side by side) | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 3 |
| Watchlist rows: live price and change, tick flash, names under symbols (futures, econ, bonds, crypto, "Spread") | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Core `chartizer_data::stream`, `names` |
| Watchlist rows: ticker logos | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 4. Core logo.rs picks the logo and logos.rs fetches and re-checks them; Apple and Linux draw them |
| Watchlist rows: flag, extended-hours price, D (delayed) / EOD badges | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 5 |
| Chart: 13 chart types, volume, last-price tag | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | The core's draw list, painted with Core Graphics / Cairo / Win2D / Android canvas |
| Chart style: bar thickness, area fill, baseline level and the other style settings | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 6 (themes and their colors are there) |
| Pan, zoom, crosshair and OHLC legend | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Drag / wheel; touch: drag, pinch, long-press crosshair |
| Zoom remembered per chart as candle width (holds across timeframes) | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 7 |
| Timeframes: all 24, starred ones as chips | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | prefs.json `tf.favorites` |
| Scale: log, %, invert, auto, ETH (floating capsule) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI |  |
| Price-axis stretch and double-click / double-tap to fit: main chart | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI; iOS 2026-12-13 UI test |  |
| Price-axis stretch: indicator panes | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-13 UI test; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 8 |
| Indicators: add, remove, panes, every input, source, MA type, line styles, levels, decimals, my default / reset | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Saved as Swift's Study shape |
| Moving averages editor (8 types, source, offset, width, dash) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI |  |
| VWAP anchors (period, bars in view, date) and ±σ bands | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 9 |
| Volume profiles (visible range, fixed period, style, outline width, opacity) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Opacity is a number field on Linux / Windows / Android, a slider on Apple |
| Net Dollar Volume | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | |
| Net Dollar Volume: one rule for leaving out a venue and for two markets of one venue | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-14 tests | A venue is left out when an excluded entry matches its code or title in any case; two markets of one venue (USD and USDT) add up. Core `net_volume::is_excluded` / `venue_plan` / `venue_sum`, which every shell calls (the Mac and iPhone through nvPlan / nvVenues, the others through chartizer-data) |
| Compare symbols, formulas | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | |
| Drawing tools (11), magnet, select / drag / delete / color, date & price range label | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI; iOS 2026-12-13 UI test | |
| Drawing tools strip folds to one button (AI: `set_preferences` `drawing_tools_folded`) | ✓ | n/a | ✓ | ✓ | open | Mac; Linux 2026-12-14 CI; Windows 2026-12-14 CI | n/a: the iPhone's drawing bar shows only while drawing (from the pencil), so there is nothing to fold. Open: 10 |
| Select a line, volume, profile or pane on the chart and remove it | ✓ | ✓ | ✓ | open | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI | Open: 11 (drawings can be selected everywhere) |
| Visual order of what's under the pointer, Arrange all | ✓ | ✓ | ✓ | open | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI | Open: 11 |
| Events: E / D bubbles and cards | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | |
| Financials: all five tabs, estimates, dividends | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Core fin_view |
| Futures curve and structure | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Core curve_view |
| Options: chain, expiries, greeks, all strikes | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | |
| Options: Columns choice | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 12 (Android shows three fixed columns) |
| Options: strategy builder (presets, legs, payoff at expiry and on a date, IV shift, stats) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Core options_view |
| Options: saved strategies; the window shows the strategy an AI agent builds | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 13 |
| Options: one rule for "same expiry" (which calendar day a leg's contract is matched on) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-14 tests | The same New York calendar day (the exchange's), whatever the device's zone. Core `option_chain::same_day` in `options_view` (adding a leg, presets, moving a strike), which every shell calls; the Mac and iPhone no longer pass their zone, and their chain table's leg marks and expiry strip use the core's New York day too |
| Options: payoff zoom (pinch / drag / double-tap, wheel on desktop) | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-13 UI test; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 14 |
| Panel title switches the symbol in place (Financials, Options, futures curve) | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 15 |
| Portfolios (PF: / PFGEO:), editor, list, duplicate, delete, Portfolios watchlist | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI |  |
| Typed dates with a calendar and presets (portfolio start, VWAP anchor) | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 16 (dates can be typed or picked, without presets) |
| Multi-chart grid (23 presets), per-chart timeframes, saved layouts | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | layouts.json in the Swift shape |
| Appearance, 8 theme families (light and dark), custom themes with editor, export / import | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI |  |
| Extended-hours shading color and opacity | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 17 |
| Time zone of the time axis, plus your own zone; right margin | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI |  |
| Settings: every setting, Reset to defaults | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Grouped as each platform does it (Mac tabs, iPhone pages, libadwaita pages, one Windows dialog, the Android Settings tab) |
| Sync (iCloud Drive on Apple, a picked folder elsewhere; same files) | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Core `chartizer_core::sync` |
| Settings export / import to a file | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 18 |
| Undo / redo of your own changes | ✓ | ✓ | ✓ | ✓ | open | iOS 2026-12-12 sim; Linux 2026-12-14 CI; Windows 2026-12-14 CI | Open: 19 (Windows undoes only AI changes) |
| Menus mark the current choice with a checkmark | ✓ | ✓ | ✓ | open | open | iOS 2026-12-13 UI test; Linux 2026-12-14 CI | Open: 20 (some menus do) |
| Menus in the platform's own place | ✓ | ✓ | ✓ | ✓ | ✓ | 2026-12-13 CI | Mac menu bar, iPhone touch menus, GNOME main menu, WinUI command bar, Android menus |
| Keyboard shortcuts (undo, timeframes, panels) | ✓ | n/a | ✓ | ✓ | n/a | Mac; Linux 2026-12-14 CI; Windows 2026-12-14 CI | n/a: touch apps, no keyboard expected |
| Several windows, window tabs | ✓ | n/a | ✓ | open | n/a | Mac; Linux 2026-12-14 CI | n/a: a phone app has one window. Open: 22 |
| AI control (MCP server, `chartizer-mcp`), off by default, Undo notice | ✓ | n/a | ✓ | ✓ | n/a | 2026-12-14 tests | n/a: the owner decided the iPhone and Android have no AI control: "no new way into the phone" (a phone app can't host a server other apps reach without opening it to every app on the device). Keys, sign-ins and the AI-control switch stay unreachable |
| AI control: window and grid commands, and undoing them | ✓ | n/a | ✓ | open | n/a | 2026-12-14 tests; Linux 2026-12-14 CI | n/a: no AI control on phones. Open: 23 |

## Open items

Gaps found in the 2026-12-14 audit (24 and 25 carried over from the port). Each lands on every platform that lacks
it, in one change. Technical follow-ups that aren't platform gaps are in `docs/follow-ups.md`.

1. Hyperliquid perps on Windows and Android don't show funding and open interest under the quote.
2. Windows and Android have no way to pick the source of NAS100 / US500 / US30 / US2000 (Hyperliquid perp,
   CME futures or the cash index); they always use the default and don't show which one (`list_index_feeds` and
   `set_index_feed` aren't available there either).
3. Watchlists on Android: sections can't be collapsed, and there is no tab strip of lists (one list at a
   time from a menu).
4. Android shows no ticker logos (watchlist rows, Financials, Options).
5. Watchlist rows on Android have no flag, no extended-hours price and no D / EOD badge for
   delayed data.
6. The chart style settings (bar thickness, area fill, baseline level …) are missing on Android;
   only themes and their colors can be set.
7. Android doesn't remember each chart's zoom: switching timeframes or restarting resets it.
8. The price axis of an indicator pane can't be stretched on Android (the main chart's can).
9. VWAP on Android has no anchor choice (period, bars in view, date) and no ±σ bands.
10. The drawing tools strip can't be folded on Android, and the AI command that folds it does
    nothing there.
11. On Windows and Android only drawings can be clicked and removed; lines, volume, profiles and panes can't,
    and there is no Visual order / Arrange all.
12. Options on Android have no Columns choice (Android shows only delta, bid and ask).
13. The Options builder on Android keeps its own strategy: no saved strategies (save, list, load),
    and a strategy an AI agent builds opens the Options window without showing it there.
14. The options payoff chart can't be zoomed or panned on Android.
15. On Android the Financials, Options and futures curve titles don't switch the symbol in place.
16. Date fields on Android have no presets menu.
17. The extended-hours shading color and opacity can't be set on Android.
18. Android can't export or import settings to a file (sync works).
19. Android has no undo / redo of your own changes.
20. Menus on Windows and Android don't all mark the current choice with a checkmark.
21. (Closed: every desktop has the Mac's keyboard shortcuts.)
22. Windows has one window: no second window or window tabs.
23. On Windows the AI agent's window and grid commands can't be undone, and `new_window` / `new_tab` answer that
    they aren't available.
24. (Closed: "same expiry" is the New York day on all five; the Mac and iPhone used the device's day.)
25. (Closed: on all five a venue is left out by code or title in any case, and a venue's USD and USDT markets add up.)

## Platform notes

- iPhone: everything the Mac does, touch-adapted; a feature counts only once it works in the running iOS app (the
  Simulator, `scripts/ios-smoke.sh` or the gesture UI tests in `scripts/ios-ui-tests.sh`). First-run defaults are
  identical on Mac and iPhone (`Store.firstRunReport`).
- Brokers: E*TRADE's authorize address percent-encodes "+" and the other reserved characters of the request token,
  and a NaN tastytrade / DXLink volume is 0, on every platform (2026-12-14; broker.rs, broker_swift.rs,
  BrokerRecordTests with canned answers only).
