//! Yahoo quotes as the Swift app read them (YahooProvider.quotes, recorded in tests/fixtures/yahoo-quotes/
//! swift-answers.json): saved AAPL / SPY 15-minute answers with pre/post-market, an index, FX and a future, and odd
//! answers (a pre-market last bar, a null last time, no closes, no price), each read with and without the extended
//! session.

mod common;
use chartizer_data::parse_yahoo_quote;
use common::{fixture, hex};
use serde_json::{json, Value};

#[test]
fn as_swift_did() {
    let a: Value = serde_json::from_slice(&fixture("yahoo-quotes", "swift-answers.json")).unwrap();
    for n in ["aapl-15m", "spy-15m", "gspc", "eur", "es", "pre", "pre2", "regular", "lastnull", "noclose", "noprice", "nometa"] {
        let v: Value = chartizer_data::net::json(&fixture("yahoo-quotes", &format!("{n}.json"))).unwrap();
        for (ext, k) in [(true, "ext"), (false, "plain")] {
            let got = parse_yahoo_quote(&v["chart"]["result"][0], ext).map(|(q, m)| {
                json!({"price": hex(q.price), "prev": hex(q.previous_close), "ext": q.ext.map(hex), "extLabel": q.ext_label,
                       "name": m.name, "exchange": m.exchange, "currency": m.currency})
            });
            let mut want = a[format!("{n}|{k}")].clone();
            // The pre- / post-market session now comes from Yahoo's own trading periods in the answer, not from New
            // York hours: EUR/USD's answer says it has no pre/post-market, and the synthetic "pre" answers give no
            // periods, so none of them has an extended price.
            if k == "ext" && ["eur", "pre", "pre2"].contains(&n) {
                (want["ext"], want["extLabel"]) = (Value::Null, Value::Null);
            }
            assert_eq!(got.unwrap_or(Value::Null), want, "{n} {k}");
        }
    }
}

/// The quote's times and session come from Yahoo's answer: regularMarketTime, the last bar's time, and the trading
/// periods the answer gives (no hours of the day).
#[test]
fn times_and_session_from_the_answer() {
    let v: Value = chartizer_data::net::json(&fixture("yahoo-quotes", "aapl-15m.json")).unwrap();
    let (q, _) = parse_yahoo_quote(&v["chart"]["result"][0], true).unwrap();
    assert_eq!((q.time, q.ext_time), (Some(1_797_022_801.0), Some(1_797_037_173.0)));
    assert_eq!((q.ext_label, q.session), (Some("post"), Some("post")));
    // Without the extended session: the regular price, traded at the end of Yahoo's regular period.
    let (q, _) = parse_yahoo_quote(&v["chart"]["result"][0], false).unwrap();
    assert_eq!((q.ext, q.session), (None, Some("closed")));
    // A currency: Yahoo says it has no pre/post-market, so no session is claimed.
    let v: Value = chartizer_data::net::json(&fixture("yahoo-quotes", "eur.json")).unwrap();
    let (q, _) = parse_yahoo_quote(&v["chart"]["result"][0], true).unwrap();
    assert_eq!((q.ext, q.session), (None, None));

    // The per-day periods (meta.tradingPeriods) count as well as the current one.
    let meta = json!({"tradingPeriods": {
        "pre": [[{"start": 100, "end": 200}], [{"start": 1100, "end": 1200}]],
        "regular": [[{"start": 200, "end": 500}], [{"start": 1200, "end": 1500}]],
        "post": [[{"start": 500, "end": 700}], [{"start": 1500, "end": 1700}]]}});
    let m = meta.as_object().unwrap();
    let s = |t: f64| chartizer_data::yahoo_session(m, t);
    assert_eq!([s(150.0), s(300.0), s(600.0), s(900.0), s(1150.0), s(1600.0)], [Some("pre"), Some("regular"), Some("post"), Some("overnight"), Some("pre"), Some("post")]);
    assert_eq!(chartizer_data::yahoo_session(json!({}).as_object().unwrap(), 300.0), None, "no periods: nothing claimed");
}
