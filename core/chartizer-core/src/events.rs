//! Earnings and dividend markers (ChartView.markerSpots / drawEvents): E / D bubbles along the bottom of the price
//! plot, stacked upwards where they would overlap, plus the next earnings date past the last bar.

use crate::chart::{Anchor, Chart, Frame, Op, Rect, Rgba, Seg};
use crate::theme::palette;
use serde_json::{json, Value};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EventKind {
    Dividend,
    Earnings,
    /// The next earnings date (past the last bar).
    Upcoming,
}

impl EventKind {
    pub fn name(self) -> &'static str {
        match self {
            EventKind::Dividend => "dividend",
            EventKind::Earnings => "earnings",
            EventKind::Upcoming => "upcoming",
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ChartEvent {
    /// Unix seconds.
    pub time: f64,
    pub kind: EventKind,
    /// Dividend amount or reported EPS.
    pub value: Option<f64>,
    /// EPS estimate (earnings only).
    pub estimate: Option<f64>,
}

impl ChartEvent {
    pub fn from_json(v: &Value) -> Option<ChartEvent> {
        let kind = match v["kind"].as_str()? {
            "dividend" => EventKind::Dividend,
            "earnings" => EventKind::Earnings,
            _ => return None,
        };
        Some(ChartEvent { time: v["time"].as_f64()?, kind, value: v["value"].as_f64(), estimate: v["estimate"].as_f64() })
    }

    pub fn to_json(&self) -> Value {
        json!({"time": self.time, "kind": self.kind.name(), "value": self.value, "estimate": self.estimate})
    }
}

/// Bubble radius.
pub const MARKER_R: f64 = 8.0;

/// A bubble on screen.
#[derive(Clone, Debug, PartialEq)]
pub struct Spot {
    pub kind: EventKind,
    pub time: f64,
    pub value: Option<f64>,
    pub estimate: Option<f64>,
    pub x: f64,
    pub y: f64,
    pub color: Rgba,
}

impl Spot {
    pub fn to_json(&self) -> Value {
        json!({
            "kind": self.kind.name(), "time": self.time, "date": day_label(self.time), "value": self.value,
            "estimate": self.estimate, "x": self.x, "y": self.y, "color": format!("#{:02X}{:02X}{:02X}",
                (self.color.r * 255.0).round() as u8, (self.color.g * 255.0).round() as u8, (self.color.b * 255.0).round() as u8),
            "title": self.title(),
        })
    }

    /// "Dividend · ex Mar 3 '25", as the tip above the bubble under the pointer.
    pub fn title(&self) -> String {
        let d = day_label(self.time);
        match self.kind {
            EventKind::Dividend => format!("Dividend · ex {d}"),
            EventKind::Upcoming => format!("Next earnings · {d}"),
            EventKind::Earnings => format!("Earnings · {d}"),
        }
    }
}

/// "Mar 3 '25" in New York time (OptionDays.label).
pub fn day_label(t: f64) -> String {
    use chrono::TimeZone;
    let d = chrono_tz::America::New_York.timestamp_opt(t as i64, 0).single();
    d.map(|d| d.format("%b %-d '%y").to_string()).unwrap_or_default()
}

/// One marker per kind per bar (the latest): on quarterly or yearly bars several fall in one bar.
pub fn index_events(bars: &[crate::model::Bar], events: &[ChartEvent], now: f64) -> Vec<(usize, ChartEvent)> {
    let mut out: Vec<(usize, ChartEvent)> = vec![];
    if bars.is_empty() {
        return out;
    }
    let mut sorted: Vec<&ChartEvent> = events.iter().collect();
    sorted.sort_by(|a, b| a.time.total_cmp(&b.time));
    let mut j = 0;
    for e in sorted {
        if e.time < bars[0].time || e.time > now {
            continue;
        }
        while j + 1 < bars.len() && bars[j + 1].time <= e.time {
            j += 1;
        }
        out.retain(|(i, o)| !(*i == j && o.kind == e.kind));
        out.push((j, e.clone()));
    }
    out
}

impl Chart {
    /// Bubble color: dividends blue; earnings green on a beat, red on a miss, grey without an estimate.
    fn event_color(&self, e: &ChartEvent) -> Rgba {
        match e.kind {
            EventKind::Dividend => self.tc(palette::BLUE),
            EventKind::Upcoming => Rgba::hex(&self.theme.guide),
            EventKind::Earnings => match (e.value, e.estimate) {
                (Some(a), Some(est)) => self.tc(if a >= est { palette::UP } else { palette::DOWN }),
                _ => self.tc(palette::GRAY),
            },
        }
    }

    /// Every bubble on screen: left to right, earnings before dividends on the same bar, each in the lowest row with
    /// room so none overlap.
    pub fn marker_spots(&self, f: &Frame, plot: Rect) -> Vec<Spot> {
        let r = MARKER_R;
        let mut items: Vec<Spot> = vec![];
        for (i, e) in &self.event_index {
            if *i >= f.start && *i < f.end {
                items.push(Spot { kind: e.kind, time: e.time, value: e.value, estimate: e.estimate, x: f.x(*i as f64), y: 0.0, color: self.event_color(e) });
            }
        }
        if let (Some(next), Some(last)) = (self.next_earnings, self.bars.last()) {
            if next > last.time {
                let x = f.x(crate::drawings::index_of(&self.bars, next));
                if x > plot.x && x < plot.max_x() {
                    let e = ChartEvent { time: next, kind: EventKind::Upcoming, value: None, estimate: None };
                    items.push(Spot { kind: e.kind, time: next, value: None, estimate: None, x, y: 0.0, color: self.event_color(&e) });
                }
            }
        }
        items.sort_by(|a, b| a.x.total_cmp(&b.x).then(((a.kind == EventKind::Dividend) as u8).cmp(&((b.kind == EventKind::Dividend) as u8))));
        let gap = 2.0;
        let mut rows_right: Vec<f64> = vec![];
        for e in items.iter_mut() {
            let left = e.x - r;
            let row = rows_right.iter().position(|edge| edge + gap <= left).unwrap_or(rows_right.len());
            if row == rows_right.len() {
                rows_right.push(0.0);
            }
            rows_right[row] = e.x + r;
            e.y = plot.max_y() - r - 3.0 - row as f64 * (2.0 * r + gap);
        }
        items
    }

    /// The bubble nearest a point, within reach (a finger's width on a touch screen).
    pub fn marker_at(&self, x: f64, y: f64, width: f64, height: f64, touch: bool) -> Option<Spot> {
        let plot = self.plot_rect(width, height);
        let f = self.frame(plot)?;
        let reach = if touch { 22.0 } else { MARKER_R + 2.0 };
        self.marker_spots(&f, plot)
            .into_iter()
            .map(|s| ((s.x - x).hypot(s.y - y), s))
            .filter(|(d, _)| *d <= reach)
            .min_by(|a, b| a.0.total_cmp(&b.0))
            .map(|(_, s)| s)
    }

    pub(crate) fn render_events(&self, ops: &mut Vec<Op>, f: &Frame, plot: Rect) {
        let spots = self.marker_spots(f, plot);
        if spots.is_empty() {
            return;
        }
        let hot = self.hover.and_then(|(hx, hy)| {
            spots.iter().filter(|s| (s.x - hx).hypot(s.y - hy) <= MARKER_R + 2.0).min_by(|a, b| (a.x - hx).hypot(a.y - hy).total_cmp(&(b.x - hx).hypot(b.y - hy))).cloned()
        });
        for s in spots.iter().filter(|s| Some(*s) != hot.as_ref()) {
            self.bubble(ops, s, 1.0);
        }
        // The bubble under the pointer: larger, ringed, on top, with what it is.
        let Some(m) = hot else { return };
        let r = MARKER_R * 1.15 + 2.5;
        ops.push(Op::Stroke { path: vec![Seg::Ellipse(Rect { x: m.x - r, y: m.y - r, w: 2.0 * r, h: 2.0 * r })], color: m.color.opacity(0.45), width: 2.0, dash: vec![] });
        self.bubble(ops, &m, 1.15);
        let what = m.title();
        let w = what.chars().count() as f64 * 5.8 + 12.0;
        let h = 17.0;
        let x = (m.x - w / 2.0).max(plot.x + 2.0).min(plot.max_x() - w - 2.0);
        let y = m.y - r - h - 6.0;
        ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x, y, w, h })], color: m.color });
        ops.push(Op::Text { text: what, x: x + w / 2.0, y: y + h / 2.0, anchor: Anchor::Center, size: 10.0, bold: true, mono: false, color: Rgba::WHITE });
    }

    fn bubble(&self, ops: &mut Vec<Op>, m: &Spot, scale: f64) {
        let r = MARKER_R * scale;
        let rect = Rect { x: m.x - r, y: m.y - r, w: 2.0 * r, h: 2.0 * r };
        ops.push(Op::Fill { path: vec![Seg::Ellipse(rect)], color: Rgba::hex(&self.theme.background) });
        let dash = if m.kind == EventKind::Upcoming { vec![2.0, 2.0] } else { vec![] };
        ops.push(Op::Stroke { path: vec![Seg::Ellipse(rect)], color: m.color, width: if dash.is_empty() { 1.5 } else { 1.2 }, dash });
        let letter = if m.kind == EventKind::Dividend { "D" } else { "E" };
        ops.push(Op::Text { text: letter.into(), x: m.x, y: m.y, anchor: Anchor::Center, size: 9.0 * scale, bold: true, mono: false, color: m.color });
    }
}
