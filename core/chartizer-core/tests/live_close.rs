//! Which price moves the chart's newest bar between reloads (symbols.rs `live_close`, Store.patchLastBar): the
//! extended-hours price on the bar its trade falls in, after the regular trade; the regular price everywhere else.
//! Decided from the quote's own times: no hours of the day.
use chartizer_core::symbols::live_close;

// Monday 2026-12-14 (New York is UTC-5); the times below are only test data.
const DAY: f64 = 1_797_206_400.0;
const fn ny(h: f64, m: f64) -> f64 {
    DAY + (h + 5.0) * 3600.0 + m * 60.0
}
const M15: f64 = 900.0;
/// The regular session's last trade, 15:59:59.
const CLOSE: Option<f64> = Some(ny(15.0, 59.0) + 59.0);

#[test]
fn a_bar_with_the_regular_trade_takes_the_regular_price() {
    assert_eq!(live_close(ny(15.0, 45.0), M15, 332.67, CLOSE, Some(333.21), Some(ny(16.0, 5.0))), 332.67, "the last regular bar");
    assert_eq!(live_close(ny(10.0, 30.0), M15, 332.67, Some(ny(10.0, 31.0)), None, None), 332.67);
}

#[test]
fn the_bar_the_extended_trade_falls_in_takes_it() {
    assert_eq!(live_close(ny(16.0, 0.0), M15, 332.67, CLOSE, Some(333.21), Some(ny(16.0, 5.0))), 333.21);
    assert_eq!(live_close(ny(19.0, 0.0), M15, 332.67, CLOSE, Some(333.21), Some(ny(19.0, 10.0))), 333.21);
    // The next morning's pre-market trade on its own bar (the regular trade was yesterday's).
    assert_eq!(live_close(ny(7.0, 0.0) + 86400.0, M15, 332.67, CLOSE, Some(331.5), Some(ny(7.0, 2.0) + 86400.0)), 331.5);
    // Not into an older bar: a pre-market trade isn't written over yesterday's post-market bar.
    assert_eq!(live_close(ny(19.0, 45.0), M15, 332.67, CLOSE, Some(331.5), Some(ny(7.0, 2.0) + 86400.0)), 332.67);
    // No time for the regular trade: the extended trade's bar still takes it.
    assert_eq!(live_close(ny(16.0, 0.0), M15, 332.67, None, Some(333.21), Some(ny(16.0, 5.0))), 333.21);
}

#[test]
fn without_times_extended_prices_or_on_daily_charts_the_regular_price() {
    assert_eq!(live_close(ny(16.0, 0.0), M15, 332.67, CLOSE, Some(333.21), None), 332.67, "no trade time: nothing assumed");
    assert_eq!(live_close(ny(16.0, 0.0), M15, 332.67, CLOSE, None, None), 332.67);
    assert_eq!(live_close(ny(16.0, 0.0), M15, 332.67, CLOSE, Some(f64::NAN), Some(ny(16.0, 5.0))), 332.67);
    assert_eq!(live_close(ny(16.0, 0.0), M15, 332.67, CLOSE, Some(0.0), Some(ny(16.0, 5.0))), 332.67);
    assert_eq!(live_close(DAY, 0.0, 332.67, CLOSE, Some(333.21), Some(ny(16.0, 5.0))), 332.67, "daily bars");
}
