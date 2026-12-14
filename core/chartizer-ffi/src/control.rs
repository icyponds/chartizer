//! AI control for the desktop ports (Linux, Windows): the command registry the `chartizer-mcp` bridge serves as MCP
//! tools, and the execution of every command that only needs core state, so the shells don't each reimplement them.
//! The Mac app's equivalent is Control.swift (`AppCommands.all`); names, parameters and answers follow it.
//!
//! A request is `{"command","args","state"}`. `state` carries what the shell keeps as files and the chart's defaults
//! for calls made without a chart: `{"watchlists","layouts","portfolios"` (the files' text), `"demo"` (generated data,
//! no network), `"symbol","interval"}`. The answer is `{"ok":true,"result",…}` or `{"ok":false,"error"}`, plus
//! `"mutates"` (show the agent toast with Undo) and `"changes"`, what the shell applies after the core edited the chart
//! in place: `"chart"` (save chart.json, redraw, refresh the header), `"prefs"` (save prefs.json, apply the appearance,
//! give every chart the same prefs), `"reload"` (fetch bars: the symbol or timeframe changed, or compares are
//! missing), `"watchlists"` / `"layouts"` / `"portfolios"` (the new files' text), `"applyLayout"` (a layout the shell
//! applies through its own path, grid included), `"extras"` (load what volume profiles / net dollar volume need:
//! `chartizer_ffi::load_extras` or the `loadExtras` chart command), `"themes"` (themes.json's new text), `"sync"`
//! (`{"enabled"}` after set_sync_enabled, `{"reload":[files]}` after sync_now: re-read them), `"grid"` (`{"preset"}`,
//! `{"select": index}` or `{"sync"}`, applied through the shell's grid). `state` may also carry `"localDir"` (the
//! settings folder, for the sync tools) and `"grid": {"preset","sync"}` (the window's grid, for the grid tools).
//!
//! Kinds: `session` commands need the live chart and run on the UI thread; `data` commands only read the network (or
//! demo data) and the shells run them off the UI thread without a chart; `shell` commands (screenshot, open_panel) are
//! the shell's to run. Every mutating command snapshots the chart and the files first; `undo` restores the last
//! snapshot. Not reachable here, as on the Mac: keys, broker sign-ins and the AI-control switch itself.

use chartizer_core::chart::AXIS_WIDTH;
use chartizer_core::drawings::{ChartPoint, Drawing, DrawingTool};
use chartizer_core::indicators::StudyKind;
use chartizer_core::layouts::{LayoutFile, DEFAULT_LAYOUT_ID};
use chartizer_core::session::{self, Session};
use chartizer_core::theme::{self, ChartStyle, ChartType};
use chartizer_core::watchlist::{self, WatchlistFile};
use chartizer_core::Interval;
use serde_json::{json, Map, Value};
use std::sync::Mutex;

mod more;
pub use more::{clear_history, run_with_shell, validate, ShellHost, SECTIONS, SHELL_SUPPORT};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// Needs the live chart (UI thread).
    Session,
    /// Network or demo reads; no chart needed.
    Data,
    /// The shell runs it (screenshot, panels).
    Shell,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Session => "session",
            Kind::Data => "data",
            Kind::Shell => "shell",
        }
    }
}

pub struct Param {
    pub name: &'static str,
    pub kind: &'static str,
    pub summary: String,
    pub required: bool,
    pub choices: Option<Vec<String>>,
    pub items: Option<&'static str>,
}

fn req(name: &'static str, kind: &'static str, summary: &str) -> Param {
    Param { name, kind, summary: summary.into(), required: true, choices: None, items: None }
}

fn opt(name: &'static str, kind: &'static str, summary: &str) -> Param {
    Param { name, kind, summary: summary.into(), required: false, choices: None, items: None }
}

impl Param {
    fn choices<S: ToString>(mut self, c: impl IntoIterator<Item = S>) -> Param {
        self.choices = Some(c.into_iter().map(|s| s.to_string()).collect());
        self
    }
    fn items(mut self, k: &'static str) -> Param {
        self.items = Some(k);
        self
    }
}

pub struct Command {
    pub name: &'static str,
    pub summary: String,
    pub params: Vec<Param>,
    /// Changes app state (the agent toast with Undo, and an undo snapshot first).
    pub mutates: bool,
    pub kind: Kind,
}

impl Command {
    /// JSON Schema of the parameters (MCP inputSchema).
    pub fn schema(&self) -> Value {
        let mut props = Map::new();
        for p in &self.params {
            let mut s = json!({"type": p.kind, "description": p.summary});
            if let Some(c) = &p.choices {
                s["enum"] = json!(c);
            }
            if let Some(i) = p.items {
                s["items"] = json!({"type": i});
            }
            props.insert(p.name.into(), s);
        }
        json!({"type": "object", "properties": props, "required": self.params.iter().filter(|p| p.required).map(|p| p.name).collect::<Vec<_>>()})
    }
}

fn cmd(name: &'static str, kind: Kind, mutates: bool, summary: &str, params: Vec<Param>) -> Command {
    Command { name, summary: summary.into(), params, mutates, kind }
}

const PANELS: [&str; 5] = ["financials", "futures_curve", "options", "portfolios", "settings"];

/// Volume profile options an agent can set (Control.swift profileParams).
fn profile_params() -> Vec<Param> {
    vec![
        opt("period", "string", "Volume Profile (Fixed Period): one profile per this timeframe (15m, 30m, 1h, 4h, D, W, M, 3M, 6M, 12M) or 'auto' (next timeframe up from the chart's)"),
        opt("placement", "string", "Volume profiles: rows grow from the left or right edge").choices(["left", "right"]),
        opt("split_up_down", "boolean", "Volume profiles: up and down volume in two colors"),
        opt("poc", "boolean", "Volume profiles: point of control line"),
        opt("value_area_lines", "boolean", "Volume profiles: VAH / VAL lines"),
        opt("extend_poc", "boolean", "Fixed period profiles: extend each POC until price returns to it"),
        opt("style", "string", "Volume profiles: filled rows, outline only (no fill), or outline and fill").choices(["filled", "outline", "both"]),
        opt("outline_width", "number", "Volume profiles: outline width in points (0.5–4)"),
        opt("labels", "boolean", "Volume profiles: price labels"),
        opt("extend_value_area", "boolean", "Fixed period profiles: extend VAH / VAL until price returns to them"),
        opt("prior_levels", "boolean", "Fixed period profiles: previous period's high and low across each period, labelled on the price axis (pDH / pDL, pWH…)"),
        opt("open_lines", "boolean", "Fixed period profiles: a dotted line where each period opens"),
        opt("stats", "boolean", "Fixed period profiles: volume and high–low range under each profile"),
    ]
}

/// Net dollar volume options (PortfolioCommands.netVolumeParams).
fn nv_params() -> Vec<Param> {
    vec![
        opt("mode", "string", "Net Dollar Volume: net (long − short), gross, or one line per holding").choices(["net", "gross", "holdings"]),
        opt("all_venues", "boolean", "Net Dollar Volume, crypto: add up every venue (Coinbase, Kraken, Binance, OKX)"),
        opt("perps", "boolean", "Net Dollar Volume, crypto: include perpetuals"),
        opt("filter_outliers", "boolean", "Net Dollar Volume, crypto: drop a venue's bar whose volume per unit of range is an outlier vs the other venues (wash trading)"),
        opt("exclude_venues", "array", "Net Dollar Volume, crypto: venues to leave out").items("string"),
    ]
}

fn color_keys_doc() -> String {
    let keys: Vec<&str> = theme::COLOR_KEYS.iter().map(|k| k.0).collect();
    format!("Color keys: {}, ma1…ma8, series1…series15; values are hex (#RRGGBB or #RRGGBBAA).", keys.join(", "))
}

/// The `vp` / `period` / `nv` part of an indicator update from an agent's parameters (None when it set none).
fn profile_nv_update(kind: StudyKind, a: &Args) -> Value {
    let mut upd = json!({});
    if matches!(kind, StudyKind::VpFixed | StudyKind::VpVisible) {
        let mut vp = Map::new();
        if let Some(p) = a.str("placement") {
            vp.insert("left".into(), json!(p == "left"));
        }
        for (k, key) in [("split_up_down", "split"), ("poc", "poc"), ("value_area_lines", "valueArea"), ("extend_poc", "extendPOC"), ("labels", "labels"), ("extend_value_area", "extendVA"), ("prior_levels", "priorLevels"), ("open_lines", "openLines"), ("stats", "stats")] {
            if let Some(b) = a.bool(k) {
                vp.insert(key.into(), json!(b));
            }
        }
        if let Some(st) = a.str("style").filter(|s| ["filled", "outline", "both"].contains(&s.as_str())) {
            vp.insert("outline".into(), json!(st != "filled"));
            vp.insert("style".into(), json!(st));
        }
        if let Some(w) = a.f64("outline_width") {
            vp.insert("outlineWidth".into(), json!(w.clamp(0.5, 4.0)));
        }
        if !vp.is_empty() {
            upd["vp"] = Value::Object(vp);
        }
        if kind == StudyKind::VpFixed {
            if let Some(p) = a.str("period") {
                upd["period"] = if p == "auto" { Value::Null } else { json!(parse_interval(&p).map(|i| i.name()).unwrap_or("")) };
            }
        }
    }
    if kind == StudyKind::NetVolume {
        let nv = nv_options_patch(a);
        if !nv.is_empty() {
            upd["nv"] = Value::Object(nv);
        }
    }
    upd
}

fn nv_options_patch(a: &Args) -> Map<String, Value> {
    let mut nv = Map::new();
    if let Some(m) = a.str("mode").filter(|m| ["net", "gross", "holdings"].contains(&m.as_str())) {
        nv.insert("mode".into(), json!(m));
    }
    for (k, key) in [("all_venues", "allVenues"), ("perps", "perps"), ("filter_outliers", "dropOutliers")] {
        if let Some(b) = a.bool(k) {
            nv.insert(key.into(), json!(b));
        }
    }
    if let Some(x) = a.0["exclude_venues"].as_array() {
        nv.insert("excluded".into(), json!(x.iter().filter_map(|v| v.as_str().map(str::to_uppercase)).collect::<Vec<_>>()));
    }
    nv
}

/// Every command the desktop ports serve.
pub fn registry() -> Vec<Command> {
    use Kind::*;
    let tf_names: Vec<&str> = Interval::ALL.iter().map(|i| i.name()).collect();
    let types: Vec<&str> = ChartType::ALL.iter().map(|t| t.name()).collect();
    let ma_kinds: Vec<&str> = chartizer_core::indicators::MaKind::ALL.iter().map(|k| k.name()).collect();
    let sym = || opt("symbol", "string", "Defaults to the chart's symbol");
    let list = || opt("list", "string", "Watchlist name (default: the one shown)");
    let fields = || {
        vec![
            opt("holdings", "array", "Holdings: [{symbol, weight (percent of the starting value), side: long|short, currency (only to override what its quotes say)}]; a negative weight is a short").items("object"),
            opt("start", "string", "Bought on (YYYY-MM-DD)"),
            opt("start_value", "number", "Starting value (default 10000)"),
            opt("base_currency", "string", "Base currency (default USD)"),
            opt("rebalance", "string", "Rebalancing: none, monthly, quarterly, yearly"),
            opt("dividends", "boolean", "Reinvest dividends"),
        ]
    };
    let mut c = vec![
        // State and data
        cmd("get_state", Session, false, "Everything on screen: symbol, timeframe, chart type and style, indicators, moving averages, compares, toggles, time zone, appearance, layout, watchlists.", vec![]),
        cmd("search", Data, false, "Search symbols (stocks, ETFs, futures, crypto on each exchange, indices, FX, crypto market caps).", vec![req("query", "string", "Ticker or name, e.g. 'nvda', '2330', 'crude'")]),
        cmd("get_quotes", Data, false, "Latest price and change for symbols.", vec![req("symbols", "array", "Symbols").items("string")]),
        cmd("get_bars", Data, false, "OHLCV bars, newest last, as parallel arrays (t = unix seconds).", vec![sym(), opt("timeframe", "string", "e.g. 1m 5m 15m 1h 4h D W M; defaults to the chart's"), opt("count", "integer", "How many recent bars (default 200, max 5000)")]),
        cmd("get_events", Data, false, "Earnings and dividend events for a stock (dates, EPS actual vs estimate, dividend amounts).", vec![sym()]),
        cmd("get_financials", Data, false, "Company financials: valuation, earnings (EPS/revenue actual and estimates by quarter and year), dividends, income statement.", vec![sym()]),
        cmd("get_estimates", Data, false, "Analyst consensus for the coming quarters and fiscal years: EPS (avg/high/low, analysts) and revenue.", vec![sym()]),
        cmd("get_futures_curve", Data, false, "Futures curve: every listed contract's price, with the curve 1 week, 1/3 months and 1 year ago.", vec![opt("symbol", "string", "e.g. CL1!, USOIL, GC1!, ES1!; defaults to the chart's symbol")]),
        cmd("screenshot", Shell, false, "PNG of the app window (chart, indicators, watchlist).", vec![]),
        cmd("open_panel", Shell, false, "Open a panel of the app.", vec![req("panel", "string", "Panel").choices(PANELS)]),
        cmd("list_indicator_types", Session, false, "Every indicator in the library with its parameters and defaults.", vec![]),
        cmd("list_chart_types", Session, false, "Chart types, drawing tools and timeframes available.", vec![]),
        // Chart
        cmd("set_symbol", Session, true, "Open a symbol or formula on the chart (e.g. AAPL, COINBASE:BTCUSD, CRYPTOCAP:BTC.D, 'NVDA/AMD').", vec![req("symbol", "string", "Symbol or formula")]),
        cmd("set_timeframe", Session, true, "Chart timeframe.", vec![req("timeframe", "string", "One of the timeframes").choices(tf_names.clone())]),
        cmd("pan_chart", Session, false, "Scroll the chart sideways: by a number of bars (positive shows older bars), or back to the latest bar.", vec![opt("bars", "number", "Bars to scroll; positive = back in time"), opt("latest", "boolean", "Back to the latest bar")]),
        cmd("get_zoom", Session, false, "Chart zoom as candle width (points per bar) and the bars across, with the right margin.", vec![]),
        cmd("set_zoom", Session, true, "Set the chart zoom as candle width in points per bar (0.2 to 80). reset: back to the default.", vec![opt("width", "number", "Points per bar"), opt("reset", "boolean", "Back to the default zoom"), opt("right_margin", "integer", "Empty bars between the last candle and the price axis (0-50, default 6), on every chart")]),
        cmd("set_chart_type", Session, true, "Chart type (candles, Heikin-Ashi, line, area…).", vec![req("type", "string", "Chart type").choices(types)]),
        cmd("set_chart_style", Session, true, "Candle/line colors and sizes. Pass only the fields to change; 'reset': true restores defaults.", vec![opt("style", "object", "Fields of chart_style from get_state, e.g. {\"upBody\":\"#26A69A\",\"thickness\":0.6}"), opt("reset", "boolean", "Back to the default style (keeps the chart type)")]),
        cmd("set_toggles", Session, true, "Scale and session switches; pass only those to change.", vec![opt("log", "boolean", "Log scale"), opt("percent", "boolean", "Percent scale"), opt("invert", "boolean", "Inverted scale"), opt("auto", "boolean", "Auto-fit the price scale"), opt("eth", "boolean", "Show extended hours (US stocks)")]),
        // Indicators
        cmd("add_indicator", Session, true, "Add an indicator from the library (see list_indicator_types). Returns it with its id.", {
            let mut p = vec![req("name", "string", "e.g. 'RSI', 'Bollinger Bands', 'VWAP', 'MACD', 'Volume Profile (Visible Range)', 'Net Dollar Volume'"), opt("params", "object", "Parameter values by name, e.g. {\"Length\": 7}"), opt("color", "string", "Hex color")];
            p.extend(profile_params());
            p.extend(nv_params());
            p
        }),
        cmd("update_indicator", Session, true, "Change an indicator's parameters, color, style or visibility.", vec![
            req("id", "string", "Indicator id (or its name)"),
            opt("params", "object", "Parameter values by name"),
            opt("color", "string", "Hex color"),
            opt("visible", "boolean", "Show or hide"),
            opt("reset", "boolean", "Back to the shipped settings"),
            opt("source", "string", "Price source, for indicators that take one").choices(chartizer_core::indicators::PriceSource::ALL.iter().map(|s| s.name())),
            opt("ma_type", "string", "Moving average it's built on (Bollinger, envelope, Keltner, MACD)").choices(ma_kinds.clone()),
            opt("offset", "integer", "Bars to shift the lines"),
            opt("precision", "string", "Decimals in the legend and axis: 0-8 or 'auto'"),
            opt("lines", "object", "Per output line, by name: {color, width, dashed, visible}"),
            opt("levels", "array", "Guide levels, e.g. [20, 50, 80]").items("number"),
            opt("show_levels", "boolean", "Show the guide levels"),
            opt("level_fill", "boolean", "Shade between the outer levels"),
        ]
        .into_iter()
        .chain(profile_params())
        .chain(nv_params())
        .collect()),
        cmd("remove_indicator", Session, true, "Remove an indicator (by id or name). 'all': true removes every indicator.", vec![opt("id", "string", "Indicator id or name"), opt("all", "boolean", "Remove all")]),
        cmd("set_moving_averages", Session, true, &format!("Replace the moving averages: list of {{kind: {}, length, color, source (close, open, high, low, hl2, hlc3, ohlc4), offset, width, dashed}}. Empty list removes all. 'reset': true restores the shipped set.", ma_kinds.join("|")), vec![opt("averages", "array", "The moving averages").items("object"), opt("reset", "boolean", "Back to the shipped set")]),
        cmd("add_compare", Session, true, "Overlay another symbol for comparison (switches to % scale).", vec![req("symbol", "string", "Symbol or formula")]),
        cmd("remove_compare", Session, true, "Remove a compared symbol ('all': true removes every one).", vec![opt("symbol", "string", "Symbol"), opt("all", "boolean", "Remove all")]),
        // Drawings
        cmd("list_drawings", Session, false, "Drawings on the current symbol: tool, points {time, price}, color.", vec![]),
        cmd("add_drawing", Session, true, "Draw on the chart. Points are {time (ISO 8601 or unix seconds), price}: 1 point for horizontal/vertical lines and horizontal rays, 3 for a parallel channel (third sets the width) or position (third is the stop), 2 otherwise.", vec![req("tool", "string", "Drawing tool").choices(DrawingTool::ALL.iter().map(|t| t.name())), req("points", "array", "Points {time, price}").items("object"), opt("color", "string", "Hex color")]),
        cmd("remove_drawing", Session, true, "Remove a drawing by id ('all': true clears the symbol's drawings).", vec![opt("id", "string", "Drawing id"), opt("all", "boolean", "Remove all")]),
        cmd("set_magnet_mode", Session, true, "Snap drawing points to the bars' open, high, low and close.", vec![req("on", "boolean", "Magnet on or off")]),
        // Settings
        cmd("get_time_zone", Session, false, "The chart's time zone setting and what it resolves to.", vec![]),
        cmd("set_time_zone", Session, true, "Set the chart's time zone: exchange (the symbol's exchange; crypto in UTC), utc, local, or an IANA zone id such as Europe/London.", vec![req("zone", "string", "exchange, utc, local or an IANA id")]),
        cmd("list_themes", Session, false, "Chart themes and theme families (a light and a dark variant each).", vec![]),
        cmd("get_appearance", Session, false, "Light / dark mode and the themes used in each.", vec![]),
        cmd("set_appearance", Session, true, "Set light / dark: mode system, light or dark; and the theme used in light mode and in dark mode.", vec![opt("mode", "string", "Appearance").choices(["system", "light", "dark"]), opt("light_theme", "string", "Theme id for light mode"), opt("dark_theme", "string", "Theme id for dark mode")]),
        cmd("set_theme", Session, true, "Use a theme: a family id sets both variants, a theme id the variant of its kind (light or dark).", vec![req("theme", "string", "Theme or family id (see list_themes)")]),
        cmd("set_preferences", Session, true, "Change settings: right_margin (bars, 0-50), extended_hours, show_local_time, ext_hours_color (hex or empty), ext_hours_opacity (0-100), flash_ticks, favorite_timeframes (starred, shown as chips), show_futures_names.", vec![opt("right_margin", "integer", "Empty bars after the last one"), opt("extended_hours", "boolean", "Pre- and post-market bars"), opt("show_local_time", "boolean", "Also show this computer's time"), opt("ext_hours_color", "string", "Extended hours shading color"), opt("ext_hours_opacity", "number", "Extended hours shading opacity"), opt("flash_ticks", "boolean", "Flash watchlist prices green or red on each tick"), opt("favorite_timeframes", "array", "Starred timeframes, shown beside the picker").items("string"), opt("show_futures_names", "boolean", "Name line under futures symbols in the watchlist (\"Corn · Dec 2026\")")]),
        cmd("reset_to_defaults", Session, true, "Settings back to the shipped defaults (appearance, themes, time zone, margins, extended hours).", vec![]),
        // Layouts
        cmd("list_layouts", Session, false, "Saved layouts and the current one.", vec![]),
        cmd("load_layout", Session, true, "Apply a saved layout (or Default).", vec![req("name", "string", "Layout name or id")]),
        cmd("save_layout", Session, true, "Save the chart's setup as a layout (replaces one of the same name).", vec![req("name", "string", "Name"), opt("include_symbol", "boolean", "Also save the symbol and compares")]),
        cmd("rename_layout", Session, true, "Rename a layout.", vec![req("name", "string", "Current name"), req("new_name", "string", "New name")]),
        cmd("delete_layout", Session, true, "Delete a layout.", vec![req("name", "string", "Name")]),
        // Watchlists
        cmd("list_watchlists", Session, false, "Every watchlist with its symbols (section headers start with ###).", vec![]),
        cmd("select_watchlist", Session, true, "Show a watchlist.", vec![req("list", "string", "Watchlist name")]),
        cmd("create_watchlist", Session, true, "Create a watchlist (and show it).", vec![req("name", "string", "Name"), opt("symbols", "array", "Symbols to add").items("string")]),
        cmd("rename_watchlist", Session, true, "Rename a watchlist.", vec![req("list", "string", "Current name"), req("new_name", "string", "New name")]),
        cmd("delete_watchlist", Session, true, "Delete a watchlist (not the last one).", vec![req("list", "string", "Name")]),
        cmd("move_watchlist", Session, true, "Move a watchlist left or right among the lists.", vec![req("list", "string", "Name"), req("direction", "string", "left or right").choices(["left", "right"])]),
        cmd("watchlist_add", Session, true, "Add a symbol to a watchlist, optionally into a section.", vec![req("symbol", "string", "Symbol"), opt("section", "string", "Section name"), list()]),
        cmd("watchlist_remove", Session, true, "Remove a symbol from a watchlist.", vec![req("symbol", "string", "Symbol"), list()]),
        cmd("watchlist_move_symbol", Session, true, "Move a symbol into a section (or to the top without one).", vec![req("symbol", "string", "Symbol"), opt("section", "string", "Section name"), list()]),
        cmd("add_section", Session, true, "Add a section header to a watchlist.", vec![req("name", "string", "Section name"), opt("before", "string", "Put it above this symbol"), list()]),
        cmd("rename_section", Session, true, "Rename a watchlist section.", vec![req("name", "string", "Section"), req("new_name", "string", "New name"), list()]),
        cmd("remove_section", Session, true, "Remove a section header (its symbols join the section above), or with with_symbols the symbols too.", vec![req("name", "string", "Section"), opt("with_symbols", "boolean", "Also remove its symbols"), list()]),
        // Portfolios
        cmd("list_portfolios", Session, false, "Portfolios: each one's holdings, start date and value, rebalancing, and the symbol it's charted as (PF:NAME).", vec![]),
        cmd("create_portfolio", Session, true, "Create a portfolio from a starting composition; chart it as PF:NAME.", {
            let mut p = vec![req("name", "string", "Name (letters and digits)")];
            p.extend(fields());
            p
        }),
        cmd("update_portfolio", Session, true, "Change a portfolio: rename, replace its holdings, start, starting value, currency, rebalancing or dividends.", {
            let mut p = vec![req("name", "string", "Portfolio name or symbol"), opt("new_name", "string", "New name")];
            p.extend(fields());
            p
        }),
        cmd("delete_portfolio", Session, true, "Delete a portfolio.", vec![req("name", "string", "Portfolio name or symbol")]),
        // Options
        cmd("get_option_expiries", Data, false, "Listed option expiries for a symbol (default: the chart's).", vec![sym()]),
        cmd("get_option_chain", Data, false, "Option chain for one expiry: per strike, call and put bid/ask/last/volume/open interest, implied volatility and greeks.", vec![sym(), opt("expiry", "string", "YYYY-MM-DD (default: about a month out)"), opt("strikes", "integer", "Strikes around the money (default 10)"), opt("all_strikes", "boolean", "Every listed strike")]),
        cmd("get_greeks", Data, false, "Price, implied volatility and greeks of one option from inputs (Black-Scholes; Black-76 with model 'black76'). Give iv, or price to solve for it.", vec![
            req("type", "string", "call or put"),
            req("strike", "number", "Strike"),
            req("spot", "number", "Underlying price"),
            opt("days", "number", "Days to expiry"),
            opt("iv", "number", "Volatility, e.g. 0.25 or 25"),
            opt("price", "number", "Option price (solves for iv)"),
            opt("rate", "number", "Risk-free rate (default 0.04)"),
            opt("dividend_yield", "number", "Dividend yield"),
            opt("model", "string", "bsm or black76").choices(["bsm", "black76"]),
        ]),
        cmd("list_strategy_presets", Data, false, "Ready-made option strategies by group, with their legs.", vec![]),
        cmd("get_payoff", Data, false, "Analysis of an option strategy (a preset around the money, or explicit legs): net debit/credit, max profit and loss, breakevens, probability of profit, position greeks.", vec![
            sym(),
            opt("preset", "string", "Preset name (see list_strategy_presets)"),
            opt("width", "integer", "Strike steps between preset legs (default 1)"),
            opt("legs", "array", "Legs: {kind: C|P|U, quantity (+ buy, - sell), strike, expiry?, price?, iv?}").items("object"),
            opt("expiry", "string", "YYYY-MM-DD (default: about a month out)"),
            opt("days_forward", "number", "Value the 'now' curve this many days ahead"),
            opt("iv_change", "number", "Relative IV change, e.g. -0.2"),
        ]),
        // Scale, visibility, timeframes, names
        cmd("get_price_scale", Session, false, "The price axis: auto-fit on or off, and with it off the stretch (range height relative to the auto-fitted range: 2 = twice the span, flatter candles; 0.5 = taller) and shift (middle moved by that fraction of the fitted span).", vec![]),
        cmd("set_price_scale", Session, true, "Stretch or squeeze the price axis, as dragging it does. auto: true fits prices again (like double-clicking the axis). stretch (0.05-20; >1 squeezes candles, <1 stretches them) and shift turn auto off.", vec![opt("auto", "boolean", "Fit prices automatically"), opt("stretch", "number", "Range height / fitted height"), opt("shift", "number", "Middle shift, fraction of the fitted height (up is positive)")]),
        cmd("set_visibility", Session, true, "Show or hide a series: 'volume', 'ma' (all moving averages), 'ma:<id>', 'st:<indicator id>', 'cmp:<symbol>'.", vec![req("key", "string", "Series key"), req("visible", "boolean", "Show (true) or hide (false)")]),
        cmd("get_timeframes", Session, false, "Timeframes in the picker by group, with the starred ones (shown as chips beside it) and the current one.", vec![]),
        cmd("describe_symbol", Data, false, "What a symbol is: name, exchange, kind and, for futures, the contract month (ZC1! front month, ZC2! 2nd month, ZCZ6 Dec 2026).", vec![req("symbol", "string", "Symbol")]),
        // Volume profiles, net dollar volume
        cmd("get_volume_profile", Session, false, "Rows, POC, value area high / low of a volume profile indicator on the chart. Fixed period: the latest profiles; visible range: the bars in view.", vec![req("id", "string", "Volume profile indicator id or name"), opt("count", "integer", "Fixed period: how many of the latest profiles (default 1)"), opt("rows", "boolean", "Include every row's up / down volume (default true)")]),
        cmd("get_net_volume", Data, false, "Net Dollar Volume of a symbol or portfolio per bar: dollar volume (volume × typical price), for a portfolio signed by side (long − short) and gross; crypto summed across venues with the wash-trade outlier filter, reporting which venues were counted or filtered.", {
            let mut p = vec![sym(), opt("timeframe", "string", "Defaults to the chart's"), opt("count", "integer", "Latest bars (default 30)")];
            p.extend(nv_params());
            p
        }),
        // Custom themes
        cmd("get_theme", Session, false, &format!("A custom theme's colors (light and dark). {}", color_keys_doc()), vec![req("theme", "string", "Custom theme id or name")]),
        cmd("create_theme", Session, true, &format!("Make a custom theme (light and dark variants) from a built-in or custom family, optionally with colors set, and pick it. {}", color_keys_doc()), vec![opt("name", "string", "Name (default: My theme)"), opt("from", "string", "Family to start from (default: the current one)"), opt("light", "object", "Colors for the light variant, {key: hex}"), opt("dark", "object", "Colors for the dark variant, {key: hex}")]),
        cmd("update_theme", Session, true, &format!("Change a custom theme: rename it, set colors in either variant, monospaced labels. Charts using it update at once. {}", color_keys_doc()), vec![req("theme", "string", "Custom theme id or name"), opt("name", "string", "New name"), opt("light", "object", "Colors for the light variant, {key: hex}"), opt("dark", "object", "Colors for the dark variant, {key: hex}"), opt("monospaced", "boolean", "Monospaced numbers and labels")]),
        cmd("delete_theme", Session, true, "Delete a custom theme; charts using it go back to Paper.", vec![req("theme", "string", "Custom theme id or name")]),
        cmd("export_theme", Session, false, "A custom theme as JSON text, the same as the editor's Export… file (import_theme reads it back).", vec![req("theme", "string", "Custom theme id or name")]),
        cmd("import_theme", Session, true, "Add a theme from exported JSON ({name, light: {key: hex}, dark: {key: hex}}); missing colors come from Paper. Picks it.", vec![req("json", "string", "The theme's JSON text")]),
        // Sync through a folder
        cmd("sync_status", Session, false, "Folder sync: on or off, the folder, last sync, what changed last, errors, and the files that sync.", vec![]),
        cmd("sync_now", Session, true, "Sync with the folder now (when sync is on). Returns what moved.", vec![]),
        cmd("set_sync_enabled", Session, true, "Turn sync of watchlists, layouts, strategies and settings through the picked folder on or off (default off). The first sync merges this device's files with the folder's; nothing is dropped.", vec![req("enabled", "boolean", "On or off")]),
        // Chart grid
        cmd("set_grid", Session, true, "How many charts the window shows. Either rows and columns (up to 32 charts), or 'groups': charts per row, e.g. [1,2] = one on top, two below; with 'columns': true the groups are columns, e.g. [1,2] = one big left, two stacked right.", vec![opt("rows", "integer", "Rows"), opt("cols", "integer", "Columns"), opt("groups", "array", "Charts per row (or column)").items("integer"), opt("columns", "boolean", "Groups are columns")]),
        cmd("select_chart", Session, true, "Make a chart of the grid the active one (the one other tools change). Charts are numbered left to right, top to bottom, from 1.", vec![req("chart", "integer", "Chart number")]),
        cmd("set_chart_sync", Session, true, "What the charts of the window share: symbol, timeframe, crosshair, time range.", vec![opt("symbol", "boolean", "Same symbol"), opt("timeframe", "boolean", "Same timeframe"), opt("crosshair", "boolean", "Crosshair"), opt("time", "boolean", "Scroll and zoom together")]),
        cmd("undo", Session, false, "Undo the last change made by an AI agent.", vec![]),
    ];
    c.extend(more::registry_more());
    c.sort_by_key(|x| x.name);
    c
}

/// The tools as MCP lists them: `[{"name","description","inputSchema","mutates"}]` (the bridge turns `mutates` into the
/// readOnlyHint annotation).
pub fn tools() -> Value {
    Value::Array(registry().iter().map(|c| json!({"name": c.name, "description": c.summary, "inputSchema": c.schema(), "mutates": c.mutates})).collect())
}

/// `{"known","kind","mutates"}` for a command name (shells route by kind).
pub fn info(name: &str) -> Value {
    match registry().into_iter().find(|c| c.name == name) {
        Some(c) => json!({"known": true, "kind": c.kind.name(), "mutates": c.mutates}),
        None => json!({"known": name == "list", "kind": if name == "list" { "data" } else { "" }, "mutates": false}),
    }
}

/// Where the Linux app listens and the bridge connects (Unix): `$CHARTIZER_SOCKET`, else
/// `$XDG_RUNTIME_DIR/chartizer/control.sock`, else `<config dir>/chartizer/control.sock`. On Windows the app serves the
/// named pipe `\\.\pipe\chartizer-control-<user name>` instead.
pub fn socket_path() -> std::path::PathBuf {
    use std::path::PathBuf;
    let env = |k: &str| std::env::var_os(k).filter(|v| !v.is_empty()).map(PathBuf::from);
    if let Some(p) = env("CHARTIZER_SOCKET") {
        return p;
    }
    let base = env("XDG_RUNTIME_DIR").or_else(|| env("XDG_CONFIG_HOME")).or_else(|| env("HOME").map(|h| h.join(".config"))).unwrap_or_else(std::env::temp_dir);
    base.join("chartizer").join("control.sock")
}

// MARK: - Undo

static UNDO: Mutex<Vec<more::Snap>> = Mutex::new(Vec::new());
const UNDO_DEPTH: usize = 50;

/// The chart's state an agent can change, as JSON (restored by `restore`).
pub fn snapshot(s: &Session) -> Value {
    let o = s.chart.options;
    json!({
        "symbol": s.symbol,
        "interval": s.interval.name(),
        "settings": s.settings_json(),
        "style": serde_json::to_value(&s.chart.style).unwrap_or(Value::Null),
        "options": {"log": o.log, "percent": o.percent, "inverted": o.inverted, "auto": o.auto_scale},
        "prefs": s.prefs.to_json(),
        "view": {"count": s.chart.visible_count, "offset": s.chart.right_offset},
        "range": s.chart.manual_range.map(|r| json!([r.0, r.1])),
        // Custom themes (themes.json), so theme edits undo too.
        "themes": if theme::custom_loaded() { json!(theme::custom().to_json()) } else { Value::Null },
    })
}

pub fn restore(s: &mut Session, v: &Value) {
    if let Some(t) = v["themes"].as_str() {
        if theme::custom().to_json() != t {
            theme::set_custom(theme::CustomThemes::parse(t));
        }
    }
    if let Some(sym) = v["symbol"].as_str() {
        s.symbol = sym.to_string();
    }
    if let Some(i) = v["interval"].as_str().and_then(Interval::from_name) {
        s.interval = i;
    }
    if v["prefs"].is_object() {
        s.apply_prefs(&v["prefs"]);
    }
    if v["style"].is_object() {
        s.chart.style = ChartStyle::from_value(&v["style"]);
    }
    let o = &v["options"];
    let opts = &mut s.chart.options;
    opts.log = o["log"].as_bool().unwrap_or(opts.log);
    opts.percent = o["percent"].as_bool().unwrap_or(opts.percent);
    opts.inverted = o["inverted"].as_bool().unwrap_or(opts.inverted);
    opts.auto_scale = o["auto"].as_bool().unwrap_or(opts.auto_scale);
    if let (Some(c), Some(off)) = (v["view"]["count"].as_f64(), v["view"]["offset"].as_f64()) {
        s.chart.visible_count = c;
        s.chart.right_offset = off;
    }
    s.chart.manual_range = v["range"].as_array().and_then(|r| Some((r.first()?.as_f64()?, r.get(1)?.as_f64()?)));
    if v["settings"].is_object() {
        s.apply_settings(&v["settings"]);
    } else {
        s.recompute();
    }
}

fn files_of(state: &Value) -> Value {
    json!({
        "watchlists": state["watchlists"].as_str().unwrap_or(""),
        "layouts": state["layouts"].as_str().unwrap_or(""),
        "portfolios": state["portfolios"].as_str().unwrap_or(""),
    })
}

/// Forgets the agent's undo history (tests; a shell may call it when the person turns AI control off).
pub fn clear_undo() {
    if let Ok(mut u) = UNDO.lock() {
        u.clear();
    }
}

pub fn undo_depth() -> usize {
    UNDO.lock().map(|u| u.len()).unwrap_or(0)
}

// MARK: - Running commands

struct Ctx<'a> {
    s: Option<&'a mut Session>,
    state: &'a Value,
    changes: Map<String, Value>,
    demo: bool,
}

type R = Result<Value, String>;

impl<'a> Ctx<'a> {
    fn s(&mut self) -> Result<&mut Session, String> {
        self.s.as_deref_mut().ok_or_else(|| "No chart".to_string())
    }
    fn chart_changed(&mut self) {
        self.changes.insert("chart".into(), json!(true));
    }
    fn prefs_changed(&mut self) {
        self.changes.insert("prefs".into(), json!(true));
    }
    fn reload(&mut self) {
        self.changes.insert("reload".into(), json!(true));
    }
    /// The chart's studies need data beside the bars (volume profiles, net dollar volume): the shell loads it.
    fn extras(&mut self) {
        self.changes.insert("extras".into(), json!(true));
    }
    fn symbol(&self, a: &Args) -> String {
        a.str("symbol")
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .or_else(|| self.s.as_ref().map(|s| s.symbol.clone()))
            .or_else(|| self.state["symbol"].as_str().map(str::to_string))
            .unwrap_or_else(|| session::defaults::SYMBOL.into())
    }
    fn interval(&self) -> Interval {
        self.s
            .as_ref()
            .map(|s| s.interval)
            .or_else(|| self.state["interval"].as_str().and_then(parse_interval))
            .unwrap_or(session::defaults::INTERVAL)
    }
    fn lists(&self) -> WatchlistFile {
        // Changes made earlier in the same command win over the state passed in.
        let text = self.changes.get("watchlists").and_then(Value::as_str).or_else(|| self.state["watchlists"].as_str()).unwrap_or("");
        WatchlistFile::parse(text).unwrap_or_else(|| {
            let id = watchlist::new_id();
            WatchlistFile { version: 1, watchlists: watchlist::defaults(id.clone()), selected_list_id: Some(id) }
        })
    }
    fn layouts(&self) -> LayoutFile {
        LayoutFile::parse(self.changes.get("layouts").and_then(Value::as_str).or_else(|| self.state["layouts"].as_str()).unwrap_or(""))
    }
    fn portfolios_text(&self) -> String {
        self.changes.get("portfolios").and_then(Value::as_str).or_else(|| self.state["portfolios"].as_str()).unwrap_or("").to_string()
    }
}

struct Args<'a>(&'a Value);

impl Args<'_> {
    fn str(&self, k: &str) -> Option<String> {
        match &self.0[k] {
            Value::String(s) => Some(s.clone()),
            Value::Number(n) => Some(n.to_string()),
            _ => None,
        }
    }
    fn need(&self, k: &str) -> Result<String, String> {
        self.str(k).filter(|s| !s.trim().is_empty()).ok_or_else(|| format!("Missing parameter {k}"))
    }
    fn f64(&self, k: &str) -> Option<f64> {
        match &self.0[k] {
            Value::Number(n) => n.as_f64(),
            Value::String(s) => s.trim().parse().ok(),
            _ => None,
        }
    }
    fn bool(&self, k: &str) -> Option<bool> {
        match &self.0[k] {
            Value::Bool(b) => Some(*b),
            Value::Number(n) => n.as_f64().map(|x| x != 0.0),
            Value::String(s) => match s.as_str() {
                "true" | "1" | "yes" => Some(true),
                "false" | "0" | "no" => Some(false),
                _ => None,
            },
            _ => None,
        }
    }
}

/// Timeframe from what an agent is likely to write: "5m", "1h", "D", "1D", "daily", "W", "1W", "M" (month).
pub fn parse_interval(s: &str) -> Option<Interval> {
    let t = s.trim();
    if let Some(i) = Interval::from_name(t) {
        return Some(i);
    }
    let l = t.to_lowercase();
    let alias = match l.as_str() {
        "1d" | "d1" | "daily" | "day" | "d" => Some("D"),
        "1w" | "weekly" | "week" | "w" => Some("W"),
        "1mo" | "monthly" | "month" | "1month" => Some("M"),
        "60m" | "60" => Some("1h"),
        "240m" => Some("4h"),
        "1min" => Some("1m"),
        "5min" => Some("5m"),
        "15min" => Some("15m"),
        _ => None,
    };
    alias.and_then(Interval::from_name).or_else(|| Interval::ALL.iter().copied().find(|i| i.name().to_lowercase() == l))
}

fn study_kind(s: &str) -> Option<StudyKind> {
    let l = s.trim().to_lowercase();
    StudyKind::ALL
        .iter()
        .copied()
        .find(|k| k.name().to_lowercase() == l || k.short().to_lowercase() == l)
        .or_else(|| StudyKind::ALL.iter().copied().find(|k| k.name().to_lowercase().contains(&l)))
}

fn parse_time(v: &Value) -> Option<f64> {
    if let Some(n) = v.as_f64() {
        return Some(if n > 1e11 { n / 1000.0 } else { n });
    }
    let s = v.as_str()?.trim();
    if let Ok(n) = s.parse::<f64>() {
        return Some(if n > 1e11 { n / 1000.0 } else { n });
    }
    // YYYY-MM-DD[THH:MM[:SS]][Z], taken as UTC.
    let (date, time) = s.split_once(['T', ' ']).unwrap_or((s, ""));
    let day = chartizer_core::financials::parse_ymd(date)?;
    let time = time.trim_end_matches('Z');
    let time = time.split(['+']).next().unwrap_or("");
    let mut secs = 0.0;
    for (k, part) in time.split(':').filter(|p| !p.is_empty()).enumerate().take(3) {
        secs += part.parse::<f64>().ok()? * [3600.0, 60.0, 1.0][k];
    }
    Some(day + secs)
}

fn iso(t: f64) -> String {
    let d = (t / 86_400.0).floor() as i64;
    let rem = (t - d as f64 * 86_400.0).max(0.0) as i64;
    // Civil date from days since 1970 (Howard Hinnant's algorithm).
    let z = d + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    let y = yoe + era * 400 + i64::from(m <= 2);
    format!("{y:04}-{m:02}-{day:02}T{:02}:{:02}:{:02}Z", rem / 3600, rem % 3600 / 60, rem % 60)
}

fn now() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

/// Runs one request (see the module docs). `s`: the live chart, or None for `data` commands run off the UI thread.
pub fn run(s: Option<&mut Session>, req: &Value) -> Value {
    let name = req["command"].as_str().unwrap_or("").to_string();
    let null = Value::Null;
    let args = if req["args"].is_object() { &req["args"] } else { &null };
    let state = &req["state"];
    if name == "list" {
        return json!({"ok": true, "result": tools()});
    }
    if name == "note_edit" {
        let mut ctx = Ctx { s, state, changes: Map::new(), demo: false };
        return more::note_edit(&mut ctx);
    }
    let Some(c) = registry().into_iter().find(|c| c.name == name) else {
        return json!({"ok": false, "error": format!("Unknown command {name}")});
    };
    if c.kind == Kind::Shell {
        // The shell runs it (`run_with_shell`, or itself over the C ABI) with the arguments checked here.
        return match validate(&name, args) {
            Ok(a) => json!({"ok": false, "error": format!("{name} is run by the app"), "shell": true, "args": a}),
            Err(e) => json!({"ok": false, "error": e, "mutates": false, "changes": {}}),
        };
    }
    if c.kind == Kind::Session && s.is_none() {
        return json!({"ok": false, "error": format!("{name} needs the chart")});
    }
    let mut ctx = Ctx { s, state, changes: Map::new(), demo: state["demo"].as_bool().unwrap_or(false) };
    if name == "undo" {
        return undo(&mut ctx);
    }
    let before = if c.mutates { Some(more::snap_now(&ctx)) } else { None };
    let r = exec(&mut ctx, &name, &Args(args));
    let mut out = match r {
        Ok(v) => json!({"ok": true, "result": v}),
        Err(e) => json!({"ok": false, "error": e}),
    };
    if let Some(b) = before {
        let after = more::snap_now(&ctx);
        let changed = after.chart != b.chart
            || after.builder != b.builder
            || ["watchlists", "layouts", "portfolios", "strategies", "prefsFile"].iter().any(|k| ctx.changes.get(*k).is_some_and(|v| v != &b.files[*k]))
            || ctx.changes.contains_key("applyLayout");
        if changed {
            more::push_edit(b.clone());
            if let Ok(mut u) = UNDO.lock() {
                u.push(b);
                let n = u.len();
                if n > UNDO_DEPTH {
                    u.drain(..n - UNDO_DEPTH);
                }
            }
        }
        out["mutates"] = json!(changed);
    } else {
        out["mutates"] = json!(false);
    }
    out["changes"] = Value::Object(ctx.changes);
    out
}

fn undo(ctx: &mut Ctx) -> Value {
    let Some(snap) = UNDO.lock().ok().and_then(|mut u| u.pop()) else {
        return json!({"ok": false, "error": "Nothing to undo", "mutates": false, "changes": {}});
    };
    let ch = more::restore_snap(ctx, &snap);
    json!({"ok": true, "result": {"undone": true, "remaining": undo_depth()}, "mutates": false, "changes": ch})
}

fn exec(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    match name {
        "get_state" => get_state(ctx),
        "search" | "get_quotes" | "get_bars" | "get_events" | "get_financials" | "get_estimates" | "get_futures_curve" => data(ctx, name, a),
        "get_option_expiries" | "get_option_chain" | "get_greeks" | "list_strategy_presets" | "get_payoff" => options(ctx, name, a),
        "list_indicator_types" => Ok(Value::Array(
            StudyKind::ALL
                .iter()
                .map(|k| json!({"name": k.name(), "short": k.short(), "pane": if k.overlay() { "price" } else { "below" }, "params": k.params().iter().map(|(n, d)| json!({"name": n, "default": d})).collect::<Vec<_>>()}))
                .collect(),
        )),
        "list_chart_types" => Ok(json!({
            "chart_types": ChartType::ALL.iter().map(|t| t.name()).collect::<Vec<_>>(),
            "drawing_tools": DrawingTool::ALL.iter().map(|t| t.name()).collect::<Vec<_>>(),
            "timeframes": Interval::ALL.iter().map(|i| i.name()).collect::<Vec<_>>(),
        })),
        "set_symbol" => {
            let sym = a.need("symbol")?.trim().to_uppercase();
            let s = ctx.s()?;
            s.symbol = sym.clone();
            ctx.chart_changed();
            ctx.reload();
            Ok(json!(sym))
        }
        "set_timeframe" => {
            let t = a.need("timeframe")?;
            let i = parse_interval(&t).ok_or_else(|| format!("Unknown timeframe {t}"))?;
            ctx.s()?.interval = i;
            ctx.chart_changed();
            ctx.reload();
            Ok(json!(i.name()))
        }
        "pan_chart" => {
            let s = ctx.s()?;
            let pw = (s.size.0 - AXIS_WIDTH).max(50.0);
            if a.bool("latest") == Some(true) {
                s.chart.right_offset = -(s.prefs.right_margin as f64);
            } else if let Some(b) = a.f64("bars") {
                let per_bar = (pw / s.chart.visible_count).max(0.5);
                s.chart.pan(b * per_bar, pw);
            }
            let (off, n) = (s.chart.right_offset, s.chart.bars.len());
            ctx.chart_changed();
            Ok(json!({"bars_hidden_right": off, "bars": n}))
        }
        "get_zoom" => {
            let s = ctx.s()?;
            Ok(zoom_json(s))
        }
        "set_zoom" => {
            let mut prefs = false;
            {
                let s = ctx.s()?;
                if let Some(m) = a.f64("right_margin") {
                    s.apply_prefs(&json!({"chart.rightMargin": m}));
                    s.chart.right_offset = -(s.prefs.right_margin as f64);
                    prefs = true;
                }
                let pw = (s.size.0 - AXIS_WIDTH).max(50.0);
                if a.bool("reset") == Some(true) {
                    s.reset_view();
                } else if let Some(w) = a.f64("width") {
                    if w.is_nan() || w <= 0.0 {
                        return Err("width: points per bar, e.g. 6".into());
                    }
                    let w = w.clamp(0.2, 80.0);
                    let target = pw / w;
                    s.chart.zoom(target / s.chart.visible_count, pw);
                } else if !prefs {
                    return Err("Give width, reset or right_margin".into());
                }
            }
            if prefs {
                ctx.prefs_changed();
            }
            ctx.chart_changed();
            Ok(zoom_json(ctx.s()?))
        }
        "set_chart_type" => {
            let t = a.need("type")?;
            let k = ChartType::ALL.iter().copied().find(|x| x.name().eq_ignore_ascii_case(t.trim())).ok_or_else(|| format!("Unknown chart type {t}"))?;
            ctx.s()?.set_type(k);
            ctx.chart_changed();
            Ok(json!(k.name()))
        }
        "set_chart_style" => {
            let s = ctx.s()?;
            if a.bool("reset") == Some(true) {
                let k = s.chart.style.kind;
                s.chart.style = ChartStyle::default();
                s.chart.style.kind = k;
            }
            if let Some(o) = a.0["style"].as_object() {
                let mut cur = serde_json::to_value(&s.chart.style).unwrap_or(json!({}));
                for (k, v) in o {
                    cur[k] = v.clone();
                }
                s.chart.style = ChartStyle::from_value(&cur);
            }
            let v = serde_json::to_value(&s.chart.style).unwrap_or(Value::Null);
            ctx.chart_changed();
            Ok(v)
        }
        "set_toggles" => {
            let mut prefs = false;
            let s = ctx.s()?;
            let (log, pct) = (a.bool("log").unwrap_or(s.chart.options.log), a.bool("percent").unwrap_or(s.chart.options.percent));
            s.set_scale(log, pct);
            if let Some(v) = a.bool("invert") {
                s.chart.options.inverted = v;
            }
            if let Some(v) = a.bool("auto") {
                s.chart.options.auto_scale = v;
                if v {
                    s.chart.manual_range = None;
                }
            }
            if let Some(v) = a.bool("eth") {
                if v != s.prefs.extended_hours {
                    s.apply_prefs(&json!({"chart.eth": v}));
                    prefs = true;
                }
            }
            s.recompute();
            let t = toggles(s);
            ctx.chart_changed();
            if prefs {
                ctx.prefs_changed();
                ctx.reload();
            }
            Ok(t)
        }
        "add_indicator" => {
            let n = a.need("name")?;
            let k = study_kind(&n).ok_or_else(|| format!("No indicator called {n}"))?;
            let s = ctx.s()?;
            let id = s.add_study(k);
            let mut upd = json!({});
            if let Some(p) = a.0["params"].as_object() {
                upd["params"] = params_by_name(k, &p_values(s, &id), p);
            }
            if let Some(c) = a.str("color") {
                upd["color"] = json!(c);
            }
            if let Some(o) = profile_nv_update(k, a).as_object() {
                for (key, v) in o {
                    upd[key] = v.clone();
                }
            }
            if upd.as_object().is_some_and(|o| !o.is_empty()) {
                s.update_study(&id, &upd);
            }
            let info = study_info(s, &id);
            ctx.chart_changed();
            if matches!(k, StudyKind::VpFixed | StudyKind::VpVisible | StudyKind::NetVolume) {
                ctx.extras();
            }
            Ok(info)
        }
        "update_indicator" => {
            let s = ctx.s()?;
            let id = find_study(s, &a.need("id")?)?;
            let kind = s.studies.iter().find(|x| x.id == id).map(|x| x.study.kind).unwrap_or(StudyKind::ALL[0]);
            if a.bool("reset") == Some(true) || a.str("reset").is_some_and(|r| r == "shipped" || r == "mine") {
                s.update_study(&id, &json!({"reset": true}));
            }
            let mut upd = json!({});
            if let Some(p) = a.0["params"].as_object() {
                upd["params"] = params_by_name(kind, &p_values(s, &id), p);
            }
            for (from, to) in [("color", "color"), ("source", "source"), ("ma_type", "maType")] {
                if let Some(v) = a.str(from) {
                    upd[to] = json!(v);
                }
            }
            if let Some(o) = a.f64("offset") {
                upd["offset"] = json!(o.round() as i64);
            }
            if let Some(p) = a.str("precision") {
                upd["precision"] = p.parse::<u64>().map(|x| json!(x.min(8))).unwrap_or(Value::Null);
            }
            if let Some(ls) = a.0["lines"].as_object() {
                let mut m = Map::new();
                for (k, l) in ls {
                    let mut e = l.clone();
                    if let Some(v) = l["visible"].as_bool() {
                        e["hidden"] = json!(!v);
                    }
                    m.insert(k.clone(), e);
                }
                upd["lines"] = Value::Object(m);
            }
            if let Some(v) = a.bool("visible") {
                let names = line_names(s, &id);
                upd["lines"] = Value::Object(names.into_iter().map(|n| (n, json!({"hidden": !v}))).collect());
            }
            if a.0["levels"].is_array() {
                upd["levels"] = a.0["levels"].clone();
            }
            if let Some(b) = a.bool("show_levels") {
                upd["showLevels"] = json!(b);
            }
            if let Some(b) = a.bool("level_fill") {
                upd["levelFill"] = json!(b);
            }
            if let Some(o) = profile_nv_update(kind, a).as_object() {
                for (key, v) in o {
                    upd[key] = v.clone();
                }
            }
            if upd.as_object().is_some_and(|o| !o.is_empty()) {
                s.update_study(&id, &upd);
            }
            let info = study_info(s, &id);
            ctx.chart_changed();
            if matches!(kind, StudyKind::VpFixed | StudyKind::VpVisible | StudyKind::NetVolume) {
                ctx.extras();
            }
            Ok(info)
        }
        "remove_indicator" => {
            let s = ctx.s()?;
            if a.bool("all") == Some(true) {
                s.studies.clear();
                s.recompute();
            } else {
                let id = find_study(s, &a.need("id")?)?;
                s.remove_study(&id);
            }
            let left = s.studies.len();
            ctx.chart_changed();
            Ok(json!({"indicators": left}))
        }
        "set_moving_averages" => {
            let s = ctx.s()?;
            if a.bool("reset") == Some(true) || a.str("reset").is_some() {
                s.reset_averages();
            } else {
                let list = a.0["averages"].as_array().ok_or("Give averages (a list) or reset")?;
                let mut out = vec![];
                for (i, m) in list.iter().enumerate() {
                    let kind = m["kind"].as_str().unwrap_or("SMA");
                    let k = chartizer_core::indicators::MaKind::ALL.iter().find(|x| x.name().eq_ignore_ascii_case(kind)).ok_or_else(|| format!("Unknown average kind {kind}"))?;
                    let len = m["length"].as_f64().ok_or_else(|| format!("Average {}: length missing", i + 1))?;
                    let color = m["color"].as_str().or(m["colorHex"].as_str()).unwrap_or(theme::palette::COMPARES[i % theme::palette::COMPARES.len()]);
                    let mut o = json!({"kind": k.name(), "length": len.round() as u64, "colorHex": color});
                    for key in ["source", "offset", "width", "dashed", "id"] {
                        if !m[key].is_null() {
                            o[key] = m[key].clone();
                        }
                    }
                    out.push(o);
                }
                s.set_averages(&Value::Array(out));
            }
            let v = s.averages_json();
            ctx.chart_changed();
            Ok(v)
        }
        "add_compare" => {
            let sym = a.need("symbol")?;
            let s = ctx.s()?;
            if !s.add_compare(&sym) {
                return Err(format!("{} is already on the chart", sym.trim().to_uppercase()));
            }
            let list = s.compare_symbols.clone();
            ctx.chart_changed();
            ctx.reload();
            Ok(json!({"compares": list}))
        }
        "remove_compare" => {
            let s = ctx.s()?;
            if a.bool("all") == Some(true) {
                for c in s.compare_symbols.clone() {
                    s.remove_compare(&c);
                }
            } else {
                let sym = a.need("symbol")?.trim().to_uppercase();
                if !s.compare_symbols.contains(&sym) {
                    return Err(format!("{sym} isn't compared"));
                }
                s.remove_compare(&sym);
            }
            let list = s.compare_symbols.clone();
            ctx.chart_changed();
            Ok(json!({"compares": list}))
        }
        "list_drawings" => {
            let s = ctx.s()?;
            s.sync_drawings();
            Ok(Value::Array(s.chart.drawings.iter().map(drawing_info).collect()))
        }
        "add_drawing" => {
            let t = a.need("tool")?;
            let tool = DrawingTool::ALL.iter().copied().find(|x| x.name().eq_ignore_ascii_case(t.trim())).ok_or_else(|| format!("Unknown drawing tool {t}"))?;
            let pts: Vec<ChartPoint> = a.0["points"]
                .as_array()
                .ok_or("points: a list of {time, price}")?
                .iter()
                .map(|p| Some(ChartPoint { time: parse_time(&p["time"])?, price: p["price"].as_f64()? }))
                .collect::<Option<Vec<_>>>()
                .ok_or("Each point needs a time (ISO 8601 or unix seconds) and a price")?;
            let need = tool.clicks();
            if pts.len() < need {
                return Err(format!("{} needs {need} point(s)", tool.name()));
            }
            let s = ctx.s()?;
            s.sync_drawings();
            let color = a.str("color").unwrap_or_else(|| s.chart.theme.line.clone());
            let d = Drawing { id: watchlist::new_id(), tool, a: pts[0], b: *pts.get(1).unwrap_or(&pts[0]), c: if need >= 3 { pts.get(2).copied() } else { None }, color };
            let info = drawing_info(&d);
            s.chart.drawings.push(d);
            let settings = s.settings_json();
            s.apply_settings(&json!({"drawings": settings["drawings"]}));
            ctx.chart_changed();
            Ok(info)
        }
        "remove_drawing" => {
            let s = ctx.s()?;
            s.sync_drawings();
            if a.bool("all") == Some(true) {
                s.command(&json!({"cmd": "clearDrawings"}));
            } else {
                let id = a.need("id")?;
                if !s.chart.drawings.iter().any(|d| d.id == id) {
                    return Err(format!("No drawing {id}"));
                }
                s.chart.selected = Some(id);
                s.command(&json!({"cmd": "deleteSelected"}));
            }
            let n = s.chart.drawings.len();
            ctx.chart_changed();
            Ok(json!({"drawings": n}))
        }
        "set_magnet_mode" => {
            let on = a.bool("on").ok_or("Missing parameter on")?;
            ctx.s()?.chart.magnet = on;
            ctx.chart_changed();
            Ok(json!({"magnet": on}))
        }
        "get_time_zone" => {
            let s = ctx.s()?;
            Ok(json!({"zone": s.prefs.time_zone, "title": chartizer_core::timezones::title(&s.prefs.time_zone, &s.symbol), "recent": s.prefs.time_zone_recents}))
        }
        "set_time_zone" => {
            let z = a.need("zone")?;
            let z = match z.trim().to_lowercase().as_str() {
                "exchange" | "utc" | "local" => z.trim().to_lowercase(),
                _ => z.trim().to_string(),
            };
            if !chartizer_core::timezones::is_valid(&z) {
                return Err(format!("Unknown time zone {z}"));
            }
            let s = ctx.s()?;
            s.command(&json!({"cmd": "applyPrefs", "prefs": {"chart.timeZone": z}}));
            let r = json!({"zone": s.prefs.time_zone, "title": chartizer_core::timezones::title(&s.prefs.time_zone, &s.symbol)});
            ctx.prefs_changed();
            ctx.chart_changed();
            Ok(r)
        }
        "list_themes" => Ok(json!({
            "themes": theme::builtin().iter().map(|t| json!({"id": t.id, "name": t.name, "dark": t.dark})).collect::<Vec<_>>(),
            "families": theme::families().iter().map(|f| json!({"id": f.id, "name": f.name, "light": f.light, "dark": f.dark})).collect::<Vec<_>>(),
        })),
        "get_appearance" => Ok(appearance(ctx.s()?)),
        "set_appearance" => {
            let mut p = json!({});
            if let Some(m) = a.str("mode") {
                if !["system", "light", "dark"].contains(&m.as_str()) {
                    return Err(format!("mode: system, light or dark, not {m}"));
                }
                p["appearance"] = json!(m);
            }
            for (k, key, dark) in [("light_theme", "lightTheme", false), ("dark_theme", "darkTheme", true)] {
                if let Some(t) = a.str(k) {
                    check_theme(&t, dark)?;
                    p[key] = json!(t);
                }
            }
            let s = ctx.s()?;
            s.apply_prefs(&p);
            let r = appearance(s);
            ctx.prefs_changed();
            ctx.chart_changed();
            Ok(r)
        }
        "set_theme" => {
            let t = a.need("theme")?;
            let p = if let Some(f) = theme::families().iter().find(|f| f.id == t || f.name.eq_ignore_ascii_case(&t)) {
                json!({"lightTheme": f.light, "darkTheme": f.dark})
            } else if let Some(th) = theme::builtin().iter().find(|x| x.id == t || x.name.eq_ignore_ascii_case(&t)) {
                if th.dark { json!({"darkTheme": th.id}) } else { json!({"lightTheme": th.id}) }
            } else {
                return Err(format!("No theme {t} (see list_themes)"));
            };
            let s = ctx.s()?;
            s.apply_prefs(&p);
            let r = appearance(s);
            ctx.prefs_changed();
            ctx.chart_changed();
            Ok(r)
        }
        "set_preferences" => {
            let mut p = json!({});
            for (k, key) in [("right_margin", "chart.rightMargin"), ("ext_hours_opacity", "chart.extHoursOpacity")] {
                if let Some(v) = a.f64(k) {
                    p[key] = json!(v);
                }
            }
            if let Some(f) = a.0["favorite_timeframes"].as_array() {
                p["tf.favorites"] = json!(f.iter().filter_map(|x| x.as_str().and_then(parse_interval)).map(|i| i.name()).collect::<Vec<_>>());
            }
            for (k, key) in [("extended_hours", "chart.eth"), ("show_local_time", "chart.showLocalTime"), ("flash_ticks", "flashTicks"), ("show_futures_names", "watchlist.futuresNames")] {
                if let Some(v) = a.bool(k) {
                    p[key] = json!(v);
                }
            }
            if let Some(c) = a.str("ext_hours_color") {
                p["chart.extHoursColor"] = json!(c);
            }
            if p.as_object().is_some_and(|o| o.is_empty()) {
                return Err("Nothing to change".into());
            }
            let s = ctx.s()?;
            let eth = s.prefs.extended_hours;
            s.apply_prefs(&p);
            let reload = eth != s.prefs.extended_hours;
            let mut v = s.prefs.to_json();
            if let Some(o) = v.as_object_mut() {
                o.remove("secContact");
            }
            ctx.prefs_changed();
            ctx.chart_changed();
            if reload {
                ctx.reload();
            }
            Ok(v)
        }
        "reset_to_defaults" => {
            let s = ctx.s()?;
            s.command(&json!({"cmd": "resetPrefs"}));
            let mut v = s.prefs.to_json();
            if let Some(o) = v.as_object_mut() {
                o.remove("secContact");
            }
            ctx.prefs_changed();
            ctx.chart_changed();
            ctx.reload();
            Ok(v)
        }
        "get_price_scale" | "set_price_scale" | "set_visibility" | "get_timeframes" | "get_volume_profile" => chart_extra(ctx, name, a),
        "describe_symbol" => {
            let sym = a.need("symbol")?.trim().to_uppercase();
            if !ctx.demo && chartizer_core::names::describe(&sym, chartizer_core::names::now()).is_none() {
                let _ = chartizer_data::quote(&sym); // fetches the name with the quote
            }
            Ok(describe(&sym))
        }
        "get_net_volume" => {
            let sym = ctx.symbol(a);
            let iv = match a.str("timeframe") {
                Some(t) => parse_interval(&t).ok_or_else(|| format!("Unknown timeframe {t}"))?,
                None => ctx.interval(),
            };
            let mut o = chartizer_core::net_volume::NetVolumeOptions::default();
            let patch = Value::Object(nv_options_patch(a));
            if patch.as_object().is_some_and(|m| !m.is_empty()) {
                let mut cur = o.to_json();
                for (k, v) in patch.as_object().unwrap() {
                    cur[k] = v.clone();
                }
                o = chartizer_core::net_volume::NetVolumeOptions::from_json(&cur);
            }
            let d = if ctx.demo {
                let mut d = chartizer_core::net_volume::NetVolumeData::default();
                for b in session::demo_bars(200, 42, iv) {
                    let t = chartizer_core::expr::bucket(b.time, iv, chrono_tz::America::New_York).to_bits();
                    let x = chartizer_core::net_volume::dollars(&b);
                    d.net.insert(t, x);
                    d.gross.insert(t, x);
                }
                d
            } else {
                chartizer_data::extras::net_volume(&sym, iv, &o)
            };
            let n = a.f64("count").map(|c| c.max(1.0) as usize).unwrap_or(30);
            let mut times: Vec<u64> = d.gross.keys().copied().collect();
            times.sort_by(|x, y| f64::from_bits(*x).total_cmp(&f64::from_bits(*y)));
            let times = &times[times.len().saturating_sub(n)..];
            let r1 = |v: f64| (v * 10.0).round() / 10.0;
            let note = d.note();
            Ok(json!({
                "symbol": sym,
                "timeframe": iv.name(),
                "options": o.to_json(),
                "bars": times.iter().map(|t| json!({
                    "time": iso(f64::from_bits(*t)),
                    "net": r1(d.net.get(t).copied().unwrap_or(0.0)),
                    "gross": r1(d.gross.get(t).copied().unwrap_or(0.0)),
                    "by_holding": d.holdings.iter().map(|(n, s)| (n.clone(), json!(r1(s.get(t).copied().unwrap_or(0.0))))).collect::<Map<_, _>>(),
                })).collect::<Vec<_>>(),
                "venues": d.to_json()["venues"].clone(),
                "note": note.as_ref().map(|x| x.0.clone()),
                "detail": note.map(|x| x.1),
            }))
        }
        "get_theme" | "create_theme" | "update_theme" | "delete_theme" | "export_theme" | "import_theme" => theme_cmd(ctx, name, a),
        "sync_status" | "sync_now" | "set_sync_enabled" => sync_cmd(ctx, name, a),
        "set_grid" | "select_chart" | "set_chart_sync" => grid_cmd(ctx, name, a),
        "list_layouts" => Ok(ctx.layouts().menu()),
        "load_layout" => {
            let n = a.need("name")?;
            let mut f = ctx.layouts();
            let (id, l) = if n == DEFAULT_LAYOUT_ID || n.eq_ignore_ascii_case("default") {
                let mut l = Session::new(false).capture_layout("Default", false);
                l["id"] = json!(DEFAULT_LAYOUT_ID);
                (DEFAULT_LAYOUT_ID.to_string(), l)
            } else {
                let l = find_layout(&f, &n)?.clone();
                (l["id"].as_str().unwrap_or("").to_string(), l)
            };
            if f.apply(&json!({"op": "select", "id": id})) {
                ctx.changes.insert("layouts".into(), json!(f.to_json().to_string()));
            }
            let name = l["name"].clone();
            ctx.changes.insert("applyLayout".into(), l);
            ctx.chart_changed();
            Ok(json!({"loaded": name}))
        }
        "save_layout" => {
            let n = a.need("name")?.trim().to_string();
            let mut f = ctx.layouts();
            let include = a.bool("include_symbol").unwrap_or(f.include_symbol);
            let l = ctx.s()?.capture_layout(&n, include);
            let existing = f.layouts.iter().find(|x| x["name"].as_str().is_some_and(|x| x.eq_ignore_ascii_case(&n))).and_then(|x| x["id"].as_str()).map(str::to_string);
            match &existing {
                Some(id) => {
                    f.apply(&json!({"op": "save", "id": id, "layout": l}));
                    f.apply(&json!({"op": "select", "id": id}));
                }
                None => {
                    f.apply(&json!({"op": "saveAs", "layout": l}));
                }
            }
            ctx.changes.insert("layouts".into(), json!(f.to_json().to_string()));
            Ok(json!({"saved": n, "replaced": existing.is_some()}))
        }
        "rename_layout" => {
            let mut f = ctx.layouts();
            let id = find_layout(&f, &a.need("name")?)?["id"].as_str().unwrap_or("").to_string();
            let nn = a.need("new_name")?;
            if !f.apply(&json!({"op": "rename", "id": id, "name": nn})) {
                return Err("Nothing renamed".into());
            }
            ctx.changes.insert("layouts".into(), json!(f.to_json().to_string()));
            Ok(json!({"renamed": nn.trim()}))
        }
        "delete_layout" => {
            let mut f = ctx.layouts();
            let n = a.need("name")?;
            let id = find_layout(&f, &n)?["id"].as_str().unwrap_or("").to_string();
            f.apply(&json!({"op": "delete", "id": id}));
            ctx.changes.insert("layouts".into(), json!(f.to_json().to_string()));
            Ok(json!({"deleted": n}))
        }
        "list_watchlists" => {
            let f = ctx.lists();
            let cur = f.current().id.clone();
            Ok(Value::Array(
                f.watchlists.iter().map(|w| json!({"name": w.name, "symbols": w.symbols, "shown": w.id == cur, "read_only": w.id == watchlist::PORTFOLIOS_ID})).collect(),
            ))
        }
        "select_watchlist" | "rename_watchlist" | "delete_watchlist" | "move_watchlist" | "create_watchlist" | "watchlist_add" | "watchlist_remove" | "watchlist_move_symbol" | "add_section" | "rename_section"
        | "remove_section" => watchlist_cmd(ctx, name, a),
        "list_portfolios" | "create_portfolio" | "update_portfolio" | "delete_portfolio" => portfolio_cmd(ctx, name, a),
        other => more::exec_more(ctx, other, a).unwrap_or_else(|| Err(format!("{other} isn't available here"))),
    }
}

fn zoom_json(s: &Session) -> Value {
    let pw = (s.size.0 - AXIS_WIDTH).max(50.0);
    json!({"candle_width": pw / s.chart.visible_count, "bars_across": s.chart.visible_count, "right_margin": s.prefs.right_margin, "bars_hidden_right": s.chart.right_offset})
}

fn toggles(s: &Session) -> Value {
    let o = s.chart.options;
    json!({"log": o.log, "percent": o.percent, "invert": o.inverted, "auto": o.auto_scale, "eth": s.prefs.extended_hours, "magnet": s.chart.magnet})
}

fn appearance(s: &Session) -> Value {
    json!({"mode": s.prefs.appearance, "light_theme": s.prefs.light_theme, "dark_theme": s.prefs.dark_theme, "dark": s.is_dark(), "theme": s.chart.theme.id})
}

fn check_theme(id: &str, dark: bool) -> Result<(), String> {
    match theme::builtin().iter().find(|t| t.id == id) {
        Some(t) if t.dark == dark => Ok(()),
        Some(_) => Err(format!("{id} is a {} theme", if dark { "light" } else { "dark" })),
        None if id.starts_with(theme::CUSTOM_PREFIX) => Ok(()),
        None => Err(format!("No theme {id} (see list_themes)")),
    }
}

fn find_study(s: &Session, key: &str) -> Result<String, String> {
    if s.studies.iter().any(|x| x.id == key) {
        return Ok(key.to_string());
    }
    let k = study_kind(key);
    s.studies.iter().find(|x| Some(x.study.kind) == k).map(|x| x.id.clone()).ok_or_else(|| format!("No indicator {key} on the chart"))
}

fn study_info(s: &Session, id: &str) -> Value {
    s.studies_json().as_array().and_then(|a| a.iter().find(|x| x["id"] == id).cloned()).unwrap_or(Value::Null)
}

fn p_values(s: &Session, id: &str) -> Vec<f64> {
    study_info(s, id)["params"].as_array().map(|a| a.iter().filter_map(|p| p["value"].as_f64()).collect()).unwrap_or_default()
}

fn line_names(s: &Session, id: &str) -> Vec<String> {
    study_info(s, id)["lines"].as_array().map(|a| a.iter().filter_map(|l| l["name"].as_str().map(str::to_string)).collect()).unwrap_or_default()
}

/// The full parameter list with the named values replaced (names matched without case).
fn params_by_name(k: StudyKind, current: &[f64], p: &Map<String, Value>) -> Value {
    let vals: Vec<f64> = k
        .params()
        .iter()
        .enumerate()
        .map(|(i, (n, d))| {
            p.iter().find(|(key, _)| key.eq_ignore_ascii_case(n)).and_then(|(_, v)| v.as_f64().or_else(|| v.as_str().and_then(|s| s.parse().ok()))).unwrap_or(current.get(i).copied().unwrap_or(*d))
        })
        .collect();
    json!(vals)
}

fn drawing_info(d: &Drawing) -> Value {
    let pt = |p: &ChartPoint| json!({"time": iso(p.time), "price": p.price});
    let mut pts = vec![pt(&d.a), pt(&d.b)];
    if let Some(c) = &d.c {
        pts.push(pt(c));
    }
    pts.truncate(d.tool.clicks().max(1).max(if d.c.is_some() { 3 } else { 0 }));
    json!({"id": d.id, "tool": d.tool.name(), "points": pts, "color": d.color})
}

fn find_layout<'f>(f: &'f LayoutFile, key: &str) -> Result<&'f Value, String> {
    f.layouts
        .iter()
        .find(|l| l["id"] == key || l["name"].as_str().is_some_and(|n| n.eq_ignore_ascii_case(key.trim())))
        .ok_or_else(|| format!("No layout {key}"))
}

fn get_state(ctx: &mut Ctx) -> R {
    let lists = ctx.lists();
    let layouts = ctx.layouts().menu();
    let pf = chartizer_core::portfolios::PortfoliosFile::parse(&ctx.portfolios_text());
    let s = ctx.s()?;
    s.sync_drawings();
    let cur_layout = layouts["layouts"].as_array().and_then(|a| a.iter().find(|l| l["id"] == layouts["current"]).map(|l| l["name"].clone())).unwrap_or(Value::Null);
    Ok(json!({
        "symbol": s.symbol,
        "timeframe": s.interval.name(),
        "chart_type": s.chart.style.kind.name(),
        "chart_style": serde_json::to_value(&s.chart.style).unwrap_or(Value::Null),
        "bars": s.chart.bars.len(),
        "last_close": s.chart.bars.last().map(|b| b.close),
        "indicators": s.studies_json(),
        "moving_averages": s.averages_json(),
        "compares": s.compare_symbols,
        "drawings": s.chart.drawings.len(),
        "toggles": toggles(s),
        "zoom": zoom_json(s),
        "time_zone": {"zone": s.prefs.time_zone, "title": chartizer_core::timezones::title(&s.prefs.time_zone, &s.symbol)},
        "appearance": appearance(s),
        "layout": cur_layout,
        "watchlist": {"shown": lists.current().name, "lists": lists.watchlists.iter().map(|w| w.name.clone()).collect::<Vec<_>>(), "symbols": lists.current().symbols},
        "portfolios": pf.portfolios.iter().map(|p| p.symbol()).collect::<Vec<_>>(),
    }))
}

fn list_id(f: &WatchlistFile, a: &Args, key: &str) -> Result<String, String> {
    match a.str(key) {
        None => Ok(f.current().id.clone()),
        Some(n) => f.watchlists.iter().find(|w| w.name.eq_ignore_ascii_case(n.trim()) || w.id == n).map(|w| w.id.clone()).ok_or_else(|| format!("No watchlist {n}")),
    }
}

fn watchlist_cmd(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    let mut f = ctx.lists();
    let id = list_id(&f, a, "list")?;
    let sym = || a.need("symbol").map(|s| watchlist::normalize(&s));
    let op = match name {
        "select_watchlist" => json!({"op": "select", "id": id}),
        "rename_watchlist" => json!({"op": "renameList", "id": id, "name": a.need("new_name")?}),
        "delete_watchlist" => {
            if f.watchlists.len() < 2 {
                return Err("The last watchlist stays".into());
            }
            json!({"op": "deleteList", "id": id})
        }
        "move_watchlist" => json!({"op": "moveList", "id": id, "by": if a.str("direction").as_deref() == Some("left") { -1 } else { 1 }}),
        "create_watchlist" => {
            let nid = watchlist::new_id();
            f.apply(&json!({"op": "newList", "id": nid, "name": a.need("name")?}));
            for s in a.0["symbols"].as_array().into_iter().flatten().filter_map(Value::as_str) {
                f.apply(&json!({"op": "add", "symbol": s, "list": nid}));
            }
            ctx.changes.insert("watchlists".into(), json!(f.to_json()));
            return Ok(json!({"created": f.current().name, "symbols": f.current().symbols}));
        }
        "watchlist_add" => json!({"op": "add", "symbol": sym()?, "section": a.str("section").map(|s| s.to_uppercase()), "list": id}),
        "watchlist_remove" => {
            let s = sym()?;
            if !f.watchlists.iter().any(|w| w.id == id && w.symbols.contains(&s)) {
                return Err(format!("{s} isn't in that watchlist"));
            }
            json!({"op": "remove", "symbol": s, "list": id})
        }
        "watchlist_move_symbol" => json!({"op": "moveToSection", "symbol": sym()?, "section": a.str("section").map(|s| s.to_uppercase()), "list": id}),
        "add_section" => json!({"op": "addSection", "name": a.need("name")?, "before": a.str("before").map(|s| watchlist::normalize(&s)), "list": id}),
        "rename_section" => json!({"op": "renameSection", "old": section_name(&f, &id, &a.need("name")?), "name": a.need("new_name")?, "list": id}),
        "remove_section" => {
            let n = section_name(&f, &id, &a.need("name")?);
            json!({"op": if a.bool("with_symbols") == Some(true) { "deleteSection" } else { "removeSection" }, "name": n, "list": id})
        }
        _ => return Err(format!("{name} isn't available here")),
    };
    if id == watchlist::PORTFOLIOS_ID && !matches!(name, "select_watchlist" | "move_watchlist") {
        return Err("The Portfolios list follows your portfolios and can't be edited".into());
    }
    if !f.apply(&op) {
        return Err("Nothing changed".into());
    }
    ctx.changes.insert("watchlists".into(), json!(f.to_json()));
    let w = f.watchlists.iter().find(|w| w.id == id).or(Some(f.current())).cloned().unwrap();
    Ok(json!({"list": w.name, "symbols": w.symbols}))
}

/// A section's name as stored ("###NAME" without the marks), matched without case.
fn section_name(f: &WatchlistFile, id: &str, n: &str) -> String {
    f.watchlists
        .iter()
        .find(|w| w.id == id)
        .and_then(|w| w.symbols.iter().filter_map(|s| watchlist::section(s)).find(|s| s.eq_ignore_ascii_case(n.trim())).map(str::to_string))
        .unwrap_or_else(|| n.trim().to_string())
}

fn portfolio_cmd(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    use chartizer_core::portfolios::PortfoliosFile;
    let text = ctx.portfolios_text();
    let file = PortfoliosFile::parse(&text);
    let info = |file: &PortfoliosFile, id: &str| -> Value {
        let mut v: Value = serde_json::from_str(&file.to_json()).unwrap_or(Value::Null);
        let p = v.as_array_mut().and_then(|a| a.iter_mut().find(|p| p["id"].as_str().is_some_and(|x| x.eq_ignore_ascii_case(id)))).map(|p| p.take()).unwrap_or(Value::Null);
        let mut p = p;
        if let Some(sp) = file.by_id(id) {
            p["symbol"] = json!(sp.symbol());
        }
        p
    };
    if name == "list_portfolios" {
        return Ok(Value::Array(file.portfolios.iter().map(|p| info(&file, &p.id)).collect()));
    }
    let find = |file: &PortfoliosFile, n: &str| -> Result<String, String> {
        file.portfolios
            .iter()
            .find(|p| p.name.eq_ignore_ascii_case(n.trim()) || p.symbol().eq_ignore_ascii_case(n.trim()) || p.id.eq_ignore_ascii_case(n.trim()))
            .map(|p| p.id.clone())
            .ok_or_else(|| format!("No portfolio {n}"))
    };
    let mut ops: Vec<Value> = vec![];
    let id = match name {
        "create_portfolio" => {
            let n = a.need("name")?;
            if find(&file, &n).is_ok() {
                return Err(format!("There's already a portfolio {n}: use update_portfolio"));
            }
            let id = watchlist::new_id();
            ops.push(json!({"op": "new", "id": id, "name": n}));
            id
        }
        "update_portfolio" | "delete_portfolio" => find(&file, &a.need("name")?)?,
        _ => return Err(format!("{name} isn't available here")),
    };
    if name == "delete_portfolio" {
        ops.push(json!({"op": "delete", "id": id}));
    } else {
        if let Some(nn) = a.str("new_name") {
            ops.push(json!({"op": "rename", "id": id, "name": nn}));
        }
        let mut set = json!({"op": "set", "id": id});
        for (k, key) in [("start", "start"), ("base_currency", "base"), ("rebalance", "rebalance")] {
            if let Some(v) = a.str(k) {
                set[key] = json!(v);
            }
        }
        if let Some(v) = a.f64("start_value") {
            set["startValue"] = json!(v);
        }
        if let Some(v) = a.bool("dividends") {
            set["dividends"] = json!(v);
        }
        if set.as_object().is_some_and(|o| o.len() > 2) {
            ops.push(set);
        }
        if let Some(hs) = a.0["holdings"].as_array() {
            ops.push(json!({"op": "clearHoldings", "id": id}));
            for h in hs {
                let w = h["weight"].as_f64().unwrap_or(0.0);
                let short = h["side"].as_str() == Some("short") || w < 0.0;
                let mut op = json!({"op": "addHolding", "id": id, "symbol": h["symbol"], "weight": w.abs(), "short": short});
                if let Some(c) = h["currency"].as_str() {
                    op["currency"] = json!(c);
                }
                ops.push(op);
            }
        }
    }
    let mut cur = text;
    let mut wl = ctx.changes.get("watchlists").and_then(Value::as_str).or_else(|| ctx.state["watchlists"].as_str()).map(str::to_string);
    // "clearHoldings": as many removals as the portfolio has holdings by then (a new one starts with some).
    let mut queue = std::collections::VecDeque::from(ops);
    while let Some(op) = queue.pop_front() {
        if op["op"] == "clearHoldings" {
            let n = PortfoliosFile::parse(&cur).by_id(&id).map(|p| p.holdings.len()).unwrap_or(0);
            for _ in 0..n {
                queue.push_front(json!({"op": "removeHolding", "id": id, "holding": 0}));
            }
            continue;
        }
        let mut q = json!({"fn": "portfolioEdit", "file": cur, "op": op});
        if let Some(w) = &wl {
            q["watchlists"] = json!(w);
        }
        let r = crate::portfolio_call(&q);
        if let Some(e) = r["error"].as_str() {
            return Err(e.to_string());
        }
        cur = r["file"].as_str().unwrap_or("").to_string();
        if let Some(w) = r["watchlists"].as_str() {
            wl = Some(w.to_string());
            ctx.changes.insert("watchlists".into(), json!(w));
        }
    }
    ctx.changes.insert("portfolios".into(), json!(cur));
    let after = PortfoliosFile::parse(&cur);
    Ok(if name == "delete_portfolio" { json!({"deleted": a.need("name")?}) } else { info(&after, &id) })
}

fn data(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    let sym = ctx.symbol(a);
    let demo = ctx.demo;
    match name {
        "search" => {
            let q = a.need("query")?;
            let wl: Vec<String> = ctx.lists().watchlists.iter().flat_map(|w| w.symbols.clone()).filter(|s| watchlist::section(s).is_none()).collect();
            let hits = chartizer_data::search(&q, &wl, !demo);
            Ok(Value::Array(hits.iter().take(25).map(|h| json!({"symbol": h.symbol, "name": h.name, "exchange": h.exchange, "type": h.kind})).collect()))
        }
        "get_quotes" => {
            let syms: Vec<String> = a.0["symbols"].as_array().ok_or("symbols: a list")?.iter().filter_map(|s| s.as_str().map(|s| s.trim().to_uppercase())).collect();
            let mut m = Map::new();
            if demo {
                for (k, s) in syms.iter().enumerate() {
                    let b = session::demo_bars(2, 42 + k as u64, Interval::D1);
                    let (p, c) = (b[1].close, b[0].close);
                    m.insert(s.clone(), json!({"price": p, "previous_close": c, "change": p - c, "change_percent": (p / c - 1.0) * 100.0}));
                }
            } else {
                for (k, q) in chartizer_data::quotes(&syms) {
                    m.insert(k, json!({"price": q.price, "previous_close": q.previous_close, "change": q.change(), "change_percent": q.change_percent()}));
                }
            }
            Ok(Value::Object(m))
        }
        "get_bars" => {
            let iv = match a.str("timeframe") {
                Some(t) => parse_interval(&t).ok_or_else(|| format!("Unknown timeframe {t}"))?,
                None => ctx.interval(),
            };
            let n = a.f64("count").unwrap_or(200.0).clamp(1.0, 5000.0) as usize;
            let bars = if demo { session::demo_bars(600, 42, iv) } else { chartizer_data::bars(&sym, iv, true).map_err(|e| e.to_string())? };
            let b = &bars[bars.len().saturating_sub(n)..];
            Ok(json!({"symbol": sym, "timeframe": iv.name(), "t": b.iter().map(|x| x.time as i64).collect::<Vec<_>>(),
                "o": b.iter().map(|x| x.open).collect::<Vec<_>>(), "h": b.iter().map(|x| x.high).collect::<Vec<_>>(),
                "l": b.iter().map(|x| x.low).collect::<Vec<_>>(), "c": b.iter().map(|x| x.close).collect::<Vec<_>>(),
                "v": b.iter().map(|x| x.volume).collect::<Vec<_>>()}))
        }
        "get_events" => {
            let ev = if demo {
                let mut s = Session::new(false);
                s.symbol = sym.clone();
                s.set_bars(session::demo_bars(600, 42, Interval::D1));
                s.command(&json!({"cmd": "demoEvents"}));
                s.events.clone()
            } else {
                chartizer_data::events(&sym, &crate::sec_contact())
            };
            Ok(Value::Array(ev.iter().map(|e| json!({"time": iso(e.time), "kind": e.kind.name(), "value": e.value, "estimate": e.estimate})).collect()))
        }
        "get_financials" | "get_estimates" => {
            let f = if demo { Ok(chartizer_core::fin_view::demo(now())) } else { chartizer_data::financials(&sym, &crate::sec_contact()) };
            let f = f.map_err(|e| e.to_string())?;
            let mut j = f.to_json();
            j["symbol"] = json!(sym);
            if name == "get_financials" {
                return Ok(j);
            }
            let est = |k: &str| -> Vec<Value> { j[k].as_array().map(|a| a.iter().filter(|p| p["isEstimate"] == true).cloned().collect()).unwrap_or_default() };
            Ok(json!({"symbol": sym, "quarters": est("quarterly"), "years": est("annual")}))
        }
        "get_futures_curve" => {
            use chartizer_core::futures::{CurveSpec, Now};
            let t = now();
            let spec = CurveSpec::of(&sym, Now::new(t, chartizer_core::timezones::exchange_zone(&sym))).ok_or_else(|| format!("No futures curve for {sym}"))?;
            let cs = if demo { chartizer_core::curve_view::demo(&spec, t) } else { chartizer_data::curve(&spec) };
            let ago = [("1W", 7.0), ("1M", 30.0), ("3M", 91.0), ("1Y", 365.0)];
            Ok(json!({"name": spec.name, "root": spec.root, "contracts": cs.iter().map(|c| {
                let mut r = json!({"symbol": c.symbol, "month": &iso(c.month)[..7], "last": c.last});
                for (k, d) in ago {
                    r[format!("close_{k}")] = json!(c.close_on_or_before(t - d * 86_400.0));
                }
                r
            }).collect::<Vec<_>>()}))
        }
        _ => Err(format!("{name} isn't available here")),
    }
}

fn options(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    use chartizer_core::options::{self as om, OptionRight};
    if name == "get_greeks" {
        let right = if a.need("type")?.to_lowercase().starts_with('p') { OptionRight::Put } else { OptionRight::Call };
        let (k, spot) = (a.f64("strike").ok_or("strike is required")?, a.f64("spot").ok_or("spot is required")?);
        let t = a.f64("days").ok_or("Give days")? / 365.0;
        let rate = a.f64("rate").unwrap_or(0.04);
        let q = if a.str("model").as_deref() == Some("black76") { rate } else { a.f64("dividend_yield").unwrap_or(0.0) };
        let vol = a.f64("iv").map(|v| if v > 3.0 { v / 100.0 } else { v }).or_else(|| a.f64("price").and_then(|p| om::implied_vol(right, p, spot, k, t, rate, q)));
        let v = vol.ok_or("Give iv, or a price within what any volatility gives")?;
        let g = om::greeks(right, spot, k, t, rate, q, v);
        return Ok(json!({"price": om::price(right, spot, k, t, rate, q, v), "iv": v, "delta": g.delta, "gamma": g.gamma, "theta_per_day": g.theta,
            "vega_per_vol_point": g.vega, "rho_per_point": g.rho, "rate": rate}));
    }
    if name == "list_strategy_presets" {
        return Ok(chartizer_core::options_view::presets_json());
    }
    let mut q = json!({"fn": "optionsView", "symbol": ctx.symbol(a), "demo": ctx.demo, "w": 600, "h": 300});
    if let Some(e) = a.str("expiry") {
        q["expiry"] = json!(e);
    }
    if name == "get_option_chain" {
        q["strikes"] = json!(a.f64("strikes").unwrap_or(10.0) as u64);
        q["allStrikes"] = json!(a.bool("all_strikes").unwrap_or(false));
    }
    if name == "get_payoff" {
        if let Some(p) = a.str("preset") {
            q["strategy"] = json!({"preset": p, "width": a.f64("width").unwrap_or(1.0) as i64});
        } else if a.0["legs"].is_array() {
            let legs: Vec<Value> = a.0["legs"]
                .as_array()
                .unwrap()
                .iter()
                .map(|l| {
                    let mut l = l.clone();
                    if let Some(t) = l["type"].as_str().or(l["kind"].as_str()) {
                        l["kind"] = json!(match t.to_lowercase().chars().next() {
                            Some('p') => "P",
                            Some('s') | Some('u') => "U",
                            _ => "C",
                        });
                    }
                    l
                })
                .collect();
            q["strategy"] = json!({"legs": legs});
        } else {
            return Err("Give a preset or legs".into());
        }
        if let Some(d) = a.f64("days_forward") {
            q["daysForward"] = json!(d.max(0.0));
        }
        if let Some(v) = a.f64("iv_change") {
            q["ivShift"] = json!(v);
        }
    }
    let mut r = crate::options_view_call(&q);
    if let Some(e) = r["error"].as_str() {
        return Err(e.to_string());
    }
    Ok(match name {
        "get_option_expiries" => json!({"symbol": r["chain"]["symbol"], "expiries": r["chain"]["expiries"]}),
        "get_option_chain" => r["chain"].take(),
        _ => {
            let mut p = r["payoff"].take();
            if let Some(o) = p.as_object_mut() {
                o.remove("ops");
            }
            json!({"strategy": r["strategy"], "analysis": p})
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn registry_is_well_formed() {
        let r = registry();
        let mut names: Vec<&str> = r.iter().map(|c| c.name).collect();
        let n = names.len();
        names.dedup();
        assert_eq!(names.len(), n, "names are unique");
        assert!(n >= 60, "{n} commands");
        for c in &r {
            assert!(c.name.chars().all(|ch| ch.is_ascii_lowercase() || ch == '_'), "{}", c.name);
            assert!(!c.summary.is_empty(), "{}", c.name);
            let s = c.schema();
            assert_eq!(s["type"], "object");
            let props = s["properties"].as_object().unwrap();
            for p in &c.params {
                let ty = props[p.name]["type"].as_str().unwrap();
                assert!(["string", "number", "integer", "boolean", "array", "object"].contains(&ty), "{}.{}", c.name, p.name);
                if ty == "array" {
                    assert!(props[p.name]["items"]["type"].is_string(), "{}.{} needs items", c.name, p.name);
                }
                assert!(!p.summary.is_empty());
            }
            for q in s["required"].as_array().unwrap() {
                assert!(props.contains_key(q.as_str().unwrap()), "{}: required {q} not a property", c.name);
            }
            let mut pn: Vec<&str> = c.params.iter().map(|p| p.name).collect();
            pn.sort();
            let m = pn.len();
            pn.dedup();
            assert_eq!(pn.len(), m, "{}: duplicate params", c.name);
        }
        let t = tools();
        assert_eq!(t.as_array().unwrap().len(), n);
        assert_eq!(info("set_symbol")["kind"], "session");
        assert_eq!(info("get_bars")["kind"], "data");
        assert_eq!(info("screenshot")["kind"], "shell");
        // What the person alone controls isn't reachable.
        for c in &r {
            assert!(!c.name.contains("control") && (!c.name.contains("broker") || c.name == "disconnect_broker") && !c.name.contains("key"), "{}", c.name);
        }
    }

    #[test]
    fn helpers() {
        assert_eq!(parse_interval("daily"), Some(Interval::D1));
        assert_eq!(parse_interval("1W"), Some(Interval::W1));
        assert_eq!(parse_interval("15m"), Some(Interval::M15));
        assert_eq!(parse_interval("4H"), Some(Interval::H4));
        assert_eq!(parse_time(&json!("2024-03-01")), Some(1_709_251_200.0));
        assert_eq!(parse_time(&json!("2024-03-01T12:30:00Z")), Some(1_709_251_200.0 + 45_000.0));
        assert_eq!(iso(1_709_251_200.0 + 45_000.0), "2024-03-01T12:30:00Z");
        assert_eq!(study_kind("rsi").map(|k| k.short()), Some("RSI"));
    }
    /// Several commands through the control layer on a demo chart, with undo. One test, since the undo history is
    /// shared by the process.
    #[test]
    fn round_trip() {
        let _book = crate::TEST_BOOK_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        clear_undo();
        let mut s = Session::new(false);
        s.set_bars(session::demo_bars(600, 42, s.interval));
        let wl = WatchlistFile { version: 1, watchlists: watchlist::defaults("L1".into()), selected_list_id: Some("L1".into()) }.to_json();
        let mut state = json!({"watchlists": wl, "layouts": "", "portfolios": "", "demo": true});
        let go = |s: &mut Session, state: &Value, c: &str, a: Value| run(Some(s), &json!({"command": c, "args": a, "state": state}));

        let r = go(&mut s, &state, "set_symbol", json!({"symbol": "aapl"}));
        assert_eq!(r["ok"], true, "{r}");
        assert_eq!(r["mutates"], true);
        assert_eq!(r["changes"]["reload"], true);
        assert_eq!(s.symbol, "AAPL");
        let r = go(&mut s, &state, "add_indicator", json!({"name": "rsi", "params": {"length": 7}, "color": "#112233"}));
        assert_eq!(r["result"]["short"], "RSI", "{r}");
        assert_eq!(r["result"]["params"][0]["value"], 7.0);
        assert_eq!(r["result"]["color"], "#112233");
        let id = r["result"]["id"].as_str().unwrap().to_string();
        let r = go(&mut s, &state, "update_indicator", json!({"id": "RSI", "params": {"Length": 9}, "visible": false}));
        assert_eq!(r["result"]["id"], id.as_str());
        assert_eq!(r["result"]["params"][0]["value"], 9.0);
        assert!(r["result"]["lines"].as_array().unwrap().iter().all(|l| l["hidden"] == true));
        let r = go(&mut s, &state, "set_timeframe", json!({"timeframe": "daily"}));
        assert_eq!(r["result"], "D");
        let r = go(&mut s, &state, "set_chart_type", json!({"type": "line"}));
        assert_eq!(r["ok"], true, "{r}");
        let r = go(&mut s, &state, "set_chart_type", json!({"type": "nope"}));
        assert_eq!(r["ok"], false);
        assert_eq!(r["mutates"], false, "a failed command leaves no undo step");

        // Drawings, by time and price.
        let t0 = s.chart.bars[500].time;
        let r = go(&mut s, &state, "add_drawing", json!({"tool": "Trend line", "points": [{"time": t0, "price": 100}, {"time": iso(t0 + 86_400.0 * 20.0), "price": 110}]}));
        assert_eq!(r["ok"], true, "{r}");
        let r = go(&mut s, &state, "list_drawings", json!({}));
        assert_eq!(r["result"].as_array().unwrap().len(), 1, "{r}");
        assert_eq!(r["mutates"], false);
        assert_eq!(s.settings_json()["drawings"]["AAPL"].as_array().unwrap().len(), 1, "saved with the chart's settings");

        // Files the shell keeps come back as new text.
        let r = go(&mut s, &state, "watchlist_add", json!({"symbol": "intc", "section": "stocks"}));
        assert_eq!(r["ok"], true, "{r}");
        let new_wl = r["changes"]["watchlists"].as_str().unwrap().to_string();
        assert!(new_wl.contains("\"INTC\""));
        state["watchlists"] = json!(new_wl);
        let r = go(&mut s, &state, "save_layout", json!({"name": "Agent"}));
        let layouts = r["changes"]["layouts"].as_str().unwrap().to_string();
        state["layouts"] = json!(layouts);
        let r = go(&mut s, &state, "list_layouts", json!({}));
        assert_eq!(r["result"]["layouts"][1]["name"], "Agent", "{r}");
        let r = go(&mut s, &state, "load_layout", json!({"name": "default"}));
        assert_eq!(r["changes"]["applyLayout"]["name"], "Default", "{r}");
        let r = go(&mut s, &state, "create_portfolio", json!({"name": "Agent Mix", "holdings": [{"symbol": "SPY", "weight": 60}, {"symbol": "TLT", "weight": 40}]}));
        assert_eq!(r["ok"], true, "{r}");
        assert_eq!(r["result"]["symbol"], "PF:AGENT_MIX");
        assert_eq!(r["result"]["holdings"].as_array().unwrap().len(), 2, "{r}");
        state["portfolios"] = r["changes"]["portfolios"].clone();

        // Settings in the core.
        let r = go(&mut s, &state, "set_appearance", json!({"mode": "dark"}));
        assert_eq!(r["changes"]["prefs"], true);
        assert!(s.is_dark());
        let r = go(&mut s, &state, "set_time_zone", json!({"zone": "Europe/London"}));
        assert_eq!(r["result"]["zone"], "Europe/London", "{r}");
        let st = go(&mut s, &state, "get_state", json!({}));
        assert_eq!(st["result"]["symbol"], "AAPL");
        assert_eq!(st["result"]["timeframe"], "D");
        assert_eq!(st["result"]["watchlist"]["symbols"].as_array().unwrap().iter().filter(|x| *x == "INTC").count(), 1);
        assert_eq!(st["result"]["portfolios"], json!(["PF:AGENT_MIX"]));

        // Undo walks back, files included.
        let u = go(&mut s, &state, "undo", json!({}));
        assert_eq!(s.prefs.time_zone, "exchange", "{u}");
        let u = go(&mut s, &state, "undo", json!({}));
        assert!(!s.is_dark(), "{u}");
        let u = go(&mut s, &state, "undo", json!({}));
        assert_eq!(u["changes"]["portfolios"], "", "{u}");
        for _ in 0..3 {
            go(&mut s, &state, "undo", json!({}));
        }
        let u = go(&mut s, &state, "undo", json!({}));
        assert_eq!(u["changes"]["watchlists"].as_str(), Some(wl.as_str()), "{u}");
        while go(&mut s, &state, "undo", json!({}))["ok"] == true {}
        assert_eq!(s.symbol, "SPY");
        assert!(s.studies.is_empty());
        assert_eq!(s.chart.style.kind, ChartStyle::default().kind);

        // Data commands run without a chart.
        let r = run(None, &json!({"command": "get_bars", "args": {"symbol": "SPY", "timeframe": "D", "count": 5}, "state": {"demo": true}}));
        assert_eq!(r["result"]["c"].as_array().unwrap().len(), 5, "{r}");
        let r = run(None, &json!({"command": "get_greeks", "args": {"type": "call", "strike": 100, "spot": 100, "days": 30, "iv": 20}}));
        assert!((r["result"]["delta"].as_f64().unwrap() - 0.53).abs() < 0.03, "{r}");
        let r = run(None, &json!({"command": "get_option_chain", "args": {"symbol": "SPY", "strikes": 3}, "state": {"demo": true}}));
        assert_eq!(r["ok"], true, "{r}");
        let r = run(None, &json!({"command": "get_payoff", "args": {"symbol": "SPY", "preset": "Iron condor"}, "state": {"demo": true}}));
        assert!(r["result"]["analysis"].is_object(), "{r}");
        assert_eq!(run(None, &json!({"command": "set_symbol", "args": {"symbol": "X"}}))["ok"], false);
        assert_eq!(run(None, &json!({"command": "screenshot"}))["shell"], true);
        assert_eq!(run(None, &json!({"command": "list"}))["result"].as_array().unwrap().len(), registry().len());
    }
}


// MARK: - Scale, visibility, timeframes, profiles

/// The auto-fitted price range of the chart as drawn now.
fn fitted_range(s: &mut Session) -> Option<(f64, f64)> {
    let (auto, manual) = (s.chart.options.auto_scale, s.chart.manual_range);
    s.chart.options.auto_scale = true;
    let plot = s.chart.plot_rect(s.size.0, s.size.1);
    let r = s.chart.frame(plot).map(|f| (f.lo, f.hi));
    s.chart.options.auto_scale = auto;
    s.chart.manual_range = manual;
    r
}

fn price_scale_json(s: &mut Session) -> Value {
    let fit = fitted_range(s);
    let (stretch, shift) = match (s.chart.options.auto_scale, s.chart.manual_range, fit) {
        (false, Some((lo, hi)), Some((a, b))) if b > a => {
            let h = b - a;
            (json!((hi - lo) / h), json!(((hi + lo) / 2.0 - (a + b) / 2.0) / h))
        }
        _ => (Value::Null, Value::Null),
    };
    json!({"auto": s.chart.options.auto_scale, "stretch": stretch, "shift": shift})
}

fn chart_extra(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    match name {
        "get_price_scale" => Ok(price_scale_json(ctx.s()?)),
        "set_price_scale" => {
            let s = ctx.s()?;
            if a.bool("auto") == Some(true) {
                s.set_auto_scale(true);
            } else if let Some(k) = a.f64("stretch") {
                let fit = fitted_range(s).ok_or("No bars on the chart yet")?;
                let ps = chartizer_core::theme::PriceScale { stretch: k.clamp(0.05, 20.0), shift: a.f64("shift").unwrap_or(0.0) };
                s.chart.manual_range = Some(ps.apply(fit.0, fit.1));
                s.chart.options.auto_scale = false;
            } else if a.bool("auto") == Some(false) {
                s.set_auto_scale(false);
            } else {
                return Err("Give auto: true, or a stretch".into());
            }
            let r = price_scale_json(s);
            ctx.chart_changed();
            Ok(r)
        }
        "set_visibility" => {
            let k = a.need("key")?;
            let v = a.bool("visible").unwrap_or(true);
            let s = ctx.s()?;
            if !(k == "volume" || k == "ma" || k.starts_with("ma:") || k.starts_with("st:") || k.starts_with("cmp:")) {
                return Err(format!("Unknown series {k}: use volume, ma, ma:<id>, st:<indicator id> or cmp:<symbol>"));
            }
            s.prefs.set_hidden(&k, !v);
            s.recompute();
            ctx.prefs_changed();
            ctx.chart_changed();
            Ok(json!({"key": k, "visible": v}))
        }
        "get_timeframes" => Ok(ctx.s()?.timeframes_json()),
        "get_volume_profile" => {
            let s = ctx.s()?;
            let id = find_study(s, &a.need("id")?)?;
            let kind = s.studies.iter().find(|x| x.id == id).map(|x| x.study.kind);
            if !matches!(kind, Some(StudyKind::VpFixed | StudyKind::VpVisible)) {
                return Err(format!("{} is not a volume profile", kind.map(|k| k.name()).unwrap_or("?")));
            }
            if s.chart.bars.is_empty() {
                return Err("No bars on the chart yet".into());
            }
            let mut v = s.volume_profile_json(Some(&id));
            let mut one = v.as_array_mut().and_then(|x| x.pop()).unwrap_or(Value::Null);
            let count = a.f64("count").map(|c| c.max(1.0) as usize).unwrap_or(1);
            let rows = a.bool("rows").unwrap_or(true);
            if let Some(ps) = one["profiles"].as_array_mut() {
                let keep = ps.len().saturating_sub(count);
                ps.drain(..keep);
                for p in ps.iter_mut() {
                    for k in ["start", "end"] {
                        if let Some(t) = p[k].as_f64() {
                            p[k] = json!(iso(t));
                        }
                    }
                    if !rows {
                        if let Some(o) = p.as_object_mut() {
                            o.remove("rows");
                        }
                    }
                }
            }
            Ok(one)
        }
        _ => Err(format!("Unknown command {name}")),
    }
}

/// Name, exchange, kind and (futures) contract month of a symbol (Control.swift describe).
fn describe(sym: &str) -> Value {
    use chartizer_core::names;
    let now = names::now();
    let mut out = json!({"symbol": sym, "display": chartizer_core::symbols::display(sym), "kind": chartizer_core::search::instrument_kind(sym, now)});
    if let Some((n, e, m)) = names::describe(sym, now) {
        out["name"] = json!(n);
        out["exchange"] = json!(e);
        out["contract_month"] = json!(m);
    }
    if let Some(f) = names::futures(sym, now) {
        out["futures_root"] = json!(f.root);
        out["contract_month"] = json!(f.month.clone().unwrap_or_else(|| "front month".into()));
        out["futures_name"] = json!(f.label());
        out["data_symbol"] = json!(chartizer_core::symbols::yahoo(sym, now));
    }
    out
}

// MARK: - Custom themes

fn theme_info(t: &chartizer_core::theme::CustomTheme) -> Value {
    json!({"id": t.id, "name": t.name, "light": t.light.colors(), "dark": t.dark.colors(), "monospaced": t.light.monospaced})
}

fn theme_cmd(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    use chartizer_core::theme::{custom, edit_custom};
    let find = |a: &Args| -> Result<String, String> {
        let k = a.need("theme")?;
        custom().theme(&k).map(|t| t.id.clone()).ok_or_else(|| format!("No custom theme {k}; list_themes shows them (custom: true)"))
    };
    let colors = |v: &Value| v.as_object().cloned().unwrap_or_default();
    let r = match name {
        "get_theme" => return Ok(theme_info(custom().theme(&find(a)?).ok_or("No such theme")?)),
        "export_theme" => return custom().export(&find(a)?).map(Value::String).ok_or_else(|| "No such theme".into()),
        "create_theme" => {
            let from = a.str("from").unwrap_or_else(|| {
                let s = ctx.s.as_ref().map(|s| s.prefs.light_theme.clone()).unwrap_or_default();
                theme::families().iter().find(|f| f.light == s).map(|f| f.id.clone()).unwrap_or_else(|| "paper".into())
            });
            let t = edit_custom(|c| c.create(&a.str("name").unwrap_or_else(|| "My theme".into()), &from));
            let mut ignored = vec![];
            for (dark, k) in [(false, "light"), (true, "dark")] {
                let m = colors(&a.0[k]);
                if !m.is_empty() {
                    if let Err(e) = edit_custom(|c| c.set_colors(&t.id, dark, &m)) {
                        ignored.push(e);
                    }
                }
            }
            let t = custom().theme(&t.id).cloned().ok_or("Theme lost")?;
            pick_theme(ctx, &t)?;
            let mut out = theme_info(&t);
            if !ignored.is_empty() {
                out["ignored"] = json!(ignored);
            }
            out
        }
        "update_theme" => {
            let id = find(a)?;
            if let Some(n) = a.str("name").filter(|n| !n.trim().is_empty()) {
                edit_custom(|c| c.rename(&id, &n));
            }
            let mut ignored = vec![];
            for (dark, k) in [(false, "light"), (true, "dark")] {
                let m = colors(&a.0[k]);
                if !m.is_empty() {
                    if let Err(e) = edit_custom(|c| c.set_colors(&id, dark, &m)) {
                        ignored.push(e);
                    }
                }
            }
            if let Some(m) = a.bool("monospaced") {
                edit_custom(|c| {
                    c.set_monospaced(&id, false, m);
                    c.set_monospaced(&id, true, m)
                });
            }
            let mut out = theme_info(custom().theme(&id).ok_or("No such theme")?);
            if !ignored.is_empty() {
                out["ignored"] = json!(ignored);
            }
            out
        }
        "delete_theme" => {
            let id = find(a)?;
            edit_custom(|c| c.delete(&id));
            json!(theme::all_families_json().iter().filter_map(|f| f["name"].as_str().map(str::to_string)).collect::<Vec<_>>())
        }
        "import_theme" => {
            let t = edit_custom(|c| c.import(&a.need("json")?))?;
            pick_theme(ctx, &t)?;
            theme_info(&t)
        }
        _ => return Err(format!("Unknown command {name}")),
    };
    // The chart re-reads its theme (a deleted one falls back to Paper); the shell saves themes.json.
    if let Ok(s) = ctx.s() {
        s.apply_prefs(&json!({}));
    }
    ctx.changes.insert("themes".into(), json!(custom().to_json()));
    ctx.prefs_changed();
    ctx.chart_changed();
    Ok(r)
}

/// Uses a custom theme for both modes (as picking its family in the style settings).
fn pick_theme(ctx: &mut Ctx, t: &chartizer_core::theme::CustomTheme) -> Result<(), String> {
    let s = ctx.s()?;
    s.apply_prefs(&json!({"lightTheme": t.light.id, "darkTheme": t.dark.id}));
    Ok(())
}

// MARK: - Sync

fn sync_cmd(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    let dir = ctx.state["localDir"].as_str().filter(|d| !d.is_empty()).ok_or("The app didn't say where its settings live")?.to_string();
    let r = match name {
        "sync_status" => crate::sync_call::call(&json!({"fn": "syncStatus", "localDir": dir})),
        "set_sync_enabled" => {
            let on = a.bool("enabled").ok_or("Give enabled: true or false")?;
            let st = crate::sync_call::call(&json!({"fn": "syncSet", "localDir": dir, "enabled": on}));
            ctx.changes.insert("sync".into(), json!({"enabled": on}));
            st
        }
        "sync_now" => {
            let st = crate::sync_call::call(&json!({"fn": "syncStatus", "localDir": dir}));
            if st["enabled"] != json!(true) {
                return Err("Sync is off (set_sync_enabled)".into());
            }
            if st["folder"].is_null() {
                return Err("No sync folder picked yet (Settings > Sync)".into());
            }
            let r = crate::sync_call::call(&json!({"fn": "syncNow", "localDir": dir}));
            // Files another device changed: the shell reads them again.
            ctx.changes.insert("sync".into(), json!({"reload": r["reload"].clone()}));
            r
        }
        _ => return Err(format!("Unknown command {name}")),
    };
    if r["error"].is_string() && r["state"] == "error" {
        return Err(r["error"].as_str().unwrap_or("Sync failed").to_string());
    }
    Ok(r)
}

// MARK: - Chart grid (the shell applies it through its own grid path)

fn grid_cmd(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    use chartizer_core::layouts::{GridPreset, MAX_CELLS};
    let grid = &ctx.state["grid"];
    let cur = GridPreset::from_json(&grid["preset"]).unwrap_or_else(GridPreset::single);
    match name {
        "set_grid" => {
            let p = if let Some(g) = a.0["groups"].as_array().filter(|g| !g.is_empty()) {
                let groups: Vec<usize> = g.iter().map(|x| x.as_f64().unwrap_or(1.0).max(1.0) as usize).collect();
                GridPreset::new(&groups, a.bool("columns").unwrap_or(false))
            } else {
                let rows = a.f64("rows").unwrap_or(1.0).max(1.0) as usize;
                let cols = a.f64("cols").unwrap_or(1.0).max(1.0) as usize;
                GridPreset::custom(rows, cols)
            };
            if p.count() > MAX_CELLS {
                return Err(format!("Up to {MAX_CELLS} charts"));
            }
            ctx.changes.insert("grid".into(), json!({"preset": p.to_json()}));
            Ok(json!({"grid": p.name(), "charts": p.count(), "preset": p.to_json()}))
        }
        "select_chart" => {
            let n = a.f64("chart").ok_or("Give chart (a number from 1)")? as usize;
            if n < 1 || n > cur.count() {
                return Err(format!("No chart {n}; the window has {}", cur.count()));
            }
            ctx.changes.insert("grid".into(), json!({"select": n - 1}));
            Ok(json!({"grid": cur.name(), "charts": cur.count(), "active": n}))
        }
        "set_chart_sync" => {
            let mut y = grid["sync"].clone();
            if !y.is_object() {
                y = json!({"symbol": false, "interval": false, "crosshair": true, "time": false});
            }
            for (k, key) in [("symbol", "symbol"), ("timeframe", "interval"), ("crosshair", "crosshair"), ("time", "time")] {
                if let Some(b) = a.bool(k) {
                    y[key] = json!(b);
                }
            }
            ctx.changes.insert("grid".into(), json!({"sync": y.clone()}));
            Ok(json!({"grid": cur.name(), "sync": y}))
        }
        _ => Err(format!("Unknown command {name}")),
    }
}
