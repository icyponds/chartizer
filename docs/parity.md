# Mac / iOS feature parity

Every Mac feature and where it stands on iOS. `✓` done, `◐` partly, `✗` missing, `Mac-only` with the reason.
Rule (CLAUDE.md, Definition of done): a feature isn't done until it works in the running iOS app and this file says so.
"Verified on iOS" is the date it was last checked in the Simulator (with a screenshot, the smoke test or the gesture UI tests in `scripts/ios-ui-tests.sh`), or `not yet`.
`scripts/check-dod.sh` fails on `✗` rows and on rows without the column, and counts the `not yet` ones.

| Feature | iOS | Verified on iOS | Notes |
|---|---|---|---|
| Watchlists: lists, sections, collapse, reorder, remove | ✓ | 2026-12-12 sim | Swipe to remove, drag to reorder; an empty list says how to add symbols (Mac too) |
| Watchlists: rename list or section, move a symbol between sections | ✓ | 2026-12-13 UI test | Long-press a section header or a ticker; Rename in the ⋯ menu |
| Watchlists: same lists as the Mac | ✓ | 2026-12-12 sim | iCloud Drive sync (Settings), or export / import |
| Watchlist rows: logo, flag, last, change, extended hours | ✓ | 2026-12-12 sim | |
| Watchlist rows: names under symbols (futures, econ, bonds, crypto) | ✓ | 2026-12-12 sim | Same names, "Spread" for formulas |
| Watchlist tick flash | ✓ | 2026-12-13 UI test | Shared row code |
| Watchlist tab strip (several lists side by side) | ✓ | 2026-12-12 sim | A row of list tabs above the list (and the picker in the title) |
| Chart: candles, bars, line, area, baseline, Heikin-Ashi | ✓ | 2026-12-12 sim | |
| Chart style: colors, sizes | ✓ | 2026-12-12 sim | |
| Timeframes: all, starred ones as chips, outlined selection | ✓ | 2026-12-12 sim | |
| Saved zoom per chart as candle width (holds across timeframes) | ✓ | 2026-12-12 sim | Pinch |
| Zoom past the history (short histories) | ✓ | 2026-12-13 UI test | |
| Log, %, invert, auto scale, ETH | ✓ | 2026-12-12 sim | Chart menu |
| Indicators: add, settings, panes | ✓ | 2026-12-12 sim | Full-height list with search and Done: what's on the chart (tap to edit, swipe to remove), then the library |
| Moving averages set | ✓ | 2026-12-12 sim | |
| Compare symbols | ✓ | 2026-12-12 sim | Chart menu → Compare with…, or long-press / swipe a search result or watchlist row; remove from the legend |
| Drawing tools, magnet mode (snap to OHLC) | ✓ | 2026-12-13 UI test | Pencil beside the timeframes: pick a tool, tap its points; tap a drawing to select it and drag its handles, long-press for Delete; magnet, lock and clear in the same bar |
| E / D event bubbles and cards | ✓ | 2026-12-12 sim | Shared; larger touch target |
| D badge (delayed data), EOD badge | ✓ | 2026-12-12 sim | Shared row code |
| Multi-chart grid and per-chart timeframes | ✓ | 2026-12-12 sim | Chart menu → Charts: 1–3 stacked or 2 × 2 (iPad: side by side, 3 × 2 too); tap a chart to make it active; sync toggles |
| Layouts: save, load, rename | ✓ | 2026-12-13 UI test | Chart menu → Layout; layouts sync with the Mac |
| Financials: all tabs | ✓ | 2026-12-12 sim | All five tabs fit the width (short names on the phone) |
| Forward earnings estimates (multi-year) | ✓ | 2026-12-12 sim | Same financials sheet |
| Cache: Financials show the last copy at once with a spinner while refreshing; compact financials / events / SEC series; 200 MB cap (least recently used out); logos re-checked weekly, redrawn only when changed; Settings → Data Sources → Cache with Clear cache | ✓ | 2026-12-14 sim | Shared code (FinancialsView, CacheSettings, LogoStore on the core's cache.rs / logos.rs) |
| Futures curve and structure label | ✓ | 2026-12-12 sim | |
| Options: chain, greeks, Columns | ✓ | 2026-12-12 sim | Greeks toggle on phone |
| Options: 35 grouped strategies (delta-picked strikes), legs, payoff, saved strategies | ✓ | 2026-12-12 sim | Shared view |
| Options: payoff zoom | ✓ | 2026-12-13 UI test | Pinch, drag, double-tap |
| Options: all strikes | ✓ | 2026-12-12 sim | "All" toggle |
| Search: results, + per result (watchlist, section, another list; ✓ when already in the list), compare button, names for watchlist symbols, instant local results | ✓ | 2026-12-12 sim | Type-anywhere is Mac-only (no hardware keyboard needed on iOS); same + and compare buttons on each row |
| Search: exchange column, flags, spot/perp tags | ✓ | 2026-12-12 sim | Exchange with flag and the type tag on the right of each result |
| Crypto feed picker (venue, spot, perp), Hyperliquid, perp funding and OI | ✓ | 2026-12-12 sim | ⋯ → Data source; source under the quote, funding and OI on a second line (the header no longer runs off screen) |
| Index sources for NAS100 / US500 / US30 / US2000 (Hyperliquid perp, CME futures, cash index), perp sessions in UTC | ✓ | 2026-12-12 sim | Source label under the quote in the chart header, same menu |
| Settings: reset to defaults | ✓ | 2026-12-12 sim | Bottom of the Settings list |
| Settings sections: General, Appearance, Chart, Data Sources, Sync (AI Control) | ✓ | 2026-12-12 sim | Mac: tabs along the top of a resizable Settings window that opens centered; iPhone: a list of pages, as in the system Settings app. AI Control is Mac-only (no MCP server on iOS) |
| Settings: preferences (flash, names, futures names…) | ✓ | 2026-12-12 sim | Flash, futures names, SEC email, data sources, sync, reset (AI control is Mac-only) |
| Undo / redo of changes | ✓ | 2026-12-12 sim | Undo / redo glass buttons beside the timeframes while there is something to undo, and at the top of the chart and watchlist menus (Mac: ⌘Z, ⇧⌘Z) |
| Price axis stretch: drag the axis (chart or indicator pane), double-click to fit; saved per chart | ✓ | 2026-12-13 UI test | Drag or pinch vertically on the axis; double-tap it to fit |
| Date & price range label: change, bars and elapsed time (days on daily charts; d/h/m intraday) | ✓ | 2026-12-12 sim | Same label |
| Menus mark the current choice with a checkmark (chart type, watchlist, layout, grid, crypto feed, timeframe, drawing tool) | ✓ | 2026-12-13 UI test | Same menus, same checkmarks |
| Volume profile style (filled / outline only / both), outline width, opacity sliders | ✓ | 2026-12-12 sim | Same indicator settings sheet |
| Number fields: a Done key over the iPhone number pad, scroll to dismiss | ✓ | 2026-12-12 sim | Indicator, moving average and portfolio settings |
| Moving averages: 8 types, source, offset, width, dash; every indicator's inputs, source, MA type, line styles, levels, decimals; save as my default / reset | ✓ | 2026-12-12 sim | Same settings as forms: tap a legend line, or Indicators → On the chart / Moving averages |
| Extended-hours shading color and opacity (theme warm gray by default) | ✓ | 2026-12-12 sim | Chart style sheet |
| Config sync with the Mac (iCloud Drive), export / import | ✓ | 2026-12-12 sim | Pick iCloud Drive/Chartizer once in Files |
| AI control (MCP server) | Mac-only | 2026-12-12 sim | An iPhone app can't host a local server for other apps |
| Window tabs (⌘T), several windows | Mac-only | 2026-12-12 sim | iPad multi-window later |
| Menu bar commands, keyboard shortcuts | Mac-only | 2026-12-12 sim | Touch equivalents in menus |
| Liquid Glass toolbar (native, separate glass groups) | ✓ | 2026-12-12 sim | Glass tab bar (shrinks while scrolling), glass header group and timeframe capsule |
| Watchlist as a floating glass panel over the mirrored chart | ✓ | 2026-12-12 sim | Watchlists tab (full screen on a phone) |
| Drawing tools in a glass strip over the chart, legends start past it (foldable) | – | 2026-12-12 sim | Mac-only: no drawing on the phone yet |
| One selected-item style (soft accent pill) everywhere | ✓ | 2026-12-12 sim | Same shared modifier |
| Volume profiles (visible range, fixed period) | ✓ | 2026-12-12 sim | Same settings, edited from the Indicators sheet |
| VWAP: anchors (period, bars in view, date), ±σ bands, several at once | ✓ | 2026-12-12 sim | Same anchors and bands, edited from the Indicators sheet. Right-click "Anchor VWAP here" is Mac-only (no hover on touch): pick a date in the editor |
| Brokerage data sources (IBKR first on the Mac, then Schwab, E*TRADE, tastytrade, Tradier, Alpaca), order, fallback to Yahoo | ✓ | 2026-12-12 sim | Same Data sources section in Settings; sign-ins are per device (Keychain, not synced). 2026-12-14, every platform (the Mac and iPhone included): a NaN tastytrade / DXLink volume is 0 (was NaN on the Mac); E*TRADE's authorize address percent-encodes "+" and the other reserved characters of the request token (URLComponents left "+", which a server may read as a space). Tests: broker.rs, broker_swift.rs, BrokerRecordTests (canned answers only). |
| Broker setup help (ⓘ on each broker) | ✓ | 2026-12-13 UI test | Same popover |
| Interactive Brokers through the Client Portal Gateway | Mac-only | — | IBKR's gateway runs on the Mac and is reached at localhost; the iPhone can't reach it |
| Rounded tick flash (toolbar price, watchlist prices) | ✓ | 2026-12-13 UI test | Same |
| Watchlist: soft capsule highlight on the chart's symbol, a symbol picked elsewhere scrolled into view only if off-screen, clicks never scroll | ✓ | 2026-12-12 sim | Same highlight; on returning to the list it shows the chart's symbol |
| Panels close with × at top left (and Esc / click outside on Mac, swipe on iOS) | ✓ | 2026-12-12 sim | Same header on both |
| Chart themes (8 families, each light and dark), whole-chart palette | ✓ | 2026-12-12 sim | Chart style sheet; Settings → Appearance for mixing |
| Appearance: match system / always light / always dark, a light and a dark theme, live switch | ✓ | 2026-12-12 sim | Settings → Appearance, and the chart style sheet |
| Visual order of what's under the pointer, and Arrange all grouped like the legend | ✓ | 2026-12-12 sim | Long-press a line or legend line → Visual order: <it>, Arrange all |
| Portfolios (PF:NAME, geometric index), editor with drift and P&L | ✓ | 2026-12-12 sim | Chart menu → Portfolios; briefcase on a portfolio chart; keyboard Done on the number pad |
| Portfolios list (a click charts, the pencil edits; duplicate, delete), currency from quotes, Portfolios watchlist | ✓ | 2026-12-12 sim | "Saved · tap to chart" at the top of the panel with a pencil per portfolio; the title menu has New / Duplicate / Delete; long-press a row in the Portfolios list → Edit portfolio… |
| Typed dates with calendar and presets (portfolio start, VWAP anchor) | ✓ | 2026-12-12 sim | The system's compact date picker plus the same presets menu |
| Panel title switches symbol in place (Financials, Options, futures curve) | ✓ | 2026-12-12 sim | Same title button and search popover (shown as a sheet on the phone) |
| Dividends by quarter or year (YTD), Adjusted or As paid, splits named, specials marked, every payment fetched | ✓ | 2026-12-12 sim | Six quarters / five years per view on the phone (ten / seven on the Mac); the arrows go back |
| Date & price range labels placed clear of each other, other drawing labels and the legend | ✓ | 2026-12-12 sim | Same placement; the Mac also keeps clear of the floating drawing tools |
| Watchlist tab strip: selected tab scrolled fully into view, edges fade | ✓ | 2026-12-12 sim | Same on both |
| Custom themes: New theme / Customize a copy, editor (every color, light and dark), export/import, sync | ✓ | 2026-12-12 sim | Same editor in the chart style sheet; export/import through the Files picker |
| Net Dollar Volume (portfolio net / gross / by holding, crypto venues, wash filter) | ✓ | 2026-12-12 sim | Same indicator and settings |
| Select a line, volume, profile or pane by clicking it; Delete removes it | ✓ | 2026-12-12 sim | Tap it, then the Remove button (no Delete key); long-press a legend line → Remove |
| Time zone of the time axis (exchange, UTC, local, any) | ✓ | 2026-12-12 sim | Tap the zone under the price axis, or Settings → Chart |
| Exchange time plus your own zone on the axis and crosshair | ✓ | 2026-12-12 sim | Same (long-press crosshair shows both) |
| Right margin after the last candle | ✓ | 2026-12-12 sim | Settings → Chart |
| Scale switches (% log ETH auto) as floating glass capsules | ✓ | 2026-12-12 sim | Same shared control (ScaleControls); invert stays in the ⋯ menu |
| Symbol search as a floating glass panel (like Spotlight) | ✓ | 2026-12-12 sim | Search tab |
| Glass buttons (Done, Save, Close; option legs) | ✓ | 2026-12-12 sim | Same shared views |

## New platforms (port in progress, branch port/rust-core)

The Linux (GTK 4 / libadwaita), Windows (WinUI 3 / Mica) and Android (Compose / Material 3) apps run on the Rust core
in `core/` (see docs/port-plan.md). `✓` done, `◐` partly, `—` not built yet. "Verified" is the date of the CI run whose
screenshots showed it (workflows `linux.yml`, `windows.yml`, `android.yml`; artifacts `*-screenshots`). This table
isn't part of the iOS definition-of-done check yet; a feature reaches parity on a platform when its cell is `✓`.
When every row is `✓`, the line below changes to `Enforce new platforms: yes` and `scripts/check-dod.sh` checks this
table too.

Enforce new platforms: yes

| Feature | Linux | Windows | Android | Verified | Notes |
|---|---|---|---|---|---|
| Core logic: indicators, VWAP, profiles, bars, formulas, options math, portfolios, sync merge, symbols | ✓ | ✓ | ✓ | 2026-12-13 CI | Shared Rust core; bit-identical to Swift on Apple, within 1e-9 elsewhere (goldens in core/golden) |
| Data: Yahoo (stocks, ETFs, indices, futures, FX, rates) and Coinbase (crypto) | ✓ | ✓ | ✓ | 2026-12-13 CI | chartizer-data; Kraken, Binance and OKX too (market lists, every timeframe, Feed menu, older daily history stitched in); CNBC bond yields, Deribit DVOL, crypto market caps and dominance (CRYPTOCAP:TOTAL … OTHERS.D), the CL=F roll fix and index names' sources too (chartizer-data, step 5); FRED only on Apple (its bot manager drops non-Apple, non-browser clients that send the app's User-Agent: chartizer-data fred.rs), Hyperliquid (spot, perpetuals, the HIP-3 index perps; quotes, funding and OI from its market contexts, trades websocket) too |
| Watchlist editing: add (to a section), remove, reorder, move to a section; sections; multiple lists | ✓ | ✓ | ✓ | 2026-12-13 CI | Core `WatchlistFile::apply`; menus: right-click / long-press, drag (Linux, Windows) or swipe (Android) |
| Watchlist quotes: live price and change, tick flash | ✓ | ✓ | ✓ | 2026-12-13 CI | Done: core `chartizer_data::stream` (crypto ticks over Coinbase / Kraken / Binance / OKX websockets, the rest polled 5 s active / 30 s background, bad-tick guard 20 % / 12 %, flash at most every 0.25 s) via cz_call `streamSet` / `streamPoll`; rows flash #089981 / #F23645 (0.35, 180 ms full, 180 ms half, fade); "Flash price changes" switch. Debug hook `CHARTIZER_FLASH` / extra `flash`; checked in CI screenshot `tick-flash` |
| Chart: all 13 chart types, volume, last-price tag | ✓ | ✓ | ✓ | 2026-12-13 CI | Draw list from the core, painted with Cairo / Win2D / Android canvas |
| Pan, zoom, reset, crosshair and OHLC legend | ✓ | ✓ | ✓ | 2026-12-13 CI | Drag / wheel; touch: drag, pinch, long-press crosshair |
| Timeframes | ✓ | ✓ | ✓ | 2026-12-13 CI | Done: all 24 in a grouped picker (Minutes / Hours / Days / Weeks / Months) with stars; starred ones as chips; saved as the Mac does (prefs.json `tf.favorites`, picker order), Reset to defaults. Chart commands `timeframes` / `toggleFavorite`; checked in CI screenshot `timeframes-custom` |
| Log and % scale | ✓ | ✓ | ✓ | 2026-12-13 CI | Log and % checked. Added: capsule with %, log, invert, ETH (when it applies), auto (saved in settings.json as on the Mac); price-axis drag stretches (exp(dy/150), auto off), double-click / double-tap the axis fits again. Debug hook `CHARTIZER_SCALE` / extra `scale`; checked in CI screenshot `scale-inverted` |
| Indicators: add and remove, panes | ✓ | ✓ | ✓ | 2026-12-13 CI | Done: volume profiles (visible range, fixed period with every Mac option: split, POC, value area, extend POC / VA, outline style, labels, prior levels, open lines, stats; finer bars loaded beside the chart) and Net Dollar Volume (net / gross / holdings, crypto venues summed with the outlier filter, venue note) in the picker and study settings, drawn by the core; checked in CI screenshot `volume-profile`, `net-volume` |
| Indicator settings: inputs, color, source, MA type, offset, precision, line styles, levels, reset, remove | ✓ | ✓ | ✓ | 2026-12-13 CI | Saved as Swift's Study shape (chart.json) |
| Moving averages editor: type, length, color, source, offset, width, dashed, add, remove, reset to defaults | ✓ | ✓ | ✓ | 2026-12-13 CI | |
| Light / dark, chart themes, custom themes | ✓ | ✓ | ✓ | 2026-12-13 CI | Appearance (system / light / dark) and all 8 built-in theme families; custom themes (themes.json in the Swift shape) with the editor, duplicate, reset, delete, export / import (native file dialogs, Android SAF); synced by the folder sync |
| Compare symbols, formulas | ✓ | ✓ | ✓ | 2026-12-13 CI | Formulas as chart symbols or compares; compares switch to % and are saved; legend chips with remove |
| Symbol search: built-ins, watchlists, Yahoo (every instrument type, exchange and flag), add to watchlist or compare from a hit | ✓ | ✓ | ✓ | 2026-12-13 CI | Crypto hits per exchange that lists the coin (Coinbase, Kraken, Binance, OKX spot and OKX perps) |
| Drawing tools, magnet | ✓ | ✓ | ✓ | 2026-12-13 CI | All 11 tools, select / drag / delete / color, saved per symbol |
| Events: E / D bubbles (beat / miss colors, stacking, next earnings), hover title, card on click or tap | ✓ | ✓ | ✓ | 2026-12-13 CI | Dividends from Yahoo, report dates from SEC (with the contact email from settings, as on the Mac); the card's financials lines come with the financials row |
| Financials: overview, EPS (adjusted / GAAP) and revenue, quarterly / annual, reported vs estimate, surprises, forecasts; Estimates (consensus fan), Dividends (adjusted / as paid, splits, specials, recent payments), income statement | ✓ | ✓ | ✓ | 2026-12-13 CI | Core fin_view draws the charts and builds every tab; all five tabs checked in CI screenshots on the three platforms |
| Cache: the Financials window shows the last copy at once with a spinner while refreshing; event markers load after the bars (never hold the chart back); compact financials / events / SEC series; 200 MB cap; Settings → Cache with Clear cache | ✓ | ✓ | ✓ | 2026-12-14 Linux build; Windows / Android CI | Core cache.rs (`cacheStatus` / `cacheClear`, `finView` "cached", cz_chart_events_wait / _apply); no ticker logos on these platforms yet (logos.rs ready) |
| Options: chain (expiries, columns, ITM shading, spot line), strategy builder (click / tap to buy, right-click / long-press to sell, presets), payoff at expiry and on a date, IV shift, stats | ✓ | ✓ | ✓ | 2026-12-13 CI | Core option_chain / options_view; Yahoo chains; Windows and Android show a compact column set |
| Futures curve: contracts, 1W / 1M / 3M / 1Y overlays, spreads, structure, table | ✓ | ✓ | ✓ | 2026-12-13 CI | Core curve_view; Android sheet fixed to follow the chart symbol, checked in CI screenshot |
| Portfolios: PF: / PFGEO: symbols at every timeframe, editor (holdings, long / short, start, rebalance, dividends, base currency), Portfolios watchlist kept in step | ✓ | ✓ | ✓ | 2026-12-13 CI | portfolios.json in the Swift shape (byte for byte); holdings priced from Yahoo / Coinbase / crypto venues |
| Multi-chart grid (all 23 presets, symbol / timeframe follow), saved layouts (save, save as, rename, delete, include symbol) | ✓ | ✓ | ✓ | 2026-12-13 CI | layouts.json in the Swift shape; dividers drag (double-click evens them out), sizes saved as outer / inner; crosshair sync across charts |
| Settings: appearance, light / dark theme, time zone (search, recents), my time zone, extended hours, right margin, SEC contact, reset to defaults | ✓ | ✓ | ✓ | 2026-12-13 CI | prefs.json in the Swift shape; Linux Ctrl+, (libadwaita), Windows Ctrl+, (dialog), Android Settings tab |
| Sync through a picked folder (same files and format as the Mac's iCloud Drive/Chartizer folder; on / off, folder, status, Sync now; on start, after a save, every 2 min) | ✓ | ✓ | ✓ | 2026-12-13 CI | Core engine `chartizer_core::sync` + cz_call `sync*` (offline tests: two devices, and a folder made by the Mac's merge code); Linux GTK FileDialog, Windows FolderPicker, Android SAF (OpenDocumentTree, persisted); settings.json is kept locally as chart.json. Settings screenshots `sync-settings` checked; MCP tools sync_status / sync_now / set_sync_enabled added (core test control_new.rs); sync_status called in the Windows CI step |
| Brokerage data sources (Settings > Data sources: IBKR, Schwab, E*TRADE, tastytrade, Tradier, Alpaca): order, on / off, connect / sign in / disconnect, test, help, status; brokers first per capability, Yahoo fallback | ✓ | ✓ | ✓ | 2026-12-13 CI | Core `chartizer_data::broker` + cz_call `broker*` (offline fixture tests, read-only endpoint check). Keys only in the OS secure store (libsecret, Credential Manager, Android Keystore); sign-ins in the system browser. IBKR desktop only (gateway on a computer). Not tested against live accounts (as on the Mac). Screenshots `data-sources` checked; no MCP tool yet. 2026-12-14, every platform (the Mac and iPhone included): a NaN tastytrade / DXLink volume is 0 (was NaN on the Mac); E*TRADE's authorize address percent-encodes "+" and the other reserved characters of the request token (URLComponents left "+", which a server may read as a space). Tests: broker.rs, broker_swift.rs, BrokerRecordTests (canned answers only). |
| Tick flash, futures names | ✓ | ✓ | ✓ | 2026-12-13 CI | Tick flash: see Watchlist quotes. Futures names: core `names` (contract name and month, e.g. "Corn · Dec 2026"; names from quotes cached) as a second line in watchlist rows, in the legend and in search; "Show futures names" switch (prefs.json `watchlist.futuresNames`). checked in CI screenshot `tick-flash`, `futures-names` |
| AI control (MCP server) | ✓ | ✓ | n/a | 2026-12-14 tests | Every tool of the core (130), shared in the core (chartizer-ffi control.rs, `cz_control`); Linux socket and Windows named pipe, Settings switch off by default, notice with Undo, `chartizer-mcp` shipped with the app; Linux and Windows driven end to end by their CI step "AI control (MCP)" (window and grid commands included). What data commands change (saved strategies, the Options panel, a forgotten sign-in) is applied on both; Windows now hands the core the active chart (`grid.active`) and strategies.json. Keys, sign-ins and the AI-control switch stay unreachable (core test control_shells.rs: through the shells' own settings folder, `localDir`, as well as the Mac's prefs.json text). Android: n/a, no transport yet: no socket the bridge can reach and no `chartizer-mcp` for Android (iOS has none either). Proposal (not built): an opt-in Settings switch serving the same JSON lines on an abstract Unix socket `chartizer-control` that only `adb forward tcp:N localabstract:chartizer-control` reaches from a computer, with `chartizer-mcp` given a `CHARTIZER_TCP=127.0.0.1:N` mode; needs a decision on who may connect (any app on the device can open an abstract socket, so it would need a per-session token shown in Settings). |
| AI control window commands (`list_windows`, `show_watchlist`, `set_pane_symbol`, `set_pane_interval`, `clear_pane_interval`, `set_shared_timeframe`, `show_event_card`, `open_settings`, `open_panel` incl. search / none, `screenshot`, `list_tabs`, `select_tab`, `close_tab`, `close_window`) | ✓ | ✓ | n/a | 2026-12-14 tests | The core checks them and holds the shared logic (control/more.rs: `SHELL_SUPPORT`, `pane_intervals` = Grid.swift's shared / own timeframes, `event_card` = the Mac's bubble pick); each shell answers in the Mac's shapes (gridInfo). Not available on Linux / Windows (they answer "… isn't available on Linux / Windows"): `new_window`, `new_tab`: both apps have one window and no window tabs. Window and grid commands aren't in `undo` on these ports (as before; the Mac's AgentSnapshot covers its windows). Android: no AI-control transport (row above). |
