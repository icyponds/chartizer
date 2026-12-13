//! Yahoo's crumb session on the ureq path (its own cookie store per named session, `net::send_in`): financials and
//! an options chain, live. `cargo test -p chartizer-data --test session_live -- --ignored`. The Mac and iPhone path
//! (URLSession's jar) is checked by RustDataTests.testLiveSessionFetchesThroughRust.

#[test]
#[ignore]
fn crumb_session_live() {
    let f = chartizer_data::financials("AAPL", "").expect("financials");
    assert!(f.market_cap.unwrap_or(0.0) > 1e11, "market cap from quoteSummary (crumb session)");
    assert!(!f.quarterly.is_empty());
    let c = chartizer_data::options("AAPL", None).expect("chain");
    assert!(!c.calls.is_empty());
}
