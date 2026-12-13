use chartizer_core::Interval;
use chartizer_data::*;

#[test]
fn parses_a_chart_result() {
    let v: serde_json::Value = serde_json::json!({
        "meta": {"currency": "USD", "regularMarketPrice": 101.5},
        "timestamp": [1700000000, 1700086400, 1700172800, 1700259200],
        "indicators": {"quote": [{
            "open": [100.0, 101.0, null, 102.0], "high": [101.0, 102.0, 103.0, "103.5"],
            "low": [99.0, 100.5, 101.0, 101.5], "close": [100.5, 101.8, 102.0, 103.0], "volume": [1000, null, 3000, 4000]
        }]}
    });
    let b = parse_yahoo_bars(&v);
    assert_eq!(b.len(), 3);
    assert_eq!(b[1].volume, 0.0);
    assert_eq!(b[2].high, 103.5);
    let fx = fix_fx_daily_closes(&b, Some(104.0));
    assert_eq!(fx[0].close, 101.0);
    assert_eq!(fx[2].close, 104.0);
    assert_eq!(fx[2].high, 104.0);
}

#[test]
fn requests_by_timeframe() {
    assert_eq!(yahoo_request(Interval::M1), ("7d", "1m"));
    assert_eq!(yahoo_request(Interval::M45), ("60d", "15m"));
    assert_eq!(yahoo_request(Interval::H4), ("730d", "60m"));
    assert_eq!(yahoo_request(Interval::W2), ("max", "1wk"));
    assert_eq!(yahoo_request(Interval::Mo3), ("max", "1d"));
}

/// Live: `cargo test -p chartizer-data -- --ignored`.
#[test]
#[ignore]
fn live_spy() {
    let b = bars("SPY", Interval::D1, false).unwrap();
    assert!(b.len() > 1000);
    let q = quote("SPY").unwrap();
    assert!(q.price > 0.0);
}
