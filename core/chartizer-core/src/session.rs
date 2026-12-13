//! One chart as the apps show it (Store.swift's chart state): symbol, timeframe, the shipped moving averages, the
//! user's indicators, and the OHLC legend. Shared by the Linux, Windows and Android shells so they behave alike.

use crate::chart::{moving_average, Chart, Pane, SeriesLine};
use crate::format::{fmt, fmt_change};
use crate::indicators::{MaKind, PriceSource, StudyKind};
use crate::records::{MovingAverage, StudyRecord};
use crate::drawings::{index_of, time_at_index, ChartPoint, Drawing, DrawingTool};
use crate::watchlist::new_id;
use serde_json::{json, Value};
use crate::symbols::{crypto_product, display};
use crate::theme::{self, is_close_only, ChartType};
use crate::{Bar, Interval};

/// Defaults.swift: symbol, timeframe, themes and the moving averages.
pub mod defaults {
    use super::*;
    pub const SYMBOL: &str = "SPY";
    pub const INTERVAL: Interval = Interval::W1;
    pub const LIGHT_THEME: &str = "paper";
    pub const DARK_THEME: &str = "paper-dark";
    pub const RIGHT_MARGIN: f64 = 6.0;
    pub const VISIBLE_BARS: f64 = 150.0;
    pub const EXTENDED_HOURS: bool = true;
    pub const MOVING_AVERAGES: [(MaKind, usize, &str); 8] = [
        (MaKind::Ema, 20, "#7FE85A"),
        (MaKind::Ema, 50, "#EE8E3C"),
        (MaKind::Ema, 100, "#80EFF2"),
        (MaKind::Ema, 200, "#8E8E8E"),
        (MaKind::Sma, 20, "#3A8A26"),
        (MaKind::Sma, 50, "#DD3333"),
        (MaKind::Sma, 100, "#14147F"),
        (MaKind::Sma, 200, "#111111"),
    ];
}

/// Timeframes offered in the shells' pickers.
pub const PICKER_INTERVALS: [Interval; 12] = [
    Interval::M1,
    Interval::M5,
    Interval::M15,
    Interval::M30,
    Interval::H1,
    Interval::H4,
    Interval::D1,
    Interval::W1,
    Interval::Mo1,
    Interval::Mo3,
    Interval::Mo6,
    Interval::Mo12,
];

/// Indicators the shells can add (the volume profiles and net dollar volume need data these shells don't load yet).
pub fn pickable_studies() -> impl Iterator<Item = StudyKind> {
    StudyKind::ALL.iter().copied().filter(|k| !matches!(k, StudyKind::VpVisible | StudyKind::VpFixed | StudyKind::NetVolume))
}

pub struct Session {
    pub chart: Chart,
    pub symbol: String,
    pub interval: Interval,
    pub studies: Vec<StudyRecord>,
    pub averages: Vec<MovingAverage>,
    /// Last size rendered, for hit testing and pane heights.
    pub size: (f64, f64),
    /// Drawings by symbol (Store.drawings); the chart holds the current symbol's.
    pub drawings: std::collections::BTreeMap<String, Vec<Drawing>>,
    drawings_symbol: String,
    drag: Option<DrawingDrag>,
    /// Symbols (or formulas) drawn against the chart (Store.compareSymbols), and their bars at `compare_interval`.
    pub compare_symbols: Vec<String>,
    pub compare_bars: std::collections::HashMap<String, Vec<Bar>>,
    compare_interval: Option<Interval>,
    /// The % scale was switched on by the first compare (and goes off with the last).
    percent_from_compare: bool,
    /// Earnings and dividends of `events_symbol` (Store.events), and its next earnings date.
    pub events: Vec<crate::events::ChartEvent>,
    pub events_symbol: String,
    /// The Settings window's choices (appearance, themes, time zone, right margin, extended hours, …).
    pub prefs: crate::prefs::Prefs,
    /// The system's light / dark mode, as the shell last reported it.
    pub system_dark: bool,
}

/// Compare line colors, in order (ChartView.swift compareColors).
pub const COMPARE_COLORS: [&str; 6] = crate::theme::palette::COMPARES;

/// A drawing being dragged: one of its points (a handle) or all of them (the body).
#[derive(Clone, Debug)]
struct DrawingDrag {
    id: String,
    handle: Option<usize>,
    start: ChartPoint,
    original: Drawing,
}

impl Default for Session {
    fn default() -> Self {
        Session::new(false)
    }
}

impl Session {
    pub fn new(dark: bool) -> Session {
        let mut chart = Chart::new(theme::named(if dark { defaults::DARK_THEME } else { defaults::LIGHT_THEME }).clone());
        chart.visible_count = defaults::VISIBLE_BARS;
        chart.right_offset = -defaults::RIGHT_MARGIN;
        Session {
            chart,
            symbol: defaults::SYMBOL.into(),
            interval: defaults::INTERVAL,
            studies: vec![],
            averages: MovingAverage::defaults(|_| new_id()),
            size: (1000.0, 700.0),
            drawings: Default::default(),
            drawings_symbol: String::new(),
            drag: None,
            compare_symbols: vec![],
            compare_bars: Default::default(),
            compare_interval: None,
            percent_from_compare: false,
            events: vec![],
            events_symbol: String::new(),
            prefs: Default::default(),
            system_dark: dark,
        }
    }

    /// The system's mode changed (or is first reported): the chart takes the theme the appearance setting picks.
    pub fn set_dark(&mut self, dark: bool) {
        self.system_dark = dark;
        self.apply_theme();
    }

    /// Whether the app shows dark (appearance setting over the system's mode).
    pub fn is_dark(&self) -> bool {
        self.prefs.is_dark(self.system_dark)
    }

    fn apply_theme(&mut self) {
        // A custom theme that was deleted (here, elsewhere or by sync) falls back to Paper's variant.
        if theme::custom_loaded() {
            if theme::lookup(&self.prefs.light_theme).is_none() {
                self.prefs.light_theme = defaults::LIGHT_THEME.into();
            }
            if theme::lookup(&self.prefs.dark_theme).is_none() {
                self.prefs.dark_theme = defaults::DARK_THEME.into();
            }
        }
        let fallback = if self.is_dark() { defaults::DARK_THEME } else { defaults::LIGHT_THEME };
        self.chart.theme = theme::lookup(self.prefs.theme_id(self.system_dark)).unwrap_or_else(|| theme::named(fallback).clone());
    }

    /// The chart's time zone for the current symbol.
    fn apply_time_zone(&mut self) {
        self.chart.tz = crate::timezones::zone(&self.prefs.time_zone, &self.symbol);
    }

    /// Applies a prefs object (the keys present); the shells save `prefs_json` to prefs.json.
    pub fn apply_prefs(&mut self, v: &Value) {
        let margin = self.prefs.right_margin;
        self.prefs.apply(v);
        self.apply_theme();
        self.apply_time_zone();
        if self.prefs.right_margin != margin && self.chart.right_offset == -(margin as f64) {
            self.chart.right_offset = -(self.prefs.right_margin as f64);
        }
    }

    fn prefs_view(&self) -> Value {
        let mut p = self.prefs.to_json();
        p["dark"] = json!(self.is_dark());
        p["timeZoneTitle"] = json!(crate::timezones::title(&self.prefs.time_zone, &self.symbol));
        p
    }

    /// The pickers' choices: theme families, and time zones (Exchange, UTC, Local, recent ones, then all or a search).
    fn choices(&self, v: &Value) -> Value {
        use crate::timezones as tz;
        let fams: Vec<Value> = theme::all_families_json();
        let themes: Vec<Value> = theme::all_themes().iter().map(|t| json!({"id": t.id, "name": t.name, "dark": t.dark, "background": t.background, "up": t.up_body, "down": t.down_body, "line": t.line, "custom": t.id.starts_with(theme::CUSTOM_PREFIX)})).collect();
        let q = v["query"].as_str().unwrap_or("");
        let mut zones: Vec<Value> = vec![];
        if q.is_empty() {
            for s in [tz::EXCHANGE, tz::UTC, tz::LOCAL].iter().map(|s| s.to_string()).chain(self.prefs.time_zone_recents.iter().cloned()) {
                zones.push(json!({"id": s, "title": tz::title(&s, &self.symbol), "recent": ![tz::EXCHANGE, tz::UTC, tz::LOCAL].contains(&s.as_str())}));
            }
        }
        for id in tz::search(q) {
            zones.push(json!({"id": id, "title": tz::title(&id, &self.symbol)}));
        }
        json!({"families": fams, "themes": themes, "timeZones": zones, "appearances": [["system", "Match system"], ["light", "Always light"], ["dark", "Always dark"]]})
    }

    pub fn set_type(&mut self, t: ChartType) {
        self.chart.style.kind = t;
    }

    /// New bars for the current symbol and timeframe: the view goes back to the latest bar.
    /// Keeps the chart's drawings in step with the symbol shown (called before anything that reads them).
    pub fn sync_drawings(&mut self) {
        if self.drawings_symbol == self.symbol {
            return;
        }
        let old = std::mem::take(&mut self.chart.drawings);
        if !self.drawings_symbol.is_empty() {
            if old.is_empty() {
                self.drawings.remove(&self.drawings_symbol);
            } else {
                self.drawings.insert(self.drawings_symbol.clone(), old);
            }
        }
        self.chart.drawings = self.drawings.get(&self.symbol).cloned().unwrap_or_default();
        self.chart.selected = None;
        self.chart.pending.clear();
        self.drag = None;
        self.drawings_symbol = self.symbol.clone();
    }

    /// Writes the chart's drawings back into the by-symbol map.
    fn store_drawings(&mut self) {
        if self.chart.drawings.is_empty() {
            self.drawings.remove(&self.symbol);
        } else {
            self.drawings.insert(self.symbol.clone(), self.chart.drawings.clone());
        }
    }

    fn frame(&self) -> Option<crate::chart::Frame> {
        self.chart.frame(self.chart.plot_rect(self.size.0, self.size.1))
    }

    /// A click or tap at (x, y): places a point of the tool being drawn, else selects the drawing there (or clears
    /// the selection). `touch` widens the hit area.
    pub fn tap(&mut self, x: f64, y: f64, touch: bool) -> Value {
        self.sync_drawings();
        let Some(f) = self.frame() else { return json!({"consumed": false}) };
        if let Some(tool) = self.chart.active_tool {
            if !f.plot.contains(x, y) {
                return json!({"consumed": false});
            }
            let p = self.chart.chart_point(x, y, &f);
            self.chart.pending.push(p);
            if self.chart.pending.len() >= tool.clicks() {
                let d = Drawing::placed(tool, &self.chart.pending);
                self.chart.selected = Some(d.id.clone());
                self.chart.drawings.push(d);
                self.chart.pending.clear();
                self.chart.active_tool = None;
                self.store_drawings();
                return json!({"consumed": true, "placed": true, "selected": self.chart.selected});
            }
            return json!({"consumed": true, "pending": self.chart.pending.len()});
        }
        let hit = self.chart.hit_drawing(x, y, &f, if touch { 28.0 } else { 10.0 });
        self.chart.selected = hit.map(|i| self.chart.drawings[i].id.clone());
        json!({"consumed": hit.is_some(), "selected": self.chart.selected})
    }

    /// Starts dragging a handle of the selected drawing, or its body; false when (x, y) is on neither, so the
    /// shell pans instead.
    pub fn drag_begin(&mut self, x: f64, y: f64, touch: bool) -> bool {
        self.sync_drawings();
        let Some(f) = self.frame() else { return false };
        let Some(id) = self.chart.selected.clone() else { return false };
        let Some(d) = self.chart.drawings.iter().find(|d| d.id == id).cloned() else { return false };
        let reach = if touch { 22.0 } else { 8.0 };
        let handle = self.chart.handles(&d, &f).iter().position(|h| (h.0 - x).hypot(h.1 - y) <= reach);
        let on_body = self.chart.hit_drawing(x, y, &f, if touch { 28.0 } else { 10.0 }).map(|i| self.chart.drawings[i].id == id).unwrap_or(false);
        if handle.is_none() && !on_body {
            return false;
        }
        let start = ChartPoint { time: time_at_index(&self.chart.bars, f.f_index(x)), price: f.price_at(y) };
        self.drag = Some(DrawingDrag { id, handle, start, original: d });
        true
    }

    pub fn drag_to(&mut self, x: f64, y: f64) {
        let (Some(dr), Some(f)) = (self.drag.clone(), self.frame()) else { return };
        let Some(i) = self.chart.drawings.iter().position(|d| d.id == dr.id) else { return };
        let mut d = dr.original.clone();
        match dr.handle {
            Some(h) => {
                let p = self.chart.chart_point(x, y, &f);
                match h {
                    0 => d.a = p,
                    1 => d.b = p,
                    _ => d.c = Some(p),
                }
                // One-point tools keep both points together.
                if d.tool.clicks() == 1 {
                    d.b = d.a;
                }
            }
            None => {
                let bars = &self.chart.bars;
                let di = (f.f_index(x) - index_of(bars, dr.start.time)).round();
                let dp = f.price_at(y) - dr.start.price;
                let shift = |p: ChartPoint| ChartPoint { time: time_at_index(bars, index_of(bars, p.time) + di), price: p.price + dp };
                d.a = shift(d.a);
                d.b = shift(d.b);
                d.c = d.c.map(shift);
            }
        }
        self.chart.drawings[i] = d;
    }

    pub fn drag_end(&mut self) {
        if self.drag.take().is_some() {
            self.store_drawings();
        }
    }

    pub fn set_bars(&mut self, bars: Vec<Bar>) {
        self.sync_drawings();
        if self.compare_interval != Some(self.interval) {
            self.compare_bars.clear();
            self.compare_interval = Some(self.interval);
        }
        self.apply_time_zone();
        if self.events_symbol != self.symbol {
            self.events.clear();
            self.chart.next_earnings = None;
        }
        self.chart.close_only = is_close_only(&bars, crypto_product(&self.symbol).is_some());
        self.chart.bars = bars;
        self.chart.interval = self.interval;
        self.reset_view();
        self.recompute();
    }

    pub fn reset_view(&mut self) {
        self.chart.visible_count = defaults::VISIBLE_BARS;
        self.chart.right_offset = -(self.prefs.right_margin as f64);
        self.chart.manual_range = None;
    }

    pub fn toggle_study(&mut self, kind: StudyKind, on: bool) {
        if on {
            if !self.studies.iter().any(|s| s.study.kind == kind) {
                self.studies.push(StudyRecord::new(kind, new_id()));
            }
        } else {
            self.studies.retain(|s| s.study.kind != kind);
        }
        self.recompute();
    }

    /// Indicators by short name ("BB,RSI,MACD"), replacing the current ones.
    pub fn set_studies(&mut self, shorts: &str) {
        self.studies = shorts
            .split(',')
            .filter_map(|k| StudyKind::ALL.iter().find(|x| x.short().eq_ignore_ascii_case(k.trim())))
            .map(|k| StudyRecord::new(*k, new_id()))
            .collect();
        self.recompute();
    }

    /// Adds an indicator (several of a kind are allowed, as in the Mac app); returns its id.
    pub fn add_study(&mut self, kind: StudyKind) -> String {
        let r = StudyRecord::new(kind, new_id());
        let id = r.id.clone();
        self.studies.push(r);
        self.recompute();
        id
    }

    pub fn remove_study(&mut self, id: &str) {
        self.studies.retain(|s| s.id != id);
        self.recompute();
    }

    /// Settings sheet changes for one indicator (see `StudyRecord::update`); `{"reset":true}` goes back to defaults.
    pub fn update_study(&mut self, id: &str, v: &Value) {
        if let Some(r) = self.studies.iter_mut().find(|s| s.id == id) {
            if v.get("reset").and_then(Value::as_bool) == Some(true) {
                r.reset();
            } else {
                r.update(v);
            }
        }
        self.recompute();
    }

    /// The indicators on the chart, described for settings sheets.
    pub fn studies_json(&self) -> Value {
        let intraday = self.interval.is_intraday();
        let sample: Vec<Bar>;
        let bars = if self.chart.bars.len() >= 50 {
            &self.chart.bars[..]
        } else {
            sample = demo_bars(120, 1, self.interval);
            &sample[..]
        };
        Value::Array(self.studies.iter().map(|s| s.describe(bars, intraday)).collect())
    }

    /// Moving averages, in the Swift app's shape.
    pub fn averages_json(&self) -> Value {
        Value::Array(self.averages.iter().map(MovingAverage::to_json).collect())
    }

    /// Replaces the moving averages (an editor's whole list); invalid entries are skipped, missing ids are made.
    pub fn set_averages(&mut self, v: &Value) {
        if let Some(a) = v.as_array() {
            self.averages = a
                .iter()
                .filter_map(MovingAverage::from_json)
                .filter(|m| (1..=2000).contains(&m.length))
                .map(|mut m| {
                    if m.id.is_empty() {
                        m.id = new_id();
                    }
                    m
                })
                .collect();
            self.recompute();
        }
    }

    pub fn reset_averages(&mut self) {
        self.averages = MovingAverage::defaults(|_| new_id());
        self.recompute();
    }

    /// One command from a shell, as JSON `{"cmd": …, …}`; returns the JSON answer (`{"error": …}` when unknown).
    /// Commands: studies, addStudy {kind}, removeStudy {id}, updateStudy {id, params?, color?, source?, reset?},
    /// averages, setAverages {averages}, resetAverages, maKinds, settings, applySettings {settings}, hoverTime,
    /// syncTime {time}.
    pub fn command(&mut self, v: &Value) -> Value {
        let id = v.get("id").and_then(Value::as_str).unwrap_or_default();
        match v.get("cmd").and_then(Value::as_str).unwrap_or_default() {
            "studies" => self.studies_json(),
            "addStudy" => match v.get("kind").and_then(Value::as_str).and_then(|k| {
                StudyKind::from_name(k).or_else(|| StudyKind::ALL.iter().copied().find(|x| x.short().eq_ignore_ascii_case(k)))
            }) {
                Some(k) => json!({"id": self.add_study(k)}),
                None => json!({"error": "unknown indicator"}),
            },
            "removeStudy" => {
                self.remove_study(id);
                self.studies_json()
            }
            "updateStudy" => {
                self.update_study(id, v);
                self.studies_json()
            }
            "averages" => self.averages_json(),
            "setAverages" => {
                self.set_averages(v.get("averages").unwrap_or(&Value::Null));
                self.averages_json()
            }
            "resetAverages" => {
                self.reset_averages();
                self.averages_json()
            }
            // Grid crosshair sync: the time under this chart's crosshair (at its last rendered size), and another
            // chart's time to show as a vertical line here (null clears it).
            "hoverTime" => json!({"time": self.chart.hover_time(self.size.0, self.size.1)}),
            "syncTime" => {
                self.chart.sync_time = v.get("time").and_then(Value::as_f64);
                json!({"x": self.chart.sync_time.and_then(|t| self.chart.time_x(t, self.size.0, self.size.1))})
            }
            "maKinds" => json!(MaKind::ALL.iter().map(|k| k.name()).collect::<Vec<_>>()),
            "tools" => json!(DrawingTool::ALL
                .iter()
                .enumerate()
                .map(|(i, t)| json!({"name": t.name(), "clicks": t.clicks(), "favorite": i < DrawingTool::FAVORITES, "icon": crate::drawings::icon_path(&t.icon())}))
                .collect::<Vec<_>>()),
            "icons" => json!({"magnet": crate::drawings::icon_path(&crate::drawings::magnet_icon())}),
            "drawState" => {
                self.sync_drawings();
                json!({
                    "tool": self.chart.active_tool.map(|t| t.name()),
                    "pending": self.chart.pending.len(),
                    "magnet": self.chart.magnet,
                    "selected": self.chart.selected,
                    "count": self.chart.drawings.len(),
                    "color": self.chart.selected.as_ref().and_then(|s| self.chart.drawings.iter().find(|d| &d.id == s)).map(|d| d.color.clone()),
                })
            }
            "setTool" => {
                self.sync_drawings();
                self.chart.active_tool = v.get("tool").and_then(Value::as_str).and_then(DrawingTool::from_name);
                self.chart.pending.clear();
                self.chart.selected = None;
                json!({"tool": self.chart.active_tool.map(|t| t.name())})
            }
            "magnet" => {
                if let Some(on) = v.get("on").and_then(Value::as_bool) {
                    self.chart.magnet = on;
                }
                json!({"magnet": self.chart.magnet})
            }
            "tap" => {
                let (x, y) = (v["x"].as_f64().unwrap_or(-1.0), v["y"].as_f64().unwrap_or(-1.0));
                self.tap(x, y, v["touch"].as_bool().unwrap_or(false))
            }
            "dragBegin" => json!({"dragging": self.drag_begin(v["x"].as_f64().unwrap_or(-1.0), v["y"].as_f64().unwrap_or(-1.0), v["touch"].as_bool().unwrap_or(false))}),
            "dragTo" => {
                self.drag_to(v["x"].as_f64().unwrap_or(0.0), v["y"].as_f64().unwrap_or(0.0));
                json!({})
            }
            "dragEnd" => {
                self.drag_end();
                json!({})
            }
            "deleteSelected" => {
                self.sync_drawings();
                if let Some(sel) = self.chart.selected.take() {
                    self.chart.drawings.retain(|d| d.id != sel);
                    self.store_drawings();
                }
                json!({"count": self.chart.drawings.len()})
            }
            "clearDrawings" => {
                self.sync_drawings();
                self.chart.drawings.clear();
                self.chart.selected = None;
                self.store_drawings();
                json!({"count": 0})
            }
            "setDrawingColor" => {
                self.sync_drawings();
                if let (Some(sel), Some(c)) = (self.chart.selected.clone(), v.get("color").and_then(Value::as_str)) {
                    if let Some(d) = self.chart.drawings.iter_mut().find(|d| d.id == sel) {
                        d.color = c.to_string();
                    }
                    self.store_drawings();
                }
                json!({})
            }
            // Debug hook for screenshots: one of each favorite tool, placed by position on the current chart, the
            // trend line selected.
            "demoDrawings" => {
                let (w, h) = self.size;
                let at = |fx: f64, fy: f64| (fx * (w - 70.0), fy * (h - 30.0));
                let plan: [(DrawingTool, &[(f64, f64)]); 7] = [
                    (DrawingTool::TrendLine, &[(0.08, 0.70), (0.33, 0.45)]),
                    (DrawingTool::ParallelChannel, &[(0.38, 0.58), (0.62, 0.42), (0.62, 0.52)]),
                    (DrawingTool::PriceRange, &[(0.66, 0.60), (0.80, 0.40)]),
                    (DrawingTool::LongPosition, &[(0.83, 0.50), (0.90, 0.40)]),
                    (DrawingTool::FibRetracement, &[(0.12, 0.20), (0.30, 0.34)]),
                    (DrawingTool::HorizontalRay, &[(0.50, 0.26)]),
                    (DrawingTool::Rectangle, &[(0.43, 0.70), (0.54, 0.80)]),
                ];
                for (tool, pts) in plan {
                    self.chart.active_tool = Some(tool);
                    self.chart.pending.clear();
                    for (fx, fy) in pts {
                        let (x, y) = at(*fx, *fy);
                        self.tap(x, y, false);
                    }
                }
                let (x, y) = at(0.205, 0.575);
                self.tap(x, y, false);
                json!({"count": self.chart.drawings.len()})
            }
            "prefs" => self.prefs_view(),
            "applyPrefs" => {
                self.apply_prefs(&v["prefs"]);
                if let Some(z) = v["prefs"]["chart.timeZone"].as_str() {
                    self.prefs.time_zone_recents = crate::timezones::note_recent(&self.prefs.time_zone_recents, z);
                }
                self.prefs_view()
            }
            // Everything in the Settings window back to the shipped defaults (the SEC contact is kept, as on the Mac it
            // lives with the data sources).
            "resetPrefs" => {
                let contact = std::mem::take(&mut self.prefs.sec_contact);
                self.prefs = crate::prefs::Prefs { sec_contact: contact, ..Default::default() };
                self.apply_theme();
                self.apply_time_zone();
                self.reset_view();
                self.prefs_view()
            }
            "choices" => self.choices(v),
            "events" => self.events_json(),
            "setEvents" => {
                let evs = v["events"].as_array().map(|a| a.iter().filter_map(crate::events::ChartEvent::from_json).collect()).unwrap_or_default();
                let sym = v["symbol"].as_str().map(str::to_string).unwrap_or_else(|| self.symbol.clone());
                self.set_events(&sym, evs, v["nextEarnings"].as_f64());
                self.events_json()
            }
            // Every bubble on screen, left to right.
            "eventSpots" => {
                let (w, h) = self.size;
                let plot = self.chart.plot_rect(w, h);
                let spots = self.chart.frame(plot).map(|f| self.chart.marker_spots(&f, plot)).unwrap_or_default();
                Value::Array(spots.iter().map(|s| s.to_json()).collect())
            }
            // The bubble at a point (for its card), or null.
            "eventAt" => {
                let (w, h) = self.size;
                self.chart
                    .marker_at(v["x"].as_f64().unwrap_or(-1.0), v["y"].as_f64().unwrap_or(-1.0), w, h, v["touch"].as_bool().unwrap_or(false))
                    .map(|s| s.to_json())
                    .unwrap_or(Value::Null)
            }
            // Quarterly earnings (beats and misses) and dividends on the loaded bars, for offline screenshots.
            "demoEvents" => {
                let b = &self.chart.bars;
                let mut evs = vec![];
                if let (Some(first), Some(last)) = (b.first(), b.last()) {
                    let q = 91.0 * 86_400.0;
                    let mut t = first.time + 20.0 * 86_400.0;
                    let mut k = 0;
                    while t <= last.time {
                        evs.push(crate::events::ChartEvent { time: t, kind: crate::events::EventKind::Earnings, value: Some(1.0 + k as f64 * 0.05), estimate: Some(if k % 3 == 2 { 1.2 + k as f64 * 0.05 } else { 0.95 + k as f64 * 0.05 }) });
                        evs.push(crate::events::ChartEvent { time: t + 35.0 * 86_400.0, kind: crate::events::EventKind::Dividend, value: Some(0.24), estimate: None });
                        t += q;
                        k += 1;
                    }
                    let next = last.time + 20.0 * 86_400.0;
                    let sym = self.symbol.clone();
                    self.set_events(&sym, evs, Some(next));
                }
                self.events_json()
            }
            "compares" => self.compares_json(),
            "addCompare" => {
                let ok = self.add_compare(v["symbol"].as_str().unwrap_or(""));
                let mut r = self.compares_json();
                r["added"] = json!(ok);
                r
            }
            "removeCompare" => {
                self.remove_compare(v["symbol"].as_str().unwrap_or(""));
                self.compares_json()
            }
            "clearCompares" => {
                for s in self.compare_symbols.clone() {
                    self.remove_compare(&s);
                }
                self.compares_json()
            }
            "drawings" => {
                self.sync_drawings();
                Value::Array(self.chart.drawings.iter().map(Drawing::to_json).collect())
            }
            "settings" => self.settings_json(),
            "layout" => self.capture_layout(v["name"].as_str().unwrap_or(""), v["includeSymbol"].as_bool().unwrap_or(false)),
            "applyLayout" => {
                self.apply_layout(&v["layout"]);
                json!({"symbol": self.symbol, "interval": self.interval.name()})
            }
            "applySettings" => {
                self.apply_settings(v.get("settings").unwrap_or(&Value::Null));
                self.settings_json()
            }
            other => json!({"error": format!("unknown command {other}")}),
        }
    }

    /// This chart's setup as a Swift ChartLayout (Store.captureLayout), with a fresh id; symbol and compares only
    /// when `include_symbol`.
    pub fn capture_layout(&self, name: &str, include_symbol: bool) -> Value {
        let o = self.chart.options;
        let mut l = json!({
            "id": new_id(),
            "name": name,
            "interval": self.interval.name(),
            "chartStyle": serde_json::to_value(&self.chart.style).unwrap_or(Value::Null),
            "studies": self.studies.iter().map(StudyRecord::to_json).collect::<Vec<_>>(),
            "movingAverages": self.averages_json(),
            "hidden": [],
            "logScale": o.log,
            "percentScale": o.percent,
            "inverted": o.inverted,
            "autoScale": o.auto_scale,
            "extendedHours": self.prefs.extended_hours,
        });
        if include_symbol {
            l["symbol"] = json!(self.symbol);
            l["compares"] = json!(self.compare_symbols);
        }
        l
    }

    /// Applies a saved ChartLayout's setup (Store.applyLayout); the shell reloads bars when the symbol or timeframe
    /// changed. The grid part is the shell's.
    pub fn apply_layout(&mut self, l: &Value) {
        if let Some(i) = l["interval"].as_str().and_then(Interval::from_name) {
            self.interval = i;
        }
        if l["chartStyle"].is_object() {
            self.chart.style = crate::theme::ChartStyle::from_value(&l["chartStyle"]);
        }
        let mut settings = json!({});
        for k in ["studies", "movingAverages"] {
            if l[k].is_array() {
                settings[k] = l[k].clone();
            }
        }
        if let Some(c) = l["compares"].as_array() {
            settings["compareSymbols"] = json!(c);
        }
        self.apply_settings(&settings);
        let b = |k: &str, d: bool| l[k].as_bool().unwrap_or(d);
        let o = &mut self.chart.options;
        o.log = b("logScale", o.log);
        o.percent = b("percentScale", o.percent);
        o.inverted = b("inverted", o.inverted);
        o.auto_scale = b("autoScale", o.auto_scale);
        if let Some(s) = l["symbol"].as_str() {
            self.symbol = s.to_string();
        }
        self.recompute();
    }

    /// What the shells save: `{"studies": […], "movingAverages": […]}` in the Swift app's shapes.
    pub fn settings_json(&self) -> Value {
        let mut drawings = self.drawings.clone();
        if !self.drawings_symbol.is_empty() {
            if self.chart.drawings.is_empty() {
                drawings.remove(&self.drawings_symbol);
            } else {
                drawings.insert(self.drawings_symbol.clone(), self.chart.drawings.clone());
            }
        }
        json!({
            "studies": self.studies.iter().map(StudyRecord::to_json).collect::<Vec<_>>(),
            "movingAverages": self.averages_json(),
            "drawings": drawings.iter().map(|(k, v)| (k.clone(), Value::Array(v.iter().map(Drawing::to_json).collect()))).collect::<serde_json::Map<_, _>>(),
            "magnet": self.chart.magnet,
            "compareSymbols": self.compare_symbols,
        })
    }

    pub fn apply_settings(&mut self, v: &Value) {
        if let Some(a) = v.get("studies").and_then(Value::as_array) {
            self.studies = a.iter().filter_map(StudyRecord::from_json).collect();
            for s in &mut self.studies {
                if s.id.is_empty() {
                    s.id = new_id();
                }
            }
        }
        if let Some(m) = v.get("movingAverages") {
            self.set_averages(m);
        }
        if let Some(d) = v.get("drawings").and_then(Value::as_object) {
            self.drawings = d
                .iter()
                .map(|(k, a)| (k.clone(), a.as_array().map(|a| a.iter().filter_map(Drawing::from_json).collect()).unwrap_or_default()))
                .filter(|(_, v): &(String, Vec<Drawing>)| !v.is_empty())
                .collect();
            self.drawings_symbol.clear();
            self.chart.drawings.clear();
            self.sync_drawings();
        }
        if let Some(m) = v.get("magnet").and_then(Value::as_bool) {
            self.chart.magnet = m;
        }
        if let Some(a) = v.get("compareSymbols").and_then(Value::as_array) {
            let syms: Vec<String> = a.iter().filter_map(|s| s.as_str().map(str::to_uppercase)).collect();
            self.compare_bars.retain(|k, _| syms.contains(k));
            self.compare_symbols = syms;
        }
        self.recompute();
    }

    /// Moving averages and indicators on the current bars.
    /// Adds a compare symbol or formula; false when it is empty, the chart's own symbol or already there. The first
    /// compare switches the price scale to % (as on the Mac).
    pub fn add_compare(&mut self, sym: &str) -> bool {
        let sym = sym.trim().to_uppercase();
        if sym.is_empty() || sym == self.symbol || self.compare_symbols.contains(&sym) {
            return false;
        }
        self.compare_symbols.push(sym);
        if !self.chart.options.percent {
            self.chart.options.percent = true;
            self.percent_from_compare = true;
        }
        self.recompute();
        true
    }

    pub fn remove_compare(&mut self, sym: &str) {
        self.compare_symbols.retain(|s| s != sym);
        self.compare_bars.remove(sym);
        if self.compare_symbols.is_empty() && self.percent_from_compare {
            self.chart.options.percent = false;
            self.percent_from_compare = false;
        }
        self.recompute();
    }

    /// Sets the price scale; a choice of the person's own keeps % when the last compare goes.
    pub fn set_scale(&mut self, log: bool, percent: bool) {
        self.chart.options.log = log;
        if percent != self.chart.options.percent {
            self.percent_from_compare = false;
        }
        self.chart.options.percent = percent;
    }

    /// Compare symbols whose bars aren't loaded for this timeframe yet.
    pub fn missing_compares(&self) -> Vec<String> {
        self.compare_symbols.iter().filter(|s| !self.compare_bars.contains_key(*s)).cloned().collect()
    }

    pub fn set_compare_bars(&mut self, sym: &str, bars: Vec<Bar>) {
        if self.compare_symbols.iter().any(|s| s == sym) {
            self.compare_bars.insert(sym.to_string(), bars);
            self.recompute();
        }
    }

    fn compares_json(&self) -> Value {
        let n = self.chart.bars.len();
        json!({
            "compares": self.compare_symbols.iter().enumerate().map(|(k, s)| {
                let line = self.chart.compares.iter().find(|c| &c.name == s);
                // Change over the visible range, as the legend chip shows it.
                let change = line.and_then(|l| {
                    let start = n.saturating_sub(self.chart.visible_count.ceil() as usize);
                    let first = l.values.get(start..)?.iter().find(|v| !v.is_nan())?;
                    let last = l.values.iter().rev().find(|v| !v.is_nan())?;
                    Some((last / first - 1.0) * 100.0)
                });
                json!({"symbol": s, "display": display(s), "color": COMPARE_COLORS[k % COMPARE_COLORS.len()],
                       "loaded": self.compare_bars.contains_key(s), "change": change})
            }).collect::<Vec<_>>(),
            "percent": self.chart.options.percent,
            "log": self.chart.options.log,
            "missing": self.missing_compares(),
        })
    }

    /// The symbol's earnings and dividends, and its next earnings date, for the E / D markers.
    pub fn set_events(&mut self, symbol: &str, events: Vec<crate::events::ChartEvent>, next_earnings: Option<f64>) {
        self.events_symbol = symbol.to_string();
        self.events = events;
        self.chart.next_earnings = next_earnings;
        self.recompute();
    }

    fn events_json(&self) -> Value {
        json!({
            "symbol": self.events_symbol,
            "events": self.events.iter().map(|e| e.to_json()).collect::<Vec<_>>(),
            "nextEarnings": self.chart.next_earnings,
        })
    }

    pub fn recompute(&mut self) {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(f64::MAX);
        self.chart.event_index = crate::events::index_events(&self.chart.bars, &self.events, now.max(self.chart.bars.last().map(|b| b.time).unwrap_or(0.0)));
        let intraday = self.interval.is_intraday();
        self.chart.compares = self
            .compare_symbols
            .iter()
            .enumerate()
            .filter_map(|(k, s)| {
                let other = self.compare_bars.get(s)?;
                Some(SeriesLine {
                    name: s.clone(),
                    values: crate::chart::align_compare(&self.chart.bars, other, intraday),
                    color: COMPARE_COLORS[k % COMPARE_COLORS.len()].into(),
                    width: 1.5,
                    dashed: false,
                })
            })
            .collect();
        let bars = &self.chart.bars;
        self.chart.averages = self
            .averages
            .iter()
            .map(|m| SeriesLine {
                name: m.label(),
                values: moving_average(bars, m.kind, m.length, m.source.unwrap_or(PriceSource::Close), m.offset.unwrap_or(0)),
                color: m.color.clone(),
                width: m.width.unwrap_or(1.2),
                dashed: m.dashed.unwrap_or(false),
            })
            .collect();
        let old: Vec<f64> = self.chart.panes.iter().map(|p| p.height).collect();
        let mut overlays = vec![];
        let mut panes = vec![];
        let n_panes = self.studies.iter().filter(|s| !s.study.kind.overlay()).count();
        for r in &self.studies {
            let s = &r.study;
            let (out, precision, level_fill) = s.styled(s.compute(bars, intraday));
            if s.kind.overlay() {
                overlays.push(out);
            } else {
                let h = r.pane_height.or(old.get(panes.len()).copied()).unwrap_or_else(|| Chart::default_pane_height(self.size.1.max(400.0), n_panes));
                panes.push(Pane { out, color: s.color.clone(), height: h, scale: 1.0, precision, level_fill });
            }
        }
        self.chart.overlays = overlays;
        self.chart.panes = panes;
    }

    /// "SPY · W   O … H … L … C …  +1.23 (+0.45%)" for the bar under the pointer, else the latest.
    pub fn legend(&self) -> String {
        let b = &self.chart.bars;
        let head = format!("{}  ·  {}", display(&self.symbol), self.interval.name());
        if b.is_empty() {
            return head;
        }
        let i = self.chart.bar_at(self.chart.hover.map(|h| h.0), self.size.0, self.size.1).unwrap_or(b.len() - 1);
        let x = b[i];
        let prev = if i > 0 { b[i - 1].close } else { x.open };
        let ch = x.close - prev;
        let pc = if prev != 0.0 { ch / prev * 100.0 } else { 0.0 };
        format!(
            "{head}    O {}  H {}  L {}  C {}   {} ({:+.2}%)",
            fmt(x.open),
            fmt(x.high),
            fmt(x.low),
            fmt(x.close),
            fmt_change(ch, x.close),
            pc
        )
    }

    pub fn render(&mut self, w: f64, h: f64) -> Vec<crate::chart::Op> {
        self.sync_drawings();
        self.size = (w, h);
        self.chart.render(w, h)
    }
}

/// Generated bars (a seeded random walk) for offline demos and screenshots.
pub fn demo_bars(n: usize, seed: u64, interval: Interval) -> Vec<Bar> {
    let mut s = seed;
    let mut r = move || {
        s = s.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (s >> 11) as f64 / (1u64 << 53) as f64
    };
    let step = interval.minutes().map(|m| m as f64 * 60.0).unwrap_or(86_400.0);
    let t0 = 1_760_000_000.0 - n as f64 * step;
    let mut c = 100.0;
    (0..n)
        .map(|i| {
            let o = c * (1.0 + (r() - 0.5) * 0.004);
            c = f64::max(1.0, o * (1.0 + (r() - 0.48) * 0.03));
            let h = o.max(c) * (1.0 + r() * 0.01);
            let l = o.min(c) * (1.0 - r() * 0.01);
            Bar { time: t0 + i as f64 * step, open: o, high: h, low: l, close: c, volume: (1e6 * (0.5 + r())).round() }
        })
        .collect()
}

/// The draw list as compact JSON for the C ABI: `[{"k":"f","p":[…],"c":[r,g,b,a]}, …]`. Path codes: 0 x y move,
/// 1 x y line, 2 x y w h rect, 3 x y w h ellipse, 4 close. Kinds: f fill, s stroke (w width, d dash), g gradient
/// (t top, b bottom, y0, y1), t text (s string, x, y, a 0 left / 1 center, z size, B bold, m mono), c clip (r rect),
/// u unclip.
pub fn ops_json(ops: &[crate::chart::Op]) -> String {
    use crate::chart::{Anchor, Op, Rgba, Seg};
    use std::fmt::Write;
    fn n(out: &mut String, v: f64) {
        if v.is_finite() {
            let r = (v * 100.0).round() / 100.0;
            let _ = write!(out, "{r}");
        } else {
            out.push('0');
        }
    }
    fn c(out: &mut String, c: Rgba) {
        let _ = write!(out, "[{:.4},{:.4},{:.4},{:.4}]", c.r, c.g, c.b, c.a);
    }
    fn p(out: &mut String, segs: &[Seg]) {
        out.push('[');
        let mut first = true;
        let mut put = |out: &mut String, vals: &[f64]| {
            for v in vals {
                if !first {
                    out.push(',');
                }
                first = false;
                n(out, *v);
            }
        };
        for s in segs {
            match s {
                Seg::Move(x, y) => put(out, &[0.0, *x, *y]),
                Seg::Line(x, y) => put(out, &[1.0, *x, *y]),
                Seg::Rect(r) => put(out, &[2.0, r.x, r.y, r.w, r.h]),
                Seg::Ellipse(r) => put(out, &[3.0, r.x, r.y, r.w, r.h]),
                Seg::Close => put(out, &[4.0]),
            }
        }
        out.push(']');
    }
    let mut out = String::with_capacity(ops.len() * 64);
    out.push('[');
    for (i, op) in ops.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        match op {
            Op::Fill { path, color } => {
                out.push_str("{\"k\":\"f\",\"p\":");
                p(&mut out, path);
                out.push_str(",\"c\":");
                c(&mut out, *color);
            }
            Op::Stroke { path, color, width, dash } => {
                out.push_str("{\"k\":\"s\",\"p\":");
                p(&mut out, path);
                out.push_str(",\"c\":");
                c(&mut out, *color);
                out.push_str(",\"w\":");
                n(&mut out, *width);
                out.push_str(",\"d\":[");
                for (j, d) in dash.iter().enumerate() {
                    if j > 0 {
                        out.push(',');
                    }
                    n(&mut out, *d);
                }
                out.push(']');
            }
            Op::Gradient { path, top, bottom, y0, y1 } => {
                out.push_str("{\"k\":\"g\",\"p\":");
                p(&mut out, path);
                out.push_str(",\"t\":");
                c(&mut out, *top);
                out.push_str(",\"b\":");
                c(&mut out, *bottom);
                out.push_str(",\"y0\":");
                n(&mut out, *y0);
                out.push_str(",\"y1\":");
                n(&mut out, *y1);
            }
            Op::Text { text, x, y, anchor, size, bold, mono, color } => {
                out.push_str("{\"k\":\"t\",\"s\":");
                out.push_str(&serde_json::to_string(text).unwrap_or_default());
                out.push_str(",\"x\":");
                n(&mut out, *x);
                out.push_str(",\"y\":");
                n(&mut out, *y);
                let _ = write!(out, ",\"a\":{},\"z\":", if *anchor == Anchor::Center { 1 } else { 0 });
                n(&mut out, *size);
                let _ = write!(out, ",\"B\":{},\"m\":{},\"c\":", bold, mono);
                c(&mut out, *color);
            }
            Op::Clip(r) => {
                out.push_str("{\"k\":\"c\",\"r\":");
                p(&mut out, &[Seg::Rect(*r)]);
            }
            Op::Unclip => out.push_str("{\"k\":\"u\""),
        }
        out.push('}');
    }
    out.push(']');
    out
}

/// `ops_json` read back (for Rust shells that get a draw list through `cz_call`'s JSON). Unknown entries are skipped.
pub fn ops_from_str(s: &str) -> Vec<crate::chart::Op> {
    use crate::chart::{Anchor, Op, Rect, Rgba, Seg};
    let Ok(Value::Array(a)) = serde_json::from_str::<Value>(s) else {
        return vec![];
    };
    let f = |v: &Value| v.as_f64().unwrap_or(0.0);
    let col = |v: &Value| Rgba {
        r: f(&v[0]) as f32,
        g: f(&v[1]) as f32,
        b: f(&v[2]) as f32,
        a: f(&v[3]) as f32,
    };
    let path = |v: &Value| {
        let p: Vec<f64> = v
            .as_array()
            .map(|a| a.iter().map(f).collect())
            .unwrap_or_default();
        let mut out = vec![];
        let mut i = 0;
        while i < p.len() {
            let r = |j: usize| Rect {
                x: p[j],
                y: p[j + 1],
                w: p[j + 2],
                h: p[j + 3],
            };
            match p[i] as i64 {
                0 if i + 2 < p.len() => {
                    out.push(Seg::Move(p[i + 1], p[i + 2]));
                    i += 3
                }
                1 if i + 2 < p.len() => {
                    out.push(Seg::Line(p[i + 1], p[i + 2]));
                    i += 3
                }
                2 if i + 4 < p.len() => {
                    out.push(Seg::Rect(r(i + 1)));
                    i += 5
                }
                3 if i + 4 < p.len() => {
                    out.push(Seg::Ellipse(r(i + 1)));
                    i += 5
                }
                4 => {
                    out.push(Seg::Close);
                    i += 1
                }
                _ => break,
            }
        }
        out
    };
    a.iter()
        .filter_map(|o| {
            Some(match o["k"].as_str()? {
                "f" => Op::Fill {
                    path: path(&o["p"]),
                    color: col(&o["c"]),
                },
                "s" => Op::Stroke {
                    path: path(&o["p"]),
                    color: col(&o["c"]),
                    width: f(&o["w"]),
                    dash: o["d"]
                        .as_array()
                        .map(|d| d.iter().map(f).collect())
                        .unwrap_or_default(),
                },
                "g" => Op::Gradient {
                    path: path(&o["p"]),
                    top: col(&o["t"]),
                    bottom: col(&o["b"]),
                    y0: f(&o["y0"]),
                    y1: f(&o["y1"]),
                },
                "t" => Op::Text {
                    text: o["s"].as_str().unwrap_or("").to_string(),
                    x: f(&o["x"]),
                    y: f(&o["y"]),
                    anchor: if o["a"].as_i64() == Some(1) {
                        Anchor::Center
                    } else {
                        Anchor::Leading
                    },
                    size: f(&o["z"]),
                    bold: o["B"].as_bool().unwrap_or(o["B"].as_i64() == Some(1)),
                    mono: o["m"].as_bool().unwrap_or(o["m"].as_i64() == Some(1)),
                    color: col(&o["c"]),
                },
                "c" => match path(&o["r"]).first() {
                    Some(Seg::Rect(r)) => Op::Clip(*r),
                    _ => return None,
                },
                "u" => Op::Unclip,
                _ => return None,
            })
        })
        .collect()
}
