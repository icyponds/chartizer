# Indicator settings

Every indicator starts from a shipped default. You can change any of it on a chart, and save your own default so new
charts and new copies of that indicator start your way.

## Where

- **Mac:** hover a legend line and click the gear. Moving averages: the gear on the "MAs" legend line, or
  Indicators → Moving averages….
- **iPhone / iPad:** tap a legend line. Or open Indicators (the slider menu), then pick one under "On the chart" or
  "Moving averages…".
- **Linux, Windows, Android:** the chart's indicator settings (on Linux "Settings…" in the Indicators popover), with
  a page for the indicators on the chart and one for the moving averages; the same settings, saved the same way.
- **AI agents (MCP, Mac / Linux / Windows):** `set_moving_averages` and `update_indicator` take the same settings (below).

## Moving averages

The "MAs" legend line is a set of moving averages. Each one has:

| Setting | Values | Default |
|---|---|---|
| Type | SMA, EMA, WMA, Hull (HMA), volume-weighted (VWMA), smoothed / RMA (SMMA), double EMA (DEMA), triple EMA (TEMA) | EMA 20/50/100/200, SMA 20/50/100/200 |
| Length | 1–2000 bars | |
| Source | close, open, high, low, (H+L)/2, (H+L+C)/3, (O+H+L+C)/4 | close |
| Offset | −500…500 bars (positive moves the line right) | 0 |
| Color, width, dashed | any color; 0.5–6 pt | palette; 1.2 pt; solid |
| Shown | on / off, without removing it | on |

Use "Add moving average" and the − button to add or remove lines.

## Every indicator

| Setting | Applies to |
|---|---|
| Inputs (lengths, multipliers, percentages) | all, as listed in the sheet; out-of-range values are clamped (lengths are whole numbers ≥ 1) |
| Source | indicators that read one price: Bollinger (and %B, BandWidth), envelope, Keltner, the averages, linear regression, RSI, MACD, Stoch RSI, ROC, momentum, TRIX, historical volatility; CCI (default (H+L+C)/3) |
| Average | the moving average it's built on: Bollinger and envelope (SMA), Keltner and MACD (EMA) |
| Offset | overlays drawn on price: Bollinger, Keltner, Donchian, envelope, the averages |
| Lines | each output line (e.g. MACD, Signal, Histogram): shown, color, width, dashed |
| Levels | oscillators' guide levels (e.g. RSI 30 / 50 / 70): on or off, which values, and the shade between the outer two |
| Decimals | values in the legend and on the pane's axis: auto or 0–8 |

Volume profiles and VWAP have their own options in the same sheet (period, placement, style, value area, anchor,
bands…).

## Your defaults

- **Save as my default:** new copies of that indicator, and new charts' moving averages, start with these settings.
  They're saved locally in prefs.json and sync between Mac and iPhone when sync is on.
- **Reset → To my default:** back to your saved default (or the shipped one if you haven't saved any).
- **Reset → To shipped default:** back to the shipped settings, and forgets your saved default.
- **Settings → Reset to defaults** clears all your saved indicator defaults as well.

Undo (⌘Z, or the undo buttons on iPhone) covers every change.

## MCP

```jsonc
// Moving averages
{"tool": "set_moving_averages", "arguments": {"averages": [
  {"kind": "HMA", "length": 21, "color": "#E91E63", "width": 2},
  {"kind": "EMA", "length": 50, "source": "hl2", "offset": 5, "dashed": true}],
  "save_as_default": true}}
{"tool": "set_moving_averages", "arguments": {"reset": "mine"}}     // or "shipped"

// Any indicator
{"tool": "update_indicator", "arguments": {"id": "MACD", "ma_type": "SMA", "precision": "3",
  "lines": {"Signal": {"dashed": true, "width": 2}, "Histogram": {"visible": false}}}}
{"tool": "update_indicator", "arguments": {"id": "RSI", "source": "hlc3", "levels": [20, 50, 80],
  "level_fill": true, "save_as_default": true}}
{"tool": "update_indicator", "arguments": {"id": "RSI", "reset": "shipped"}}
```

`get_state` lists each indicator's settings (source, ma_type, offset, lines, levels, precision, has_my_default) and
each moving average's.
