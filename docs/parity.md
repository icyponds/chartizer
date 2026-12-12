# Mac / iOS feature parity

Every Mac feature and where it stands on iOS. `✓` done, `◐` partly, `✗` missing, `Mac-only` with the reason.
Rule (CLAUDE.md, Definition of done): a feature isn't done until this file is updated. `scripts/check-dod.sh` lists the `✗` rows.

| Feature | iOS | Notes |
|---|---|---|
| Watchlists: lists, sections, collapse, reorder, remove | ✓ | Swipe to remove, drag to reorder |
| Watchlists: rename list or section, move a symbol between sections | ✓ | Long-press a section header or a ticker; Rename in the ⋯ menu |
| Watchlists: same lists as the Mac | ✓ | iCloud Drive sync (Settings), or export / import |
| Watchlist rows: logo, flag, last, change, extended hours | ✓ | |
| Watchlist rows: names under symbols (futures, econ, bonds, crypto) | ✓ | Same names, "Spread" for formulas |
| Watchlist tick flash | ✓ | Shared row code |
| Watchlist tab strip (several lists side by side) | ✓ | A row of list tabs above the list (and the picker in the title) |
| Chart: candles, bars, line, area, baseline, Heikin-Ashi | ✓ | |
| Chart style: colors, sizes | ✓ | |
| Timeframes: all, starred ones as chips, outlined selection | ✓ | |
| Saved zoom per chart as candle width (holds across timeframes) | ✓ | Pinch |
| Zoom past the history (short histories) | ✓ | |
| Log, %, invert, auto scale, ETH | ✓ | Chart menu |
| Indicators: add, settings, panes | ✓ | Add and remove; edit each from the Indicators sheet ("On the chart" → Edit); move panes (price chart too) with a long press on a legend |
| Moving averages set | ✓ | |
| Compare symbols | ✓ | Chart menu → Compare with…, or long-press / swipe a search result or watchlist row; remove from the legend |
| Drawing tools, magnet mode (snap to OHLC) | ✓ | Pencil beside the timeframes: pick a tool, tap its points; tap a drawing to select it and drag its handles, long-press for Delete; magnet, lock and clear in the same bar |
| E / D event bubbles and cards | ✓ | Shared; larger touch target |
| D badge (delayed data), EOD badge | ✓ | Shared row code |
| Multi-chart grid and per-chart timeframes | ✓ | Chart menu → Charts: 1–3 stacked or 2 × 2 (iPad: side by side, 3 × 2 too); tap a chart to make it active; sync toggles |
| Layouts: save, load, rename | ✓ | Chart menu → Layout; layouts sync with the Mac |
| Financials: all tabs | ✓ | |
| Forward earnings estimates (multi-year) | ✓ | Same financials sheet |
| Futures curve and structure label | ✓ | |
| Options: chain, greeks, Columns | ✓ | Greeks toggle on phone |
| Options: 35 grouped strategies (delta-picked strikes), legs, payoff, saved strategies | ✓ | Shared view |
| Options: payoff zoom | ✓ | Pinch, drag, double-tap |
| Options: all strikes | ✓ | "All" toggle |
| Search: results, add to watchlist, instant local results | ✓ | Type-anywhere is Mac-only (no hardware keyboard needed on iOS) |
| Search: exchange column, flags, spot/perp tags | ✓ | Exchange with flag and the type tag on the right of each result |
| Crypto feed picker (venue, spot, perp), Hyperliquid, perp funding and OI | ✓ | ⋯ → Data source; source and funding under the quote |
| Settings: reset to defaults | ✓ | |
| Settings: preferences (flash, names, futures names…) | ✓ | Flash, futures names, SEC email, data sources, sync, reset (AI control is Mac-only) |
| Undo / redo of changes | ✓ | Undo / redo glass buttons beside the timeframes while there is something to undo, and at the top of the chart and watchlist menus (Mac: ⌘Z, ⇧⌘Z) |
| Price axis stretch: drag the axis (chart or indicator pane), double-click to fit; saved per chart | ✓ | Drag or pinch vertically on the axis; double-tap it to fit |
| Date & price range label: change, bars and elapsed time (days on daily charts; d/h/m intraday) | ✓ | Same label |
| Menus mark the current choice with a checkmark (chart type, watchlist, layout, grid, crypto feed, timeframe, drawing tool) | ✓ | Same menus, same checkmarks |
| Volume profile style (filled / outline only / both), outline width, opacity sliders | ✓ | Same indicator settings sheet |
| Moving averages: 8 types, source, offset, width, dash; every indicator's inputs, source, MA type, line styles, levels, decimals; save as my default / reset | ✓ | Same settings as forms: tap a legend line, or Indicators → On the chart / Moving averages |
| Extended-hours shading color and opacity (theme warm gray by default) | ✓ | Chart style sheet |
| Config sync with the Mac (iCloud Drive), export / import | ✓ | Pick iCloud Drive/Chartizer once in Files |
| AI control (MCP server) | Mac-only | An iPhone app can't host a local server for other apps |
| Window tabs (⌘T), several windows | Mac-only | iPad multi-window later |
| Menu bar commands, keyboard shortcuts | Mac-only | Touch equivalents in menus |
| Liquid Glass toolbar (native, separate glass groups) | ✓ | Glass tab bar (shrinks while scrolling), glass header group and timeframe capsule |
| Watchlist as a floating glass panel over the mirrored chart | ✓ | Watchlists tab (full screen on a phone) |
| Drawing tools in a glass strip over the chart, legends start past it (foldable) | – | Mac-only: no drawing on the phone yet |
| One selected-item style (soft accent pill) everywhere | ✓ | Same shared modifier |
| Volume profiles (visible range, fixed period) | ✓ | Same settings, edited from the Indicators sheet |
| VWAP: anchors (period, bars in view, date), ±σ bands, several at once | ✓ | Same anchors and bands, edited from the Indicators sheet. Right-click "Anchor VWAP here" is Mac-only (no hover on touch): pick a date in the editor |
| Brokerage data sources (E*TRADE, tastytrade, Schwab, Tradier, Alpaca), order, fallback to Yahoo | ✓ | Same Data sources section in Settings; sign-ins are per device (Keychain, not synced) |
| Rounded tick flash (toolbar price, watchlist prices) | ✓ | Same |
| Panels close with × at top left (and Esc / click outside on Mac, swipe on iOS) | ✓ | Same header on both |
| Chart themes (8 families, each light and dark), whole-chart palette | ✓ | Chart style sheet; Settings → Display for mixing |
| Appearance: match system / always light / always dark, a light and a dark theme, live switch | ✓ | Settings → Display, and the chart style sheet |
| Visual order of price, volume, averages, overlays, compares, drawings | ✓ | Long-press a legend line or the chart → Visual order |
| Select a line, volume, profile or pane by clicking it; Delete removes it | ✓ | Tap it, then the Remove button (no Delete key); long-press a legend line → Remove |
| Time zone of the time axis (exchange, UTC, local, any) | ✓ | Tap the zone under the price axis, or Settings → Chart |
| Exchange time plus your own zone on the axis and crosshair | ✓ | Same (long-press crosshair shows both) |
| Right margin after the last candle | ✓ | Settings → Display |
| Scale switches (% log ETH auto) as floating glass capsules | ✓ | Same shared control (ScaleControls); invert stays in the ⋯ menu |
| Symbol search as a floating glass panel (like Spotlight) | ✓ | Search tab |
| Glass buttons (Done, Save, Close; option legs) | ✓ | Same shared views |
