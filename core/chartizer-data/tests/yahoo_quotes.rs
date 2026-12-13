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
            assert_eq!(got.unwrap_or(Value::Null), a[format!("{n}|{k}")], "{n} {k}");
        }
    }
}
