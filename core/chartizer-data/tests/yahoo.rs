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

#[test]
fn coinbase_rows() {
    let rows: Vec<serde_json::Value> = serde_json::from_str("[[200,9,12,10,11,5],[100,8,11,9,10,4],[200,9,12,10,11,5]]").unwrap();
    let b = coinbase::parse(&rows);
    assert_eq!(b.len(), 2);
    assert_eq!((b[0].time, b[0].open, b[0].high, b[0].low, b[0].close, b[0].volume), (100.0, 9.0, 11.0, 8.0, 10.0, 4.0));
    assert_eq!(coinbase::plan(Interval::M3), (60, 7));
    assert_eq!(coinbase::plan(Interval::H4), (3600, 15));
    assert_eq!(coinbase::plan(Interval::H12), (21600, 12));
    assert_eq!(coinbase::plan(Interval::W1), (86400, 14));
}

#[test]
#[ignore]
fn live_btc() {
    let b = bars("COINBASE:BTCUSD", Interval::D1, false).unwrap();
    assert!(b.len() > 2000, "{}", b.len());
    assert!(quote("COINBASE:ETHUSD").unwrap().price > 0.0);
}

/// Live: `cargo test -p chartizer-data -- --ignored live_options`.
#[test]
#[ignore]
fn live_options_spy() {
    let c = options("SPY", None).unwrap();
    assert!(c.underlying > 0.0 && c.expiries.len() > 5 && !c.calls.is_empty(), "{c:?}");
    assert!(c.atm_iv().is_some_and(|v| v > 0.03 && v < 1.5));
}

#[test]
#[ignore]
fn live_options_btc() {
    let c = options("BTC-USD", None).unwrap();
    assert!(c.underlying > 1000.0 && c.multiplier == 1.0 && !c.puts.is_empty());
    assert!(c.atm_iv().is_some());
}

#[test]
#[ignore]
fn live_curve_crude() {
    use chartizer_core::futures::{CurveSpec, Now};
    let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_secs_f64();
    let spec = CurveSpec::of("CL1!", Now::new(t, chrono_tz::America::New_York)).unwrap();
    let cs = chartizer_data::curve(&spec);
    assert!(cs.len() >= 12, "{} contracts", cs.len());
    assert!(cs.windows(2).all(|w| w[0].month < w[1].month));
}
