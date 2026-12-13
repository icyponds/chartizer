//! One chart as the apps show it (Store.swift's chart state): symbol, timeframe, the shipped moving averages, the
//! user's indicators, and the OHLC legend. Shared by the Linux, Windows and Android shells so they behave alike.

use crate::chart::{moving_average, Chart, Pane, SeriesLine};
use crate::format::{fmt, fmt_change};
use crate::indicators::{MaKind, PriceSource, Study, StudyKind};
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
    pub studies: Vec<Study>,
    /// Last size rendered, for hit testing and pane heights.
    pub size: (f64, f64),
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
        Session { chart, symbol: defaults::SYMBOL.into(), interval: defaults::INTERVAL, studies: vec![], size: (1000.0, 700.0) }
    }

    pub fn set_dark(&mut self, dark: bool) {
        self.chart.theme = theme::named(if dark { defaults::DARK_THEME } else { defaults::LIGHT_THEME }).clone();
    }

    pub fn set_type(&mut self, t: ChartType) {
        self.chart.style.kind = t;
    }

    /// New bars for the current symbol and timeframe: the view goes back to the latest bar.
    pub fn set_bars(&mut self, bars: Vec<Bar>) {
        self.chart.close_only = is_close_only(&bars, crypto_product(&self.symbol).is_some());
        self.chart.bars = bars;
        self.chart.interval = self.interval;
        self.reset_view();
        self.recompute();
    }

    pub fn reset_view(&mut self) {
        self.chart.visible_count = defaults::VISIBLE_BARS;
        self.chart.right_offset = -defaults::RIGHT_MARGIN;
        self.chart.manual_range = None;
    }

    pub fn toggle_study(&mut self, kind: StudyKind, on: bool) {
        if on {
            if !self.studies.iter().any(|s| s.kind == kind) {
                self.studies.push(Study::new(kind));
            }
        } else {
            self.studies.retain(|s| s.kind != kind);
        }
        self.recompute();
    }

    /// Indicators by short name ("BB,RSI,MACD"), replacing the current ones.
    pub fn set_studies(&mut self, shorts: &str) {
        self.studies = shorts
            .split(',')
            .filter_map(|k| StudyKind::ALL.iter().find(|x| x.short().eq_ignore_ascii_case(k.trim())))
            .map(|k| Study::new(*k))
            .collect();
        self.recompute();
    }

    /// Moving averages and indicators on the current bars.
    pub fn recompute(&mut self) {
        let bars = &self.chart.bars;
        let intraday = self.interval.is_intraday();
        self.chart.averages = defaults::MOVING_AVERAGES
            .iter()
            .map(|(k, n, c)| SeriesLine {
                name: format!("{} {n}", k.name()),
                values: moving_average(bars, *k, *n, PriceSource::Close, 0),
                color: c.to_string(),
                width: 1.2,
                dashed: false,
            })
            .collect();
        let old: Vec<f64> = self.chart.panes.iter().map(|p| p.height).collect();
        let mut overlays = vec![];
        let mut panes = vec![];
        let n_panes = self.studies.iter().filter(|s| !s.kind.overlay()).count();
        for s in &self.studies {
            let out = s.compute(bars, intraday);
            if s.kind.overlay() {
                overlays.push(out);
            } else {
                let h = old.get(panes.len()).copied().unwrap_or_else(|| Chart::default_pane_height(self.size.1.max(400.0), n_panes));
                panes.push(Pane { out, color: s.color.clone(), height: h, scale: 1.0, precision: None, level_fill: None });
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
