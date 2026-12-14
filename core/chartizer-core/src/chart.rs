//! The chart as a draw list (ChartView.swift): price series in every chart type, volume, moving averages, compare
//! lines, overlay indicators, indicator panes with their own scales, price and time axes, the last-price tag and the
//! crosshair. Each platform paints the list with its own 2D API (Core Graphics, Cairo, Direct2D, Android Canvas).
//!
//! Coordinates are points, origin top left. Text is placed by an anchor point; the painter measures it.

use crate::format::{fmt, nice_step, pane_label, pct};
use crate::indicators::{LineStyle, StudyOutput};
use crate::model::Interval;
use crate::ta::{max2, min2};
use crate::theme::{heikin_ashi, palette, ChartStyle, ChartTheme, ChartType, PriceScale};
use crate::Bar;
use chrono::{Datelike, TimeZone, Timelike, Utc};
use chrono_tz::Tz;

/// Width of the price axis on the right.
pub const AXIS_WIDTH: f64 = 76.0;
/// Height of the time axis at the bottom.
pub const TIME_AXIS_HEIGHT: f64 = 24.0;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rgba {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

impl Rgba {
    /// "#RRGGBB" or "#RGB" (gray for anything else), as Swift's `Color(hex:)`.
    pub fn hex(s: &str) -> Rgba {
        let mut h: String = s.trim_matches('#').to_string();
        if h.chars().count() == 3 {
            h = h.chars().flat_map(|c| [c, c]).collect();
        }
        let v = u64::from_str_radix(&h, 16).unwrap_or(0x888888);
        Rgba { r: ((v >> 16) & 0xFF) as f32 / 255.0, g: ((v >> 8) & 0xFF) as f32 / 255.0, b: (v & 0xFF) as f32 / 255.0, a: 1.0 }
    }
    pub fn opacity(self, a: f64) -> Rgba {
        Rgba { a: self.a * a as f32, ..self }
    }
    pub const WHITE: Rgba = Rgba { r: 1.0, g: 1.0, b: 1.0, a: 1.0 };
    pub const BLACK: Rgba = Rgba { r: 0.0, g: 0.0, b: 0.0, a: 1.0 };
    /// Light enough that black text reads better on it than white.
    pub fn is_light(self) -> bool {
        0.299 * self.r + 0.587 * self.g + 0.114 * self.b > 0.62
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rect {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Rect {
    pub fn max_x(&self) -> f64 {
        self.x + self.w
    }
    pub fn max_y(&self) -> f64 {
        self.y + self.h
    }
    pub fn contains(&self, x: f64, y: f64) -> bool {
        x >= self.x && x <= self.max_x() && y >= self.y && y <= self.max_y()
    }
}

#[derive(Clone, Debug, PartialEq)]
pub enum Seg {
    Move(f64, f64),
    Line(f64, f64),
    Rect(Rect),
    Ellipse(Rect),
    Close,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Anchor {
    /// The point is the text's left edge, vertically centred.
    Leading,
    /// The point is the text's centre.
    Center,
}

#[derive(Clone, Debug, PartialEq)]
pub enum Op {
    Fill { path: Vec<Seg>, color: Rgba },
    Stroke { path: Vec<Seg>, color: Rgba, width: f64, dash: Vec<f64> },
    /// A vertical gradient from `top` at y0 to `bottom` at y1.
    Gradient { path: Vec<Seg>, top: Rgba, bottom: Rgba, y0: f64, y1: f64 },
    Text { text: String, x: f64, y: f64, anchor: Anchor, size: f64, bold: bool, mono: bool, color: Rgba },
    /// Clip what follows to a rectangle, until the matching `Unclip`.
    Clip(Rect),
    Unclip,
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ChartOptions {
    pub log: bool,
    pub inverted: bool,
    pub percent: bool,
    pub auto_scale: bool,
}

/// A moving average or compare line already computed on the chart's bars.
#[derive(Clone, Debug, PartialEq)]
pub struct SeriesLine {
    pub name: String,
    pub values: Vec<f64>,
    pub color: String,
    pub width: f64,
    pub dashed: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Pane {
    pub out: StudyOutput,
    pub color: String,
    /// Height in points.
    pub height: f64,
    /// Stretch on its axis (1 = fitted).
    pub scale: f64,
    /// Fixed decimals for its labels.
    pub precision: Option<usize>,
    /// Shade between the first and last guide level (default: when the scale is fixed).
    pub level_fill: Option<bool>,
}

/// Everything the chart shows; the platform keeps one per chart and calls `render`.
#[derive(Clone, Debug)]
pub struct Chart {
    pub bars: Vec<Bar>,
    pub interval: Interval,
    /// Time zone for the time axis and crosshair date.
    pub tz: Tz,
    pub style: ChartStyle,
    pub theme: ChartTheme,
    pub options: ChartOptions,
    pub price_scale: Option<PriceScale>,
    pub manual_range: Option<(f64, f64)>,
    /// Empty bars past the last one (negative) or bars scrolled off the right (positive).
    pub right_offset: f64,
    /// Bars across the plot.
    pub visible_count: f64,
    pub show_volume: bool,
    /// Close-only feed: drawn as a line whatever the chart type.
    pub close_only: bool,
    pub averages: Vec<SeriesLine>,
    pub compares: Vec<SeriesLine>,
    pub overlays: Vec<StudyOutput>,
    /// Each overlay's visual-order key ("st:<study id>"), parallel to `overlays` (may be shorter: unkeyed overlays).
    pub overlay_keys: Vec<String>,
    pub panes: Vec<Pane>,
    /// How many of `panes` sit above the price chart.
    pub panes_above: usize,
    pub hover: Option<(f64, f64)>,
    /// Another grid chart's crosshair time (grid crosshair sync): a vertical line at the last bar at or before it,
    /// when this chart has no crosshair of its own.
    pub sync_time: Option<f64>,
    /// The symbol's drawings, the selected one, and the tool being placed with the points placed so far.
    pub drawings: Vec<crate::drawings::Drawing>,
    pub selected: Option<String>,
    pub active_tool: Option<crate::drawings::DrawingTool>,
    pub pending: Vec<crate::drawings::ChartPoint>,
    /// Magnet mode: points snap to the nearest high, low, open or close.
    pub magnet: bool,
    /// Earnings and dividends by bar (events::index_events), and the next earnings date.
    pub event_index: Vec<(usize, crate::events::ChartEvent)>,
    pub next_earnings: Option<f64>,
    /// Volume profile studies (drawn behind the price, over the volume).
    pub profiles: Vec<ProfileLayer>,
    /// The price chart's layers back to front (crate::layers keys, resolved); empty: the shipped order.
    pub layers: Vec<String>,
}

/// Visible bars and the mappings between bars, prices and points.
#[derive(Clone, Copy, Debug)]
pub struct Frame {
    /// Visible bar indices [start, end).
    pub start: usize,
    pub end: usize,
    /// Fractional index at the right edge.
    pub last_index: f64,
    pub per_bar: f64,
    /// Price range, in scale units (log and percent aware).
    pub lo: f64,
    pub hi: f64,
    pub plot: Rect,
    pub opts: ChartOptions,
    /// Percent mode's reference price.
    pub base: f64,
}

impl Frame {
    pub fn x(&self, i: f64) -> f64 {
        self.plot.max_x() - (self.last_index - i + 0.5) * self.per_bar
    }
    pub fn f_index(&self, x: f64) -> f64 {
        self.last_index + 0.5 - (self.plot.max_x() - x) / self.per_bar
    }
    pub fn index(&self, x: f64) -> i64 {
        safe_int(self.f_index(x).round())
    }
    /// Price to scale units.
    pub fn v(&self, p: f64, base: Option<f64>) -> f64 {
        let b = base.unwrap_or(self.base);
        if self.opts.percent {
            return if self.opts.log { max2(p / b, 1e-9).ln() } else { (p / b - 1.0) * 100.0 };
        }
        if self.opts.log { max2(p, 1e-9).ln() } else { p }
    }
    pub fn price_from_v(&self, u: f64) -> f64 {
        if self.opts.percent {
            return if self.opts.log { u.exp() * self.base } else { (u / 100.0 + 1.0) * self.base };
        }
        if self.opts.log { u.exp() } else { u }
    }
    /// Scale units to the axis label value (price, or percent in percent mode).
    pub fn label_from_v(&self, u: f64) -> f64 {
        if self.opts.percent {
            return if self.opts.log { (u.exp() - 1.0) * 100.0 } else { u };
        }
        if self.opts.log { u.exp() } else { u }
    }
    pub fn y_v(&self, u: f64) -> f64 {
        let t = (u - self.lo) / (self.hi - self.lo);
        if self.opts.inverted { self.plot.y + t * self.plot.h } else { self.plot.max_y() - t * self.plot.h }
    }
    pub fn y(&self, p: f64, base: Option<f64>) -> f64 {
        self.y_v(self.v(p, base))
    }
    pub fn price_at(&self, y: f64) -> f64 {
        let mut t = (self.plot.max_y() - y) / self.plot.h;
        if self.opts.inverted {
            t = 1.0 - t;
        }
        self.price_from_v(self.lo + t * (self.hi - self.lo))
    }
}

/// Int(Double) that never traps: NaN and ±∞ give 0, huge values are clamped.
pub fn safe_int(d: f64) -> i64 {
    if !d.is_finite() {
        return 0;
    }
    d.clamp(-1e12, 1e12) as i64
}

fn local(t: f64, tz: Tz) -> chrono::DateTime<Tz> {
    Utc.timestamp_opt(t.floor() as i64, 0).single().unwrap_or_default().with_timezone(&tz)
}

#[path = "chart_drawings.rs"]
mod chart_drawings;
#[path = "chart_profiles.rs"]
mod chart_profiles;
pub use chart_profiles::{ProfileLayer, VpOptions};

const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
const WEEKDAYS: [&str; 7] = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

/// One item of the price chart's visual order.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Layer {
    Volume,
    Profile(usize),
    Price,
    Averages,
    Overlay(usize),
    Compare(usize),
    Drawings,
}

struct Path(Vec<Seg>);

impl Path {
    fn new() -> Self {
        Path(vec![])
    }
    fn mv(&mut self, x: f64, y: f64) {
        self.0.push(Seg::Move(x, y));
    }
    fn ln(&mut self, x: f64, y: f64) {
        self.0.push(Seg::Line(x, y));
    }
    fn rect(&mut self, r: Rect) {
        self.0.push(Seg::Rect(r));
    }
    fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

fn line_path(a: (f64, f64), b: (f64, f64)) -> Vec<Seg> {
    vec![Seg::Move(a.0, a.1), Seg::Line(b.0, b.1)]
}

impl Chart {
    pub fn new(theme: ChartTheme) -> Chart {
        Chart {
            bars: vec![],
            interval: Interval::D1,
            tz: chrono_tz::America::New_York,
            style: ChartStyle::default(),
            theme,
            options: ChartOptions { auto_scale: true, ..Default::default() },
            price_scale: None,
            manual_range: None,
            right_offset: -6.0,
            visible_count: 150.0,
            show_volume: true,
            close_only: false,
            averages: vec![],
            compares: vec![],
            overlays: vec![],
            overlay_keys: vec![],
            panes: vec![],
            panes_above: 0,
            hover: None,
            sync_time: None,
            drawings: vec![],
            selected: None,
            active_tool: None,
            pending: vec![],
            magnet: false,
            event_index: vec![],
            next_earnings: None,
            profiles: vec![],
            layers: vec![],
        }
    }

    pub(crate) fn tc(&self, hex: &str) -> Rgba {
        Rgba::hex(&self.theme.resolve(hex))
    }

    /// Pane heights fitted into `h` (the chart's height without the time axis).
    pub fn pane_heights(&self, h: f64) -> Vec<f64> {
        let n = self.panes.len() as f64;
        if n == 0.0 {
            return vec![];
        }
        let mut hs: Vec<f64> = self.panes.iter().map(|p| p.height.clamp(40.0, 600.0)).collect();
        let room = max2(h - 120.0, 40.0 * n);
        let total: f64 = hs.iter().sum();
        if total > room {
            hs = hs.iter().map(|x| x * room / total).collect();
        }
        hs
    }

    /// The default height for a new pane on a chart `h` tall.
    pub fn default_pane_height(h: f64, panes: usize) -> f64 {
        min2(min2(140.0, max2(70.0, h * 0.2)), h * 0.6 / panes.max(1) as f64)
    }

    /// The price chart's rectangle in a chart of this size.
    pub fn plot_rect(&self, width: f64, height: f64) -> Rect {
        let hs = self.pane_heights(height - TIME_AXIS_HEIGHT);
        let above: f64 = hs.iter().take(self.panes_above).sum();
        let all: f64 = hs.iter().sum();
        Rect { x: 0.0, y: above, w: max2(width - AXIS_WIDTH, 10.0), h: max2(height - TIME_AXIS_HEIGHT - all, 10.0) }
    }

    /// Candles between about 60 pt wide and 1 pt, whatever the length of the history.
    pub fn clamp_count(&self, c: f64, plot_width: f64) -> f64 {
        let w = max2(plot_width, 300.0);
        min2(max2(c, max2(w / 60.0, 5.0)), max2(w, self.bars.len() as f64 + 20.0))
    }

    pub fn clamp_offset(&self, o: f64) -> f64 {
        min2(max2(o, -self.visible_count * 0.8), max2(self.bars.len() as f64 - 5.0, 0.0))
    }

    /// Pan by `dx` points (positive: back in time).
    pub fn pan(&mut self, dx: f64, plot_width: f64) {
        let per_bar = max2(plot_width / self.visible_count, 0.5);
        self.right_offset = self.clamp_offset(self.right_offset + dx / per_bar);
    }

    /// Zoom by a factor (> 1: more bars), keeping the right edge.
    pub fn zoom(&mut self, factor: f64, plot_width: f64) {
        self.visible_count = self.clamp_count(self.visible_count * factor, plot_width);
        if self.right_offset < 0.0 {
            self.right_offset = max2(self.right_offset, -self.visible_count * 0.3);
        }
    }

    pub fn frame(&self, plot: Rect) -> Option<Frame> {
        if self.bars.is_empty() {
            return None;
        }
        let n = self.bars.len();
        let last_f = (n - 1) as f64 - self.right_offset;
        let per_bar = plot.w / self.visible_count;
        let end = (safe_int(last_f.ceil()) + 1).clamp(0, n as i64) as usize;
        let start = safe_int((last_f - self.visible_count).floor()).min(n as i64 - 1).max(0) as usize;
        if start >= end {
            return None;
        }
        let base = self.bars[start].close;
        let proto = Frame { start, end, last_index: last_f, per_bar, lo: 0.0, hi: 1.0, plot, opts: self.options, base };
        let (mut lo, mut hi) = (f64::INFINITY, -f64::INFINITY);
        for b in &self.bars[start..end] {
            lo = min2(lo, proto.v(b.low, None));
            hi = max2(hi, proto.v(b.high, None));
        }
        for c in &self.compares {
            if c.values.len() != n {
                continue;
            }
            let cb = (start..end).find(|i| !c.values[*i].is_nan()).map(|i| c.values[i]);
            for i in start..end {
                if c.values[i].is_nan() {
                    continue;
                }
                let u = if self.options.percent { proto.v(c.values[i], cb) } else { proto.v(c.values[i], None) };
                lo = min2(lo, u);
                hi = max2(hi, u);
            }
        }
        if !lo.is_finite() || !hi.is_finite() {
            lo = 0.0;
            hi = 1.0;
        }
        if hi <= lo {
            hi = lo + 1.0;
        }
        let pad = (hi - lo) * 0.08;
        let range = (hi - lo) + 2.0 * pad;
        let has_volume = self.show_volume && self.bars[start..end].iter().any(|b| b.volume > 0.0);
        let mut r = (lo - pad - range * if has_volume { 0.2 } else { 0.0 }, hi + pad);
        if !self.options.auto_scale {
            if let Some(m) = self.manual_range {
                r = m;
            } else if let Some(ps) = self.price_scale {
                r = ps.apply(r.0, r.1);
            }
        }
        Some(Frame { lo: r.0, hi: r.1, ..proto })
    }

    /// The bar under x (for legends), or the last bar.
    pub fn bar_at(&self, x: Option<f64>, width: f64, height: f64) -> Option<usize> {
        let plot = self.plot_rect(width, height);
        let f = self.frame(plot)?;
        match x {
            Some(x) if x < plot.max_x() => Some(f.index(x).clamp(0, self.bars.len() as i64 - 1) as usize),
            _ => Some(self.bars.len() - 1),
        }
    }

    /// The time of the bar under the crosshair (what the other charts of a grid line up on), if it's over the chart.
    pub fn hover_time(&self, width: f64, height: f64) -> Option<f64> {
        let (hx, hy) = self.hover?;
        let plot = self.plot_rect(width, height);
        let hs = self.pane_heights(height - TIME_AXIS_HEIGHT);
        let full = Rect { x: plot.x, y: 0.0, w: plot.w, h: plot.h + hs.iter().sum::<f64>() };
        if !full.contains(hx, hy) {
            return None;
        }
        let f = self.frame(plot)?;
        let i = f.index(hx).clamp(0, self.bars.len() as i64 - 1) as usize;
        Some(self.bars[i].time)
    }

    /// The last bar at or before `t` (none before the first bar): where another chart's crosshair time falls here.
    pub fn sync_index(&self, t: f64) -> Option<usize> {
        if self.bars.first().map(|b| t < b.time).unwrap_or(true) {
            return None;
        }
        Some(self.bars.partition_point(|b| b.time <= t) - 1)
    }

    /// The x of time `t` in a chart of this size (the sync line's place), when that bar is on screen.
    pub fn time_x(&self, t: f64, width: f64, height: f64) -> Option<f64> {
        let f = self.frame(self.plot_rect(width, height))?;
        let i = self.sync_index(t).filter(|i| *i >= f.start && *i < f.end)?;
        Some(f.x(i as f64))
    }

    pub fn date_label(&self, t: f64) -> String {
        let d = local(t, self.tz);
        let wd = WEEKDAYS[d.weekday().num_days_from_monday() as usize];
        let mo = MONTHS[d.month0() as usize];
        if self.interval.is_intraday() {
            format!("{wd}, {mo} {}, {:02}:{:02}", d.day(), d.hour(), d.minute())
        } else {
            format!("{wd}, {mo} {}, {:02}", d.day(), d.year() % 100)
        }
    }

    /// The draw list for a chart of this size.
    pub fn render(&self, width: f64, height: f64) -> Vec<Op> {
        let mut ops = vec![];
        let t = &self.theme;
        ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: 0.0, y: 0.0, w: width, h: height })], color: Rgba::hex(&t.background) });
        let plot = self.plot_rect(width, height);
        let hs = self.pane_heights(height - TIME_AXIS_HEIGHT);
        let full = Rect { x: plot.x, y: 0.0, w: plot.w, h: plot.h + hs.iter().sum::<f64>() };
        let Some(f) = self.frame(plot) else { return ops };
        let text = Rgba::hex(&t.text);
        let mono = t.monospaced;

        // Axis lines.
        ops.push(Op::Stroke {
            path: vec![Seg::Move(plot.max_x(), plot.y), Seg::Line(plot.max_x(), plot.max_y()), Seg::Line(plot.x, plot.max_y())],
            color: Rgba::hex(&t.axis),
            width: 1.0,
            dash: vec![],
        });

        // Price axis labels.
        let (lv, hv) = (f.label_from_v(f.lo), f.label_from_v(f.hi));
        let step = nice_step((hv - lv).abs() / 9.0);
        let mut p = (min2(lv, hv) / step).ceil() * step;
        let mut last_y = f64::INFINITY;
        let o = self.options;
        while p < max2(lv, hv) {
            let u = if o.percent {
                if o.log { max2(p / 100.0 + 1.0, 1e-9).ln() } else { p }
            } else if o.log {
                max2(p, 1e-9).ln()
            } else {
                p
            };
            let y = f.y_v(u);
            if (y - last_y).abs() > 16.0 && y > plot.y + 6.0 && y < plot.max_y() - plot.h * 0.18 && (o.percent || p >= 0.0) {
                ops.push(Op::Text {
                    text: if o.percent { pct(p) } else { fmt(p) },
                    x: plot.max_x() + 6.0,
                    y,
                    anchor: Anchor::Leading,
                    size: 11.0,
                    bold: false,
                    mono,
                    color: text,
                });
                last_y = y;
            }
            p += step;
        }

        self.time_axis(&mut ops, &f, full, text);
        self.draw_panes(&mut ops, &f, plot, &hs);

        ops.push(Op::Clip(plot));
        for l in self.layer_items() {
            self.draw_layer(&mut ops, l, &f, plot);
        }
        self.render_events(&mut ops, &f, plot);
        // Last price.
        let ink = self.tc(&t.line);
        let last = self.bars[self.bars.len() - 1];
        let y = f.y(last.close, None);
        ops.push(Op::Stroke { path: line_path((plot.x, y), (plot.max_x(), y)), color: ink.opacity(0.6), width: 1.0, dash: vec![2.0, 3.0] });
        ops.push(Op::Unclip);
        self.profile_axis_tags(&mut ops, &f, plot);
        if y > plot.y && y < plot.max_y() {
            let label = if o.percent { pct(f.label_from_v(f.v(last.close, None))) } else { fmt(last.close) };
            self.tag(&mut ops, label, y, plot.max_x(), ink, 20.0, 11.0);
        }
        for c in &self.compares {
            let Some(lv) = c.values.iter().rev().find(|v| !v.is_nan()).copied() else { continue };
            let cb = (f.start..f.end).find(|i| *i < c.values.len() && !c.values[*i].is_nan()).map(|i| c.values[i]);
            let y = f.y(lv, if o.percent { cb } else { None });
            if y > plot.y && y < plot.max_y() {
                let label = if o.percent { pct(f.label_from_v(f.v(lv, cb))) } else { fmt(lv) };
                self.tag(&mut ops, label, y, plot.max_x(), self.tc(&c.color), 20.0, 11.0);
            }
        }
        // Another chart's crosshair (grid sync): the vertical line at the same time (ChartView.syncTime).
        if self.hover.is_none() {
            if let Some(i) = self.sync_time.and_then(|t| self.sync_index(t)).filter(|i| *i >= f.start && *i < f.end) {
                let x = f.x(i as f64);
                let mut line = Path::new();
                line.mv(x, full.y);
                line.ln(x, full.max_y());
                ops.push(Op::Stroke { path: line.0, color: text.opacity(0.4), width: 1.0, dash: vec![4.0, 4.0] });
            }
        }
        // Crosshair: through the panes, with price and date tags.
        if let Some((hx, hy)) = self.hover {
            if full.contains(hx, hy) {
                let mut cross = Path::new();
                if plot.contains(hx, hy) {
                    cross.mv(plot.x, hy);
                    cross.ln(plot.max_x(), hy);
                }
                let i = f.index(hx).clamp(0, self.bars.len() as i64 - 1);
                let x = f.x(i as f64);
                cross.mv(x, full.y);
                cross.ln(x, full.max_y());
                ops.push(Op::Stroke { path: cross.0, color: text.opacity(0.5), width: 1.0, dash: vec![4.0, 4.0] });
                let bottom = if self.show_volume { plot.h * 0.18 } else { 22.0 };
                if plot.contains(hx, hy) && hy < plot.max_y() - bottom {
                    let pv = f.price_at(hy);
                    let label = if o.percent { pct(f.label_from_v(f.v(pv, None))) } else { fmt(pv) };
                    self.tag(&mut ops, label, hy, plot.max_x(), Rgba::hex(&t.tag), 20.0, 11.0);
                }
                let dl = self.date_label(self.bars[i as usize].time);
                let w = dl.chars().count() as f64 * 7.0 + 14.0;
                ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: x - w / 2.0, y: full.max_y() + 2.0, w, h: 20.0 })], color: Rgba::hex(&t.tag) });
                ops.push(Op::Text { text: dl, x, y: full.max_y() + 12.0, anchor: Anchor::Center, size: 11.0, bold: false, mono, color: Rgba::WHITE });
            }
        }
        ops
    }

    /// What's drawn on the price chart, back to front: `layers` (keys missing from the chart skipped), or the shipped
    /// order (crate::layers::rank) when it is empty.
    fn layer_items(&self) -> Vec<Layer> {
        let mut shipped = vec![Layer::Volume];
        shipped.extend((0..self.profiles.len()).map(Layer::Profile));
        shipped.extend([Layer::Price, Layer::Averages]);
        shipped.extend((0..self.overlays.len()).map(Layer::Overlay));
        shipped.extend((0..self.compares.len()).map(Layer::Compare));
        shipped.push(Layer::Drawings);
        if self.layers.is_empty() {
            return shipped;
        }
        let key = |l: &Layer| -> Option<String> {
            Some(match *l {
                Layer::Volume => "volume".into(),
                Layer::Price => "price".into(),
                Layer::Averages => "ma".into(),
                Layer::Drawings => "drawings".into(),
                Layer::Compare(i) => format!("cmp:{}", self.compares[i].name),
                Layer::Overlay(i) => self.overlay_keys.get(i)?.clone(),
                Layer::Profile(i) => self.profiles[i].key.clone(),
            })
        };
        let mut out = vec![];
        for k in &self.layers {
            out.extend(shipped.iter().filter(|l| key(l).as_deref() == Some(k.as_str())).copied());
        }
        out
    }

    fn draw_layer(&self, ops: &mut Vec<Op>, l: Layer, f: &Frame, plot: Rect) {
        match l {
            Layer::Volume if self.show_volume => self.volume(ops, f, plot),
            Layer::Volume => {}
            Layer::Profile(i) => self.render_profile(ops, &self.profiles[i], f, plot),
            Layer::Price => self.price(ops, f, plot),
            Layer::Averages => {
                for a in &self.averages {
                    self.stroke_line(ops, &a.values, f, self.tc(&a.color), a.width, None, a.dashed);
                }
            }
            Layer::Compare(i) => {
                let c = &self.compares[i];
                if c.values.len() == self.bars.len() {
                    let cb = (f.start..f.end).find(|i| !c.values[*i].is_nan()).map(|i| c.values[i]);
                    self.stroke_line(ops, &c.values, f, self.tc(&c.color), c.width, if self.options.percent { cb } else { None }, false);
                }
            }
            Layer::Overlay(i) => {
                let out = &self.overlays[i];
                if out.lines.first().map(|l| l.values.len()) == Some(self.bars.len()) {
                    self.study(ops, out, f, &|v| f.y(v, None), None);
                }
            }
            Layer::Drawings => self.render_drawings(ops, f, plot),
        }
    }

    fn tag(&self, ops: &mut Vec<Op>, text: String, y: f64, x: f64, color: Rgba, h: f64, size: f64) {
        ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x, y: y - h / 2.0, w: AXIS_WIDTH, h })], color });
        ops.push(Op::Text {
            text,
            x: x + 6.0,
            y,
            anchor: Anchor::Leading,
            size,
            bold: true,
            mono: self.theme.monospaced,
            color: if color.is_light() { Rgba::BLACK } else { Rgba::WHITE },
        });
    }

    fn stroke_line(&self, ops: &mut Vec<Op>, line: &[f64], f: &Frame, color: Rgba, width: f64, base: Option<f64>, dashed: bool) {
        let mut p = Path::new();
        let mut started = false;
        let lo = f.start.saturating_sub(1);
        for i in lo..(f.end + 1).min(line.len()) {
            if line[i].is_nan() {
                continue;
            }
            let (x, y) = (f.x(i as f64), f.y(line[i], base));
            if started {
                p.ln(x, y)
            } else {
                p.mv(x, y);
                started = true;
            }
        }
        if !p.is_empty() {
            ops.push(Op::Stroke { path: p.0, color, width, dash: if dashed { vec![5.0, 3.0] } else { vec![] } });
        }
    }

    fn volume(&self, ops: &mut Vec<Op>, f: &Frame, plot: Rect) {
        let max_vol = self.bars[f.start..f.end].iter().fold(0.0, |a, b| max2(a, b.volume));
        if !(max_vol > 0.0) {
            return;
        }
        let body_w = max2(f.per_bar * 0.7, 1.0);
        let vh = plot.h * 0.18;
        let (mut up, mut dn) = (Path::new(), Path::new());
        for i in f.start..f.end {
            let b = self.bars[i];
            let h = b.volume / max_vol * vh;
            let r = Rect { x: f.x(i as f64) - body_w / 2.0, y: plot.max_y() - h, w: body_w, h };
            if b.close >= b.open { up.rect(r) } else { dn.rect(r) }
        }
        let t = &self.theme;
        ops.push(Op::Fill { path: up.0, color: Rgba::hex(&t.vol_up).opacity(t.vol_opacity) });
        ops.push(Op::Fill { path: dn.0, color: Rgba::hex(&t.vol_down).opacity(t.vol_opacity) });
    }

    fn price(&self, ops: &mut Vec<Op>, f: &Frame, plot: Rect) {
        let st = self.theme.apply(&self.style);
        let kind = if self.close_only && !st.kind.uses_line() { ChartType::Line } else { st.kind };
        let bars = &self.bars;
        let w = max2(f.per_bar * st.thickness, 1.0);
        let (up, dn, line_c) = (self.tc(&st.up_color), self.tc(&st.down_color), self.tc(&st.line_color));
        let lw = st.line_width;
        let paper = Rgba::hex(&self.theme.background);
        let lo_i = f.start.saturating_sub(1);
        let hi_i = (f.end + 1).min(bars.len());
        let line_path = |v: &dyn Fn(usize) -> f64, step: bool| -> Vec<Seg> {
            let mut p = Path::new();
            let mut last: Option<(f64, f64)> = None;
            for i in lo_i..hi_i {
                let pt = (f.x(i as f64), f.y(v(i), None));
                match last {
                    Some(l) => {
                        if step {
                            p.ln(pt.0, l.1);
                        }
                        p.ln(pt.0, pt.1);
                    }
                    None => p.mv(pt.0, pt.1),
                }
                last = Some(pt);
            }
            p.0
        };
        let closed = |mut p: Vec<Seg>, y: f64| -> Vec<Seg> {
            let lo = lo_i;
            let hi = f.end.min(bars.len() - 1);
            if hi >= lo {
                p.push(Seg::Line(f.x(hi as f64), y));
                p.push(Seg::Line(f.x(lo as f64), y));
                p.push(Seg::Close);
            }
            p
        };
        match kind {
            ChartType::Candles | ChartType::Hollow | ChartType::HeikinAshi | ChartType::VolumeCandles => {
                let src = if kind == ChartType::HeikinAshi { heikin_ashi(bars) } else { bars.clone() };
                let max_v = if kind == ChartType::VolumeCandles {
                    max2(bars[f.start..f.end].iter().fold(0.0, |a, b| max2(a, b.volume)), 1.0)
                } else {
                    1.0
                };
                // Grouped by color, in first-use order, so each part is one fill or stroke per color.
                let mut bodies: Vec<(String, Path)> = vec![];
                let mut hollow: Vec<(String, Path)> = vec![];
                let mut borders: Vec<(String, Path)> = vec![];
                let mut wicks: Vec<(String, Path)> = vec![];
                fn group<'a>(v: &'a mut Vec<(String, Path)>, c: &str) -> &'a mut Path {
                    if let Some(k) = v.iter().position(|x| x.0 == c) {
                        return &mut v[k].1;
                    }
                    v.push((c.to_string(), Path::new()));
                    &mut v.last_mut().unwrap().1
                }
                for i in f.start..f.end {
                    let b = src[i];
                    let x = f.x(i as f64);
                    let is_up = b.close >= b.open;
                    let mut bw = w;
                    if kind == ChartType::VolumeCandles {
                        bw = max2(1.0, f.per_bar * 0.95 * (0.15 + 0.85 * bars[i].volume / max_v));
                    }
                    let (y1, y2) = (f.y(b.open, None), f.y(b.close, None));
                    let body = Rect { x: x - bw / 2.0, y: min2(y1, y2), w: bw, h: max2((y1 - y2).abs(), 1.0) };
                    if kind == ChartType::Hollow {
                        let c = if i > 0 && b.close < src[i - 1].close { &st.down_color } else { &st.up_color };
                        if st.show_wick {
                            let p = group(&mut wicks, c);
                            p.mv(x, f.y(b.high, None));
                            p.ln(x, f.y(b.low, None));
                        }
                        if is_up { group(&mut hollow, c).rect(body) } else { group(&mut bodies, c).rect(body) }
                        continue;
                    }
                    if st.show_wick {
                        let p = group(&mut wicks, if is_up { &st.up_wick } else { &st.down_wick });
                        p.mv(x, f.y(b.high, None));
                        p.ln(x, f.y(b.low, None));
                    }
                    if st.show_body {
                        group(&mut bodies, if is_up { &st.up_body } else { &st.down_body }).rect(body);
                    }
                    if st.show_border {
                        group(&mut borders, if is_up { &st.up_border } else { &st.down_border }).rect(body);
                    }
                }
                for (c, p) in wicks {
                    ops.push(Op::Stroke { path: p.0, color: self.tc(&c), width: 1.0, dash: vec![] });
                }
                for (c, p) in bodies {
                    ops.push(Op::Fill { path: p.0, color: self.tc(&c) });
                }
                for (c, p) in hollow {
                    ops.push(Op::Fill { path: p.0.clone(), color: paper });
                    ops.push(Op::Stroke { path: p.0, color: self.tc(&c), width: 1.0, dash: vec![] });
                }
                for (c, p) in borders {
                    ops.push(Op::Stroke { path: p.0, color: self.tc(&c), width: 1.0, dash: vec![] });
                }
            }
            ChartType::Bars | ChartType::HighLow => {
                let (mut up_p, mut dn_p) = (Path::new(), Path::new());
                let tick = max2(min2(w / 2.0, 6.0), 1.0);
                for i in f.start..f.end {
                    let b = bars[i];
                    let x = f.x(i as f64);
                    let p = if b.close >= b.open { &mut up_p } else { &mut dn_p };
                    p.mv(x, f.y(b.high, None));
                    p.ln(x, f.y(b.low, None));
                    if kind == ChartType::Bars {
                        p.mv(x - tick, f.y(b.open, None));
                        p.ln(x, f.y(b.open, None));
                        p.mv(x, f.y(b.close, None));
                        p.ln(x + tick, f.y(b.close, None));
                    }
                }
                let bw = if kind == ChartType::HighLow { max2(min2(w, 4.0), 1.5) } else if f.per_bar > 6.0 { 1.5 } else { 1.0 };
                ops.push(Op::Stroke { path: up_p.0, color: if st.mono_bars { line_c } else { up }, width: bw, dash: vec![] });
                ops.push(Op::Stroke { path: dn_p.0, color: if st.mono_bars { line_c } else { dn }, width: bw, dash: vec![] });
            }
            ChartType::Columns => {
                let (mut up_p, mut dn_p) = (Path::new(), Path::new());
                for i in f.start..f.end {
                    let b = bars[i];
                    let y = f.y(b.close, None);
                    let r = Rect { x: f.x(i as f64) - w / 2.0, y, w, h: max2(plot.max_y() - y, 1.0) };
                    if i == 0 || b.close >= bars[i - 1].close { up_p.rect(r) } else { dn_p.rect(r) }
                }
                ops.push(Op::Fill { path: up_p.0, color: up.opacity(0.7) });
                ops.push(Op::Fill { path: dn_p.0, color: dn.opacity(0.7) });
            }
            ChartType::Line | ChartType::LineMarkers | ChartType::Step => {
                ops.push(Op::Stroke { path: line_path(&|i| bars[i].close, kind == ChartType::Step), color: line_c, width: lw, dash: vec![] });
                if kind == ChartType::LineMarkers {
                    let r = max2(1.5, min2(3.0, f.per_bar * 0.25));
                    let mut p = vec![];
                    for i in f.start..f.end {
                        p.push(Seg::Ellipse(Rect { x: f.x(i as f64) - r, y: f.y(bars[i].close, None) - r, w: 2.0 * r, h: 2.0 * r }));
                    }
                    ops.push(Op::Fill { path: p, color: line_c });
                }
            }
            ChartType::Area => {
                let p = line_path(&|i| bars[i].close, false);
                ops.push(Op::Gradient {
                    path: closed(p.clone(), plot.max_y()),
                    top: line_c.opacity(st.area_opacity * 2.0),
                    bottom: line_c.opacity(st.area_opacity * 0.2),
                    y0: plot.y,
                    y1: plot.max_y(),
                });
                ops.push(Op::Stroke { path: p, color: line_c, width: lw, dash: vec![] });
            }
            ChartType::HlcArea => {
                let hi = line_path(&|i| bars[i].high, false);
                let lo = line_path(&|i| bars[i].low, false);
                let cl = line_path(&|i| bars[i].close, false);
                ops.push(Op::Fill { path: closed(hi.clone(), plot.max_y()), color: up.opacity(st.area_opacity) });
                ops.push(Op::Fill { path: closed(lo.clone(), plot.max_y()), color: paper });
                ops.push(Op::Fill { path: closed(lo.clone(), plot.max_y()), color: dn.opacity(st.area_opacity * 0.5) });
                ops.push(Op::Stroke { path: hi, color: up, width: 1.0, dash: vec![] });
                ops.push(Op::Stroke { path: lo, color: dn, width: 1.0, dash: vec![] });
                ops.push(Op::Stroke { path: cl, color: line_c, width: lw, dash: vec![] });
            }
            ChartType::Baseline => {
                let base_y = plot.y + plot.h * (1.0 - st.baseline_level);
                let p = line_path(&|i| bars[i].close, false);
                let guide = Rgba::hex(&self.theme.guide);
                let above = if st.mono_bars { (guide, st.area_opacity) } else { (up, st.area_opacity) };
                let below = if st.mono_bars { (guide, st.area_opacity * 0.4) } else { (dn, st.area_opacity) };
                for (fill, rect) in [
                    (above, Rect { x: plot.x, y: plot.y, w: plot.w, h: base_y - plot.y }),
                    (below, Rect { x: plot.x, y: base_y, w: plot.w, h: plot.max_y() - base_y }),
                ] {
                    ops.push(Op::Clip(rect));
                    ops.push(Op::Fill { path: closed(p.clone(), base_y), color: fill.0.opacity(fill.1) });
                    if !st.mono_bars {
                        ops.push(Op::Stroke { path: p.clone(), color: fill.0, width: lw, dash: vec![] });
                    }
                    ops.push(Op::Unclip);
                }
                if st.mono_bars {
                    ops.push(Op::Stroke { path: p, color: line_c, width: lw, dash: vec![] });
                }
                ops.push(Op::Stroke { path: line_path_xy(plot.x, plot.max_x(), base_y), color: guide, width: 1.0, dash: vec![3.0, 3.0] });
            }
        }
    }

    /// Lines, histograms, dots and band fills of one indicator, with `y` mapping values to points.
    fn study(&self, ops: &mut Vec<Op>, out: &StudyOutput, f: &Frame, y: &dyn Fn(f64) -> f64, zero_y: Option<f64>) {
        let lo = f.start.saturating_sub(1);
        for (a, b, hex) in &out.fills {
            if *a >= out.lines.len() || *b >= out.lines.len() || out.lines[*a].hidden || out.lines[*b].hidden {
                continue;
            }
            let (la, lb) = (&out.lines[*a].values, &out.lines[*b].values);
            let end = (f.end + 1).min(la.len()).min(lb.len());
            let mut i = lo;
            while i < end {
                if la[i].is_nan() || lb[i].is_nan() {
                    i += 1;
                    continue;
                }
                let (mut top, mut bottom) = (vec![], vec![]);
                while i < end && !la[i].is_nan() && !lb[i].is_nan() {
                    top.push((f.x(i as f64), y(la[i])));
                    bottom.push((f.x(i as f64), y(lb[i])));
                    i += 1;
                }
                let mut p = vec![];
                for (k, pt) in top.iter().chain(bottom.iter().rev()).enumerate() {
                    p.push(if k == 0 { Seg::Move(pt.0, pt.1) } else { Seg::Line(pt.0, pt.1) });
                }
                p.push(Seg::Close);
                ops.push(Op::Fill { path: p, color: self.tc(hex).opacity(0.08) });
            }
        }
        for line in out.lines.iter().filter(|l| !l.hidden) {
            let v = &line.values;
            let color = self.tc(&line.color);
            let end = (f.end + 1).min(v.len());
            match line.style {
                LineStyle::Histogram => {
                    let base = zero_y.unwrap_or_else(|| y(0.0));
                    let w = max2(1.0, f.per_bar * 0.6);
                    // One fill per color, in first-use order.
                    let mut groups: Vec<(String, Path)> = vec![];
                    for i in lo..end {
                        if v[i].is_nan() {
                            continue;
                        }
                        let yy = y(v[i]);
                        let c = line.colors.as_ref().map(|cs| cs[i].to_string()).unwrap_or_else(|| line.color.clone());
                        let r = Rect { x: f.x(i as f64) - w / 2.0, y: min2(yy, base), w, h: max2(1.0, (base - yy).abs()) };
                        match groups.iter_mut().find(|g| g.0 == c) {
                            Some(g) => g.1.rect(r),
                            None => {
                                let mut p = Path::new();
                                p.rect(r);
                                groups.push((c, p));
                            }
                        }
                    }
                    for (c, p) in groups {
                        ops.push(Op::Fill { path: p.0, color: self.tc(&c) });
                    }
                }
                LineStyle::Dots => {
                    let r = max2(1.2, min2(2.5, f.per_bar * 0.2));
                    let mut p = vec![];
                    for i in lo..end {
                        if !v[i].is_nan() {
                            p.push(Seg::Ellipse(Rect { x: f.x(i as f64) - r, y: y(v[i]) - r, w: 2.0 * r, h: 2.0 * r }));
                        }
                    }
                    ops.push(Op::Fill { path: p, color });
                }
                LineStyle::Line | LineStyle::Dashed | LineStyle::Stepped => {
                    let mut p = Path::new();
                    let mut started = false;
                    let mut last = (0.0, 0.0);
                    for i in lo..end {
                        if v[i].is_nan() {
                            started = false;
                            continue;
                        }
                        let pt = (f.x(i as f64), y(v[i]));
                        if started {
                            if line.style == LineStyle::Stepped {
                                p.ln(pt.0, last.1);
                            }
                            p.ln(pt.0, pt.1);
                        } else {
                            p.mv(pt.0, pt.1);
                            started = true;
                        }
                        last = pt;
                    }
                    if !p.is_empty() {
                        ops.push(Op::Stroke {
                            path: p.0,
                            color,
                            width: line.width,
                            dash: if line.style == LineStyle::Dashed { vec![4.0, 3.0] } else { vec![] },
                        });
                    }
                }
            }
        }
    }

    fn pane_top(&self, plot: Rect, hs: &[f64], k: usize) -> f64 {
        let above = self.panes_above.min(hs.len());
        if k < above { hs[..k].iter().sum() } else { plot.max_y() + hs[above..k.min(hs.len())].iter().sum::<f64>() }
    }

    fn draw_panes(&self, ops: &mut Vec<Op>, f: &Frame, plot: Rect, hs: &[f64]) {
        let t = &self.theme;
        for (k, pane) in self.panes.iter().enumerate() {
            if k >= hs.len() {
                break;
            }
            let r = Rect { x: plot.x, y: self.pane_top(plot, hs, k), w: plot.w, h: hs[k] };
            let sep_y = if k < self.panes_above { r.max_y() } else { r.y };
            ops.push(Op::Stroke { path: line_path((0.0, sep_y), (r.max_x() + AXIS_WIDTH, sep_y)), color: Rgba::hex(&t.separator), width: 1.0, dash: vec![] });
            ops.push(Op::Stroke { path: line_path((r.max_x(), r.y), (r.max_x(), r.max_y())), color: Rgba::hex(&t.axis), width: 1.0, dash: vec![] });
            let out = &pane.out;
            let Some(first) = out.lines.first() else { continue };
            if first.values.len() != self.bars.len() {
                continue;
            }
            let (mut lo, mut hi) = (f64::INFINITY, -f64::INFINITY);
            if let Some(fr) = out.range {
                lo = fr.0;
                hi = fr.1;
            } else {
                for l in out.lines.iter().filter(|l| !l.hidden) {
                    for i in f.start..f.end.min(l.values.len()) {
                        if !l.values[i].is_nan() {
                            lo = min2(lo, l.values[i]);
                            hi = max2(hi, l.values[i]);
                        }
                    }
                }
                if out.lines.iter().any(|l| l.style == LineStyle::Histogram) {
                    lo = min2(lo, 0.0);
                    hi = max2(hi, 0.0);
                }
                for &lv in &out.levels {
                    if lv > lo - (hi - lo) && lv < hi + (hi - lo) {
                        lo = min2(lo, lv);
                        hi = max2(hi, lv);
                    }
                }
                if !lo.is_finite() || !hi.is_finite() {
                    continue;
                }
                if hi <= lo {
                    hi = lo + 1.0;
                }
                let pad = (hi - lo) * 0.08;
                lo -= pad;
                hi += pad;
            }
            if pane.scale != 1.0 {
                let (mid, half) = ((lo + hi) / 2.0, (hi - lo) / 2.0 * pane.scale);
                lo = mid - half;
                hi = mid + half;
            }
            let (top, bot) = (r.y + 6.0, r.max_y() - 4.0);
            let yv = |v: f64| bot - (v - lo) / (hi - lo) * (bot - top);
            for &lv in &out.levels {
                ops.push(Op::Stroke { path: line_path((r.x, yv(lv)), (r.max_x(), yv(lv))), color: Rgba::hex(&t.guide), width: 0.8, dash: vec![3.0, 3.0] });
            }
            if pane.level_fill.unwrap_or(out.range.is_some()) && out.levels.len() >= 2 {
                let (a, b) = (yv(*out.levels.last().unwrap()), yv(out.levels[0]));
                ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: r.x, y: a, w: r.w, h: b - a })], color: self.tc(&pane.color).opacity(0.05) });
            }
            ops.push(Op::Clip(r));
            self.study(ops, out, f, &yv, Some(yv(0.0)));
            ops.push(Op::Unclip);
            let marks = if out.levels.is_empty() { vec![lo + (hi - lo) * 0.15, hi - (hi - lo) * 0.15] } else { out.levels.clone() };
            for m in marks {
                if yv(m) > r.y + 8.0 && yv(m) < r.max_y() - 6.0 {
                    ops.push(Op::Text {
                        text: pane_label(m, pane.precision),
                        x: r.max_x() + 6.0,
                        y: yv(m),
                        anchor: Anchor::Leading,
                        size: 10.0,
                        bold: false,
                        mono: t.monospaced,
                        color: Rgba::hex(&t.text),
                    });
                }
            }
            let last_line = out.lines.iter().find(|l| l.style != LineStyle::Histogram && !l.hidden).or_else(|| out.lines.iter().find(|l| !l.hidden));
            if let Some(ll) = last_line {
                if let Some(lv) = ll.values.iter().rev().find(|v| !v.is_nan()) {
                    let yy = yv(*lv).clamp(r.y + 8.0, r.max_y() - 8.0);
                    ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: r.max_x(), y: yy - 8.0, w: AXIS_WIDTH, h: 16.0 })], color: self.tc(&ll.color) });
                    ops.push(Op::Text {
                        text: pane_label(*lv, pane.precision),
                        x: r.max_x() + 6.0,
                        y: yy,
                        anchor: Anchor::Leading,
                        size: 10.0,
                        bold: true,
                        mono: t.monospaced,
                        color: Rgba::WHITE,
                    });
                }
            }
        }
    }

    /// Date labels along the bottom: years, months, days or times depending on zoom.
    fn time_axis(&self, ops: &mut Vec<Op>, f: &Frame, plot: Rect, color: Rgba) {
        let bars = &self.bars;
        let tz = self.tz;
        // Boundary level of bar i vs bar i-1: 4 year, 3 month, 2 day, 1 hour, 0 none.
        let level = |i: usize| -> u8 {
            if i == 0 {
                return 4;
            }
            let (a, b) = (local(bars[i - 1].time, tz), local(bars[i].time, tz));
            if a.year() != b.year() {
                4
            } else if a.month() != b.month() {
                3
            } else if a.day() != b.day() {
                2
            } else if a.hour() != b.hour() {
                1
            } else {
                0
            }
        };
        let lo = (f.index(plot.x).max(f.start as i64)) as usize;
        let hi = ((f.index(plot.max_x()) + 1).min(f.end as i64)).max(lo as i64) as usize;
        let levels: Vec<u8> = (lo..hi).map(level).collect();
        let min_gap = 60.0;
        let count = |l: u8| levels.iter().filter(|x| **x >= l).count();
        let mut chosen: Option<u8> = None;
        for l in 0..=4u8 {
            let n = count(l);
            if n > 0 && plot.w / n as f64 >= min_gap {
                chosen = Some(l);
                break;
            }
        }
        let mut shown = chosen.unwrap_or_else(|| (2..=4u8).rev().find(|l| count(*l) >= 2).unwrap_or(2));
        let mut month_step = 1;
        if shown == 4 {
            let months = count(3);
            if let Some(step) = [2u32, 3, 6].into_iter().find(|s| plot.w / (months as f64 / *s as f64) >= min_gap) {
                if months >= 2 {
                    shown = 3;
                    month_step = step;
                }
            }
        }
        let mut last_x = -f64::INFINITY;
        for (k, i) in (lo..hi).enumerate() {
            if levels[k] < shown {
                continue;
            }
            let d = local(bars[i].time, tz);
            if levels[k] == 3 && month_step > 1 && (d.month() - 1) % month_step != 0 {
                continue;
            }
            let x = f.x(i as f64);
            if x - last_x < min_gap || x <= plot.x + 16.0 || x >= plot.max_x() - 16.0 {
                continue;
            }
            let text = match levels[k] {
                4 => d.year().to_string(),
                3 => MONTHS[d.month0() as usize].to_string(),
                2 => d.day().to_string(),
                _ => format!("{:02}:{:02}", d.hour(), d.minute()),
            };
            ops.push(Op::Text {
                text,
                x,
                y: plot.max_y() + TIME_AXIS_HEIGHT / 2.0,
                anchor: Anchor::Center,
                size: 11.0,
                bold: levels[k] >= 4,
                mono: false,
                color,
            });
            last_x = x;
        }
    }
}

fn line_path_xy(x0: f64, x1: f64, y: f64) -> Vec<Seg> {
    vec![Seg::Move(x0, y), Seg::Line(x1, y)]
}

/// A moving average's values on the bars (IndicatorStyle.swift `MovingAverage.values`).
pub fn moving_average(bars: &[Bar], kind: crate::indicators::MaKind, length: usize, source: crate::indicators::PriceSource, offset: i64) -> Vec<f64> {
    let v = kind.compute(&source.values(bars), length, &bars.iter().map(|b| b.volume).collect::<Vec<_>>());
    shifted(&v, offset)
}

/// Values moved `k` bars to the right (left when negative), NaN where nothing moved in.
pub fn shifted(v: &[f64], k: i64) -> Vec<f64> {
    if k == 0 {
        return v.to_vec();
    }
    (0..v.len() as i64).map(|i| { let j = i - k; if j >= 0 && j < v.len() as i64 { v[j as usize] } else { f64::NAN } }).collect()
}

/// Compare series lined up with the main bars: the last close at or before each bar (12 h of slack on daily bars).
pub fn align_compare(bars: &[Bar], other: &[Bar], intraday: bool) -> Vec<f64> {
    let slack = if intraday { 1.0 } else { 12.0 * 3600.0 };
    let mut out = vec![f64::NAN; bars.len()];
    let mut j: i64 = -1;
    for (i, b) in bars.iter().enumerate() {
        while ((j + 1) as usize) < other.len() && other[(j + 1) as usize].time <= b.time + slack {
            j += 1;
        }
        if j >= 0 {
            out[i] = other[j as usize].close;
        }
    }
    out
}
