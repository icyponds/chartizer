//! The chart legend's numbers (ChartView.swift): which bar the legend reads (the one under the pointer, else the
//! latest), its change from the bar before, and a compare line's value there (in percent mode, as a percent of the
//! line's first value in view). The platforms format the texts (locale-aware) and lay the legend out.

use crate::chart::Frame;
use crate::Bar;

/// The bar the legend reads: the one under the pointer at (hx, hy) while it is left of the price axis (and, with
/// `need_y`, not above the chart), else the latest. None without bars.
pub fn index(f: &Frame, hover: Option<(f64, f64)>, n: usize, need_y: bool) -> Option<usize> {
    if n == 0 {
        return None;
    }
    match hover {
        Some((hx, hy)) if hx < f.plot.max_x() && (!need_y || hy >= 0.0) => Some(f.index(hx).clamp(0, n as i64 - 1) as usize),
        _ => Some(n - 1),
    }
}

/// Bar i's change from the close before, and that in percent (0 for the first bar or a zero close before).
pub fn change(bars: &[Bar], i: usize) -> (f64, f64) {
    if i == 0 || i >= bars.len() {
        return (0.0, 0.0);
    }
    let prev = bars[i - 1].close;
    let c = bars[i].close - prev;
    (c, if prev != 0.0 { c / prev * 100.0 } else { 0.0 })
}

/// A compare line's value at bar i (NaN when it has none); in percent mode the percent from its first value in view.
pub fn compare_value(f: &Frame, line: &[f64], i: usize) -> f64 {
    let v = if i < line.len() { line[i] } else { f64::NAN };
    if v.is_nan() || !f.opts.percent {
        return v;
    }
    let cb = (f.start..f.end).find(|k| *k < line.len() && !line[*k].is_nan()).map(|k| line[k]);
    f.label_from_v(f.v(v, cb))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::chart::{ChartOptions, Rect};

    #[test]
    fn values() {
        let plot = Rect { x: 0.0, y: 0.0, w: 100.0, h: 100.0 };
        let mut f = Frame { start: 0, end: 10, last_index: 9.0, per_bar: 10.0, lo: 0.0, hi: 1.0, plot, opts: ChartOptions::default(), base: 1.0 };
        assert_eq!(index(&f, None, 10, true), Some(9));
        assert_eq!(index(&f, Some((15.0, 5.0)), 10, true), Some(1));
        assert_eq!(index(&f, Some((15.0, -5.0)), 10, true), Some(9));
        assert_eq!(index(&f, Some((15.0, -5.0)), 10, false), Some(1));
        assert_eq!(index(&f, Some((100.0, 5.0)), 10, true), Some(9));
        assert_eq!(index(&f, None, 0, true), None);
        let b = |c: f64| Bar { time: 0.0, open: c, high: c, low: c, close: c, volume: 0.0 };
        assert_eq!(change(&[b(100.0), b(110.0)], 1), (10.0, 10.0));
        assert_eq!(change(&[b(100.0), b(110.0)], 0), (0.0, 0.0));
        let line = [f64::NAN, 50.0, 55.0];
        assert_eq!(compare_value(&f, &line, 2), 55.0);
        f.opts.percent = true;
        assert!((compare_value(&f, &line, 2) - 10.0).abs() < 1e-9);
        assert!(compare_value(&f, &line, 0).is_nan());
    }
}
