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

/// Validation 2026-12-16: a real AAPL daily chart on Linux and Windows had no E bubbles. Why: with no SEC contact
/// address (the owner keeps it empty) SEC refuses its ticker list (HTTP 403), so no earnings dates came at all. Now
/// SEC isn't asked without an address, and Nasdaq's report days (with EPS and consensus) serve on every platform.
#[test]
fn earnings_without_a_sec_contact() {
    use chartizer_data::net;
    use std::sync::{Arc, Mutex};
    let seen: Arc<Mutex<Vec<String>>> = Arc::new(Mutex::new(vec![]));
    let rec = seen.clone();
    let nasdaq = br#"{"data":{"symbol":"zzev","earningsSurpriseTable":{"rows":[
        {"fiscalQtrEnd":"Sep 2026","dateReported":"11/2/2026","eps":2.05,"consensusForecast":"1.98","percentageSurprise":"3.54"},
        {"fiscalQtrEnd":"Jun 2026","dateReported":"7/30/2026","eps":1.91,"consensusForecast":"1.88"},
        {"fiscalQtrEnd":"Mar 2026","dateReported":"bad","eps":2.01,"consensusForecast":"1.92"}]}}}"#
        .to_vec();
    let div = br#"{"chart":{"result":[{"meta":{"symbol":"ZZEV"},"timestamp":[],"events":{"dividends":{"1786000000":{"amount":0.26,"date":1786000000}}}}],"error":null}}"#.to_vec();
    net::set_transport(Some(Box::new(move |r: &net::Request| {
        rec.lock().unwrap().push(r.url.to_string());
        if r.url.contains("api.nasdaq.com/api/company/ZZEV/earnings-surprise") {
            return Ok((200, nasdaq.clone()));
        }
        if r.url.contains("finance.yahoo.com/v8/finance/chart/ZZEV") {
            return Ok((200, div.clone()));
        }
        if r.url.contains("sec.gov") {
            return Ok((403, b"Your request has been identified as part of a network automated tool".to_vec()));
        }
        Err(format!("offline: {}", r.url))
    })));
    let e = chartizer_data::events("ZZEV", "");
    let urls = seen.lock().unwrap().clone();
    net::set_transport(None);
    assert!(!urls.iter().any(|u| u.contains("sec.gov")), "SEC isn't asked without a contact address: {urls:?}");
    let earn: Vec<_> = e.iter().filter(|x| x.kind == EventKind::Earnings).collect();
    assert_eq!(earn.len(), 2, "{e:?}");
    assert_eq!((earn[1].value, earn[1].estimate), (Some(2.05), Some(1.98)));
    assert_eq!(earn[0].time, net::ny_day("2026-07-30").unwrap());
    assert!(e.iter().any(|x| x.kind == EventKind::Dividend));

    // SEC's filings (no numbers) and Nasdaq's report days: Nasdaq's replaces a filing within 3 days.
    let at = |d: &str, v: Option<f64>| ChartEvent { time: net::ny_day(d).unwrap(), kind: EventKind::Earnings, value: v, estimate: None };
    let m = chartizer_data::merge_earnings(vec![at("2026-07-31", None), at("2025-10-30", None)], vec![at("2026-07-30", Some(1.0))]);
    assert_eq!(m.iter().map(|x| x.value).collect::<Vec<_>>(), vec![None, Some(1.0)]);
}
