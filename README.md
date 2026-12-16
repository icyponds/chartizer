# Chartizer

A charting app with native apps for the Mac, iPhone (and iPad), Linux, Windows and Android: candlestick charts with
drawing tools, indicators, moving averages, compares and formulas, watchlists with sections, live crypto,
extended-hours stock data, financials, options and futures curves, all from free data sources.

## One core, five native apps

The logic (data feeds, symbols, bar cleaning, indicators, the chart's layout and drawing, options math, portfolios,
saved files and sync) is one Rust core (`core/`). Each platform has its own app over it, built with that platform's
toolkit, so it looks and behaves like a native app there:

| Platform | App | Toolkit | Look |
|---|---|---|---|
| Mac (macOS 14+) | `apps/apple` (Swift package) | SwiftUI | Liquid Glass on macOS 26, materials before |
| iPhone and iPad (iOS 17+) | `apps/apple/ios` (XcodeGen project) | SwiftUI | Liquid Glass on iOS 26 |
| Linux | `apps/linux` (Rust) | GTK 4 + libadwaita | GNOME / Adwaita |
| Windows 10 / 11 | `apps/windows` (C#) | WinUI 3, Win2D | Fluent, Mica |
| Android 9+ | `apps/android` (Kotlin) | Jetpack Compose | Material 3 |

Every feature lands on all five in the same change, unless a platform is left out for a recorded reason.
[docs/parity.md](docs/parity.md) lists every feature and where it stands on each platform, including the gaps still
open on Linux, Windows and Android (for example ticker logos, saved option strategies and undo of your own changes).
By design, AI control is on the Mac, Linux and Windows only, and Interactive Brokers needs a computer.

## Features

Everything below is on the Mac, and on the iPhone touch-adapted (apart from several windows, tabs and keyboard
shortcuts); most of it is on Linux, Windows and Android too, as [docs/parity.md](docs/parity.md) details. Names in `code` are the matching AI-control tools.

- Liquid Glass design (macOS 26 / iOS 26): a native glass toolbar in groups, the watchlist as a floating glass panel
  over the chart, drawing tools in a floating glass capsule, glass scale switches, and symbol search as a floating
  glass panel like Spotlight. The plot, the watchlist text and the options chain stay opaque for readability.
  Reduce Transparency and Increase Contrast are handled by the system; on macOS 14 and 15 the same pieces use
  materials.
- Candles, bars, line, area, baseline and more, black and white by default (`set_chart_style` `monoBars`), 1m to 12M timeframes (starred favorites), log / % / inverted / auto scale
- Zoom is remembered per chart as candle width, so switching D / W / M keeps the candles the same size; double-click
  a chart to go back to the default zoom. Zoom stays per device (not synced)
- Chart themes, each in a light and a dark version: Paper (black and white, the default), Classic, Midnight, Terminal,
  Solar, Ocean and High contrast (both colorblind-friendly) and Synthwave. A theme colors the whole chart: background,
  axes, candles, volume, moving averages, every indicator, drawings, volume profiles. Colors you pick yourself stay;
  "Reset colors to theme" drops them. Pick one in the chart style menu (`list_themes`, `set_theme`)
- Custom themes: "New theme" in the theme grid (or right-click a theme → Customize a copy) starts one from the current
  theme; the editor sets every color of its light and dark variants (chart, candles, volume, volume profile, the 8
  moving averages, the 15 indicator and compare colors) with the chart updating as you go. Export… / Import theme…
  share a theme as a JSON file. Saved in themes.json, which syncs like the watchlists; Reset to defaults keeps them.
  (`create_theme`, `get_theme`, `update_theme`, `delete_theme`, `export_theme`, `import_theme`)
- Light and dark mode: by default the app matches the system's light / dark mode (including Auto at sunset), showing
  the theme's light or dark version, window included; or keep it always light or always dark. Settings → Appearance
  can also mix themes (one's light version with another's dark) (`get_appearance`, `set_appearance`)
- Volume profiles, two indicators: Visible Range (one profile for the bars in view) and Fixed Period (one per
  15m / 1h / 4h / day / week / month / quarter / half / year on any timeframe; by default the next timeframe up, so a
  daily profile spans that day's hourly candles). Up / down split, value area (70 %), POC and VAH / VAL lines, POCs
  extended until revisited, labels, left or right. Style: filled rows, outline only (one stepped outline, no fill,
  width settable) or outline and fill; opacity 80 % by default. Fixed Period extras: value area extended until revisited,
  the previous period's high / low across each period with pDH / pDL (pWH, pMH…) tags on the price axis, period open
  lines, and each profile's volume and range under it. Built from finer bars than the chart where they load
  (`add_indicator`, `update_indicator` with `period`, `placement`, `prior_levels`, `extend_value_area`, `open_lines`,
  `stats`…; `get_volume_profile`)
- VWAP anchored to each session, week, month, quarter, half year or year, to the bars in view, or to a date (right-click
  a bar: "Anchor VWAP here"); ±1σ / ±2σ / ±3σ volume-weighted standard deviation bands with a shaded inner band. Add
  as many as you like, each in its own color (`add_indicator` / `update_indicator` with `anchor`, `bands`, `band_fill`)
- Moving averages: SMA, EMA, WMA, Hull, volume-weighted, smoothed (RMA), DEMA and TEMA, each with its own length,
  price source, offset, color, width and dash; add as many as you like. Every indicator's settings cover its inputs,
  price source and moving-average type where it has them, each line's color / width / dash / visibility, guide levels
  and their fill, and decimals. "Save as my default" makes new charts and new copies start that way; "Reset" goes back
  to your default or the shipped one. See [docs/indicators.md](docs/indicators.md) (`set_moving_averages`,
  `update_indicator` with `source`, `ma_type`, `offset`, `lines`, `levels`, `precision`, `save_as_default`, `reset`)
- Time zone of the time axis and crosshair: the exchange's (default), UTC, your local zone or any other, from the corner
  under the price axis or Settings → Chart. Daily and longer bars keep their session's date (`get_time_zone`, `set_time_zone`)
- "Also show my time zone" (on by default): intraday charts get a second, smaller row of times in your own zone under the
  exchange's, and the crosshair label shows both ("Fri 12 Dec 14:30 ET" / "11:30 PT"). Hidden when the zones match
  (`set_time_zone` `show_local`)
- Right margin: empty bars between the last candle and the price axis when a chart opens or goes back to the latest
  bar (6 by default; Settings, `set_zoom` `right_margin`)
- Click a line on the chart (a moving average, an indicator, a compare), a volume bar, a volume profile or an
  indicator pane, or its legend line, to select it: it's drawn bolder and its legend line is outlined. Delete removes it
  (the volume and the moving averages too: they are indicators, added back from the indicator picker), Esc deselects, ⌘Z brings it back. On iPhone tap it, then Remove
- Visual order: right-click what you want to move (a line, the volume, a profile, a legend line; long-press on
  iPhone) → Visual order: <it> → Bring to front / Bring forward / Send backward / Send to back. Nothing under the
  pointer means the price. "Arrange all" lists everything on the price chart front to back, grouped like the legend
  (the moving averages as one row, each indicator its own row), each with the same moves. Saved with the chart and its layouts (`get_visual_order`, `set_visual_order`)
- CFD-style index names (NAS100 / US100 / USTEC, US500 / SPX500, US30, US2000, with or without a broker prefix such as
  `CAPITALCOM:`) pick their source like a crypto coin, from the label at the chart's bottom left: the Hyperliquid
  perpetual (trade.xyz XYZ100 and SP500: free, live around the clock, history from late 2025), the CME front-month
  future (live from a connected broker that carries it, otherwise Yahoo, 10 minutes late) or the cash index. They're
  different series (funding, basis), so a chart shows one and the label says which; automatic is futures with such a
  broker, else the perpetual, else the cash index. The same menu adds one source as its own watchlist row.
- Date & price range labels move out of the way: past the end the range points to, else the other end, inside, or
  stepped further out, never over another range's label, a drawing's label, the legend or the drawing tools.
- Dividends tab: dividends per share by quarter or by year (the current year marked YTD), special dividends flagged.
  Adjusted (per today's share) or As paid; the note names the splits, including spinoffs the data books as splits.
  `get_financials` returns `dividends_by_quarter`, `dividends_by_year`, `dividends_by_year_as_paid`, `splits` and
  `special_dividends`. Estimates show every
  period with a published consensus (about five quarters and four years of EPS, two of revenue) and never extrapolate.
- Financials, Options and the futures curve: click the panel's title (company name ⌄) to switch to another symbol in
  place: type to search, or pick from the current watchlist. The chart follows. `open_panel` takes a `symbol`.
- Symbol search: each result has + (add to the watchlist, into a section, or to another list; a check when it's
  already there) and the compare button (the toolbar's ⊕). Return opens, ⌘Return compares, ⌥Return adds. Symbols
  already in a watchlist show their name and a list icon. `open_panel` with `search` takes a `query`.
- Dates are typed (1/15/2024, 2024-01-15, Jan 15 2024, 15 Jan 24, in your locale or ISO; ↑ / ↓ step a day), picked
  from a calendar that opens on the field's month, or set from presets (start of the year, 1 / 3 / 5 / 10 years ago):
  the portfolio start and the VWAP anchor.
- Watchlist: the chart's symbol has the app's soft capsule highlight; clicking a row never scrolls the list, and a
  symbol picked elsewhere (typed, searched, from MCP) is scrolled into view only when it's off-screen; ↑ / ↓ step
  through the symbols. Removing a row from the keyboard takes ⌘⌫ (a plain Delete no longer does).
- Portfolios as symbols: a starting composition (holdings with weights, long or short, a start date and value) charted
  as `PF:NAME` anywhere a symbol goes (chart, watchlist, compare, grid panes). Buy-and-hold from the first open, so the
  weights drift; optional monthly / quarterly / yearly rebalancing, dividends paid into cash, holdings in other
  currencies converted at each bar's FX rate, and markets with different calendars forward-filled. A short's proceeds
  are held as cash. `PFGEO:NAME` is the weighted geometric-mean index of the same holdings, to compare against. Candle
  highs and lows are bounds (every holding at its extreme at once). The Portfolio button (briefcase) lists the saved
  portfolios with their return (a click charts one, the pencil edits it), edits them, and shows how the weights drifted and each
  holding's P&L; Open Chart saves and charts. Each holding's currency comes from its quotes (pence and other minor
  units included), with a per-holding override. Saved portfolios also appear in an automatic, read-only
  **Portfolios** watchlist (right-click → Edit portfolio…)
- Net Dollar Volume indicator: volume × typical price, so assets add up; for a portfolio, long minus short (or gross,
  or one line per holding). Crypto can be summed across every venue Chartizer reads (Coinbase, Kraken, Binance, OKX,
  Hyperliquid; perpetuals optional), with a wash-trading filter that drops a venue's bar when its volume per unit of
  price range is far above the other venues' (3 robust standard deviations); venues can be left out, and the legend
  says which were counted or filtered
- The price chart is a pane like the indicator panes: move any pane up or down (legend arrows or right-click), RSI
  can sit above the chart; drag a divider to resize
- Drawing tools with magnet mode (the magnet in the tool capsule, or hold ⌘: points snap to the high, low, open or
  close), compare symbols, formula symbols (e.g. `AAPL/COST`)
- Watchlists with sections, drag-to-reorder lists and rows, resizable columns, ticker logos, delayed-feed badges
- Pre-market / after-hours bars and quotes for US stocks
- Live crypto over exchange websockets: Coinbase, Kraken, Binance, OKX and Hyperliquid, spot and perpetuals (`.P`,
  e.g. `HYPERLIQUID:HYPEUSD.P`, with funding and open interest). Pick a coin's exchange, spot or perp in the source
  menu under the chart (iPhone: ⋯ → Data source). The default joins older daily history from the exchange that goes
  back furthest, only where the two agree within 1%.
- Earnings and dividend markers with reported vs. estimate details
- Financials sheet: overview, earnings, estimates, dividends, income statement. Estimates reach about 5 quarters
  and 2–4 fiscal years ahead (Yahoo, plus Nasdaq for EPS further out when the two agree). Quarters reported but not
  filed yet take revenue from the earnings release
- Futures curve with historical overlays
- Options (⌘O): chain with bid/ask/last/volume/open interest, IV and greeks (pick the columns; ±15 strikes or All
  strikes), and a strategy builder: click an ask to buy or a bid to sell, or start from one of 35 strategies in the
  Strategies menu (single legs, covered/collar, verticals, straddles/strangles, condors and butterflies, ratios and
  backspreads, synthetics, jade lizard, calendars and diagonals), with short strikes picked by delta. Payoff at expiry and on any date with an IV change, max profit/loss, breakevens, probability of
  profit, position greeks (delta, gamma, theta, vega, rho). Zoom the payoff chart with scroll or pinch, drag to pan,
  drag an axis to scale it, double-click to reset; the zoom is saved with the strategy. Strategies are saved in strategies.json. Stocks, ETFs and indices from Yahoo, BTC and
  ETH from Deribit; futures have no free chain, so their legs are priced with Black-76 from a volatility you set.
- Several charts per window (2 to 32, preset or custom tiles, draggable dividers) and several windows (⌘N) or tabs (⌘T), each tab its own charts, titled by its symbol and timeframe, reopened at launch.
  Charts share one timeframe by default; changing the timeframe of the active chart changes only that chart
  (marked with a pin, click it to go back). Sync options: symbol, same timeframe, crosshair, time range.
  The window grid is saved in windows.json and in saved layouts.

## iPhone and iPad

The iOS app (iOS 17+) shares the Mac app's data feeds, charts, financials, options and futures curves
(`apps/apple/Sources/ChartizerCore`), with a tab bar: **Watchlists**, **Chart**, **Search**, **Settings**. From a chart, the
buttons at the top open options, financials and the futures curve; the sliders button has indicators, chart type and
style, and scale options. Pinch to zoom, drag to pan, long-press a watchlist row for more, swipe to remove.
Settings and watchlists are saved on the device. There is no AI control on the iPhone (nor on Android): the
owner's decision, so the app adds no new way into the phone.

Build (needs Xcode with the iOS platform, `brew install xcodegen`, and rustup with the iOS targets: see
[Build](#build); the Xcode project builds the Rust core in a build phase):

```sh
./build.sh ios          # unsigned dist/Chartizer-iOS.ipa, for sideloading
./build.sh ios sim      # dist/Chartizer-iOS-sim.app for the simulator
```

Install on your phone, either way:

- **Xcode** (simplest): run `./build.sh ios` once (it generates `apps/apple/ios/ChartizerMobile.xcodeproj`), open that project,
  select the ChartizerMobile target → Signing & Capabilities → Team: your Apple ID (a free "Personal Team" works),
  plug in the phone, pick it as the destination and press Run. On the phone, turn on Settings → Privacy & Security →
  Developer Mode, and trust your developer profile under Settings → General → VPN & Device Management.
- **Sideloadly, AltStore or SideStore**: open `dist/Chartizer-iOS.ipa` in one of them and sign it with your Apple ID.

With a free Apple ID the app's signature lasts 7 days; run it from Xcode again (or refresh in AltStore/SideStore) to
renew it. Your watchlists and settings stay on the phone.

## Sync between devices

Settings → **Sync via iCloud Drive** (off by default) keeps watchlists, layouts, option strategies, chart settings and
preferences the same on every device, through the folder iCloud Drive/Chartizer. On iPhone, pick that folder once in
the Files picker. On Linux, Windows and Android, Settings → Sync syncs through a folder you pick (Dropbox, OneDrive,
Syncthing, a mounted iCloud Drive …), with the same files and format, so all five can share one folder. It needs no paid developer account. Each device keeps its own copy, so it works offline; changes are
merged item by item (a symbol added on one device and another removed on the other both count) and a copy of the
previous version is kept as `<file>.bak` in the folder. What a screen shows (symbol, timeframe, window sizes, tabs)
stays per device. **Export settings…** / **Import…** (Mac and iPhone) do the same through a single file.

A copy that doesn't read (cut short by a crash or a full disk, half synced) is never taken from the folder or sent to
it. If one of your own files doesn't read when Chartizer opens it and sync is on, it is restored from the folder's
copy when that copy reads; your device's own keys (the selected watchlist and layout, the screen's symbol and
timeframe, column widths) are not taken from it. You are told ("restored from your sync folder"), and the damaged file
is still kept next to the original (see [Settings and files](#settings-and-files)). On the Mac and iPhone, `prefs.json`
holds the sync switch itself, so it isn't restored this way: turn sync back on and the next pass merges the
folder's copy back in (nothing in the folder is deleted). Only the synced files themselves go to and from the folder:
never a damaged copy kept aside, a temporary file or a `.bak`.

## Build

Every app needs Rust ([rustup](https://rustup.rs)): the core is compiled into each of them. CI builds all five
(`.github/workflows/`: `apple.yml`, `linux.yml`, `windows.yml`, `android.yml`, plus `core.yml` for the core's
tests) and uploads downloadable builds and screenshots.

From the repository root, `./build.sh <app>` builds one app and `./clean.sh <app>` removes its build output. Each app's
folder has its own `build.sh` and `clean.sh` (`apps/apple` also `build-ios.sh`), which run that platform's usual tools,
the same commands as CI, and say what is missing when this machine can't build it:

```sh
./build.sh mac [--install]   # Mac app (apps/apple/build.sh)
./build.sh ios [sim]         # iPhone / iPad app (apps/apple/build-ios.sh)
./build.sh linux [--check]   # Linux app (apps/linux/build.sh); --check: cargo check only, also on a Mac
./build.sh windows           # Windows app, on Windows from Git Bash (apps/windows/build.sh)
./build.sh android           # Android app (apps/android/build.sh)
./clean.sh mac|ios|apple|linux|windows|android|core|all   # removes that build output inside the project, prints the space freed
```

`./build.sh` and `./clean.sh` with no argument print their usage. `./clean.sh` removes only regenerable output inside
the repository (never the installed app, your settings or anything tracked by git); `core` is `core/target`, `all`
is every app, the core and `dist`.

### Mac and iPhone

The Swift package is `apps/apple`; the scripts run from the repository root. Requires macOS 14+, the Swift toolchain
(Xcode or Command Line Tools; Xcode and `brew install xcodegen` for the iPhone app, see
[iPhone and iPad](#iphone-and-ipad)) and rustup with the Apple targets (the core is linked in as a static library):

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
```

```sh
./build.sh mac          # builds dist/Chartizer.app (builds the Rust core first: scripts/build-rust-core.sh)
./build.sh mac --install   # builds and moves it to /Applications/Chartizer.app (refused while Chartizer runs); no copy left in dist
CHARTIZER_DIST=/tmp/out ./build.sh mac   # the same as the first, into /tmp/out/Chartizer.app (./build.sh ios takes it too)
./clean.sh apple        # removes apps/apple/.build, apps/apple/build, the generated iOS project, the Apple Rust targets' output and the apps in dist (not /Applications)
open dist/Chartizer.app
```

`swift build --package-path apps/apple` / `swift test --package-path apps/apple` need
`apps/apple/build/rust/ChartizerFFI.xcframework` (made by `scripts/build-rust-core.sh macos` or `./build.sh mac`) and stop
with a message saying so when it is missing. The Swift code is the shell (views, windows, menus, platform services)
over the core.

### Linux

```sh
sudo apt install libgtk-4-dev libadwaita-1-dev     # or your distribution's GTK 4 and libadwaita packages
./build.sh linux    # apps/linux/target/release/chartizer, and core/target/release/chartizer-mcp (the AI-control bridge, shipped beside the app)
```

It runs `cargo build --release` in `apps/linux`, then `cargo build --release -p chartizer-mcp` in `core`.

CI also packages an AppImage and a tarball (`linux.yml`).

### Windows

Needs Visual Studio's MSBuild with the Windows App SDK (or the .NET 8 SDK) and Rust:

```sh
./build.sh windows    # from Git Bash: apps/windows/Chartizer/bin/…/Chartizer.exe
```

It runs `cargo build --release -p chartizer-ffi -p chartizer-mcp` in `core` (chartizer_ffi.dll, chartizer-mcp.exe),
then `msbuild Chartizer.csproj -restore -p:Configuration=Release -p:Platform=x64 -p:RuntimeIdentifier=win-x64` in
`apps/windows/Chartizer` (MSBuild from PATH, or found through Visual Studio's vswhere).

The app is unpackaged and self-contained; CI uploads it as a zip (`windows.yml`). Windows draws flag emoji as two
letters, so the app bundles the flags it can show as small images (`Assets/Flags`, [THIRD_PARTY.md](THIRD_PARTY.md)).

### Android

Needs the Android SDK and NDK, Gradle and `cargo install cargo-ndk`:

```sh
./build.sh android    # apps/android/app/build/outputs/apk/debug/app-debug.apk
```

It runs `cargo ndk -t arm64-v8a -t x86_64 -P 28 -o ../apps/android/app/src/main/jniLibs build --release -p chartizer-ffi`
in `core`, then `gradle --no-daemon assembleDebug` in `apps/android` (`ANDROID_HOME` and `ANDROID_NDK_HOME`, or
Android Studio's default SDK folder).

### Checks

Run `scripts/install-hooks.sh` once after cloning. The hooks enforce the definition of done (CLAUDE.md):
a commit that changes the UI of some platforms but not all five needs a `Parity: …` line saying where else it lands
(or the docs/parity.md exception), and `scripts/check-dod.sh` must pass before a commit or push. Tests: `cargo test --workspace` in `core/`,
`swift test --package-path apps/apple`; `scripts/ios-smoke.sh` checks a fresh iOS install on a throwaway simulator
(first-run defaults the same as the Mac, every tab opens) and `scripts/ios-ui-tests.sh` runs the iOS gesture tests.

## Data sources

All free; quotes may be delayed depending on the exchange. The same feeds on every platform (the core's
chartizer-data).

- Yahoo Finance: stock, ETF, index, futures and FX bars and quotes; estimates; dividends
- SEC EDGAR: reported financials (10-Q / 10-K) and earnings dates
- Nasdaq: consensus EPS forecasts for later quarters and years
- CNBC: government bond yields
- FRED (St. Louis Fed): economic series. Optional free API key (Settings → Data Sources; request one at
  fredaccount.stlouisfed.org/apikeys). The Mac and iPhone use FRED's free download first and the key's API only when
  that fails; on Linux, Windows and Android FRED blocks the free download, so FRED series need the key there. The key
  stays in the device's secure store.
- Coinbase, Kraken, OKX, Binance, Hyperliquid (public market data): crypto bars and live ticks, perpetuals with
  funding and open interest
- Deribit: DVOL, BTC and ETH options
- Optionally your own brokerage accounts (below)

Chartizer is a personal tool, not financial advice. Respect each source's terms of use.

### Cache

Downloads are kept in the cache folder (`~/Library/Caches/Chartizer` on the Mac, the app's cache folder elsewhere),
the same way on every platform (the core's `cache.rs`): only what the app shows, compactly. Financials keep the
merged numbers the Financials window draws (a few KB a symbol; SEC filings keep the parsed revenue, EPS and income
series, not SEC's multi-MB raw answer), chart events (dividends, earnings, splits) their short history, ticker logos
their 36 px image. The Financials window shows the last copy at once with a small spinner while it refreshes (a
failed refresh keeps it); event markers appear under the chart when they arrive and never hold the chart back. Logos
are checked again in the background after a week (If-Modified-Since, else the bytes compared) and replaced only when
they changed. The folder is capped at 200 MB: the least recently used files go first, checked on writes. **Settings →
Data Sources → Cache** shows its size and **Clear cache** empties it (settings, layouts and watchlists aren't in it).

### Brokerage accounts (optional)

Connect the brokerage accounts you have in **Settings → Data Sources**, on every platform. Interactive Brokers is
first by default (Mac, Linux and Windows: its gateway runs on a computer), then Schwab, E*TRADE, tastytrade, Tradier and Alpaca; move them in any order. For stocks, ETFs and indices,
each kind of data (quotes, chart history, option chains, symbol search) comes from the first connected broker, in the
order you set, that offers it and carries the symbol; Yahoo fills in the rest, and the chart says which source served
what ("E*TRADE quotes · Yahoo history"). Every broker is off until it is connected: its switch stays off and can't be
used until you connect it with your keys or sign-in (the gear), which switches it on; disconnecting turns it off, and
Reset to defaults switches every broker off (connections are kept). A broker that isn't connected makes no network
request at all. Market data only: Chartizer never calls an order or account endpoint. Keys and
sign-ins are kept in this device's secure store (Keychain, libsecret, Windows Credential Manager, Android Keystore),
never in settings files, sync or the repository. None of them has
been tried with a live account yet; each is built from its API reference and tested against recorded responses.

**Freshest quote wins.** For a symbol a broker carries, Yahoo's quote is fetched as well, and the one whose newest
trade or quote is latest is shown, judged from each source's own timestamp (E*TRADE's `timeOfLastTrade` /
`ehQuote.timeOfLastTrade` / `dateTimeUTC`, Yahoo's `regularMarketTime` and newest bar, the other brokers' trade or
quote times). Nothing uses a clock time or a table of market hours: when the broker's prices stop at 8 pm and Yahoo's
keep moving, Yahoo's are shown; when the broker's move ahead again, it's back. Within 60 seconds of each other the
broker wins, so two live sources don't take turns; a broker that fails, has expired or has nothing just loses until
its timestamp moves ahead again (a quote with no timestamp keeps its place by order). A source whose timestamp hasn't
moved for 3 polls is asked less often (every 2nd, 4th, up to 9th poll) until it moves, so a broker never gets more
requests than before. The chart's label says the source and the session that source reports ("E*TRADE quotes ·
after hours · Yahoo history", "Yahoo · overnight"): E*TRADE's `quoteStatus`, Yahoo's trading periods in its answer.
Chart history is never spliced from two sources: a series comes whole from the first broker that serves bars (or
Yahoo), and only its newest bar moves with the shown quote between reloads (on the Mac and iPhone, the extended-hours
price on the bar its trade falls in, by the trade's own time).

| Broker | Quotes | Chart history | Options | Sign-in |
| --- | --- | --- | --- | --- |
| E*TRADE | real-time once the market data agreement is accepted, else delayed | — (Yahoo) | chains with greeks | your consumer key and secret, then a code from E*TRADE's page; ends at midnight Eastern each day (Reconnect) |
| tastytrade | yes | yes (DXLink candles) | chains | personal OAuth client secret + refresh token (read scope); doesn't expire |
| Schwab | real-time | yes, 20 years daily | chains | your app key and secret, then a browser sign-in; about every 7 days (Reconnect) |
| Tradier | real-time | yes | chains with greeks | API access token |
| Alpaca | IEX on the free plan (SIP if you pay) | yes | — | API key ID and secret |
| Interactive Brokers (Mac, Linux, Windows) | your IBKR subscriptions | yes | — (Yahoo) | IBKR's Client Portal Gateway running on the Mac, signed in at https://localhost:5000 in the browser |

**When a sign-in ends.** Chartizer never stores or types your broker password, and never automates a broker's login
page: you sign in on the broker's own page, in your browser. What it does instead: while the app runs it keeps sign-ins
alive where the broker allows (E*TRADE's token is renewed before its two idle hours run out, IBKR's gateway is
tickled every minute, Schwab's and tastytrade's short access tokens are refreshed when needed). When a broker ends a
sign-in anyway (it says so in its answer: a refused token), that broker stops being asked, Yahoo fills in and the
chart's label says so, and a single **Reconnect <broker>** bar appears at the top of the window (at start, or when it
happens while the app runs). Close it and it stays closed until that broker ends a later sign-in; Settings → Data
Sources still has **Reconnect**. Reconnecting switches the broker back on by itself. AI control can see that a broker
needs reconnecting (`list_data_sources`, `sign_in`) but can't reconnect it.

| Broker | What ends | How often | Renewed silently | What you do |
| --- | --- | --- | --- | --- |
| E*TRADE | access token | after 2 idle hours (renewable), and at midnight US Eastern | yes, the idle limit (`renew_access_token`) | Reconnect: approve on E*TRADE's page, paste its code (E*TRADE shows a code unless its customer service ties a callback address to your key; Chartizer uses the code) |
| Schwab | refresh token | about every 7 days (Schwab's rule; can't be extended) | the 30-minute access token | Reconnect: approve on Schwab's page, paste the address it ends on (Schwab requires an https callback, which an app can't receive on 127.0.0.1 without a certificate warning) |
| Interactive Brokers | gateway session | after ~5 idle minutes, and IBKR's daily reset | yes, the idle limit (`/tickle`) | Reconnect: sign in at the gateway's page; Chartizer notices and switches it back on by itself (it never starts an IBKR session itself: IBKR allows one per username) |
| tastytrade | nothing on a schedule (refresh tokens don't expire) | only if you delete the grant or regenerate the secret | the 15-minute access token | paste a new refresh token (Create Grant) |
| Tradier | nothing (token lasts until regenerated) | — | — | paste the new token |
| Alpaca | nothing (keys last until regenerated) | — | — | paste the new keys |

**Connecting E*TRADE**

1. Sign in to your E*TRADE account on the web. Open developer.etrade.com → *Getting Started* and request API keys
   (the key page is us.etrade.com/etx/ris/apikey once signed in). You get a **sandbox** key at once; the **production**
   key needs E*TRADE's API agreement to be signed and is usually issued within a few business days.
2. For real-time quotes, accept E*TRADE's **real-time market data agreement for non-professional subscribers** when the
   key page or E*TRADE asks (Customer Service → Market Data if it doesn't). Without it quotes are delayed; the option
   chain's source line says "(real-time)" or "(delayed)".
3. In Chartizer: Settings → Data Sources → E*TRADE's gear. Paste the consumer key and consumer secret (tick *Sandbox*
   only for sandbox keys, which return test data), then **Sign in at E*TRADE…**.
4. Your browser opens E*TRADE's page: sign in there (Chartizer never sees your password), press **Accept**, and copy the
   short code it shows. Paste it into *Code from E*TRADE* and press **Finish**. The row turns green: "Connected".
5. E*TRADE ends every sign-in at midnight Eastern time (see *When a sign-in ends* below): the next time you open
   Chartizer it shows **Reconnect E*TRADE**; one click opens E*TRADE's page, and you paste the code it shows.

**Others:** tastytrade: my.tastytrade.com → Manage → My Profile → API → OAuth Applications → New, scope *read* only,
then *Create Grant* for a refresh token. Schwab: developer.schwab.com → create an app (Market Data Production) with
callback `https://127.0.0.1`; when it's "Ready For Use", enter its key and secret, sign in, and paste the address the
browser ends on (`https://127.0.0.1/?code=…`, which doesn't load: that's expected). Tradier: Settings → API Access →
token. Alpaca: dashboard → API keys. Interactive Brokers (IBKR Pro): download IBKR's Client Portal Gateway (needs
Java), start it with `bin/run.sh root/conf.yaml`, sign in at https://localhost:5000 in your browser (accept the
certificate warning), then press Connect in Chartizer; its self-signed certificate is trusted for localhost only.
Desktop only, since the gateway runs on the computer. Each broker's ⓘ in Settings shows these steps.

## AI control (MCP)

On the Mac, Linux and Windows, Chartizer can be driven by an AI agent such as Claude Code or Claude Desktop through
the Model Context Protocol. It is off by default. The iPhone and Android have no AI control (the owner's decision:
no new way into the phone).

1. In Chartizer, open Settings and turn on **Allow AI control (MCP)** (Settings → AI Control on the Mac; saved as
   `aiControl` in prefs.json elsewhere; Reset to defaults turns it off). The app then listens on a local channel only
   your user account can open. Nothing listens on the network:
   - Mac: the socket `~/Library/Application Support/Chartizer/control.sock`
   - Linux: `$XDG_RUNTIME_DIR/chartizer/control.sock` (else `~/.config/chartizer/control.sock`; mode 0600 in a 0700
     folder)
   - Windows: the named pipe `\\.\pipe\chartizer-control-<user name>`, opened to your account only
   - `CHARTIZER_SOCKET` overrides the socket or pipe for both the app and the bridge.
2. Register the bridge, `chartizer-mcp` (the same Rust program, `core/chartizer-mcp`, on every platform). It ships
   with the app: inside the Mac app (`Chartizer.app/Contents/MacOS/chartizer-mcp`), in the Linux tarball (and inside
   the AppImage: `--appimage-extract usr/bin/chartizer-mcp`) and in the Windows zip (`chartizer-mcp.exe`):

   ```bash
   claude mcp add chartizer -- /Applications/Chartizer.app/Contents/MacOS/chartizer-mcp
   ```

   Use the path where your copy lives. For Claude Desktop, add it under `mcpServers`:
   `{ "mcpServers": { "chartizer": { "command": "/path/to/chartizer-mcp" } } }`.

What an agent can't do: read or change API keys, broker sign-ins, the FRED key or the AI-control switch itself; those
stay with you in Settings (connecting a broker needs your keys and sign-in). It can't clear the cache or remove the
damaged files kept aside either (both destructive).

The agent gets one tool for each feature:

- **Reading:** chart state, bars, quotes, events, financials, analyst estimates (`get_estimates`), futures curves, symbol search, screenshots.
- **Changing:** symbol, timeframe, chart type and style, scale toggles, indicators and their panes (`list_panes`, `move_pane`,
  the price chart included), moving averages,
  the moving averages and the volume as indicators like the others (`list_indicator_types` lists them as
  `ma` and `volume`; `remove_indicator` takes them off, the volume's band going to the price; `add_indicator` puts them
  back, the averages as your default set; `update_indicator` with `visible` hides or shows them; each step undoable),
  compares, drawings, layouts, watchlists and sections, panels, preferences, reset to defaults.
- **Options:** `get_option_expiries`, `get_option_chain`, `get_greeks` (price/IV/greeks from inputs),
  `build_strategy` (preset or legs), `list_strategy_presets`, `apply_preset`, `add_option_leg`, `remove_option_leg`, `get_payoff`, `save_strategy`,
  `list_strategies`, `load_strategy`, `delete_strategy`, `set_payoff_range` (payoff chart zoom), `set_option_columns`,
  `set_option_strikes` (±N or all; `get_option_chain` takes `all_strikes`); `open_panel` with `options`.
- **Symbols:** `describe_symbol` also returns the parsed instrument (asset class, root, venue, contract month,
  option fields) and each data source's symbol for it (Yahoo, Schwab, E*TRADE, Tradier, Alpaca, tastytrade; IBKR by lookup).
- **Settings:** `open_settings` (open the Settings window on a section: general, appearance, chart, data, sync, ai;
  or close it), `get_settings` (every setting by section, with its value and whether it can be set), `set_setting`
  (section, key, value; undoable). Keys, sign-ins and AI control itself stay with the person.
- **Data sources:** `list_data_sources` (brokers, their order and status, `sign_in`: connected, needs_reconnect or
  never_connected (read-only: reconnecting is the person's, from the app's prompt or Settings), which source served a symbol's quotes,
  history and options, and `source_label`: the chart's source label as the app shows it bottom left of the chart,
  e.g. "Yahoo · pre-market", "E*TRADE · after hours · Yahoo history", "Coinbase · BTC/USD · spot · live"), `set_data_sources` (order, on / off: only a connected broker can be switched on),
  `disconnect_broker`. Connecting and reconnecting need your keys and sign-in, in the app only.
- **Portfolios:** `list_portfolios`, `create_portfolio`, `update_portfolio`, `delete_portfolio`,
  `get_portfolio_series` (value, drifted weights, P&L, rebalances, the geometric index, optionally net dollar volume);
  `get_net_volume` for any symbol or portfolio (venues counted and filtered); `add_indicator` / `update_indicator` take
  the Net Dollar Volume options (`mode`, `all_venues`, `perps`, `filter_outliers`, `exclude_venues`); `open_panel` with `portfolio`.
- **Price axis:** `get_price_scale`, `set_price_scale` (auto-fit, or a stretch and shift of the fitted range; also per indicator pane).
- **Timeframes:** `get_timeframes` (the picker's groups, the starred ones and the current one); `set_preferences` stars them.
- **Zoom:** `get_zoom`, `set_zoom` (candle width in points per bar, saved per chart, the same on every timeframe).
- **Scroll:** `pan_chart` (by a number of bars, past the first or last bar into empty space, or back to the latest).
- **Extended-hours price line:** on daily and longer charts, when the quote's newest price is a pre-market,
  after-hours or overnight one, `get_state` shows it as `extended_price` (`{"price", "session", "shown"}`, or null);
  `set_setting` with section `chart`, key `extended_price_line` (true/false; undoable) shows or hides the line.
- **Drawing:** `set_magnet_mode` (snap points to high, low, open or close; `get_state` shows `magnet_mode`).
- **Crypto feeds:** `list_crypto_feeds`, `set_crypto_feed`, `get_perp_stats` (`describe_symbol` shows the bar sources).
- **Index sources:** `list_index_feeds`, `set_index_feed` (`perp`, `futures`, `cash` or `automatic`) for CFD-style index names
  (NAS100, US500, US30, US2000 …); `get_perp_stats` works on an index showing its perpetual. `watchlist_add` takes `after`.
- **Sync:** `sync_status`, `sync_now`, `set_sync_enabled`, `export_settings`, `import_settings`.
- **Tabs:** `list_tabs`, `new_tab`, `select_tab`, `close_tab`.
- **Charts and windows:** grid layout, active chart, per-chart symbol and timeframe, shared timeframe, sync options,
  windows (open, close, list), watchlist panel.

Every change shows a "Changed by AI agent" note in the window with an Undo button. The agent also has an `undo` tool. `undo_edit` and `redo_edit` step through the app's whole history (the person's changes and the agent's), like ⌘Z and ⇧⌘Z.
The tool list (names, descriptions, parameters) comes from the Rust core's registry (`core/chartizer-ffi/src/control.rs`),
the same on every platform; the Mac app runs the commands that act on its windows and panels itself
(`apps/apple/Sources/Chartizer/Control.swift`, CoreControl.swift) and lets the core run the rest. A new feature needs
its tool in the registry and, where it acts on a shell's own state, the command in each desktop shell.

Every tool (130); a parameter a tool doesn't take is an error that lists the ones it does: `add_compare`, `add_drawing`, `add_indicator`, `add_option_leg`, `add_section`, `apply_preset`, `build_strategy`, `clear_pane_interval`, `close_tab`, `close_window`, `collapse_section`, `create_portfolio`, `create_theme`, `create_watchlist`, `delete_layout`, `delete_portfolio`, `delete_strategy`, `delete_theme`, `delete_watchlist`, `describe_symbol`, `disconnect_broker`, `export_settings`, `export_theme`, `get_appearance`, `get_bars`, `get_estimates`, `get_events`, `get_financials`, `get_futures_curve`, `get_greeks`, `get_net_volume`, `get_option_chain`, `get_option_expiries`, `get_payoff`, `get_perp_stats`, `get_portfolio_series`, `get_price_scale`, `get_quotes`, `get_settings`, `get_state`, `get_theme`, `get_time_zone`, `get_timeframes`, `get_visual_order`, `get_volume_profile`, `get_zoom`, `import_settings`, `import_theme`, `list_chart_types`, `list_crypto_feeds`, `list_data_sources`, `list_drawings`, `list_index_feeds`, `list_indicator_types`, `list_layouts`, `list_panes`, `list_portfolios`, `list_strategies`, `list_strategy_presets`, `list_tabs`, `list_themes`, `list_watchlists`, `list_windows`, `load_layout`, `load_strategy`, `move_indicator_pane`, `move_pane`, `move_watchlist`, `new_tab`, `new_window`, `open_panel`, `open_settings`, `pan_chart`, `redo_edit`, `remove_compare`, `remove_drawing`, `remove_indicator`, `remove_option_leg`, `remove_section`, `rename_layout`, `rename_section`, `rename_watchlist`, `reset_to_defaults`, `save_layout`, `save_strategy`, `screenshot`, `search`, `select_chart`, `select_tab`, `select_watchlist`, `set_appearance`, `set_chart_style`, `set_chart_sync`, `set_chart_type`, `set_crypto_feed`, `set_data_sources`, `set_grid`, `set_index_feed`, `set_magnet_mode`, `set_moving_averages`, `set_option_columns`, `set_option_strikes`, `set_pane_interval`, `set_pane_symbol`, `set_payoff_range`, `set_preferences`, `set_price_scale`, `set_setting`, `set_shared_timeframe`, `set_symbol`, `set_sync_enabled`, `set_theme`, `set_time_zone`, `set_timeframe`, `set_toggles`, `set_visibility`, `set_visual_order`, `set_zoom`, `show_event_card`, `show_watchlist`, `sync_now`, `sync_status`, `undo`, `undo_edit`, `update_indicator`, `update_portfolio`, `update_theme`, `watchlist_add`, `watchlist_move_symbol`, `watchlist_remove`.

### On Linux and Windows

The tool list, every argument check and most commands are the core's, shared by the three desktop apps
(`core/chartizer-ffi/src/control.rs`, also reachable as `cz_control` over the C ABI); each shell answers the window
commands itself (`control::SHELL_SUPPORT`). Each change shows a notice with Undo, and `undo` reverts the last one.
On Linux and Windows the window commands cover several windows and window tabs (`new_window`, `new_tab`, numbered
together in the order they opened), and `undo` reverts a window or grid command too.
The core lists every tool the Mac has, with the same names, parameters and descriptions
(core/chartizer-ffi/tests/control_more.rs compares with `tests/fixtures/swift-tools.json`, recorded from the Mac's
list by `RECORD_SWIFT_TOOLS=1 swift test --package-path apps/apple --filter ControlToolsTests`); the CI step "AI
control (MCP)" drives the Linux and Windows apps through them.

## Privacy

- API keys, broker sign-ins and the FRED key are kept only in the operating system's secure store: the Keychain on
  the Mac and iPhone, libsecret (Secret Service) on Linux, Credential Manager on Windows, an Android Keystore key on
  Android. Never in settings files, sync, exports, AI control or the repository.
- Market data only: Chartizer never calls an order or account endpoint of a broker.
- AI control is off by default and local to your user account; nothing listens on the network.
- Settings, watchlists and layouts stay on the device unless you turn on sync (your own iCloud Drive or folder).
- A damaged settings file is restored only from your own sync folder, and only while sync is on.

## Settings and files

Every setting has one shipped default, defined in the core (`core/chartizer-core/src/prefs.rs`; on Apple through
`apps/apple/Sources/ChartizerCore/Defaults.swift`). Whatever you change is saved on the device: on the Mac in
`~/Library/Application Support/Chartizer/` (the iPhone in the app's container), on Linux in `~/.config/chartizer/`,
on Windows in `%APPDATA%\Chartizer`, on Android in the app's private storage. The files have the same format
everywhere (Linux, Windows and Android keep `settings.json` as `chart.json`):

- `settings.json`: chart state (timeframe, symbol, indicators, moving averages, chart options, divider position)
- `prefs.json`: app preferences (price flash, starred timeframes, column widths, hidden series)
- `layouts.json`: saved chart layouts
- `watchlists.json`: your watchlists
- `strategies.json`: saved option strategies
- `portfolios.json`, `themes.json`: portfolios and custom themes

A file that can't be read is never written over: Chartizer moves it aside as `<name>-damaged-<date and time>.json`
in the same folder, tells you, and starts from the defaults for that file (or from your sync folder's copy, see
[Sync between devices](#sync-between-devices)). Every file is saved whole (written to a temporary file, then renamed
over the old one), so a crash mid-save leaves the previous version. The same rule runs on all five apps
(`core/chartizer-core/src/userfile.rs`).

Nothing piles up: only the newest damaged copy of each file is kept (an older one is deleted when a new one is set
aside), damaged copies older than 30 days are deleted when the app starts, and so are temporary files a crash left
between writing and renaming (`.<name>.tmp`, in the settings folder, its `.sync-base` and a sync folder the app writes
itself). While any damaged copy is left, Settings → Data Sources (Cache) shows a line such as "1 damaged file kept
aside" with **Remove…**, which deletes them after you confirm. **Clear cache** doesn't touch them, and AI control
can't remove them.

The cache (downloads only) is separate: see [Cache](#cache).

None of this is in the repository. **Settings → Reset to defaults** goes back to the shipped values (watchlists,
drawings and layouts are kept). New features follow the same rule: add the default to the core (`prefs.rs`), save the
user's choice to the local config, never to the repo.

## License

MIT, see [LICENSE](LICENSE). Bundled third-party files (the Windows app's country flags, from flag-icons, MIT) and
their licenses: [THIRD_PARTY.md](THIRD_PARTY.md).
