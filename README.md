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

## Build

Requires macOS 14+ and the Swift toolchain (Xcode or Command Line Tools).

```sh
./build.sh          # builds dist/Chartizer.app
open dist/Chartizer.app
```

## Data sources

All free and keyless; quotes may be delayed depending on the exchange.

- Yahoo Finance: stock, ETF, index, futures and FX bars and quotes; estimates; dividends
- SEC EDGAR: reported financials (10-Q / 10-K) and earnings dates
- CNBC: government bond yields
- FRED: economic series
- Coinbase, Kraken, OKX, Binance (public market data): crypto bars and live ticks
- Deribit: DVOL

Chartizer is a personal tool, not financial advice. Respect each source's terms of use.

## Settings and development notes

Every setting has one shipped default, defined in `Sources/Chartizer/Defaults.swift`. Whatever you change is saved on
your Mac in `~/Library/Application Support/Chartizer/`:

- `settings.json`: chart state (timeframe, symbol, indicators, moving averages, chart options, divider position)
- `prefs.json`: app preferences (price flash, starred timeframes, column widths, hidden series)
- `layouts.json`: saved chart layouts
- `watchlists.json`: your watchlists

None of this is in the repository. **Settings → Reset to defaults** goes back to the shipped values (watchlists,
drawings and layouts are kept). New features follow the same rule: add the default to `Defaults.swift`, save the user's
choice to the local config, never to the repo.

## License

MIT, see [LICENSE](LICENSE).
