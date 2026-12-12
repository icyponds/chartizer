# Chartizer

A native macOS charting app (SwiftUI): candlestick charts with
drawing tools, moving averages, compares and formulas, watchlists with sections, live crypto,
extended-hours stock data, financials and futures curves, all from free data sources.

## Features

- Candles / line charts, 1m to 12M timeframes (starred favorites), log / % / inverted / auto scale
- Drawing tools, compare symbols, formula symbols (e.g. `AAPL/COST`)
- Watchlists with sections, drag-to-reorder lists and rows, resizable columns, ticker logos, delayed-feed badges
- Pre-market / after-hours bars and quotes for US stocks
- Live crypto over exchange websockets
- Earnings and dividend markers with reported vs. estimate details
- Financials sheet: overview, earnings, estimates, dividends, income statement
- Futures curve with historical overlays
- Options (⌘O): chain with bid/ask/last/volume/open interest, IV and greeks (pick the columns), and a strategy
  builder: click an ask to buy or a bid to sell, or start from a preset (spreads, straddles, condors, butterflies,
  calendars…). Payoff at expiry and on any date with an IV change, max profit/loss, breakevens, probability of
  profit, position greeks. Strategies are saved in strategies.json. Stocks, ETFs and indices from Yahoo, BTC and
  ETH from Deribit; futures have no free chain, so their legs are priced with Black-76 from a volatility you set.
- Several charts per window (2 to 32, preset or custom tiles, draggable dividers) and several windows (⌘N).
  Charts share one timeframe by default; changing the timeframe of the active chart changes only that chart
  (marked with a pin, click it to go back). Sync options: symbol, same timeframe, crosshair, time range.
  The window grid is saved in windows.json and in saved layouts.

## Build

Requires macOS 14+ and the Swift toolchain (Xcode or Command Line Tools).

```sh
./build.sh          # builds dist/Chartizer.app
./clean.sh          # removes .build and dist (build output only)
open dist/Chartizer.app
```

## Data sources

All free and keyless; quotes may be delayed depending on the exchange.

- Yahoo Finance: stock, ETF, index, futures and FX bars and quotes; estimates; dividends
- SEC EDGAR: reported financials (10-Q / 10-K) and earnings dates
- CNBC: government bond yields
- FRED: economic series
- Coinbase, Kraken, OKX, Binance (public market data): crypto bars and live ticks
- Deribit: DVOL, BTC and ETH options

Chartizer is a personal tool, not financial advice. Respect each source's terms of use.

## AI control (MCP)

Chartizer can be driven by an AI agent such as Claude Code or Claude Desktop through the Model Context Protocol. This is off by default.

1. In Chartizer, open Settings and turn on **Allow AI control (MCP)**. The app then listens on a local socket,
   `~/Library/Application Support/Chartizer/control.sock`, which only your user can open. Nothing listens on the network.
2. Register the bridge that `./build.sh` puts inside the app:

   ```bash
   claude mcp add chartizer -- /Applications/Chartizer.app/Contents/MacOS/chartizer-mcp
   ```

   Use the path where your copy of `Chartizer.app` lives. For Claude Desktop, add the same command under `mcpServers`.

The agent gets one tool for each feature:

- **Reading:** chart state, bars, quotes, events, financials, futures curves, symbol search, screenshots.
- **Changing:** symbol, timeframe, chart type and style, scale toggles, indicators and their panes, moving averages,
  compares, drawings, layouts, watchlists and sections, panels, preferences, reset to defaults.
- **Options:** `get_option_expiries`, `get_option_chain`, `get_greeks` (price/IV/greeks from inputs),
  `build_strategy` (preset or legs), `add_option_leg`, `remove_option_leg`, `get_payoff`, `save_strategy`,
  `list_strategies`, `load_strategy`, `delete_strategy`; `open_panel` with `options`.
- **Charts and windows:** grid layout, active chart, per-chart symbol and timeframe, shared timeframe, sync options,
  windows (open, close, list), watchlist panel.

Every change shows a "Changed by AI agent" note in the window with an Undo button. The agent also has an `undo` tool.
The tool list comes from the app (`Sources/Chartizer/Control.swift`), so new features only need a command there.

## Settings and development notes

Every setting has one shipped default, defined in `Sources/Chartizer/Defaults.swift`. Whatever you change is saved on
your Mac in `~/Library/Application Support/Chartizer/`:

- `settings.json`: chart state (timeframe, symbol, indicators, moving averages, chart options, divider position)
- `prefs.json`: app preferences (price flash, starred timeframes, column widths, hidden series)
- `layouts.json`: saved chart layouts
- `watchlists.json`: your watchlists
- `strategies.json`: saved option strategies

None of this is in the repository. **Settings → Reset to defaults** goes back to the shipped values (watchlists,
drawings and layouts are kept). New features follow the same rule: add the default to `Defaults.swift`, save the user's
choice to the local config, never to the repo.

## License

MIT, see [LICENSE](LICENSE).
