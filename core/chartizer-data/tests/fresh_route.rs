//! The router's quotes when a broker and Yahoo both carry a symbol (router.rs `stocks_quotes`, fresh.rs): the
//! freshest wins, judged from the two answers' own timestamps; the label says which and its session. Offline: a fake
//! broker transport and a fake Yahoo answer (the saved AAPL 15-minute chart, whose newest bar is an after-hours one
//! at 1797037173).

mod common;
use chartizer_data::broker::http::Fake;
use chartizer_data::broker::{self, label, set_credential, BrokerId, Creds};
use chartizer_data::{net, router};
use std::sync::Arc;

fn tradier(trade_ms: i64) -> String {
    format!(r#"{{"quotes": {{"quote": {{"symbol": "AAPL", "last": 251.0, "prevclose": 248.5, "trade_date": {trade_ms}}}}}}}"#)
}

fn quotes(brokers: bool) -> chartizer_data::Quote {
    let r = router::Route { extended: false, brokers };
    router::quotes(&["AAPL".to_string()], r, chrono_tz::America::New_York, &mut router::Notes::default())["AAPL"]
}

#[test]
fn the_freshest_source_serves_the_quote() {
    let yahoo = common::fixture("yahoo-quotes", "aapl-15m.json");
    net::set_transport(Some(Box::new(move |r: &net::Request| {
        if r.url.contains("finance.yahoo.com/v8/finance/chart/AAPL") { Ok((200, yahoo.clone())) } else { Err(format!("offline: {}", r.url)) }
    })));
    set_credential(BrokerId::Tradier, Some(Creds::parse(r#"{"token": "dummy-tradier-token"}"#)));
    let at = |ms: i64| {
        let f = Arc::new(Fake::new().on("api.tradier.com/v1/markets/quotes", 200, &tradier(ms)));
        broker::set_transport(Some(f.clone()));
        f
    };

    // The broker's last trade is the close (15:59:59); Yahoo has an after-hours trade at 1797037173: Yahoo's quote.
    let f = at(1_797_022_799_000);
    let q = quotes(true);
    assert_eq!(f.requests().len(), 1, "the broker is asked as before");
    assert_eq!((q.price, q.ext.is_some(), q.ext_label), (338.65, true, Some("post")));
    assert_eq!(label("AAPL").as_deref(), Some("Yahoo · after hours"));

    // The broker's trade is 30 s newer than Yahoo's: within the tolerance either way, the broker (higher priority).
    at(1_797_037_203_000);
    let q = quotes(true);
    assert_eq!(q.price, 251.0);
    assert_eq!(label("AAPL").as_deref(), Some("Tradier quotes · Yahoo history"), "Tradier's quote says no session");

    // The broker fails: Yahoo, at once.
    broker::set_transport(Some(Arc::new(Fake::new().on("api.tradier.com", 500, "busy"))));
    assert_eq!(quotes(true).price, 338.65);
    assert_eq!(label("AAPL").as_deref(), Some("Yahoo · after hours"));

    // Its timestamp moves ahead again: back to the broker.
    at(1_797_040_000_000);
    assert_eq!(quotes(true).price, 251.0);

    // Brokers not in play for this call (the shell asked without them): Yahoo, and the broker isn't asked.
    let f = at(1_797_050_000_000);
    assert_eq!(quotes(false).price, 338.65);
    assert!(f.requests().is_empty());

    broker::disconnect(BrokerId::Tradier);
    broker::set_transport(None);
    net::set_transport(None);
}
