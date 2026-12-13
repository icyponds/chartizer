//! Rendering, placing and hit-testing drawings (ChartView.swift's `drawDrawings`, `render`, `outline`, `hitTest`).
//! A child module of `chart`, so it shares the chart's private helpers.

use super::*;
use crate::drawings::{elapsed, index_of, seg_dist, snap_price, time_at_index, ChartPoint, Drawing, DrawingTool};
use crate::format::{fmt, pct};

const FIB_LEVELS: [(f64, &str); 7] =
    [(0.0, "#787B86"), (0.236, "#F23645"), (0.382, "#FF9800"), (0.5, "#4CAF50"), (0.618, "#089981"), (0.786, "#00BCD4"), (1.0, "#787B86")];

type P = (f64, f64);

/// What a drawing covers: line segments, and an area for the filled tools.
struct Outline {
    lines: Vec<(P, P)>,
    area: Option<Rect>,
}

/// Label rectangles already placed, so range labels keep clear of them.
struct Boxes(Vec<Rect>);

impl Boxes {
    fn hits(&self, r: &Rect) -> bool {
        self.0.iter().any(|b| overlap(b, r) > 0.0)
    }
    fn overlap(&self, r: &Rect) -> f64 {
        self.0.iter().map(|b| overlap(b, r)).sum()
    }
}

fn overlap(a: &Rect, b: &Rect) -> f64 {
    let w = a.max_x().min(b.max_x()) - a.x.max(b.x);
    let h = a.max_y().min(b.max_y()) - a.y.max(b.y);
    if w > 0.0 && h > 0.0 { w * h } else { 0.0 }
}

/// Width of a label in the 11-point medium digits the drawings use.
fn text_width(s: &str, size: f64) -> f64 {
    s.chars().count() as f64 * size * 0.6
}

impl Chart {
    pub fn drawing_xy(&self, p: ChartPoint, f: &Frame) -> P {
        (f.x(index_of(&self.bars, p.time)), f.y(p.price, None))
    }

    /// The chart point under (x, y): with the magnet on, the nearest high, low, open or close of the bar there.
    pub fn chart_point(&self, x: f64, y: f64, f: &Frame) -> ChartPoint {
        if self.magnet && !self.bars.is_empty() {
            let i = (f.f_index(x).round().max(0.0) as usize).min(self.bars.len() - 1);
            let b = self.bars[i];
            return ChartPoint { time: b.time, price: snap_price(&b, y, |p| f.y(p, None)) };
        }
        ChartPoint { time: time_at_index(&self.bars, f.f_index(x)), price: f.price_at(y) }
    }

    pub fn handles(&self, d: &Drawing, f: &Frame) -> Vec<P> {
        let mut v = vec![self.drawing_xy(d.a, f), self.drawing_xy(d.b, f)];
        if let Some(c) = d.c {
            v.push(self.drawing_xy(c, f));
        }
        v
    }

    fn channel_offset(&self, d: &Drawing, f: &Frame) -> Option<f64> {
        let (a, b) = (self.drawing_xy(d.a, f), self.drawing_xy(d.b, f));
        let c = self.drawing_xy(d.c?, f);
        Some(c.1 - (a.1 + (b.1 - a.1) * (c.0 - a.0) / max2(b.0 - a.0, 0.001)))
    }

    fn outline(&self, d: &Drawing, f: &Frame, plot: Rect) -> Outline {
        let (a, b) = (self.drawing_xy(d.a, f), self.drawing_xy(d.b, f));
        let lines = |l: Vec<(P, P)>| Outline { lines: l, area: None };
        match d.tool {
            DrawingTool::TrendLine => lines(vec![(a, b)]),
            DrawingTool::Ray => {
                let (dx, dy) = (b.0 - a.0, b.1 - a.1);
                if dx.abs() < 0.001 {
                    return lines(vec![(a, (a.0, if dy >= 0.0 { plot.max_y() } else { plot.y }))]);
                }
                let tx = if dx > 0.0 { plot.max_x() } else { plot.x };
                lines(vec![(a, (tx, a.1 + dy * (tx - a.0) / dx))])
            }
            DrawingTool::HorizontalLine => lines(vec![((plot.x, a.1), (plot.max_x(), a.1))]),
            DrawingTool::HorizontalRay => lines(vec![(a, (plot.max_x(), a.1))]),
            DrawingTool::VerticalLine => lines(vec![((a.0, plot.y), (a.0, plot.max_y()))]),
            DrawingTool::ParallelChannel => {
                let mut l = vec![(a, b)];
                if let Some(off) = self.channel_offset(d, f) {
                    l.push(((a.0, a.1 + off), (b.0, b.1 + off)));
                }
                lines(l)
            }
            DrawingTool::Rectangle | DrawingTool::PriceRange | DrawingTool::FibRetracement => {
                let r = Rect { x: a.0.min(b.0), y: a.1.min(b.1), w: (a.0 - b.0).abs(), h: (a.1 - b.1).abs() };
                Outline { lines: rect_lines(r), area: Some(r) }
            }
            DrawingTool::LongPosition | DrawingTool::ShortPosition => {
                let s = d.c.map(|c| self.drawing_xy(c, f)).unwrap_or(a);
                let (top, bottom) = (b.1.min(s.1), b.1.max(s.1));
                let r = Rect { x: a.0, y: top, w: max2(b.0 - a.0, 1.0), h: bottom - top };
                Outline { lines: rect_lines(r), area: Some(r) }
            }
        }
    }

    /// The topmost drawing at (x, y) within `tolerance` points of its outline (or inside an area tool).
    pub fn hit_drawing(&self, x: f64, y: f64, f: &Frame, tolerance: f64) -> Option<usize> {
        (0..self.drawings.len()).rev().find(|&i| {
            let d = &self.drawings[i];
            let o = self.outline(d, f, f.plot);
            o.lines.iter().any(|(a, b)| seg_dist((x, y), *a, *b) <= tolerance / 2.0)
                || (d.tool.filled() && o.area.map(|r| r.contains(x, y)).unwrap_or(false))
        })
    }

    pub(super) fn render_drawings(&self, ops: &mut Vec<Op>, f: &Frame, plot: Rect) {
        let mut boxes = Boxes(vec![Rect { x: plot.x + 8.0, y: plot.y + 8.0, w: 460.0, h: 18.0 }]);
        let sel_first = |d: &&Drawing| if Some(&d.id) == self.selected.as_ref() { 0 } else { 1 };
        let mut ranges: Vec<&Drawing> = self.drawings.iter().filter(|d| d.tool == DrawingTool::PriceRange).collect();
        ranges.sort_by_key(sel_first);
        for d in self.drawings.iter().filter(|d| d.tool != DrawingTool::PriceRange) {
            self.render_drawing(ops, d, f, plot, false, &mut boxes);
        }
        for d in ranges {
            self.render_drawing(ops, d, f, plot, false, &mut boxes);
        }
        // Preview while placing points: to the pointer, or (touch, no pointer) dots on the points placed so far.
        if let (Some(tool), false) = (self.active_tool, self.pending.is_empty()) {
            if let Some((hx, hy)) = self.hover.filter(|h| plot.contains(h.0, h.1)) {
                let cur = self.chart_point(hx, hy, f);
                let mut pts = self.pending.clone();
                pts.push(cur);
                while pts.len() < tool.clicks() {
                    pts.push(cur);
                }
                let mut d = Drawing::placed(tool, &pts);
                d.b = if self.pending.len() > 1 { self.pending[1] } else { cur };
                if tool == DrawingTool::ParallelChannel && self.pending.len() > 1 {
                    d.c = Some(cur);
                }
                self.render_drawing(ops, &d, f, plot, true, &mut boxes);
            } else {
                let accent = self.tc(palette::BLUE);
                for p in &self.pending {
                    let (x, y) = self.drawing_xy(*p, f);
                    ops.push(Op::Fill { path: vec![Seg::Ellipse(Rect { x: x - 5.0, y: y - 5.0, w: 10.0, h: 10.0 })], color: accent });
                }
            }
        }
    }

    fn label(&self, ops: &mut Vec<Op>, text: String, x: f64, y: f64, color: Rgba, trailing: bool, boxes: &mut Boxes) {
        let w = text_width(&text, 11.0);
        let x0 = if trailing { x - w } else { x - w / 2.0 };
        boxes.0.push(Rect { x: x0, y: y - 7.0, w, h: 14.0 });
        ops.push(Op::Text { text, x: x0, y, anchor: Anchor::Leading, size: 11.0, bold: true, mono: false, color });
    }

    fn render_drawing(&self, ops: &mut Vec<Op>, d: &Drawing, f: &Frame, plot: Rect, preview: bool, boxes: &mut Boxes) {
        let t = &self.theme;
        let c = self.tc(&d.color);
        let is_sel = Some(&d.id) == self.selected.as_ref();
        let (width, dash) = if preview { (1.4, vec![5.0, 3.0]) } else { (if is_sel { 2.2 } else { 1.4 }, vec![]) };
        let stroke = |ops: &mut Vec<Op>, path: Vec<Seg>, color: Rgba| ops.push(Op::Stroke { path, color, width, dash: dash.clone() });
        let (a, b) = (self.drawing_xy(d.a, f), self.drawing_xy(d.b, f));
        let guide = self.tc(&t.guide);
        match d.tool {
            DrawingTool::FibRetracement => {
                let (x0, x1) = (a.0.min(b.0), plot.max_x());
                let mut prev: Option<f64> = None;
                for (lvl, hex) in FIB_LEVELS {
                    let price = d.b.price + (d.a.price - d.b.price) * lvl;
                    let y = f.y(price, None);
                    let col = self.tc(hex);
                    if let Some(py) = prev {
                        ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: x0, y: py.min(y), w: x1 - x0, h: (y - py).abs() })], color: col.opacity(0.08) });
                    }
                    stroke(ops, line_path((x0, y), (x1, y)), col);
                    self.label(ops, format!("{} ({})", trim_num(lvl), fmt(price)), x0 - 4.0, y, col, true, boxes);
                    prev = Some(y);
                }
                ops.push(Op::Stroke { path: line_path(a, b), color: guide, width: 1.0, dash: vec![4.0, 3.0] });
            }
            DrawingTool::PriceRange => {
                let r = Rect { x: a.0.min(b.0), y: a.1.min(b.1), w: (a.0 - b.0).abs(), h: (a.1 - b.1).abs() };
                let up = d.b.price >= d.a.price;
                let col = self.tc(if up { palette::BLUE } else { palette::DOWN });
                ops.push(Op::Fill { path: vec![Seg::Rect(r)], color: col.opacity(0.12) });
                stroke(ops, line_path((r.x + r.w / 2.0, a.1), (r.x + r.w / 2.0, b.1)), col);
                stroke(ops, line_path((a.0, r.y + r.h / 2.0), (b.0, r.y + r.h / 2.0)), col);
                let dp = d.b.price - d.a.price;
                let nb = safe_int((index_of(&self.bars, d.b.time) - index_of(&self.bars, d.a.time)).round());
                let text = format!("{} ({})  {} bars · {}", fmt(dp), pct(dp / d.a.price * 100.0), nb, elapsed(d.b.time - d.a.time, self.interval.is_intraday()));
                let (w, h) = (text_width(&text, 11.0) + 12.0, 20.0);
                let near = if up { r.y - 2.0 - h } else { r.max_y() + 2.0 };
                let far = if up { r.max_y() + 2.0 } else { r.y - 2.0 - h };
                let mut ys = vec![near, far, if up { r.y + 4.0 } else { r.max_y() - 4.0 - h }];
                for k in 1..=24 {
                    for base in [near, far] {
                        ys.push(base - k as f64 * (h + 3.0));
                        ys.push(base + k as f64 * (h + 3.0));
                    }
                }
                let xs = [r.x + r.w / 2.0 - w / 2.0, r.x, r.max_x() - w];
                let inner = Rect { x: plot.x + 2.0, y: plot.y + 2.0, w: plot.w - 4.0, h: plot.h - 4.0 };
                let fit = |x: f64, y: f64| Rect { x: x.max(inner.x).min(inner.max_x() - w), y: y.max(inner.y).min(inner.max_y() - h), w, h };
                let cands: Vec<Rect> = ys.iter().flat_map(|y| xs.iter().map(move |x| fit(*x, *y))).collect();
                let bx = cands.iter().find(|r| !boxes.hits(r)).copied().unwrap_or_else(|| {
                    cands.iter().copied().min_by(|p, q| boxes.overlap(p).total_cmp(&boxes.overlap(q))).unwrap_or(fit(xs[0], near))
                });
                boxes.0.push(bx);
                ops.push(Op::Fill { path: rounded(bx, 4.0), color: col });
                ops.push(Op::Text { text, x: bx.x + bx.w / 2.0, y: bx.y + bx.h / 2.0, anchor: Anchor::Center, size: 11.0, bold: true, mono: false, color: Rgba::hex("#FFFFFF") });
            }
            DrawingTool::LongPosition | DrawingTool::ShortPosition => {
                let stop = d.c.unwrap_or(d.a);
                let s = self.drawing_xy(stop, f);
                let x1 = max2(b.0, a.0 + 40.0);
                let (upc, dnc) = (self.tc(palette::UP), self.tc(palette::DOWN));
                ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: a.0, y: a.1.min(b.1), w: x1 - a.0, h: (b.1 - a.1).abs() })], color: upc.opacity(0.2) });
                ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: a.0, y: a.1.min(s.1), w: x1 - a.0, h: (s.1 - a.1).abs() })], color: dnc.opacity(0.2) });
                stroke(ops, line_path((a.0, a.1), (x1, a.1)), guide);
                let (reward, risk) = ((d.b.price - d.a.price).abs(), (stop.price - d.a.price).abs());
                let rr = if risk > 0.0 { reward / risk } else { 0.0 };
                let mid = (a.0 + x1) / 2.0;
                self.label(ops, format!("Target {} ({})", fmt(d.b.price), pct((d.b.price / d.a.price - 1.0) * 100.0)), mid, b.1 + if b.1 < a.1 { -10.0 } else { 10.0 }, upc, false, boxes);
                self.label(ops, format!("Stop {} ({})", fmt(stop.price), pct((stop.price / d.a.price - 1.0) * 100.0)), mid, s.1 + if s.1 > a.1 { 10.0 } else { -10.0 }, dnc, false, boxes);
                let kind = if d.tool == DrawingTool::LongPosition { "Long" } else { "Short" };
                self.label(ops, format!("{kind}  R:R {rr:.2}"), mid, a.1 - 9.0, self.tc(&t.text), false, boxes);
            }
            DrawingTool::Rectangle => {
                let o = self.outline(d, f, plot);
                if let Some(r) = o.area {
                    ops.push(Op::Fill { path: vec![Seg::Rect(r)], color: c.opacity(0.12) });
                }
                stroke(ops, lines_path(&o.lines), c);
            }
            DrawingTool::ParallelChannel => {
                let o = self.outline(d, f, plot);
                if let Some(off) = self.channel_offset(d, f) {
                    ops.push(Op::Fill {
                        path: vec![Seg::Move(a.0, a.1), Seg::Line(b.0, b.1), Seg::Line(b.0, b.1 + off), Seg::Line(a.0, a.1 + off), Seg::Close],
                        color: c.opacity(0.1),
                    });
                    ops.push(Op::Stroke { path: line_path((a.0, a.1 + off / 2.0), (b.0, b.1 + off / 2.0)), color: c.opacity(0.6), width: 1.0, dash: vec![4.0, 3.0] });
                }
                stroke(ops, lines_path(&o.lines), c);
            }
            DrawingTool::HorizontalRay | DrawingTool::HorizontalLine => {
                stroke(ops, lines_path(&self.outline(d, f, plot).lines), c);
                self.label(ops, fmt(d.a.price), plot.max_x() - 4.0, a.1 - 9.0, c, true, boxes);
            }
            _ => stroke(ops, lines_path(&self.outline(d, f, plot).lines), c),
        }
        if is_sel {
            let (paper, blue) = (self.tc(&t.background), self.tc(palette::BLUE));
            for (x, y) in self.handles(d, f) {
                let r = Rect { x: x - 4.5, y: y - 4.5, w: 9.0, h: 9.0 };
                ops.push(Op::Fill { path: vec![Seg::Ellipse(r)], color: paper });
                ops.push(Op::Stroke { path: vec![Seg::Ellipse(r)], color: blue, width: 1.5, dash: vec![] });
            }
        }
    }
}

fn rect_lines(r: Rect) -> Vec<(P, P)> {
    let (x0, y0, x1, y1) = (r.x, r.y, r.max_x(), r.max_y());
    vec![((x0, y0), (x1, y0)), ((x1, y0), (x1, y1)), ((x1, y1), (x0, y1)), ((x0, y1), (x0, y0))]
}

fn lines_path(l: &[(P, P)]) -> Vec<Seg> {
    l.iter().flat_map(|(a, b)| [Seg::Move(a.0, a.1), Seg::Line(b.0, b.1)]).collect()
}

/// A rounded rectangle as lines (painters draw no arcs from the list; corners are cut at 45°, close enough at 4 pt).
fn rounded(r: Rect, k: f64) -> Vec<Seg> {
    let (x0, y0, x1, y1) = (r.x, r.y, r.max_x(), r.max_y());
    vec![
        Seg::Move(x0 + k, y0),
        Seg::Line(x1 - k, y0),
        Seg::Line(x1, y0 + k),
        Seg::Line(x1, y1 - k),
        Seg::Line(x1 - k, y1),
        Seg::Line(x0 + k, y1),
        Seg::Line(x0, y1 - k),
        Seg::Line(x0, y0 + k),
        Seg::Close,
    ]
}

/// "%g": 0, 0.236, 0.5, 1.
fn trim_num(v: f64) -> String {
    let s = format!("{v:.3}");
    let s = s.trim_end_matches('0').trim_end_matches('.');
    if s.is_empty() { "0".into() } else { s.into() }
}
