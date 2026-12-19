# Chartizer

A charting app on one Rust core (`core/`) with five native apps: Mac and iPhone (SwiftUI, `apps/apple`), Linux
(GTK 4 / libadwaita, `apps/linux`), Windows (WinUI 3, `apps/windows`) and Android (Compose, `apps/android`). The core
has the logic; each app is a native shell over it. What each platform has: `docs/parity.md`. Build the Mac app with
`./build.sh mac` (produces `dist/Chartizer.app`; for a test build set `CHARTIZER_DIST=<scratch dir>`, which
`./build.sh ios` takes too). The owner's installed copy is `/Applications/Chartizer.app`, put there by
`./build.sh mac --install` (builds in a temporary folder, refused while it runs, leaves no copy in the project): after
every update that reaches main, by default (the owner's standing rule: quit a running copy normally, never forced,
install, reopen it); never as a test step (`CHARTIZER_INSTALL_DIR=<scratch dir>` installs there instead of /Applications,
for testing the install itself); the Swift package is `apps/apple` (run its tests as
`CHARTIZER_DATA_DIR=$(mktemp -d) TZ=America/New_York swift test --package-path apps/apple`: without a data folder some
tests reach the real Keychain, which can put a password prompt on the owner's screen).
Building and cleaning: `./build.sh mac|ios|linux|windows|android [options]` and
`./clean.sh mac|ios|apple|linux|windows|android|core|all` (no argument: usage) run each app's own `build.sh` /
`clean.sh` in its folder (`apps/apple/build.sh`, `apps/apple/build-ios.sh`, `apps/apple/clean.sh`, `apps/linux/…`,
`apps/windows/…`, `apps/android/…`), which use the same commands as the app's CI workflow and say what is missing
on a machine without that platform's tools (`./build.sh linux --check` type-checks the Linux app on a Mac). The clean
scripts remove only regenerable output inside the repository (scripts/clean-lib.sh refuses anything outside it or
tracked by git) and print the space freed; CI's workflows call `./build.sh <app>` too, so keep the scripts and the
workflows in step.

## Layout

- `core/`: the Rust core (Cargo workspace, below). `apps/linux`, `apps/windows`, `apps/android`: the other shells,
  each painting the core's chart draw list with its own 2D API. Each app folder (`apps/apple` too) holds its
  `build.sh` and `clean.sh`; the root `build.sh` / `clean.sh` only dispatch to them.
- `apps/apple/Sources/ChartizerCore`: code shared by the Mac and iOS apps (data feeds, models, Store, charts, financials,
  options, curves, agent undo state). Must compile for both: platform differences go through `Platform.swift`
  or `#if os(macOS)`.
  Logic that isn't UI belongs in the Rust core, not here: Swift keeps the views, the platform services and thin
  wrappers over the core.
- `apps/apple/Sources/Chartizer`: the Mac app's shell (windows, menus, settings) and the MCP server (Control.swift and the
  *Commands.swift files run the commands that act on the app's own state; CoreControl.swift serves the core's tool
  list, has the core check every call's parameters and run the data commands (bars, quotes, net volume, portfolio
  series and volume profiles through the core's router with the Store's routing, `state.route`), and runs the live
  chart's commands that have moved on its session, `runOnChart`: the Store's settings go in with the request
  (`Store.chartState`), what the command changed comes back through the Store's setters (`Store.take`), so saving
  stays the Store's; the watchlist, layout, theme, portfolio and settings commands go the same way, without a chart
  too: `runOnFiles`, `takeFiles`; the undo tools run on the core's edit history, `runOnHistory`). SwiftPM builds it
  as one module together with ChartizerCore, so nothing needs `public`.
- `core/chartizer-mcp`: the stdio bridge for MCP clients (Rust; `./build.sh mac` puts it in the app bundle as
  `Contents/MacOS/chartizer-mcp`; the Linux and Windows builds ship the same binary).
- `apps/apple/Sources/ChartizerMobile`: the iOS app's shell (tab bar: watchlists, chart, search, settings). Project in
  `apps/apple/ios/project.yml` (XcodeGen); `./build.sh ios` builds an unsigned .ipa, `./build.sh ios sim` a simulator app.
  Debug hooks: `CHARTIZER_TAB=chart|search|settings`, `CHARTIZER_SHEET=options|financials|curve|indicators|style|portfolio|ma|study`, `CHARTIZER_SETTINGS_PAGE=<section>`, `CHARTIZER_OPTIONS_PAGE=strategy`, `CHARTIZER_SCROLL=bottom`, `CHARTIZER_UITEST=<file>` (state probe for UI tests), `CHARTIZER_FAKE_TICKS=1` (pass them with
  `SIMCTL_CHILD_` in front to `xcrun simctl launch`). iOS has no MCP server.

## Rules

- Every setting gets one shipped default in `apps/apple/Sources/ChartizerCore/Defaults.swift`, whose values come from the Rust core
  (`core/chartizer-core/src/prefs.rs`: `shipped`, and `KEYS` / `default_of` for prefs.json keys: add a new key there). What the user changes is saved locally in
  `~/Library/Application Support/Chartizer/` (settings.json, prefs.json, layouts.json, watchlists.json). Nothing
  user-specific (watchlists, layouts, keys, emails, paths) goes into the repository.
- Offer a way back to the default ("Reset to defaults") for anything configurable.
- Use `@StateVar` (alias of SwiftUI `State`) for view state.
- Debug hooks for window captures: `CHARTIZER_SYMBOL`, `CHARTIZER_INTERVAL`, `CHARTIZER_LIST`, `CHARTIZER_SYMBOL_SEQ`, `CHARTIZER_POPOVER` (style, timezone, grid, ma or an indicator short name: those settings in a window of their own),
  `CHARTIZER_CURVE`, `CHARTIZER_DRAW_RANGES=n` (n overlapping date & price ranges on the latest bars), `CHARTIZER_THEME_EDIT=<custom theme id>` (the theme editor open in the style settings), `CHARTIZER_HOVER=x,y` (the chart's crosshair at that point), `CHARTIZER_DO=a,b` (iOS checks without touch: lists, collapse:SECTION, type:<chart type>, log, pct, invert, noauto, zoom:<bars>, undo, redo, reset, magnet, tool:<drawing tool>, cell:<k>, tf:<interval>, sync, layout:<name>, strategy:<preset>), `CHARTIZER_SELECT=line|volume` (selects what a click would: Mac and iPhone; Linux `CHARTIZER_CHART_MENU=line`, Windows `CHARTIZER_SELECT_SERIES`, Android extra `select_series`), `CHARTIZER_CARD=earnings|dividend|upcoming` (the latest such bubble's card; Android extra `events=card` / `card-dividend`), `CHARTIZER_FAKE_FRESH=<broker id>[:stale]` (core: a made-up broker quote newer, or older, than Yahoo's for the freshest-quote rule; Android extra `fake_fresh`), `CHARTIZER_OFFLINE=1` (core: every request fails as with no network, the cache's last copy shows; Android extra `offline`), `CHARTIZER_FAKE_APPEARANCE=<file holding dark or light>` (stands in for the system's mode; post
  AppleInterfaceThemeChangedNotification to apply a change), `CHARTIZER_FAKE_EXT=<percent>` (an after-hours quote that
  far above the last close: the extended-hours price line on daily and longer charts; `CHARTIZER_EXT_LINE=1` on Linux and
  Windows, extra `ext_line` on Android), `CHARTIZER_WINDOW_STATE=shown|minimized|hidden` (a test copy shows itself, minimises its windows or
  hides the app `CHARTIZER_WINDOW_AFTER` seconds after launch, default 20: for checking that nothing is fetched,
  streamed or drawn while no chart can be seen, Platform.chartsShowing; `scripts/idle-wakeups.sh <app> [shown|minimized|hidden]`
  measures a copy's CPU and wake-ups a second and fails above a budget, not in CI; `scripts/resource-check.sh <app> [idle minutes]` measures a copy's launch time to the first chart frame (debug hook `CHARTIZER_PAINT_LOG=<file>`), memory after launch, after 20 symbols and after a wait, requests a minute left alone (debug hook `CHARTIZER_NET_LOG=<file>`: a line per request the core sends, on every platform; Android extra `net_log=1` writes files/net.log; the CI's quiet-when-idle captures count its lines shown vs minimised or in the background), the cache written and a live BTC-USD chart's CPU, each against a budget, not in CI; `scripts/size-budget.sh <app>` checks the app's size, in CI too). Test in a copy made by `scripts/test-copy.sh` (below) so the real settings aren't touched.
- Chart pixels and frame times (ChartCapture.swift): each chart can draw its canvas offscreen with the same `draw`; the MCP
  `screenshot` paints them over the window capture (the layer tree leaves the canvas blank). `CHARTIZER_CHART_PNG=<dir>`
  writes each chart's canvas as `chart-<n>.png` at every capture, `CHARTIZER_FRAME_BENCH=<n>` adds `chart-<n>.txt` (median
  `draw` time of n offscreen draws, and of the frames drawn on screen since the last capture, each with all the
  work its new data cost: the core session's recompute in the draw, ChartView's `recompute` before it).
  `scripts/chart-compare.sh <old app> <new app>` runs the same chart steps in two test copies and compares the pixels
  after each (exit 1 on a difference), then the frame times on live BTC-USD ticks: run it for every chart change (old app
  built from the commit before; build both into scratch folders with `CHARTIZER_DIST`); `CHART_COMPARE_ENV="CHARTIZER_HOVER=420,180"` runs every step with the crosshair. The chart is the core session's draw list (ChartDrawList.swift: ChartView mirrors its state into a `Session`, `DrawListPainter` paints the list, measuring text with the platform's fonts through `cz_set_text_measure`); ChartView keeps the gestures, the legend and the menus, and reads the session's study outputs (`cz_mirror_studies`), averages, compare lines and event markers (`cz_mirror_series`) for them; the bars in view, the hand-set price range and the pane stretch / resize under way are the session's (`cz_view`, `cz_price`, `cz_pane`: scroll, pinch, drag, price-axis and pane gestures run there, ChartView's copies follow its answers).
- AI-control answers: `scripts/control-compare.py both <socket a> <socket b> <dir>` drives two test copies (old and new
  build, started at the same time) through the same ~270 calls (every command, bad and missing arguments, errors) and
  compares the answers (numbers within 2 % for live data; run-to-run ids masked); `record` / `compare` keep one run.
- Linked against the macOS 26+ SDK (apps/apple/build.sh records it with vtool), a copy launched in the background (`open -g`)
  opens no window until it gets a reopen event: `osascript -e 'tell application id "<bundle id>" to reopen'`.
- Test copies go through `scripts/test-copy.sh` only: `start <name> [app] [-- KEY=VALUE …]` copies the built app
  (default `dist/Chartizer.app`, never the installed one; it builds nothing) to `.test-copies/<name>/` (gitignored) with bundle id
  `local.chartizer.tc-<name>`, launches it hidden and prints its pid and control socket (drive it with
  `CHARTIZER_SOCKET=<socket> …/chartizer-mcp`); `run <name> [app] [-- KEY=VALUE …]` runs one in the foreground (for
  output such as `CHARTIZER_VALIDATE`) and cleans up; `stop <name>` quits it and removes its folder and everything
  macOS made for that bundle id under `~/Library`; `clean` stops them all. Stop every copy you start before you finish.
  Never launch a copy by hand with `open -n …` and `CHARTIZER_HIDDEN=1` alone: that still writes settings, caches and
  URL storage under `~/Library/*/<bundle id>`. Never launch or touch the installed app (`local.chartizer`).
- `CHARTIZER_DATA_DIR=<dir>` (set by the script) moves everything the app writes into `<dir>`: the support folder
  (`Platform.supportDir`: watchlists, layouts, prefs.json, settings, portfolios, strategies, themes, sync state,
  control.sock), the caches (`Platform.cacheDir` = `<dir>/Caches` unless `CHARTIZER_CACHE_DIR`) and the app's own
  preferences (`Platform.defaults`), keychain items (`<dir>/keychain.json`, never the real keychain); URL loading in a test copy (`Platform.session`, `URLCache.shared`) is memory only.
  Plain requests use `Platform.session`, never `URLSession.shared`. Without these env vars the installed app's paths
  are unchanged (PlatformPathsTests).
- `CHARTIZER_HIDDEN=1` (set by the script) keeps a copy off the owner's screen: no Dock icon, never activated, windows
  below the desktop picture with mouse events ignored; `screencapture -l <window id>` and the MCP `screenshot` still
  capture them.
- Liquid Glass helpers live in Platform.swift (`glassCapsule`, `glassPanel`, `GlassGroup`, `glassButton`,
  `glassProminentButton`, `extendsUnderSidebar`), each with a material fallback before macOS 26 / iOS 26.
- `CHARTIZER_SYNC_DIR=/tmp/x` points iCloud sync at a scratch folder (two test copies, or a copy and the simulator,
  can then sync with each other without touching iCloud Drive).
- Data check: `scripts/test-copy.sh run v -- CHARTIZER_VALIDATE=1` prints bar counts, spacing, flat bars,
  bad candles, out-of-order times and spikes for every feed and timeframe (Validate.swift);
  `CHARTIZER_VALIDATE="SYMBOL|tf|time"` prints the bars around a time. Every series goes through `BarCleaner`.
- Chart grid (Grid.swift): the live chart (Store state) is the active cell of `liveWindow`; other cells render from
  `CellFeed` and the shared `BarCache`. Debug hook `CHARTIZER_GRID=RxC`. Per-cell timeframes: `ownInterval`.
- Cache (core/chartizer-data/src/cache.rs, logos.rs): everything the feeds keep goes under `net::cache_dir()`
  (Platform.cacheDir on Apple; Android and Windows pass theirs with `cryptoFeedsLoad`), written with `cache::write`
  (a 200 MB cap, least recently used out, checked on writes) and marked used with `cache::touch`. Keep only what the
  UI shows, compactly (SEC: the parsed series, `CIK….series.json`; financials: `to_json` in `fin/`; events and
  dividends in `events/`), and add a new entry to `cache::ENTRIES`. `financials_cached` / `dividends_cached` /
  `finView` with `"cached": true` give the last copy at once for the window to show while it refreshes. Logos: the
  core fetches and re-checks (a week, If-Modified-Since or hash), the shell downsamples. Settings → Data Sources → Cache
  ("cacheStatus", "cacheClear") on every platform; not in AI control (clearing is destructive, the size isn't app state).
- Damaged user files kept aside (userfile.rs): only the newest per file, deleted after 30 days and crash-left
  `.<name>.tmp` files cleaned at start (the first read in a folder); Settings → Data Sources → Cache shows "N damaged
  files kept aside" with Remove (confirmed) on every platform (`userFilesAside`, `userFilesAsideRemove`); not in AI
  control (removing is destructive), not touched by Clear cache, never synced.
- Options (Options.swift, OptionsView.swift, OptionsCommands.swift): `OptionsProvider` gets chains (a connected
  broker's first, else Yahoo v7 with crumb or Deribit's book summary, parsed by the core's option_chain.rs);
  `OptionMath` (Black-Scholes-Merton, Black-76 for futures and Deribit, bisection IV solver), the strategy builder and
  the payoff analysis are thin wrappers over the core (options.rs, options_view.rs). Debug hook
  `CHARTIZER_OPTIONS=SYMBOL`.

## Every feature is exposed via MCP

- Each new feature ships with matching `chartizer-mcp` tools, in the same commit or the next one: anything a user can
  do or read in the app, an agent can too. The tool (name, description, parameters, `mutates`) goes in the core's
  registry (core/chartizer-ffi/src/control.rs or control/shared.rs; every platform serves it); on the Mac the command
  runs in `AppCommands.all` (Control.swift) unless the core runs it (`CoreControl.runByCore`, `runOnChart`, `runOnHistory`). ControlToolsTests checks
  the Mac serves the recorded list and that every tool has a runner.
- Commands that change state go through the undo snapshot (`mutates: true`); extend `ShellSnapshot` (AgentState.swift)
  when a feature adds state that neither it nor the chart's `chartState` covers. The steps (bursts, redo, depths) and
  the snapshots are the core's edit history (`history`); a snapshot goes back through `Store.take` like a command's
  change.
- Document new tools in the README's "AI control (MCP)" section.

## Five platforms

Every user-facing feature or behaviour change lands on all five platforms (Mac, iPhone, Linux, Windows, Android) in
the same change: the logic in the Rust core (`core/`), the UI on each shell (touch-adapted on the phones, native on
each desktop). Not "planned", not "the core covers it": each shell shows it. A platform may be left out only for a
reason recorded in `docs/parity.md` as `n/a` (e.g. AI control: Mac, Linux and Windows only; the owner decided the
iPhone and Android have no AI control, "no new way into the phone"). A gap found later is an `open` cell with an
entry under "Open items" in the owner's words, not an exception.

## Definition of done

A feature or fix counts as done only when all four hold:

1. **MCP:** matching `chartizer-mcp` tools exist (the core's registry, served by the Mac, Linux and Windows), state changes go through undo, and the README's
   "AI control (MCP)" section lists them.
2. **Five-platform parity:** it works on the Mac, the iPhone, Linux, Windows and Android (or the platform is `n/a`
   with its reason in docs/parity.md), checked in the running apps: the iPhone in the Simulator (screenshot or
   `scripts/ios-smoke.sh`), Linux, Windows and Android in their CI screenshots or tests. `docs/parity.md` gets the row
   (Feature | Mac | iPhone | Linux | Windows | Android | Verified | Notes) with the date it was verified. First-run
   defaults are identical on Mac and iPhone (`Store.firstRunReport`); the other shells take theirs from the core.
3. **Settings:** any new setting has its shipped default in `Defaults.swift`, the user's change is saved locally, and
   "Reset to defaults" covers it.
4. **Commit:** one logical commit, pushed. Its message ends with a `Parity: …` line saying where the change landed.

`scripts/check-dod.sh` checks the parity table (eight columns; every platform cell `✓`, `open` with an "Open: <n>"
item, or `n/a` with an "n/a: <reason>") and flags MCP tools missing from the README. Run `scripts/install-hooks.sh`
once per clone: the commit-msg hook refuses a commit that changes the UI of some shells but not all five
(`apps/apple/Sources/Chartizer` other than the MCP server, `apps/apple/Sources/ChartizerCore` for Mac and iPhone, `apps/apple/Sources/ChartizerMobile`,
`apps/linux`, `apps/windows`, `apps/android`) without a `Parity: …` line; when it touches one shell only, that line
must name the other platforms or a docs/parity.md exception changed in the same commit. Core, docs, CI and script
changes (the apps' `build.sh` / `clean.sh` included) need no line. The commit and push hooks run check-dod. `scripts/ios-ui-tests.sh` runs the gesture UI tests
(apps/apple/ios/UITests: long-press menus, layouts, drawing, pinch zoom, axis stretch, payoff zoom, broker help, tick flash) on a
throwaway simulator; `SHOTS=<dir>` keeps their screenshots. `scripts/ios-smoke.sh` installs the iOS app on a fresh
throwaway simulator, checks its first-run state against the shipped defaults (debug hook `CHARTIZER_SELFTEST=1`) and
opens each tab.


## The Rust core and the shells

- `core/`: the Rust core (Cargo workspace). `chartizer-core` is the platform-neutral logic, checked with golden
  files in `core/golden` (written by the Swift app before its logic moved, now by the core; exported by `GOLDEN_OUT=$PWD/core/golden swift test --package-path apps/apple --filter Golden`;
  exact on Apple, within 1e-9 elsewhere). `chartizer-data` the market data feeds, `chartizer-ffi` the C ABI
  (`chartizer_ffi`, flags as ints, strings freed with `cz_free`), `chartizer-raster` a PNG painter for the draw list.
- `apps/linux` (GTK 4 / libadwaita, Rust), `apps/windows` (WinUI 3 / Mica, C# over the C ABI), `apps/android`
  (Compose / Material 3, Kotlin over JNA). Each paints the core's chart draw list with its own 2D API.
- Branches and CI (the owner's rule, 2026-12-16): all work happens on the `dev` branch (worktree `.worktrees/dev`),
  tested locally (cargo, the Swift tests, the iPhone gesture tests, `./build.sh linux --check`, the Android and
  Windows builds where the tools exist, test copies) and pushed for backup; no workflow runs there. The workflows
  trigger on `main` and by hand only. `main` is fast-forwarded from `dev` at most a couple of times a day, and that
  push is the one CI run; if it goes red, fix forward on `dev`.
- CI: `.github/workflows/apple.yml` runs the Swift tests, builds both Apple apps and runs the iOS smoke test on a
  push; the iOS gesture tests run there nightly and by hand only (run `scripts/ios-ui-tests.sh` on the Mac before a
  push to main); the core's cargo tests run on Linux and Windows (the Mac's run is local); `.github/workflows/{core,linux,windows,android}.yml` builds each app, takes screenshots (debug hooks
  `CHARTIZER_SCREENSHOT`, `CHARTIZER_DEMO`, `CHARTIZER_SYMBOL`, `CHARTIZER_INTERVAL`, `CHARTIZER_STUDIES`,
  `CHARTIZER_HOVER`, `CHARTIZER_DARK`, `CHARTIZER_GRID=RxC` with `CHARTIZER_GRID_SIZES=0.7,0.3;0.4,0.6` (row shares, then
  each row's cell shares); Android takes them as intent extras, plus `pan=<points>`, `cell_tf=<k>:<interval>` (grid chart k
  live with its own timeframe), `popup=draw-tools` (drawing tools, magnet on, more tools open) and `options:<preset>|presets=1`
  (the Strategies menu open)) and uploads downloadable builds. `scripts/readme-claims.py` drives a running app through
  `chartizer-mcp` (Mac test copies, Linux, Windows) and writes a PASS / FAIL line per README feature claim with what the
  app answered, plus screenshots named after the claim; `scripts/mac-window-shots.sh <pid> <prefix>` captures a copy's
  windows (panels the MCP screenshot doesn't take).
- Mac and iOS run on the same Rust core, which is required (`apps/apple/Sources/ChartizerCore/RustCore.swift`, RustCorePure.swift):
  `scripts/build-rust-core.sh` builds `apps/apple/build/rust/ChartizerFFI.xcframework` (static, needs rustup + the Apple targets;
  skips slices whose sources didn't change), `./build.sh mac` and the Xcode project's "Rust core" build phase run it,
  apps/apple/Package.swift stops with a message when it is missing. No platform-neutral logic has a Swift copy left (bars,
  indicators, MAs, VWAP, symbol rules, instruments, time zones, futures names, option math and strategies, option chain
  parsing and pricing, the strategy builder (presets, legs) and the options view's logic (chain table, payoff chart numbers), formula values, magnet, the price chart's visual order (layers.rs, which the core's draw list follows too), the chart's viewport (viewport.rs: bars in view, auto-fit and price scales, zoom / pan / price-axis gestures; ChartViewport.swift), the chart's axes and crosshair (axis.rs: price and time labels, the crosshair's bar and price tag, the grid sync bar; in the core's draw list), the legend's numbers (legend.rs: the bar read, its change, compare values; `cz_legend_values`), drawings' geometry and edits (drawings.rs: time ↔ bar index, outlines, hit tests matching Core Graphics' stroke, handle and body drags; ChartDrawings.swift, `cz_drawing`; the tests reach `cz_chart_axes`, `cz_pane_scale` and the outlines through apps/apple/Tests/ChartizerTests/ChartWrappers.swift), compare lines and event bars (chart.rs `align_compare` / `compare_tag`, events.rs `index_events`; ChartSeries.swift), indicator panes (panes.rs: heights, positions, the pane under a point, value scales; ChartPanes.swift), symbol search, financials parsing and merging (Swift only fetches), the
  financials sheet's logic, event marker layout, the futures curve's logic (which curve, contracts, the window's
  numbers and texts; Swift fetches and draws), net dollar volume (legs, venue filter, FX, lines; Swift fetches), the brokers' requests and answers, their sign-in steps
  and the hub (order and on / off from prefs.json, statuses, the served-by record and the brokers-first routing; swift_broker.rs:
  Swift sends the requests with URLSession through `cz_broker_set_http`, keeps tastytrade's DXLink websocket, the Keychain
  (handed to the core on load and save, written back when the core changes a credential), the browser and the paste-back screen), and the optional FRED API key (fred.rs:
  the free download first on Apple, FRED's API with the key when it fails; Keychain item "fred.key", handed in with `fredSetKey`, never handed back or reachable through AI control)), formulas, volume profiles, the portfolio engine, financials keys / quarter
  labels, every feed's fetch and parse and the routing of symbols to feeds (router.rs; `RoutedProvider` calls it): the
  Swift functions are thin wrappers, with no Swift copy to fall back to (there is no run-time switch).
- Hot paths are direct C calls (`core/chartizer-ffi/src/swift_fast.rs`: a `[Bar]`'s storage crosses as is, a chart's
  studies in one `cz_studies` call, symbols memoized, Heikin-Ashi cached per bar set in `HeikinAshiCache`); cold ones
  are JSON through `cz_swift_call` (swift_call.rs, swift_pure.rs). The apps reference only those, so the linker drops
  the rest of the C ABI. `swift test --package-path apps/apple --filter RustCoreTests` checks every wrapper returns the Rust answer, and every
  result against the Swift answers recorded before the copies went (apps/apple/Tests/ChartizerTests/fixtures/rust-core: per-area
  digests); `testPerformance` times the hot paths against the old Swift times
  (`CHARTIZER_BENCH=1 swift test --package-path apps/apple -c release -Xswiftc -enable-testing --filter RustCoreTests/testPerformance` fails if
  one is slower). Goldens: they come from the Rust core now and must export unchanged.
- Saved files (watchlists, layouts, portfolios, strategies, custom themes) and the sync merge are modelled in the core:
  Swift reads / writes the bytes and keeps typed mirrors (FileModels.swift, core/chartizer-ffi/src/swift_files.rs);
  `chartizer_core::swift_json` writes Foundation's exact JSON. FileModelTests compares with the recorded Swift answers.
  The built-in themes are the core's (core/golden/themes.json, decoded by `BuiltInThemes`): edit them there.
  The portfolio editor's logic and the "PF:" lookups are the core's too (`PortfolioEditor` in Portfolio.swift).
  prefs.json too: the core knows every key, its type and default (prefs.rs), reads and writes the file
  (swift_prefs.rs); `LocalPrefs` keeps the dictionary and file I/O, PrefsModelTests compares with the recorded Swift reads.
  settings.json is read and written by ui_state.rs (Swift's decoder's rules; Swift builds `Store.UIState` from the
  core's normalized text), with the first-run report and indicator templates (SettingsModelTests, SettingsReadTests).
  The other platforms save it as chart.json in the Mac's encoding (`sync::overlay`).
  The saved indicator defaults ("Save as my default", prefs.json "indicator.defaults") are read into each session with
  the prefs (`Prefs::indicator_defaults`, not written back by `merge_into`): new indicators start from them
  (`Session::new_study`); the Linux, Windows and Android shells run `studyDefault` / `saveStudyDefault` / `resetStudy`
  and write the key the answer gives themselves. CI captures seed one with `CHARTIZER_PREFS` (Linux, Windows) or the
  `raw_prefs` extra (Android).
