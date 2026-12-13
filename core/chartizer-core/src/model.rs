//! Market data types (Models.swift).

/// One OHLCV bar. `time` is seconds since 1970 (UTC), as Swift's `Date.timeIntervalSince1970`.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Bar {
    pub time: f64,
    pub open: f64,
    pub high: f64,
    pub low: f64,
    pub close: f64,
    pub volume: f64,
}
