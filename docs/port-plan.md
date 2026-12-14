# Port plan: one core, five platforms

Goal: Chartizer on macOS, iOS, Linux, Windows and Android from one repository. A Rust core holds the logic. Each
platform gets a thin native shell that looks native there:

| Platform | UI toolkit | Look |
|---|---|---|
| macOS, iOS | SwiftUI (existing) | Liquid Glass |
| Linux | GTK 4 + libadwaita (gtk4-rs, libadwaita-rs) | GNOME HIG, Adwaita |
| Windows | WinUI 3 (Windows App SDK, C#) | Fluent, Mica backdrop |
| Android | Jetpack Compose (Kotlin) | Material 3, dynamic color (Material You) |

The SwiftUI apps stay as they are. They switch to the Rust core only once it reproduces today's output exactly.

## Where the code is today (2026-12-13)

| Part | Swift lines | Notes |
|---|---|---|
| `Sources/ChartizerCore` | ~20,400 | Shared by Mac and iOS. 34 files import SwiftUI/AppKit/UIKit; the other ~6,750 lines are Foundation-only logic |
| `Sources/Chartizer` | ~3,700 | Mac shell, MCP server (129 tools) |
| `Sources/ChartizerMobile` | ~780 | iOS shell |
| `Sources/ChartizerMCP` | gone | stdio bridge: core/chartizer-mcp on every platform |
| Tests | 64 unit tests, 8 iOS UI tests | |

Foundation-only logic that ports directly: data providers (Yahoo, Coinbase, Hyperliquid, Deribit, brokers), symbol
translation (`Instrument`, `SymbolMap`, `FuturesInfo`), bar cleaning, indicators (31 kinds), VWAP, volume profile,
net volume, expressions (`SPY/QQQ`), portfolio math, options math (Black-Scholes-Merton, Black-76, IV solver, strategy
analysis), futures curves, watchlists, layouts, sync merge.

Logic that is mixed into SwiftUI files today and must be pulled out first:

- **Chart layout and drawing math** (`ChartView.swift`, 2,400 lines): price/time scales, the auto-fit, pane splits,
  axis ticks, candle geometry, drawings hit-testing, the crosshair. This is the biggest and hardest piece.
- **Grid** (`Grid.swift`): cell layout and sync rules.
- **Theme palettes** (`Theme.swift`): colors are SwiftUI `Color`; they become hex strings in the core.
- **Store** (`Store.swift`): app state and persistence, observed by SwiftUI. In the port the core owns the state and
  sends change events; each shell keeps a thin observable mirror.

## Architecture

```
core/                Rust workspace
  chartizer-core/    data, symbols, indicators, portfolios, options, layouts, settings, sync merge
  chartizer-chart/   chart layout → a draw list (rects, lines, paths, text runs with colors), hit-testing
  chartizer-ffi/     UniFFI bindings (Swift, Kotlin) + a C ABI (cbindgen) for C# / WinUI
  golden/            golden files produced by today's Swift code
apple/               (today's Sources/ + ios/; moves only when the switch happens)
linux/               GTK 4 + libadwaita app (Rust, gtk4-rs): draws the draw list with Cairo / GSK
windows/             WinUI 3 app (C#): draws the draw list with Win2D
android/             Compose app (Kotlin): draws the draw list on a Compose Canvas
```

- **The draw list is the contract.** The core turns (bars, indicators, style, viewport, size) into a flat list of
  primitives. Every shell only paints it and sends back gestures (pan, pinch, tap, long-press, axis drag). Charts then
  look the same everywhere, and the hard math is written and tested once.
- **Networking in the core** (reqwest + rustls, tokio-tungstenite for streams), so feeds behave the same everywhere.
  Each shell supplies only platform services through a callback interface: secure storage (Keychain, libsecret,
  Windows Credential Manager, Android Keystore), the app's data folder, and the sync folder.
- **Settings and defaults** live in the core (`Defaults` → `defaults.rs`), with the same JSON files, so a layout or
  watchlist file moves between platforms unchanged.
- **MCP** moves into the core as a library. Desktop shells (Mac, Linux, Windows) start the same socket server; mobile
  has none, as today.

## Phases

1. **Rust core with golden tests** (branch `port/rust-core`; `main` stays shippable).
   - A golden generator in Swift (`swift run chartizer-golden`) writes today's outputs for fixed inputs to
     `core/golden/*.json`: symbol translation for every row of the tables, bar cleaning, all indicators on recorded
     bars, portfolio series, option prices, greeks and IV, strategy analysis, futures curves, sync merges, and later
     chart draw lists.
   - The Rust tests must match the goldens exactly (floats compared to 1e-9 relative, the same as the Swift tests).
   - Order: models + symbols → bar cleaning + indicators → portfolio + options → data providers (recorded HTTP
     fixtures, no live network in tests) → watchlists/layouts/settings/sync → chart layout and draw list.
2. **Linux** (GTK 4 + libadwaita): watchlists, chart, search, settings. CI on GitHub Actions `ubuntu-latest` builds
   it, runs it under Xvfb/Broadway, and uploads screenshots as artifacts.
3. **Windows** (WinUI 3, unpackaged): the same screens. CI on `windows-latest` builds it, launches it and uploads
   screenshots.
4. **Android** (Compose, Material 3): the same screens as iOS. CI builds the APK. Locally a headless emulator
   (one system image) runs the UI tests and takes screenshots.
5. **Switch Mac and iOS to the core**: the Swift shells call the core through UniFFI, one module at a time, behind the
   same tests (64 unit, 8 UI, the smoke test, the MCP sweep). Only when everything matches, and never on the owner's
   running app before full parity.
   **Done (default since this branch):** the Mac and iOS apps link the core as a static library
   (`scripts/build-rust-core.sh` → `build/rust/ChartizerFFI.xcframework`) and every platform-neutral function the
   Swift app had runs on it, with the Swift copy kept as the fallback (`CHARTIZER_RUST_CORE_OFF=1` at run time,
   `CHARTIZER_RUST_CORE=0` at build time; both later removed for most of it, see "Moving the rest"). Not UniFFI: a hand-written C ABI. The hot paths are direct calls with
   pointers and lengths (`swift_fast.rs`: bars cross as Swift's own `[Bar]` storage, a chart's studies in one call,
   Heikin-Ashi cached per bar set, symbol answers memoized), the rest JSON (`cz_swift_call`). On 5,000 bars the Rust
   paths are at or below the Swift ones (RustCoreTests.testPerformance); the release profile (LTO, one codegen unit,
   unwinding kept for catch_unwind) and the linker's dead stripping keep the Mac binary at ~7.6 MB (5.5 MB Swift-only).

`docs/parity.md` gets Linux, Windows and Android columns as screens land. A row is verified only from a screenshot
or a test in that platform's CI.

## Risks and hard parts

- **ChartView extraction.** Layout math and SwiftUI drawing are interleaved across 2,400 lines. It has to be split in
  Swift first (pure layout → draw list), proven equal on screen, and only then ported. That's the largest and
  riskiest piece of work.
- **Numerical drift.** Indicators chained over thousands of bars (EMA, Wilder smoothing, IV bisection) can drift in
  the last bits if the order of operations differs. The ported code mirrors the Swift order of operations; goldens
  catch drift.
- **Yahoo endpoints** (crumb and cookie for options, v8 chart): unofficial, and they behave differently with
  non-browser TLS fingerprints. They need checking from Linux and Windows runners, not just the Mac.
- **Broker OAuth and keys**: each platform needs its own secure store. Keys are never in CI; broker tests use recorded
  fixtures only.
- **iCloud sync** exists only on Apple platforms. Elsewhere sync is a user-chosen folder (Dropbox, Syncthing,
  OneDrive), which the existing folder-based merge (`CHARTIZER_SYNC_DIR`) already supports.
- **WinUI 3 in CI**: building works on `windows-latest`. Screenshots of a running WinUI app on a headless runner need
  a desktop session; the fallback is rendering the chart offscreen with Win2D for the screenshot artifact.
- **Fonts and text metrics** differ per platform, so axis labels lay out differently. The core asks the shell to
  measure text (callback) instead of guessing.
- **Scope.** The Mac app has ~130 MCP tools' worth of features. The first versions of Linux, Windows and Android
  cover watchlists, charts (all chart types and indicators), search and settings. Options, financials, curves and
  portfolios follow, tracked in parity.md.

## Machine constraints for this work

- Rust (stable, aarch64-apple-darwin) is installed. Android Studio / SDK with one emulator image is approved; install
  the minimum (command-line tools, one system image).
- Stop if free disk drops under 25 GB; clean `target/`, DerivedData and Gradle caches as work goes.
- CI uses GitHub's free runners on the public repository. No secrets in CI, no paid resources, no store publishing.

## Moving the rest of the logic into the Rust core

Each piece moves in one commit: route Swift to the core, add an equivalence test against the Swift behaviour, then delete the Swift copy. Tests, check-dod, iOS checks on throwaway simulators and CI stay green at every commit. Speed, binary size and idle memory are tracked per step.

Status at the start (port/rust-core): the Swift app calls Rust in 13 files (~60 call sites) for pure functions only. It never calls `cz_call`, `cz_control` or the chart session, so most of core/ is duplicated.

### 1. Pure functions with an existing bridge, then delete the Swift fallbacks
- [x] USSession.of, isPerp, cryptoParts, Elapsed.format, Interval.base
- [x] ChartTimeZone (timezones.rs), Instrument / OCC / translators (instrument.rs)
- [x] SymbolNames + FuturesInfo labels (names.rs, futures.rs), Magnet (drawings.rs)
- [x] Volume profile helpers, calendar period start, OptionDays, Currencies.major, Color.normalizedHex
- [x] Expr.eval / bucket; OptionStrategy value / pnl / greeks / entryCost; OptionMath intrinsic / years
- [x] StudyKind metadata, PriceSource, MovingAverage values / title, Study.styled (IndicatorDefaults is prefs persistence: step 3)
- [x] Delete the Swift fallbacks: TA, per-study compute, VWAPCalc, BarCleaner, resample / aggregate / candles / Heikin-Ashi, symbol rules, option math

Done: the Swift copies are gone and the Rust core is required (no `CHARTIZER_RUST_CORE=0` build). Kept for later
steps: ChartTimeZone short / abbr / second (Foundation zone names and DST), SymbolNames' cache and builtInName
(search, step 4: builtInName moved), IndicatorDefaults (prefs, step 3), and the Swift fallbacks behind `CHARTIZER_RUST_CORE_OFF` for
Expr.parse / combine, VolumeProfile.build / fixed, PortfolioEngine, financials key / quarterLabel and
the Yahoo parse (gone in step 9; CurveStructure's went with the futures curve in step 4). FuturesInfo month names are now always English (they used the device locale).

### 2. File models through existing core families
- [x] Watchlists + edits + LocalWatchlists (watchlist.rs)
- [x] Layouts + grid math (layouts.rs, grid_call); WindowsFile and multi-window state stay shell-side
- [x] Portfolios file + editor + PortfolioBook (portfolios.rs, portfolio.rs): the file, new / copy names (a long name
  whose 24-character symbol cut off the number made the copy-name loop spin forever: the core now shortens the base
  past a bound no real list reaches), the symbol name, problems, weights and their summary, Save's tidying, the
  composition's figures, the return since the start, the symbols whose currency to look up and the "PF:" / "PFGEO:"
  key (PortfolioEditor in Portfolio.swift is the wrapper). Left in Swift: PortfolioBook's locked cache of portfolios and
  results, the SymbolNames currency cache, the started-on date (locale), `isPortfolio` (a prefix test on every symbol
  loaded), and the name comparisons (Swift's == treats canonically equivalent text as equal). The engine's Swift
  fallback behind `CHARTIZER_RUST_CORE_OFF` went in step 9.
- [x] Themes: built-ins, custom themes, import / export (theme.rs); appearance observer stays native: themes.json's
  text, unique names, normalize, export, the built-ins (decoded from the core's themes.json) and colors / apply-colors.
  Left in Swift on purpose: `ChartTheme.resolve` and `apply(ChartStyle)`, which run for every drawn color (a JSON call
  each would cost frame time), and the small import / create / update glue around the core's pieces.
- [x] Sync merge (sync.rs); bookmarks, NSFileCoordinator and the iCloud container stay native
- [x] Option strategies file (strategies.rs)

Step 2 done: the files' text comes from the core (`chartizer_core::swift_json`: Foundation's `JSONEncoder` and
`JSONSerialization` output byte for byte, including JSONSerialization's `%.17g` numbers and its key order), Swift only
reads and writes the bytes (FileModels.swift, swift_files.rs). FileModelTests checks every answer against the Swift
code's, recorded before it was deleted (Tests/ChartizerTests/fixtures/file-models: watchlists, layouts, sync, files, themes, portfolio-editor).
watchlists.json is now written with sorted keys: Swift's encoder without `.sortedKeys` wrote them in its per-process
hash order, a different order each launch. The other platforms now write the Mac's bytes too (watchlists, sync merges).

### 3. Preferences and settings
- [x] Extend prefs.rs from 10 to all ~28 keys (chart.layers, crypto.feeds, curve.overlays, data.sources, draw.*, fin.tab, index.feeds, options.*, settings.section, sync.*, themes.families, watchlist.*):
  all 36 keys the apps keep in prefs.json (`prefs::KEYS`), each read as the Swift call sites did (Foundation's
  `as? Bool / Int / Double / [String] / [String: String]` on what `JSONSerialization` parsed, then the shipped default;
  the favourites' picker order, the three column widths, the former data-source orders), the file read like
  `JSONSerialization` (a trailing comma is fine, a repeated key keeps its first value) and written byte for byte
  (swift_prefs.rs). Defaults.swift's values come from the core (`prefs::shipped`). LocalPrefs keeps the file I/O and the
  saved dictionary; its typed accessors (`bool`, `int`, `double`, `string`, `strings`, `stringMap`, `doubles`) read the
  core's `resolved` map. PrefsModelTests checks the answers on ~1,600 files against the recorded Swift ones
  (fixtures/file-models/prefs.json) and every former Defaults.swift value. Other platforms' `Prefs::merge_into` now
  writes the Mac's bytes too.
- [x] Store UIState (settings.json) onto session settings; DateField; FirstRun (ui_state.rs, swift_prefs.rs): settings.json
  is read as Swift's `JSONDecoder` read Store.UIState (the synthesized decoders' rules for Study, Drawing,
  MovingAverage and their options, ChartStyle's lenient decoder, UUIDs in any case, `JSONDecoder`'s number rules) and
  Swift builds its typed state from the core's normalized text; the file's text, the averages' de-duplication, the
  themes an older file gives (the old theme's family is looked up in Swift, custom themes included), the saved price
  scale and watchlist width, the first-run report (ChartStyle's shipped defaults are `prefs::shipped()["chartStyle"]`)
  and IndicatorDefaults' templates are the core's. SettingsModelTests checks them against the recorded Swift answers
  (fixtures/file-models/settings.json, indicator-defaults.json) and the reading against `JSONDecoder` itself on ~400
  bent files. Linux, Windows and Android save chart.json (synced as settings.json) in the Mac's encoding with the keys
  the Mac needs (`sync::overlay`); their own extra key (`magnet`) is kept beside them. DateField stays native (below).

### 4. View logic already in the core
- [x] Search (search.rs, core/chartizer-ffi/src/swift_search.rs): ExchangeName, instrumentKind, builtInName (memoized
  per symbol: SymbolNames.describe asks on every redraw), the built-in table, the instant search and the full search's
  assembly (built-ins, the continuous future, the watchlists, crypto pairs, Yahoo's search answer read as
  `JSONSerialization` reads it). Swift keeps the fetches (Yahoo chart / search, the crypto directory) and the
  watchlist symbols' names (SymbolNames' cache, legend labels), passed in. Checked against the recorded Swift answers
  (RustCoreSearchTests, fixtures/rust-core/testSearch.json: ~22,000 inputs, malformed answers included). Found on the
  way: the futures-name month cut (`,Feb-2027`) ran on bridged NSStrings, where ICU's `$` also matches before one final
  line terminator, while the typed query's `CL1!` test ran on a Swift String, where it doesn't; the core does both.
- [x] Financials data (financials.rs, core/chartizer-ffi/src/swift_fin.rs): Yahoo's timeseries and quoteSummary
  answers, Nasdaq's forecasts and SEC company facts are read and merged by the core (parse, merge, release revenue,
  forecasts, assemble); Swift keeps the fetches (crumb session, SEC disk cache) and the typed model, built from the
  core's answer (`RustFinancials`). Checked against the recorded Swift answers (RustCoreFinancialsTests,
  fixtures/rust-core/testFinancials.json: 260 generated cases of all four sources, broken ones included). Found on the
  way: Darwin's `JSONSerialization` reads a number with more than 17 significant digits (or an integer outside
  Int64 / UInt64) as an NSDecimalNumber, whose `doubleValue` can be a few bits off the nearest double; and serde_json's
  own float reading isn't always the nearest double. `swift_json::parse_serialization` now does both as Foundation
  does. Also Swift's lenient `DateFormatter` ("2024-1-5", " 2024-01-05", "2024/01/05", "December 2025") and
  `Double(String)` (hexadecimal) are followed.
- [x] FinancialsView logic (fin_view.rs through swift_fin.rs): bar groups with their period labels and surprises,
  dividends by quarter / year, as paid and specials, the "nice" axis (AxisScale, also the futures curve's), the
  estimates fan's points and footnote, the source note; `quarter(reportedOn:)` / `upcomingQuarter` (financials.rs).
  The SwiftUI views keep only layout and text formatting of what the core gives.
- [x] Event markers (events.rs `layout_markers` / `marker_hit`): the chart's E / D bubbles' rows and colors (an
  earnings bubble without its own numbers takes its reported quarter's) and the bubble under the pointer, per frame
  through direct C calls (`cz_marker_layout`, `cz_marker_hit`; testPerformance "marker layout ×100": 0.805 → 0.25 ms).
  Checked against the recorded Swift answers (fixtures/rust-core/testFinView.json: ~75,000 results, 0 differences)
  and in hidden copies (HEAD vs new: get_financials / get_estimates / get_events for 20 symbols, the 15 financials
  panels of KO / AAPL / COST and the chart with its bubbles pixel-identical).
- [x] Option chains (option_chain.rs): the Yahoo v7 and Deribit book-summary answers to a chain (Swift fetches the
  bytes; Deribit names read as Swift's `dMMMyy` DateFormatter reads them, Yahoo's contract order kept), the IV /
  greeks / theo of every contract, `OptionVenue.of` (the crypto directory's base first) and the expiry-day helpers
  (`closeOf`, `utcDay`). Checked against the recorded Swift answers (fixtures/rust-core/testOptionChains.json:
  ~11,800 results incl. ~570 malformed bodies, 0 differences).
- [x] Strategy builder (options_view.rs, presets.rs): the presets table (groups, views, blurbs, legs, `named`), legs
  from the chain or the model (`LegEdit` keeps the Swift legs' ids), presets around the money on a chain or on round
  futures strikes, the later expiry of calendars, moving a leg's strike, the − / + steps, "Add leg" at the money,
  niceStep, realizedVol, round strikes. "Same expiry" is the device's calendar day. Checked against the recorded
  Swift answers (fixtures/rust-core/testStrategyBuilder.json: ~18,000 results, 0 differences).
  Follow-up (parity: pick one rule for every platform later): "same expiry" (a chain's contract taken for a leg, a
  moved strike's fill) is the device's calendar day on the Mac and iPhone (`add_theoretical_leg_in` / `set_strike` with
  the device zone) but the New York day on Linux, Windows and Android (`add_theoretical_leg`, `oc::same_day`).
- [x] Options view (options_view.rs): the chain table (columns with data, strikes shown, ATM row, spot line, fit
  scale, every cell's text; one call per chain / setting / width, kept until one changes), compactMoney /
  compactSigned, and the payoff chart's P&L range, round ticks with labels and hover readout (per frame: direct C
  calls `cz_payoff_range`, `cz_payoff_ticks`, `cz_payoff_readout`) and its zoom after a scroll, drag, axis drag or
  pinch (`PayoffView.clamped` too). Text formatting follows Swift's `String(format:)` (`printf_f`), so the payoff
  axis on every platform now labels 0 "0.00" as the Mac does. Checked against the recorded Swift answers
  (fixtures/rust-core/testOptionsView.json: ~17,000 results, 0 differences) and in test copies (the Options panel
  with a strategy and its payoff chart: 1 pixel of 3.3 million differs).
- [x] Futures curve (curve_view.rs `model`, futures.rs `CurveSpec`): which curve a symbol charts (the table and
  aliases), its contract months, their labels, the curve's shape, and what the window shows besides the drawing:
  the summary tiles, each contract's past closes (1W / 1M / 3M / 1Y), the value axis for today plus the shown
  overlays, the hover tips and the table cells (one call per contract set / overlays / minute, kept while hovering).
  The MCP `get_futures_curve` reads the same model. Swift keeps the fetch (CurveProvider) and the drawing. The core's
  own curve chart, summary, tip and table (the other platforms) now come from the same model, so their axis and
  `String(format:)` texts match the Mac's. Checked against the recorded Swift answers
  (fixtures/rust-core/testFuturesCurve.json: ~3,300 results, 0 differences).
- [x] Net volume (net_volume.rs through swift_nv.rs): a portfolio's legs (side, FX pair into the base currency), which
  crypto markets to read and which venues were left out, each leg's dollar volume per bucketed time, the venues'
  wash-trade filter (Swift's sort for the medians: a NaN stays where it was), FX conversion, adding the legs up, and the
  indicator's lines and venue note. The lines' values per bar go through a direct C call (`cz_nv_line`: 5,000 bars
  in 0.22 ms). Swift keeps the fetches (its providers, brokers first, and the crypto directory) and the cache. A venue's
  bars now line up in the venue plan's order rather than in the order the fetches finish; that only matters for two
  markets with the same name. Checked against the recorded Swift answers (fixtures/rust-core/testNetVolume.json: 712
  results, 0 differences).
  Follow-up (parity: pick one rule for every platform later): on Linux, Windows and Android (chartizer-data
  extras.rs) a venue is left out by its code or title in any case, and two markets of one venue (USD and USDT) add
  up. On the Mac and iPhone a venue is left out by its exact code only, and the last market read under a name counts.

Done: the screens' non-UI logic runs in the core. Swift keeps the fetches the data agent hasn't moved, the views'
layout and drawing, and thin wrappers.

### 5. Feeds onto chartizer-data
- [x] Port what's missing first: FRED, CNBC and DVOL fetches, crypto market cap (CMC / Gecko), WTIRoll, Hyperliquid (markets, bars, contexts, perp stats), IndexCFD choice / freshness, FeedDelay, DataValidation
  Done so far: FRED, CNBC and DVOL (fred.rs, cnbc.rs, dvol.rs), crypto market caps (cap.rs), Hyperliquid (hyperliquid.rs, a fifth `Venue`), WTIRoll (wti.rs), DataValidation's checks and table (chartizer_core::validate), FeedDelay and IndexCFD's pick,
  automatic choice, titles and freshness (chartizer_core::feeds; chartizer-data index.rs routes index names on the
  other platforms). Swift keeps thin wrappers (RustData.swift, core/chartizer-ffi/src/swift_data.rs, swift_feeds.rs);
  IndexCFD keeps reading the saved pick and asking BrokerHub whether a connected broker carries the future (brokers
  are step 6). Checked against the recorded Swift answers (core/chartizer-data/tests/{fred,cnbc,dvol,wti}.rs,
  RustCoreFeedsTests). Transport: chartizer-data plans, pages, caches and parses; on Apple the bytes go through
  URLSession (`cz_set_http` / `cz_http_reply`), because FRED's bot manager drops non-Apple, non-browser clients that send the
  app's User-Agent (ureq / rustls and curl; elsewhere FRED needs the person's own API key, see below and fred.rs) and URLSession follows the system's proxy, VPN and cellular rules; the
  other platforms use ureq. Caches go to the folder the shell sets (`net::set_cache_dir`: Platform.cacheDir).
- [x] FRED API key on all five platforms (fred.rs, chartizer-ffi fred_call.rs): one rule in the core. Where FRED's free download works (the Mac and iPhone, URLSession) it is tried first, and FRED's official API (api.stlouisfed.org, series/observations) serves when it fails (blocked, timed out, an error) and a key is set; without a key the Mac and iPhone behave as before. On Linux / Windows / Android the API serves whenever a key is set, else a FRED series answers "Add a free FRED key in Settings …" with FRED's key page. The source label says which served ("End of day (FRED API)"; feedDelay and index::feed_delay). The key is set only by the person in Settings > Data sources (a masked field, Remove, a link to FRED's key page) and kept only in the OS's secure store, next to the brokers' items (Keychain item "fred.key"; libsecret / Credential Manager service "Chartizer", account "fred.key"; Android: encrypted with the Keystore key, item "fred.key"); the shell hands it to the core in memory (fredSetKey), which never hands it back, and errors that would carry the request's address have it taken out. AI control sees only the read-only `fred_key_set`. Tests: a fake key and a mock FRED only (tests/fred.rs api_key_rule; FREDKeyTests with the memory store; the no-secrets checks in tests/control_more.rs). Windows and Android: compiled by CI only (no .NET or Gradle on the Mac). Linux / Windows / Android behaviour change: FRED series and the bond yields' FRED fallback, without a key, now answer the "add a key" message instead of a network error
- [x] Yahoo bars (cz_yahoo_fetch_bars: the chart request, parse and FX fix in chartizer-data, the bars cross as is), quotes (with the pre/post-market `ext` price, names and currency), events, splits and SEC report dates fetched by chartizer-data through URLSession (`net::send`); Swift's own fetch stays as the CHARTIZER_RUST_DATA=0 / RUST_CORE_OFF fallback for bars and quotes. Checked against Swift's reading (tests/yahoo_events.rs, tests/yahoo_quotes.rs) and with CHARTIZER_VALIDATE against the previous build
- [x] Crypto exchanges (swift_crypto.rs): the market lists (cached in Platform.cacheDir; the Mac's older cache file still reads), routing, the Feed menu's markets, search hits, bars with the stitched older history and its sources, quotes and perpetual stats from chartizer-data (crypto.rs) through URLSession; Swift keeps the feed choices and thin wrappers (CryptoDirectory, MultiCryptoProvider); CoinbaseProvider is gone. Checked against verbatim copies of the Swift code (tests/crypto_swift.rs). The core's search also takes "BTC-USD" and padded queries, which found nothing before
- [x] Streams: the websockets stay URLSession's (CryptoStream.swift); their subscribe messages and trades (with each trade's own time) are chartizer-data's (stream.rs `subscribe_messages`, `parse_trades`), and so is the bad-tick guard's rule (`tick_guard`, used by Store.acceptPrice and the other platforms' Board). Quote polling keeps Swift's timer and calls the routed quotes. Checked against verbatim copies of the Swift code (tests/stream_swift.rs) and live in a test copy (CHARTIZER_TICKLOG)
- [x] Step-4 fetches: financials (Yahoo timeseries / quoteSummary / Nasdaq in Yahoo's crumb session, SEC company facts kept a day on disk), the options chain's Yahoo v7 call and Deribit's book summary, and each futures-curve contract's chart come from chartizer-data; the parsing stays step 4's. The crumb session's cookies: `net::send_in` names the session; on Apple URLSession keeps it in its own in-memory jar (X-Chartizer-Session header, RustData.perform), elsewhere a ureq agent with its own cookie store. Checked live on both paths (RustDataTests.testLiveSessionFetchesThroughRust, tests/session_live.rs) and the curve reading against a verbatim copy (tests/curve_swift.rs)
- [x] RoutedProvider's leaves (leafBars / leafQuotes) are routed by the core (chartizer_data::router, FFI routeBars / routeQuotes; Swift's RustRoute hands it the feed picks and ETH setting and notes the names, currencies and crypto sources it gives back). Checked live against the Swift routing on the same answers (RustDataTests.testLiveRoutingMatchesSwift: 18 symbols of every source, 4 timeframes, quotes: 0 differences). lib.rs's routing for Linux / Windows / Android is now the same code, so these change there: brokers are asked only for what Yahoo would serve (not crypto, CNBC, FRED, DVOL or market caps); the WTI fix applies to the broker's or Yahoo's raw daily bars before cleaning (it cleaned first); CNBC's fallback goes through the brokers and Yahoo and is cleaned as CNBC; a symbol with no free source answers "No free data source for … yet"; crypto quotes use the picked feed
- [x] Formulas ("AAPL/COST", "(NVDA+AMD)/2") are combined by the core's router too (router::bars / formula_bars / quotes; routeBars and routeQuotes take them): the tickers' routed bars fetched side by side and matched by date in the device's time zone (Swift passes TimeZone.current; lib.rs, for Linux / Windows / Android, the device's zone too: local_zone(), where it used New York), a formula's quote from its tickers'. Checked live against ExpressionProvider on the same answers (testLiveRoutingMatchesSwift: 6 formulas, one with a ticker that has no data, at D / W / 1h / 5m and once more in Asia/Tokyo: 0 differences). Linux / Windows / Android: a batch of quotes now answers formulas too (only a single quote did), and a formula's quote asks the brokers only when the call does
- [x] Portfolios ("PF:NAME", "PFGEO:NAME") are built by the core's router as well (router::portfolio_bars and quotes, with `RouteLeaf`: each holding's routed bars, its currency, its Yahoo dividends; the device's zone). The Mac and iPhone hand the core their book on every change (FFI portfoliosSet from PortfolioBook.set) and the holdings' currencies SymbolNames knows; PortfolioBook.result reads the core's latest daily series (portfolioResult). PortfolioEngine.run stays as the CHARTIZER_RUST_CORE_OFF fallback. Checked live against the Swift engine on the same answers (testLiveRoutingMatchesSwift: a mix with a Tokyo stock, crypto, a short, dividends and monthly rebalancing; a GBP portfolio with a pence-quoted holding; one with a holding without data; a missing name; at D / W / 1h / 5m, in Asia/Tokyo, quotes and the stored daily result: 0 differences). Behaviour changes: on the Mac and iPhone a portfolio's series is kept a minute per timeframe (the core's cache), and a holding's failure reads "No data for X in NAME: <the source's message>" (Swift showed the raw error, badResponse("…")). On Linux / Windows / Android: a crypto holding quoted in USDT / USDC counts as USD (no FX series asked), dividends are asked only for holdings Yahoo serves, PFGEO's holdings are quoted with the rest, and a portfolio quote builds its daily series after the quotes rather than beside them
- [x] The broker hub on the Mac and iPhone is the core's (chartizer_data::broker: order and on / off, statuses, the served-by record, route_quotes / route_bars / route_option_chain / route_search; BrokerHub.swift and BrokerFirstProvider are thin wrappers keeping the Keychain, prefs.json and URLSession). Checked against the Swift hub's recorded routing (Tests/ChartizerTests/BrokerRoutingTests.swift, fixtures/brokers/routing-swift.json: order, on / off, a refused sign-in, a failing broker, chains, search). Behaviour changes: route_bars gives a broker's bars as the Mac's adapters did (`chart_bars`: at the broker's own bar size where that is the timeframe, not sorted and resampled; Linux / Windows / Android change accordingly); E*TRADE's last use is now saved back by every shell (`take_saves`); on the Mac and iPhone an E*TRADE or Schwab sign-in known to have run out shows "Sign in again" without a request first (the core's implied status), and a disconnect drops that broker's served-by records (the Swift hub kept them until replaced)
- [x] Symbol search's two requests (Yahoo's chart for a continuous future, Yahoo's search) made by chartizer-data (`search_fetch`); the reading was already the core's (`searchAssemble`). URLs as URLComponents / `.urlPathAllowed` built them (tests/search_urls.rs)
- [x] ureq behind chartizer-data's `native-http` feature (default on; chartizer-ffi passes it through): the Mac and iOS slices are built with `--no-default-features` (scripts/build-rust-core.sh), so every request goes through URLSession; stripped Mac binary 9,944,080 → 9,532,544 bytes. The websockets (tungstenite, rustls, webpki-roots: chartizer-data's stream threads and tastytrade's DXLink fetch) are in the same feature, since on Apple Swift keeps the sockets: → 8,544,976 bytes
- [x] Remove the legacy TradierProvider (unused: Tradier is a broker source, step 6)
- [x] Leaner cache (cache.rs, logos.rs; all five platforms): a 200 MB cap with LRU eviction on writes; SEC company
  facts kept as the parsed series (an older raw `CIK….json` is read once, replaced and removed); financials, events and
  dividends kept compactly on disk and shown at once while they refresh (Financials window spinner on every platform);
  event markers load after the bars everywhere (cz_chart_events_wait / _apply on Windows and Android, Linux grid
  cells); logos re-checked after a week (If-Modified-Since, else hash) and redrawn only when they changed; Settings →
  Cache with Clear cache on every platform. Measured (2026-12-14, 20 large US stocks): a Mac test copy's cache after
  browsing them (chart, Financials, events) is 1.3 MB (SEC series 3–8 KB a company instead of SEC's raw companyfacts
  answer; financials ~25 KB, events ~15 KB, logos 192 KB); the Financials window after a restart shows its copy in
  0.3 ms (median) instead of 2.2 s of fetching, events 168 ms → 0.2 ms (chartizer-data harness, cold vs disk copy).
  Follow-ups: the transport doesn't hand response headers back, so logos send If-Modified-Since with the last check's
  time instead of the server's ETag / Last-Modified (a changed image is still caught by the hash); the cap is fixed
  (no setting yet); SEC's company_tickers.json (~1 MB, once per run) isn't kept on disk; no read-only `get_cache_status`
  AI-control tool yet (the tool lists are recorded in several fixtures; add with the next control change);
  Linux, Windows and Android show no ticker logos yet (logos.rs is ready for them).

Done: every feed runs on chartizer-data on all five platforms; Swift keeps the URLSession transport, the sockets
and thin wrappers (the Swift copies, the CHARTIZER_RUST_CORE_OFF / CHARTIZER_RUST_DATA=0 fallback, went in step 9).

### 6. Brokers
- [ ] All six adapters + OAuth1 signing + routing through broker_call; Keychain, the system-browser sign-in and the paste-back screen stay native. Read-only, with the no-order-endpoint test kept.
  Progress: the Swift adapters' requests and answers are recorded (BrokerRecordTests, fixtures/brokers/swift-recorded.json:
  53 cases over all six brokers, plus OAuth 1 headers, URLComponents' query encoding, DXLink candles, broker symbols,
  texts); the core's adapters give the same on every case (core/chartizer-data/tests/broker_swift.rs, 0 differences).
  The Mac is the reference for every platform: without an expiry asked for, a chain is the first expiry ahead (was about
  a month out on Linux / Windows / Android); query strings are written as URLComponents writes them; E*TRADE's last use
  lives in the credential (the shell saves it) and its quotes carry the after-hours price (`Quote.ext` / `ext_label`);
  bars are resampled as each Swift adapter did (`broker::chart_bars`); tastytrade search symbols use "." ("BRK.B"). Texts: `blurb_apple` / `setup_steps_apple` say "this Mac" / Terminal.
  Switch-over: the Mac and iPhone run the core's adapters (core/chartizer-ffi/src/swift_broker.rs; `RustBrokerClient` in
  Brokers.swift is the one adapter). The core builds every request and reads every answer, the sign-in steps included
  (E*TRADE request / access token and its OAuth 1 signing, Schwab's pasted address and code exchange, tastytrade's
  check, IBKR's sign-in check); Swift sends the requests with URLSession through one C callback (`cz_broker_set_http`,
  answered on a queue of its own), keeps the Keychain (`BrokerSecrets.store`: a dictionary in tests), the browser
  page, the paste-back screen and DXLink's websocket. The Swift adapters, OAuth1, AccessTokens and their parsers are
  gone; BrokerRecordTests replays the recording through the wrappers (0 differences). Still in Swift: BrokerHub's order
  / on-off / status / served-by record, BrokerFirstProvider's fallbacks and `label` (orchestration over Swift's prefs
  and notifications; the core's `route_*` serve the other platforms).
  Follow-ups, done 2026-12-14 in the core for every platform (a behaviour change on the Mac and iPhone too): a NaN
  DXLink volume is 0 (`dxlink::parse_compact`; was NaN); E*TRADE's authorize address percent-encodes "+" and the other
  reserved characters of the request token and key (`etrade::authorize_url`, RFC 3986 `oauth::encode`; URLComponents
  left "+", which a server may read as a space). Tests on canned answers: tests/broker.rs, broker_swift.rs and
  BrokerRecordTests (the recording kept as made; `sinceRecording` / the dxlink row note the two changes).

### 7. Chart onto the core session and draw list (largest, riskiest)
- [x] Port Layers (visual order) first: `chartizer-core/src/layers.rs` (shipped rank, present keys, resolve, moves,
  titles) serves Layers.swift (memoized wrappers, one JSON call when the chart's studies / compares / order change),
  the control commands (control/more.rs) and the core's draw list (`Chart::layers`, set by the session from prefs
  "chart.layers"; the draw list used to put compares behind overlays and ignore the saved order). RustCoreTests.testLayers:
  9,769 answers recorded from the Swift copy, 0 differences; "layer order ×100" 0.783 ms (Swift) → 0.054 ms.
  Undo / redo of a visual-order change puts the live session's order back (control/more.rs `restore_snap`).
- [x] Pixel and frame-time check for the chart pieces: `scripts/chart-compare.sh <old app> <new app>` (ChartCapture.swift:
  each chart's canvas drawn offscreen with the same `draw`, `CHARTIZER_CHART_PNG`, `CHARTIZER_FRAME_BENCH`). Two copies of
  one build: 0 pixels differ on all 11 steps; offscreen draw 0.55–1.37 ms per step, within ~5 % between copies.
- [x] Viewport, zoom, pan, auto-scale and price scales (log / percent / inverted, hand-set range, saved stretch and
  shift): `chartizer-core/src/viewport.rs` (`fit`, clamps, scroll / drag pan, wheel / pinch / set zoom, axis stretch,
  price pinch and drag, the scale saved from a hand-set range), used by `Chart` and by ChartViewport.swift through
  direct calls (`cz_chart_frame`, `cz_viewport`: numbers in stack tuples, the bars and a compare line as their own
  storage; `Bar` is `repr(C)`). RustCoreTests.testViewport: 11,400 answers recorded from the Swift copy, 0 differences.
  `chart-compare.sh` old (428985e) vs new: 0 pixels differ on all 11 steps; offscreen draw and live-tick frames
  unchanged (within run-to-run noise); "viewport frame ×100" 0.039 ms (Swift) → 0.032 ms. The per-point mapping
  (`Frame.x`, `y`, `price(atY:)`) stays in Swift as the painter's arithmetic (same formulas as the core's `Frame`).
- [x] Axis ticks and labels, crosshair and grid sync: `chartizer-core/src/axis.rs` (price-axis values and their y, the
  time axis's labelled bars and levels, the crosshair's bar, x and price tag, the bar another chart's crosshair time
  falls on), used by `Chart::render` and by ChartAxes.swift in one direct call a frame (`cz_chart_axes`); Swift formats
  the texts (locale-aware dates) and draws. The price-axis loop now stops after 1000 steps (a range too narrow for its
  magnitude never ended). RustCoreTests.testAxes: 1,832 answers recorded from the Swift copy, 0 differences.
  `chart-compare.sh` old (a8b8bfb + the `CHARTIZER_HOVER` hook) vs new: 0 pixels differ on all 11 steps, with and
  without the crosshair (`CHART_COMPARE_ENV="CHARTIZER_HOVER=420,180"`); offscreen draw 0.60–1.18 ms vs 0.60–1.46 ms,
  live ticks on screen 2.61 vs 2.88 ms; "axes ×100" 49.2 ms (Swift, Calendar per bar) → 1.07 ms.
- [x] Hover readouts: `chartizer-core/src/legend.rs` (the bar the legend reads, its change and change in percent, each
  compare line's value there, percent-aware), used by `Session::legend` (whose first bar now shows no change, as on the
  Mac) and by ChartAxes.legend (`cz_legend_values`) for the price legend and the pane legends; Swift formats (locale)
  and lays out. RustCoreTests.testLegend: 4,000 answers recorded from the Swift copy, 0 differences. `chart-compare.sh`
  now also diffs the whole window captures (toolbar, side panels; the legends over the chart are in neither capture).
- [x] Drawings hit tests and edit math: `chartizer-core/src/drawings.rs` (`index_of` / `time_at_index`, `outline`,
  `hit`: Core Graphics' stroked-path `contains` with butt ends, square corners and its 1e-4 shortest segment, `handle_at`,
  `drag_edit`), used by `Chart` / `Session` (whose drags now follow the Mac: 9 / 24 pt handle reach, magnet-aware start
  and body moves, a one-point tool's second point left alone) and by ChartDrawings.swift (`cz_drawing`); ChartView draws.
  RustCoreTests.testDrawings: 63,300 answers recorded from the Swift copy (hits from Core Graphics), 0 differences. Not
  matched: a rectangle with both sides under about 0.1 pt, whose corner joins Core Graphics draws or drops by size.
  `chart-compare.sh` gained a drawings step (8 tools, kept through the later steps).
- [x] Compares' scaling, indicator panes, magnet, event placement: `chart.rs` `align_compare` / `compare_base` /
  `compare_tag` (a compare lined up with the bars, its percent base, its last-value tag), `chartizer-core/src/panes.rs`
  (pane heights, the price chart between the panes, each pane's top, the pane under a point, a pane's value scale, axis
  marks and tag), `events.rs` `index_events` (the bar each event marks), used by `Chart` and by ChartSeries.swift /
  ChartPanes.swift (`cz_compare_align`, `cz_compare_scaling`, `cz_event_index`, `cz_panes`, `cz_pane_scale`). The magnet
  (Magnet.swift) and the markers' layout and hit test (EventMarkers.swift) were the core's already.
  RustCoreTests.testSeries (2,081 answers) and testPanes (27,942) recorded from the Swift copies, 0 differences.
- [ ] The Mac's chart onto session.rs: Swift paints the draw list with Core Graphics and forwards gestures; then the
  session commands of §8's open item switch to cz_control. Steps:
  - [x] (a) Painter and shadow mode: ChartView mirrors its chart into a core `Session` (session_mirror.rs: bars and
    compare bars as their storage, the rest in the Mac's JSON shapes: settings.json's studies / averages / drawings /
    compares / scale switches, prefs.json, the theme and style drawn with, hidden series, visual order, events) and,
    with `CHARTIZER_DRAWLIST=1`, paints the session's draw list (ChartDrawList.swift; `cz_mirror_*`, the list as one
    buffer of numbers and one of text, swift_chart.rs). `CHART_COMPARE_ENV_NEW=CHARTIZER_DRAWLIST=1 chart-compare.sh
    <app> <app>` compares the two drawings. First run: the base step differs only in the earnings markers' tone (the
    financials aren't mirrored); the other steps in text widths (the core doesn't measure text, so labels placed by
    width move: fib and range labels, trailing anchors), font weights, panes above the price chart, pane stretch, and
    the series selection.
  - [ ] (b) Close those gaps in the core until that comparison shows 0 differences on every step.
    - [x] Text: text ops carry SwiftUI's anchors (`Anchor::unit`), weight (regular to bold) and face (plain, even-width
      digits, monospaced); the core places labels by the platform's measure (`set_text_measure`: the Mac resolves
      them in the context being painted, Linux with Pango; elsewhere a 0.6 em estimate; the JSON list keeps its
      leading / centre anchors by measuring). Rounded rectangles (`Seg::RoundRect`). Drawing labels keep clear of the
      platform's legend and tools (`label_keepouts`, from the view); earnings bubbles use the mirrored quarterly
      financials. Base and drawings steps: 0 differences.
    - [x] Panes (the user's height or the size's default, above the price chart first, stretch, hidden ones kept
      empty), finer bars for the visible-range profile, the saved price scale, compare width, the selected series
      (thicker lines, outlined bars, stronger profile) and drawing, histogram bars and dots filled one by one, label
      clearance (2 pt) as LabelBoxes. All 13 chart-compare steps: 0 differences, with and without the crosshair.
    - [x] The rest: the second time-zone row under the axis and the two-line crosshair date (`Chart.second_zone`,
      `timezones::abbr`, 12-hour clocks), extended-hours shading (US stocks, intraday), the placing preview and touch
      dots (with the platform's accent), pane resize / stretch while dragging (`cz_mirror_view`). chart-compare has a
      14th step (hourly bars in Tokyo time with this Mac's below): 0 differences on every step but ±1 antialiasing
      noise (base, drawings), with and without the crosshair.
    - [x] Frame time: the mirror compares the chart's inputs (and LocalPrefs' change count) instead of building the
      state JSON every frame, and sends an empty state when only the bars moved. The frame bench counts each path's
      recompute into its frames on screen (ChartView's `recompute` ran outside them). Same build, live BTC-USD 1m
      with BB + RSI: draw 0.541 vs 0.562 ms, on screen 3.069 vs 3.640 ms (core vs Swift).
  - [x] (c) The core's list is how the Mac and iOS draw the chart (also with `CHARTIZER_RUST_CORE_OFF=1`; no
    `CHARTIZER_DRAWLIST` switch): ChartView's drawing (about 950 lines: price, studies, panes, axes, events, drawings,
    profiles, their labels) is gone. The per-frame wrappers only the old drawing called (`ChartAxes.compute` /
    `cz_chart_axes`, `ChartPanes.scale` / `cz_pane_scale`, `ChartDrawings.outline`) moved to the tests
    (ChartWrappers.swift), which still check them against the recorded Swift answers. ChartView's legend, hit tests
    and menus read the studies the session computed (`cz_mirror_studies`, the `cz_studies` handle's shape) instead of
    computing them again; it computes only those the session skips (hidden ones). The session takes the Mac's
    24-hour-VWAP rule (`utcSessions`). Formula symbols are kept per text (`ChartTimeZone.perpBacked` ran a core parse
    every frame). chart-compare against the commit before: 0 differences
    but ±1 antialiasing noise (3 px drawings, 154 px base with the crosshair). Mac stripped binary 10,375,728 →
    10,241,360 bytes (−134,368). Frame times (live BTC-USD 1m, BB + RSI, ChartView's recompute counted in): draw
    0.58 vs 0.64 ms, on screen 3.97 vs 4.01 ms (means of 10 old / new rounds on a quiet machine).
  - [ ] (d) Gestures and view state to the Session.
    - [x] (d1) The legend's series: the session keeps each recompute's hidden averages and compare lines and the
      event markers' bars (`cz_mirror_series`; the shown ones are the chart's own lines), and ChartView reads them
      instead of computing the averages, compare alignment and event index again (`ChartSeries.eventIndex` is a test
      wrapper now). chart-compare against (c): 0 differences on the chart canvas, plain and with the crosshair (±1
      antialiasing noise in drawings); AI control: 0 of 272 answers differ. Frame times: on screen 3.73 vs 4.15 ms
      (means of 5 rounds), draw equal (the second copy's slot reads 0.012–0.019 ms higher with the same build in
      both); the core's recompute alone 0.150 vs 0.149 ms. Mac stripped binary 10,257,808 bytes.
    - [x] (d2) The bars in view are the session's: the wheel / trackpad scroll, the pinch zoom and the drag pan run in
      the session on its own count and offset (`cz_view`; it keeps a pinch's and a drag's start until each ends), and
      ChartView's moves (a restored or agent zoom, pan_chart, a synced range, the right margin, reset, room for the
      next earnings) go in through it; ChartView's `visibleCount` / `rightOffset` only follow the session's answers
      (they drive the redraw and the save / sync observers), and `cz_mirror_view` no longer carries them. The
      viewport's pan / zoom wrappers left ChartViewport.swift. chart-compare against (d1): 0 differences on the chart
      canvas but the noise the old build shows against itself (99 px ±1 in base, 3 px drawings); AI control: 0 of 272
      differ. Frame times: on screen 3.56 vs 3.53 ms, draw 0.55 vs 0.52 ms (means of 4 rounds; draw within the
      second slot's bias). Mac stripped binary 10,257,856 bytes.
    - [x] (d3) The hand-set price range is the session's: the price-axis drag, the price pinch and the vertical drag
      run in the session (`cz_price`; it keeps each one's starting range until it ends), ChartView's clears and
      restores (auto on, log / percent, reset, another symbol or saved scale, auto off at the last fitted range) go in
      through it, and ChartView's `manualRange` only follows its answers; `cz_mirror_view` no longer carries it. The
      price wrappers left ChartViewport.swift. chart-compare against (d2): 0 differences on every chart canvas, plain
      and with the crosshair; AI control: 0 of 272 differ. Frame times: on screen 3.61 vs 3.55 ms, draw 0.54 vs
      0.52 ms (means of 4 rounds, within the second slot's bias). Mac stripped binary 10,257,904 bytes.
    - [x] (d4) Indicator pane gestures are the session's: the axis stretch (pinch or drag) and the divider resize run
      in the session (`cz_pane`; it keeps each one's start until it ends, with Swift's limits), ChartView's
      `paneStretch` / `paneDrag` only follow its answers and `cz_mirror_view` no longer carries them. chart-compare
      against (d3): 0 differences on the chart canvas but the noise the old build shows against itself (99 px ±1 in
      base, 3 px drawings); AI control: 0 of 272 differ. Frame times on a quiet machine: on screen 3.49 vs 3.45 ms,
      draw 0.52 vs 0.51 ms (means of 6 rounds; new lower on screen in 3, draw within the second slot's bias). Mac
      stripped binary 10,257,936 bytes.
  - [ ] (e) The session commands to cz_control.
    - [x] (e1) The live chart's read-only commands run on its session (`CoreControl.runOnChart`, cz_control on
      `CoreChart.live`, the editable chart that drew last): get_time_zone, get_timeframes, get_visual_order,
      list_chart_types, list_drawings, list_indicator_types, list_panes; their Swift runners are gone. The core answers
      as the Mac did: get_time_zone / set_time_zone give the Mac's fields (setting, zone, offset, title, exchange_zone,
      recents, show_local, local_zone and the abbreviations; `time_zone_info`), list_panes the studies' titles
      ("RSI 10": `StudyRecord::title`, Study.title's rules). Until the writes move, the Store's settings are the truth:
      the request carries its prefs.json and the zones it resolves (index feed picks), and a read after an agent's
      change waits for the chart's next draw (up to 0.3 s). get_zoom / get_price_scale read the Store's saved zoom
      and price scale per grid cell: they move with set_zoom / set_price_scale in (e2). control-compare against (d4):
      0 of 272 differ; chart-compare 0 on the chart canvas (but the old build's own noise).
    - [x] (e2a) Changing chart commands on the session, first group: add_compare, remove_compare, set_chart_style,
      set_chart_type, set_magnet_mode, set_toggles (their Swift runners are gone). Before every command the session
      takes the Store's settings as they are now (`CoreControl.chartState`: symbol, timeframe, prefs.json, studies,
      averages, drawings, compares, scale switches, magnet, style, layers, hidden series, lock, "comparing switched to
      %"), so reads need no wait for a draw any more (the (e1) bridge is gone); a change comes back into the Store from
      the session's snapshots before and after it (`CoreControl.take`: only what changed, through the Store's own
      setters, so the person's undo, saving and reloading work as before). The Store keeps the undo snapshots and the
      edit history (`shellUndo`: the core pushes nothing of its own). The core answers as the Mac: set_toggles takes
      `locked` (the session keeps it) and reports it instead of the magnet, set_magnet_mode `{magnet_mode}` and off
      without `on`, add_compare / remove_compare the list (a symbol already there or not there is no error).
      control-compare against (e1): 0 of 272 differ.
    - [x] (e2b) Second group: add_drawing, add_indicator, remove_drawing, remove_indicator, set_moving_averages,
      set_symbol, set_time_zone, set_timeframe, set_visibility, set_visual_order, update_indicator (their Swift runners
      and helpers are gone). `CoreControl.take` also brings back hidden series, the time zone, its recents, the local
      time row, the right margin, the visual order and the saved indicator / average defaults (prefs.json's
      `indicator.defaults`, `indicator.movingAverages`). The core answers as the Mac on every platform: a study as
      `StudyRecord::agent_info` (Study.info: params by name, pane, the profile / VWAP / net volume options, source,
      average type, offset, decimals, lines, levels, `has_my_default`), the averages with their defaults filled in and
      whether each shows; update_indicator `visible` hides the study as a series (`st:<id>`, as the legend's eye),
      set_moving_averages `visible: false` hides `ma:<id>` and a missing kind is EMA, color #2962FF; add_drawing takes
      the points the Mac takes (one is enough, a third is kept for every tool: a position's stop) in #2962FF and says
      `{id}`; set_symbol says "ok", remove_drawing "cleared" / "removed"; the UTC zone is named GMT. control-compare
      against (e2a): 0 of 272 differ; chart-compare 0 on the chart canvas (but the old build's own noise).
    - [x] (e2c) Zoom, price scale, scrolling and panes: get_zoom, set_zoom, get_price_scale, set_price_scale,
      pan_chart, move_pane, move_indicator_pane (their Swift runners and helpers are gone). The grid's saved zoom and
      price scales per chart (Store.zoomBars) go with the request (`state.cells`: the map, the live window's chart ids,
      the active one) and come back edited (`changes.zoomBars`; control/cells.rs, with the Mac's rules: widths to 0.01,
      the last width for charts with none, scales through `ui_state::price_scale`); without `state.cells` the commands
      act on the session's view as before. An indicator pane's stretch (`set_price_scale indicator`) works on every
      platform now. pan_chart moves by bars within the history (`viewport::clamp_offset`) and the Mac's chart view
      follows (`changes.viewOffset`). get_volume_profile stays in Swift for now: the Mac's answer builds profiles from
      dates and finer bars it fetches, the core's from the view. control-compare against (e2b): 0 of 272 differ, and a
      two-chart grid script (zoom and scales per chart, reset, margin, undo, pane stretch and moves) answers the same.
    - [x] (e3a) The file commands, in the Mac's answer shapes, with or without a chart window: the watchlists
      (list / select / create / rename / delete / move_watchlist, watchlist_add / remove / move_symbol, add / rename /
      remove_section, collapse_section; control/lists.rs on watchlists.json with the Store's own edits,
      `watchlist::Lists` and `Watchlist::swift_edit`; collapsed sections keyed "<list id>|<SECTION>" in prefs.json as
      the watchlist's toggle keeps them), the layouts (list / load / save / rename / delete_layout; control/mac_layouts.rs:
      the Store's layouts, the built-in Default and the chart captured as a layout go in as `state.macLayouts`, the
      edits are layouts.rs's `swift_layouts_apply`) and the themes and appearance (list / create / get / update /
      delete / export / import_theme, get / set_appearance, set_theme with `reset_colors`; control/mac_themes.rs on the
      Swift CustomTheme values and the theme picks, with swift_files.rs's normalize / colors / export). What changed
      comes back as `changes.watchlists` / `macLayouts` / `applyLayout` / `macThemes` / `prefsFile` and goes through the
      Store's setters (CoreControl.takeFiles), so undo and saving stay the Store's; the Swift runners are gone. The
      other shells keep the core's own shapes (no `state.macLayouts` / `macThemes`). control-compare against (e2c):
      0 of 290 differ (18 new theme and appearance calls).
    - [x] (e3b) Portfolios, settings and get_state, in the Mac's answer shapes: list / create / update /
      delete_portfolio (control/mac_portfolios.rs on portfolios.json's text, with the currencies the app's quotes gave
      the holdings and each portfolio's last FX rates in `state.macPortfolios`), get_settings / set_setting /
      set_preferences (control/mac_settings.rs: the core's setting rules over the values the app reads,
      `state.macSettings`; a change comes back as `changes.macSettings` for the Store's setters; keys, sign-ins, the
      FRED key and the AI-control switch only as "is set", never changeable: ControlSecretsTests and the module's
      tests drive the runner) and get_state (control/mac_state.rs: the live session's chart, the shell's files, and
      what only its windows know in `state.macShell`: grid, event card, windows, the active chart's saved width, the
      Options panel). The Swift runners, Study.info and AppCommands.state are gone. control-compare against (e2c):
      0 of 320 differ (30 new portfolio and settings calls).
    - [x] (e4) Data commands and undo on the core: get_bars, get_quotes, get_net_volume and get_portfolio_series run
      on cz_control through the core's router with the Store's routing (`state.route`: what RustRoute hands
      routeBars / routeQuotes, so brokers first, the feed picks and extended hours as on the charts; what the router
      learnt comes back as `changes.route` and is noted as after a chart's fetch; control/mac_data.rs, extras.rs
      `net_volume_with`: each leg's and venue's bars through that routing, bucketed in the device's zone);
      get_volume_profile builds the profiles in the core from the dates asked and the finer bars it fetches
      (`state.macProfile`: the Store's studies and chart bars). The Mac's answer shapes and messages (get_net_volume's
      whole-dollar rows and venue report, "mode: net, gross or holdings", "Unknown venue …", a portfolio named by its
      name). undo, undo_edit and redo_edit run in the core on its edit history, which now keeps the snapshots too
      (the Store's `undoSnapshots` and AgentSnapshot are gone: a snapshot is the Store's `chartState` plus a
      Codable `ShellSnapshot`, handed to `history`; a step is built only when the core starts one, `keep`); putting
      one back goes through `take` like a command's change (a throwaway session takes the state now and the
      snapshot's, `snapshot` answers each, `Store.take` applies the difference), the rest through the Store's
      setters. reset_to_defaults (the AI tool and the Settings button, Mac and iPhone): the core resets a session
      holding the Store's chart (studies, compares, averages, style, scales, timeframe, preferences) and `take`
      applies it; the shell's own parts (themes, grid, columns, iCloud) stay in Store.resetToDefaults. `take` and
      `chartState` moved to ChartizerCore (Store). PortfolioCommands.swift and the Swift get_quotes / get_bars /
      get_volume_profile / undo runners are gone. control-compare against (e3b): 0 of 347 differ apart from live
      data (27 new data, volume profile and undo calls).

### 8. AI control
- [x] The 46 Swift-only commands in the core (control/more.rs: same names, parameters, descriptions; window / tab
  commands defined and checked by the core, answered by the shell through `ShellHost`); undo_edit / redo_edit with a
  redo stack; tool list compared with the Swift list (tests/fixtures/swift-tools.json). Pending: index feeds and perp
  stats (chartizer-data, step 5).
- [x] Window / tab commands on Linux and Windows (2026-12-14): every shell command answered except `new_window` /
  `new_tab` (one window, no tabs there: "isn't available on Linux / Windows", `control::SHELL_SUPPORT`); the shared
  logic in the core (`pane_intervals`: shared / own timeframes as Grid.swift; `event_card`: the Mac's bubble pick;
  cz_call `controlPaneIntervals`, `controlEventCard`, `controlShellSupports`, `gridName`, `studyShorts`); data commands'
  changes applied on both (strategies.json, the Options panel, deleted sign-ins); Windows checks shell arguments in the
  core and passes `grid.active`; both CI MCP steps drive them. Android has no AI control, like the iPhone (the owner's
  decision, 2026-12-14). Open: the Linux / Windows Options windows keep their own strategy, not the
  builder's (`build_strategy` opens them on the chart's symbol); window / grid commands aren't in `undo` there;
  `set_preferences drawing_tools_folded` has no strip to fold on Linux.
- [x] Control.swift a thin adapter over cz_control: the Mac serves the core's tool list (CoreControl.swift; the 129
  recorded Swift tools unchanged, ControlToolsTests, plus get_timeframes, new on the Mac), the core checks every call's
  parameters (the Mac's "doesn't take" message, parameters in the Mac's order) and runs the commands that need nothing
  of the app's state (describe_symbol, get_estimates, get_events, get_financials, get_futures_curve, get_greeks,
  get_perp_stats, list_crypto_feeds, list_strategy_presets, search; their Swift copies are gone); Sources/ChartizerMCP
  replaced by core/chartizer-mcp in the bundle (same socket discovery and answers); the Mac's undo and redo (agent's
  and the person's) on the core's edit history (`history`: the core keeps tokens, bursts, redo and depths, and since
  (e4) the snapshots); the 62 older tools read as the Mac's (control/shared.rs, `swift_parity`: no differences) and
  take its parameters where the core has the state. `scripts/control-compare.py both` old vs new app: 271 of 272
  answers identical, the tool list being the one difference (get_timeframes). Keys, sign-ins, broker credentials, the
  FRED key and the AI-control switch stay unchangeable and unreadable via MCP.
- [x] The Mac's session commands on cz_control (step 7 (e): (e1) the live chart's reads, (e2a)–(e2c) its changing
  commands, (e3a) watchlists, layouts and themes, (e3b) portfolios, settings and get_state, (e4) data, volume
  profiles, undo and reset): the chart, indicator, drawing, zoom / scale / pane, layout, watchlist, theme, portfolio,
  settings, data and undo commands and get_state run in the core with the Mac's answers (control-compare 0 of 347
  differ apart from live data); their Swift runners are gone. The Store stays the
  owner of what they change (CoreControl `take` / `takeFiles`), so undo, redo and saving are unchanged. Done on the
  Mac only: set_theme `reset_colors` (the Store resets the colors), `set_price_scale indicator`, set_toggles `locked`.
- [ ] Left in Swift on the Mac, each for a reason the core can't take over yet (everything they compute is already
  the core's; what's left is the app's own state or its data path):
  - Windows, tabs and grids (set_grid, select_chart, set_chart_sync, set_pane_symbol / set_pane_interval /
    clear_pane_interval, set_shared_timeframe, list_windows, new_window, list_tabs, new_tab, select_tab, close_tab,
    close_window, show_watchlist, open_panel, open_settings, show_event_card, screenshot): AppKit windows and SwiftUI
    panels. The core defines and checks them and keeps their shared rules (`pane_intervals`, `event_card`); the shell
    answers, as on Linux and Windows (`ShellHost`). The core's `validate` messages still differ from the Mac's (the
    Mac checks the window first, e.g. "No window 0; there are 1").
  - The Options panel (get_option_expiries, get_option_chain, build_strategy, apply_preset, add / remove_option_leg,
    get_payoff, set_payoff_range, set_option_columns, set_option_strikes, save / list / load / delete_strategy): they
    drive the panel's live state (the chain the Mac's routing loaded, the strategy being edited); the builder,
    analysis, payoff and strategies file are the core's. They move with the panel's state, like the Linux / Windows
    Options windows.
  - Brokers, feeds and sync (list_data_sources, set_data_sources, disconnect_broker, set_crypto_feed,
    list_index_feeds, set_index_feed, sync_status, sync_now, set_sync_enabled, export_settings, import_settings): the
    Keychain, iCloud Drive and the Mac's routing; list_index_feeds isn't in the core yet.
  - Other shells: set_theme `reset_colors` and `chart` / `window` on any chart of any window (the core answers for
    the active one), open_panel `search` / `none` on Linux and Windows. Android stays without AI control, like the
    iPhone (owner's decision).

### 9. Finish
- [x] Remove CHARTIZER_RUST_CORE_OFF and every remaining Swift fallback: `RustCore.enabled`, `RustCore.dataFeeds`
  (CHARTIZER_RUST_DATA) and `RustRoute.off` are gone with what they switched to: Expr's parser and
  ExpressionProvider.combine, VolumeProfile.build / fixed, the portfolio engine (PortfolioEngine.build / longer /
  run, its resume state and PortfolioBook's result cache: the router's are read), financials' Swift fetches (Yahoo
  crumb session, timeseries, quoteSummary, Nasdaq, SEC companyfacts and its disk cache) and key / quarter label, the
  Deribit book fetch, the futures curve's contract fetch, the logo cache, search's two requests, Yahoo's bars and
  quotes (request, parse, FX fix) and RoutedProvider's Swift routing (leaves, formulas, portfolios, broker-first
  fallback: `RoutedProvider` is the core's router with a `brokers` flag). Tests: RustCoreTests checks each wrapper
  against the Rust answer and the recorded Swift digests (testYahooParse's bars recorded as a digest from the last run
  where the Swift parse matched them bit for bit); the live routing test checks the core's routing alone; the
  broker-routing scenarios keep the old brokers-first loop as a test helper; the goldens export unchanged (symbols.json
  apart from its clock); CI's run with the switch off is gone. Sources −1,074 / +72 lines; swift test 135 (21 skipped),
  0 failures; cargo 228; Mac binary 10,038,224 bytes (10,273,648 before); control-compare 4 of 347 apart, all live
  data (quotes moving, and the old Swift venue path's net-volume filter, which changes from run to run);
  chart-compare differs only by the live last price.

### Stays native
Keychain; system-browser launch and paste-back for sign-ins; DateField (dates typed and shown in the device's locale
through DateFormatter's styles); file pickers, security-scoped / iCloud bookmarks, NSFileCoordinator; appearance observer and Locale currency names; image fetch / decode and logo ink; drawing and gestures; the window / tab registry; the MCP socket server; possibly URLSession websockets on iOS.
