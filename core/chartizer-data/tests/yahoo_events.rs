//! The D / E markers as the Swift app read them (YahooProvider.events and SECEarnings, recorded in
//! tests/fixtures/yahoo-events/swift-answers.json): Yahoo's dividends and earnings (saved AAPL and COST answers, an
//! error answer, odd rows), SEC's ticker list and 8-K item 2.02 filings (a trimmed AAPL submissions file, lenient
//! dates, a null column), and the two merged.

mod common;
use chartizer_core::events::{ChartEvent, EventKind};
use chartizer_data::{parse_sec_earnings, parse_sec_tickers, parse_yahoo_events};
use common::{fixture, hex};
use serde_json::{json, Value};

fn v(n: &str) -> Value {
    chartizer_data::net::json(&fixture("yahoo-events", n)).unwrap()
}

fn enc(e: &[ChartEvent]) -> Value {
    json!(e
        .iter()
        .map(|e| json!([hex(e.time), if e.kind == EventKind::Dividend { "dividend" } else { "earnings" }, e.value.map(hex), e.estimate.map(hex)]))
        .collect::<Vec<_>>())
}

#[test]
fn as_swift_did() {
    let a = v("swift-answers.json");
    for n in ["AAPL.json", "COST.json", "bad.json", "edge.json"] {
        assert_eq!(enc(&parse_yahoo_events(&v(n)["chart"]["result"][0])), a[format!("yahoo:{n}")], "{n}");
    }
    for n in ["sec-sub.json", "sec-sub-edge.json", "sec-sub-null.json", "AAPL.json"] {
        assert_eq!(enc(&parse_sec_earnings(&v(n))), a[format!("sec:{n}")], "{n}");
    }
    let t: serde_json::Map<String, Value> = parse_sec_tickers(&v("sec-tickers.json")).into_iter().map(|(k, c)| (k, json!(c))).collect();
    assert_eq!(Value::Object(t), a["tickers"]);
    let mut all = parse_yahoo_events(&v("AAPL.json")["chart"]["result"][0]);
    all.extend(parse_sec_earnings(&v("sec-sub.json")));
    all.sort_by(|x, y| x.time.total_cmp(&y.time));
    assert_eq!(enc(&all), a["combined"]);
}

#[test]
fn only_for_yahoo_symbols() {
    // No requests at all for the series other sources serve.
    for s in ["CRYPTOCAP:TOTAL", "COINBASE:BTCUSD", "US10Y", "FRED:SOFR", "DERIBIT:DVOL", "NVDA/AMD"] {
        assert!(chartizer_data::events(s, "").is_empty(), "{s}");
    }
}
