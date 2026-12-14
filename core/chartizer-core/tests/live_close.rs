//! Which price moves the chart's newest bar between reloads (symbols.rs `live_close`, Store.patchLastBar): the
//! after-hours price on an after-hours bar, the regular price everywhere else.
use chartizer_core::symbols::live_close;

// Monday 2026-12-14 (New York is UTC-5).
const DAY: f64 = 1_797_206_400.0;
const fn ny(h: f64, m: f64) -> f64 {
    DAY + (h + 5.0) * 3600.0 + m * 60.0
}

#[test]
fn regular_hours_bar_takes_the_regular_price() {
    assert_eq!(live_close(ny(15.0, 30.0), true, 332.67, Some(333.21), Some("post")), 332.67, "the last regular bar after the close");
    assert_eq!(live_close(ny(10.0, 30.0), true, 332.67, None, None), 332.67);
}

#[test]
fn post_and_pre_market_bars_take_the_extended_price() {
    assert_eq!(live_close(ny(16.0, 0.0), true, 332.67, Some(333.21), Some("post")), 333.21);
    assert_eq!(live_close(ny(19.0, 0.0), true, 332.67, Some(333.21), Some("post")), 333.21);
    assert_eq!(live_close(ny(7.0, 0.0), true, 332.67, Some(331.5), Some("pre")), 331.5);
    // The session must match: a pre-market price isn't written over yesterday's post-market bar.
    assert_eq!(live_close(ny(19.0, 0.0), true, 332.67, Some(331.5), Some("pre")), 332.67);
    // No extended price yet (or a bad one): the regular price.
    assert_eq!(live_close(ny(16.0, 0.0), true, 332.67, None, None), 332.67);
    assert_eq!(live_close(ny(16.0, 0.0), true, 332.67, Some(f64::NAN), Some("post")), 332.67);
    assert_eq!(live_close(ny(16.0, 0.0), true, 332.67, Some(0.0), Some("post")), 332.67);
}

#[test]
fn without_extended_bars_or_on_daily_charts_the_regular_price() {
    // Extended hours off: the newest bar is the last regular one, whatever the quote says.
    assert_eq!(live_close(ny(15.0, 30.0), true, 332.67, Some(333.21), Some("post")), 332.67);
    // Daily bars (their time is the session's day) never take the extended price.
    assert_eq!(live_close(DAY, false, 332.67, Some(333.21), Some("post")), 332.67);
    assert_eq!(live_close(ny(16.0, 0.0), false, 332.67, Some(333.21), Some("post")), 332.67);
}
