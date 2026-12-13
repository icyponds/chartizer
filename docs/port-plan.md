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
| `Sources/ChartizerMCP` | ~120 | stdio bridge |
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
