//! A symbol switch paints once, from the final data: newer bars for the chart already shown keep its view and take
//! the newest price, and the room for the next earnings date is decided once, when the chart opens.
use chartizer_core::model::{Bar, Interval};
use chartizer_core::session::{demo_bars, Session};
use chartizer_core::viewport::earnings_room;

fn session(symbol: &str) -> Session {
    let mut s = Session::new(false);
    s.symbol = symbol.into();
    s.interval = Interval::H1;
    s
}

/// The first data state, then a newer one (one more bar, the last close moved): the view keeps its candle width and
/// its right edge counted from the latest bar, and the last price is the newer data's.
#[test]
fn newer_bars_keep_the_view_and_take_the_newest_price() {
    let mut s = session("MU");
    let old = demo_bars(300, 7, Interval::H1);
    s.set_bars(old.clone());
    s.view_set(120.0, -6.0);
    let mut new = demo_bars(301, 7, Interval::H1);
    let last = new.len() - 1;
    new[last] = Bar { close: new[last].close + 0.4, ..new[last] };
    s.set_bars(new.clone());
    assert_eq!(s.chart.visible_count, 120.0);
    assert_eq!(s.chart.right_offset, -6.0);
    assert_eq!(s.chart.bars.last().unwrap().close, new[last].close);
    // A view scrolled back stays where it is too (counted from the latest bar).
    s.view_set(f64::NAN, 40.0);
    s.set_bars(new);
    assert_eq!((s.chart.visible_count, s.chart.right_offset), (120.0, 40.0));
}

/// Another symbol or timeframe opens at home: the shipped zoom and the right margin.
#[test]
fn a_new_symbol_or_timeframe_opens_at_home() {
    let mut s = session("SNPS");
    s.set_bars(demo_bars(300, 3, Interval::H1));
    s.view_set(80.0, 25.0);
    s.symbol = "MU".into();
    s.set_bars(demo_bars(300, 7, Interval::H1));
    let home = (s.chart.visible_count, s.chart.right_offset);
    assert_ne!(home, (80.0, 25.0));
    assert_eq!(home.1, -(s.prefs.right_margin as f64));
    s.view_set(80.0, 25.0);
    s.interval = Interval::D1;
    s.set_bars(demo_bars(300, 7, Interval::D1));
    assert_eq!((s.chart.visible_count, s.chart.right_offset), home);
}

#[test]
fn earnings_room_only_for_a_date_just_past_the_latest_bar() {
    // 20 bars ahead on a 150-bar view (within 30 %): the date shows with 3 bars to spare.
    assert_eq!(earnings_room(-6.0, 20.0, 150.0), -23.0);
    // Closer than the margin already leaves: home.
    assert_eq!(earnings_room(-6.0, 2.0, 150.0), -6.0);
    // Too far ahead, in the past, or unknown: home.
    assert_eq!(earnings_room(-6.0, 60.0, 150.0), -6.0);
    assert_eq!(earnings_room(-6.0, -5.0, 150.0), -6.0);
    assert_eq!(earnings_room(-6.0, f64::NAN, 150.0), -6.0);
}
