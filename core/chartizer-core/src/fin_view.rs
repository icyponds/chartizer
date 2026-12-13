//! What the Financials window shows (FinancialsView.swift), ready for any shell: the overview's stats, metric cards
//! (EPS and revenue, reported vs estimate, by quarter or year) as bar groups and a draw list for their chart, and the
//! table under it.

use crate::chart::{Anchor, Op, Rect, Rgba, Seg};
use crate::financials::{fiscal_year_label, quarter_label, FinPeriod, Financials};
use crate::format::compact;
use serde_json::{json, Value};

const BLUE: &str = "#2962FF";
const GREY: &str = "#B2B5BE";
const ORANGE: &str = "#FF9800";
pub const GREEN: &str = "#089981";
pub const RED: &str = "#F23645";

/// "1.23", "12.3".
pub fn eps(v: f64) -> String {
    if v.abs() < 10.0 { format!("{v:.2}") } else { format!("{v:.1}") }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Format {
    Eps,
    Compact,
}

impl Format {
    pub fn apply(self, v: f64) -> String {
        match self {
            Format::Eps => eps(v),
            Format::Compact => compact(v),
        }
    }
}

/// "Q3 '26", or "FY 2025" ("FY'25" on a phone).
pub fn period_label(end: f64, annual: bool, phone: bool) -> String {
    if annual {
        let l = fiscal_year_label(end);
        return if phone { format!("FY'{}", &l[l.len() - 2..]) } else { l };
    }
    quarter_label(end).replace(" 20", " '")
}

#[derive(Clone, Debug, PartialEq)]
pub struct BarGroup {
    pub label: String,
    pub reported: Option<f64>,
    pub estimate: Option<f64>,
    pub forecast: bool,
}

impl BarGroup {
    pub fn surprise(&self) -> Option<f64> {
        match (self.reported, self.estimate) {
            (Some(r), Some(e)) if e != 0.0 => Some((r - e) / e.abs() * 100.0),
            _ => None,
        }
    }

    fn to_json(&self, f: Format) -> Value {
        json!({
            "label": self.label, "reported": self.reported, "estimate": self.estimate, "forecast": self.forecast,
            "reportedText": self.reported.map(|v| f.apply(v)), "estimateText": self.estimate.map(|v| f.apply(v)),
            "surprise": self.surprise(), "surpriseText": self.surprise().map(|s| format!("{s:+.1}%")),
        })
    }
}

/// (reported, estimate) per period, oldest first; forecasts flagged.
pub fn groups(periods: &[FinPeriod], annual: bool, phone: bool, pick: impl Fn(&FinPeriod) -> (Option<f64>, Option<f64>)) -> Vec<BarGroup> {
    let mut ps: Vec<&FinPeriod> = periods.iter().collect();
    ps.sort_by(|a, b| a.end.total_cmp(&b.end));
    ps.into_iter()
        .filter_map(|p| {
            let (r, e) = pick(p);
            (r.is_some() || e.is_some()).then(|| BarGroup { label: period_label(p.end, annual, phone), reported: if p.is_estimate { None } else { r }, estimate: e, forecast: p.is_estimate })
        })
        .collect()
}

/// "Nice" axis: ticks at 1 / 2 / 2.5 / 5 × 10ⁿ covering lo…hi (AxisScale).
pub fn axis_scale(lo: f64, hi: f64, count: usize) -> (f64, f64, Vec<f64>) {
    let lo0 = if lo.is_finite() { lo } else { 0.0 };
    let mut hi0 = if hi.is_finite() { hi } else { 1.0 };
    if hi0 <= lo0 {
        hi0 = lo0 + 1.0;
    }
    let raw = (hi0 - lo0) / count.max(1) as f64;
    let mag = 10f64.powf(raw.log10().floor());
    let step = [1.0, 2.0, 2.5, 5.0, 10.0].iter().map(|m| m * mag).find(|s| *s >= raw).unwrap_or(10.0 * mag);
    let (a, b) = ((lo0 / step).floor() * step, (hi0 / step).ceil() * step);
    let mut t = vec![];
    let mut v = a;
    while v <= b + step * 0.5 && t.len() < 20 {
        t.push(if v.abs() < step * 1e-9 { 0.0 } else { v });
        v += step;
    }
    (a, b.max(a + step), t)
}

/// Width kept for the value axis on the right.
pub const AXIS_W: f64 = 58.0;

/// The grouped bar chart (GroupedBarChart): reported blue, estimates grey, forecasts orange and dashed over a hatched
/// zone, value axis on the right, period labels under the bars, the hovered group shaded.
pub fn bar_chart(groups: &[BarGroup], f: Format, w: f64, h: f64, dark: bool, hover: Option<usize>, compact_labels: bool) -> Vec<Op> {
    let secondary = Rgba::hex(if dark { "#9598A1" } else { "#787B86" });
    let (top, bottom) = (16.0, 18.0);
    let plot = Rect { x: 0.0, y: top, w: (w - AXIS_W).max(10.0), h: (h - top - bottom).max(10.0) };
    let vals: Vec<f64> = groups.iter().flat_map(|g| [g.reported, g.estimate]).flatten().collect();
    let (mn, mx) = (vals.iter().cloned().fold(f64::INFINITY, f64::min), vals.iter().cloned().fold(f64::NEG_INFINITY, f64::max));
    let (lo, hi, ticks) = axis_scale((mn.min(0.0) * 1.15).min(0.0), (mx.max(0.0) * 1.18).max(0.0), 4);
    let n = groups.len().max(1);
    let slot = plot.w / n as f64;
    let y = |v: f64| plot.max_y() - (v - lo) / (hi - lo) * plot.h;
    let mut ops = vec![];
    if let Some(fi) = groups.iter().position(|g| g.forecast) {
        let r = Rect { x: plot.x + slot * fi as f64, y: 0.0, w: slot * (n - fi) as f64, h: plot.max_y() };
        ops.push(Op::Fill { path: vec![Seg::Rect(r)], color: secondary.opacity(0.05) });
        ops.push(Op::Clip(r));
        let mut hatch = vec![];
        let mut x = r.x - r.h;
        while x < r.max_x() {
            hatch.push(Seg::Move(x, r.max_y()));
            hatch.push(Seg::Line(x + r.h, r.y));
            x += 7.0;
        }
        ops.push(Op::Stroke { path: hatch, color: secondary.opacity(0.10), width: 1.0, dash: vec![] });
        ops.push(Op::Unclip);
        ops.push(Op::Text { text: "FORECAST".into(), x: r.x + r.w / 2.0, y: 7.0, anchor: Anchor::Center, size: 9.0, bold: true, mono: false, color: Rgba::hex(ORANGE).opacity(0.9) });
    }
    if let Some(i) = hover.filter(|i| *i < n) {
        ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: plot.x + slot * i as f64, y: top, w: slot, h: plot.h })], color: secondary.opacity(0.08) });
    }
    for t in &ticks {
        let yy = y(*t);
        ops.push(Op::Stroke { path: vec![Seg::Move(plot.x, yy), Seg::Line(plot.max_x(), yy)], color: secondary.opacity(if *t == 0.0 { 0.45 } else { 0.12 }), width: 1.0, dash: vec![] });
        ops.push(Op::Text { text: f.apply(*t), x: plot.max_x() + 6.0, y: yy, anchor: Anchor::Leading, size: 10.0, bold: false, mono: false, color: secondary });
    }
    let bw = (slot * 0.32).clamp(3.0, 26.0);
    for (i, g) in groups.iter().enumerate() {
        let cx = plot.x + slot * (i as f64 + 0.5);
        let mut bar = |v: f64, x: f64, color: Rgba, dashed: bool| {
            let (y0, y1) = (y(0.0), y(v));
            let r = Rect { x, y: y0.min(y1), w: bw, h: (y1 - y0).abs().max(1.5) };
            if dashed {
                ops.push(Op::Fill { path: vec![Seg::Rect(r)], color: color.opacity(0.18) });
                ops.push(Op::Stroke { path: vec![Seg::Rect(r)], color, width: 1.2, dash: vec![3.0, 2.0] });
            } else {
                ops.push(Op::Fill { path: vec![Seg::Rect(r)], color });
            }
            if !compact_labels && slot >= 58.0 {
                ops.push(Op::Text { text: f.apply(v), x: x + bw / 2.0, y: if v >= 0.0 { y1 - 7.0 } else { y1 + 7.0 }, anchor: Anchor::Center, size: 9.0, bold: false, mono: false, color: secondary });
            }
        };
        let both = g.reported.is_some() && g.estimate.is_some();
        if let Some(r) = g.reported {
            bar(r, if both { cx - bw - 1.0 } else { cx - bw / 2.0 }, Rgba::hex(BLUE), false);
        }
        if let Some(e) = g.estimate {
            bar(e, if both { cx + 1.0 } else { cx - bw / 2.0 }, Rgba::hex(if g.forecast { ORANGE } else { GREY }), g.forecast);
        }
        ops.push(Op::Text { text: g.label.clone(), x: cx, y: plot.max_y() + 10.0, anchor: Anchor::Center, size: 10.0, bold: false, mono: false, color: if g.forecast { Rgba::hex(ORANGE) } else { secondary } });
    }
    ops
}

fn has_adjusted(f: &Financials) -> bool {
    f.quarterly.iter().any(|p| p.eps_actual.is_some())
}

pub fn source_note(f: &Financials) -> &'static str {
    if f.from_sec {
        "Sources: SEC EDGAR filings (reported), Yahoo Finance (estimates, adjusted EPS, valuation)."
    } else {
        "Source: Yahoo Finance. SEC filings weren't available for this company (e.g. non-US filer)."
    }
}

fn range_text(e: Option<&crate::financials::Estimate>, f: Format) -> String {
    let Some(e) = e else { return String::new() };
    let mut parts = vec![];
    if let (Some(l), Some(h)) = (e.low, e.high) {
        parts.push(format!("{}–{}", f.apply(l), f.apply(h)));
    }
    if let Some(n) = e.count {
        parts.push(format!("{n} analysts"));
    }
    if parts.is_empty() { String::new() } else { format!("  ({})", parts.join(", ")) }
}

fn day(t: f64) -> String {
    use chrono::TimeZone;
    chrono::Utc.timestamp_opt(t as i64, 0).single().map(|d| d.format("%b %-d, %Y").to_string()).unwrap_or_default()
}

/// The overview: stats, the next report's consensus, and two compact charts (last 8 quarters of revenue and EPS).
pub fn overview(f: &Financials, w: f64, dark: bool, phone: bool) -> Value {
    let p2 = |v: f64| format!("{v:.2}");
    let stats = [
        ("Market cap", f.market_cap.map(compact)),
        ("P/E (TTM)", f.trailing_pe.map(p2)),
        ("Forward P/E", f.forward_pe.map(p2)),
        ("EPS TTM (GAAP)", f.trailing_eps.map(eps)),
        ("Forward EPS (adj.)", f.forward_eps.map(eps)),
        ("Next earnings", f.next_earnings.map(|t| day(t) + if f.next_earnings_is_estimate { " (est.)" } else { "" })),
        ("Dividend yield", f.dividend_yield.filter(|y| *y > 0.0).map(|y| format!("{:.2}%", y * 100.0))),
    ];
    let small = |title: &str, g: Vec<BarGroup>, fm: Format| {
        let g: Vec<BarGroup> = g.iter().skip(g.len().saturating_sub(8)).cloned().collect();
        let any = g.iter().any(|x| x.reported.is_some() || x.estimate.is_some());
        json!({"title": title, "groups": g.iter().map(|x| x.to_json(fm)).collect::<Vec<_>>(), "ops": if any { crate::session::ops_json(&bar_chart(&g, fm, w, 170.0, dark, None, true)) } else { String::new() }, "height": 170})
    };
    let next = f.upcoming_quarter().map(|up| {
        let mut lines = vec![];
        if let Some(e) = up.eps_est.as_ref().and_then(|e| e.avg) {
            lines.push(format!("EPS consensus {}{}", eps(e), range_text(up.eps_est.as_ref(), Format::Eps)));
        }
        if let Some(r) = up.rev_est.as_ref().and_then(|e| e.avg) {
            lines.push(format!("Revenue consensus {}{}", compact(r), range_text(up.rev_est.as_ref(), Format::Compact)));
        }
        json!({"title": format!("Next report{}", f.next_earnings.map(|t| format!(" · {}", day(t))).unwrap_or_default()), "lines": lines})
    });
    json!({
        "stats": stats.iter().map(|(k, v)| json!([k, v.clone().unwrap_or("—".into())])).collect::<Vec<_>>(),
        "charts": [
            small("Revenue (quarterly)", groups(&f.quarterly, false, phone, |p| (p.revenue, p.rev_est.as_ref().and_then(|e| e.avg))), Format::Compact),
            small("EPS, adjusted (quarterly)", groups(&f.quarterly, false, phone, |p| (p.eps_actual, p.eps_est.as_ref().and_then(|e| e.avg))), Format::Eps),
        ],
        "next": next,
        "source": source_note(f),
    })
}

/// A metric card (MetricCard): "eps" (bases Adjusted / GAAP when adjusted EPS exists) or "revenue", quarterly or annual,
/// `shift` periods back from the latest, `window` periods wide.
#[allow(clippy::too_many_arguments)]
pub fn metric(f: &Financials, which: &str, annual: bool, basis: usize, shift: usize, window: usize, w: f64, dark: bool, hover: Option<usize>, phone: bool) -> Value {
    let (mut v, ops) = metric_parts(f, which, annual, basis, shift, window, w, dark, hover, phone);
    v["ops"] = json!(crate::session::ops_json(&ops));
    v
}

/// `metric` without the draw list serialized: the card's JSON and the chart's ops.
#[allow(clippy::too_many_arguments)]
pub fn metric_parts(f: &Financials, which: &str, annual: bool, basis: usize, shift: usize, window: usize, w: f64, dark: bool, hover: Option<usize>, phone: bool) -> (Value, Vec<Op>) {
    let periods = if annual { &f.annual } else { &f.quarterly };
    let adjusted = has_adjusted(f);
    let (title, bases, fm): (&str, Vec<&str>, Format) = if which == "revenue" { ("Revenue", vec![], Format::Compact) } else { ("EPS", if adjusted { vec!["Adjusted", "GAAP"] } else { vec!["GAAP"] }, Format::Eps) };
    let make = |b: usize| {
        if which == "revenue" {
            groups(periods, annual, phone, |p| (p.revenue, p.rev_est.as_ref().and_then(|e| e.avg)))
        } else {
            let adj = adjusted && b == 0;
            groups(periods, annual, phone, |p| (if adj { p.eps_actual } else { p.eps_gaap }, p.eps_est.as_ref().and_then(|e| e.avg)))
        }
    };
    // A basis without reported values (annual adjusted EPS isn't in the free data): the first one that has them.
    let mut basis = basis.min(bases.len().saturating_sub(1));
    if !make(basis).iter().any(|g| g.reported.is_some()) {
        if let Some(b) = (0..bases.len()).find(|b| make(*b).iter().any(|g| g.reported.is_some())) {
            basis = b;
        }
    }
    let all = make(basis);
    let max_shift = all.len().saturating_sub(window);
    let s = shift.min(max_shift);
    let end = all.len() - s;
    let visible: Vec<BarGroup> = all[end.saturating_sub(window)..end].to_vec();
    let has_est = all.iter().any(|g| g.estimate.is_some());
    let surprise = which == "revenue" || (adjusted && basis == 0);
    let note = if which == "revenue" {
        f.from_sec.then_some("Reported revenue from SEC 10-Q/10-K filings (Q4 = fiscal year minus Q1–Q3). Estimates: Yahoo consensus.")
    } else if adjusted && basis == 0 {
        Some("Adjusted (non-GAAP) EPS as reported to analysts; Yahoo's free data has the last 4 quarters. Switch to GAAP for 10 years of filings.")
    } else {
        Some("GAAP diluted EPS from SEC filings. Estimates are analysts' adjusted EPS, so surprises vs GAAP aren't shown.")
    };
    let v = json!({
        "title": title, "bases": bases, "basis": basis, "annual": annual, "shift": s, "maxShift": max_shift,
        "groups": visible.iter().map(|g| g.to_json(fm)).collect::<Vec<_>>(),
        "height": 210, "axisWidth": AXIS_W,
        "showEstimate": has_est, "showSurprise": surprise && has_est, "note": note,
    });
    (v, bar_chart(&visible, fm, w, 210.0, dark, hover, false))
}

/// Generated financials for offline screenshots: 12 reported quarters (beats and a miss), 2 forecast quarters, and
/// their fiscal years.
pub fn demo(now: f64) -> Financials {
    use crate::financials::{Estimate, FinPeriod};
    let q = 91.31 * 86_400.0;
    let last = now - 40.0 * 86_400.0;
    let mut f = Financials {
        name: Some("Demo Corp".into()),
        currency: Some("USD".into()),
        market_cap: Some(2.41e12),
        trailing_pe: Some(31.4),
        forward_pe: Some(27.9),
        trailing_eps: Some(6.42),
        forward_eps: Some(7.31),
        next_earnings: Some(now + 50.0 * 86_400.0),
        next_earnings_is_estimate: true,
        dividend_yield: Some(0.0052),
        dividend_rate: Some(0.96),
        estimate_sources: vec!["Yahoo".into()],
        ..Default::default()
    };
    for i in 0..14 {
        let end = last - (11 - i) as f64 * q;
        let base = 1.2 + i as f64 * 0.07;
        let mut p = if i < 12 { FinPeriod::new(end) } else { FinPeriod::estimate(end) };
        let est = base * if i % 4 == 2 { 1.06 } else { 0.96 };
        p.eps_est = Some(Estimate { avg: Some(est), high: Some(est * 1.08), low: Some(est * 0.93), count: Some(28) });
        p.rev_est = Some(Estimate { avg: Some(est * 4.1e10), high: None, low: None, count: Some(24) });
        if i < 12 {
            p.eps_actual = Some(base);
            p.eps_gaap = Some(base * 0.91);
            p.revenue = Some(base * 4.15e10);
        }
        f.quarterly.push(p);
    }
    for y in 0..4 {
        let end = last - (8 - y * 4) as f64 * q;
        let qs: Vec<&FinPeriod> = f.quarterly.iter().filter(|p| p.end <= end + 5.0 * 86_400.0 && p.end > end - 360.0 * 86_400.0).collect();
        let mut p = if qs.iter().all(|p| !p.is_estimate) && qs.len() == 4 { FinPeriod::new(end) } else { FinPeriod::estimate(end) };
        let sum = |g: &dyn Fn(&FinPeriod) -> Option<f64>| qs.iter().map(|p| g(p).unwrap_or(0.0)).sum::<f64>();
        if !p.is_estimate {
            p.eps_actual = Some(sum(&|p| p.eps_actual));
            p.eps_gaap = Some(sum(&|p| p.eps_gaap));
            p.revenue = Some(sum(&|p| p.revenue));
        }
        p.eps_est = Some(Estimate::avg(sum(&|p| p.eps_est.as_ref().and_then(|e| e.avg)) * 4.0 / qs.len().max(1) as f64));
        p.rev_est = Some(Estimate::avg(sum(&|p| p.rev_est.as_ref().and_then(|e| e.avg)) * 4.0 / qs.len().max(1) as f64));
        f.annual.push(p);
    }
    f
}
