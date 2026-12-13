use chartizer_core::futures::Now;
use chartizer_core::search::*;
use serde_json::json;

fn now() -> Now {
    Now::new(1_765_000_000.0, chrono_tz::America::New_York)
}

#[test]
fn local_search_matches_symbols_names_and_keywords() {
    let h = search_local("crude", &[], now());
    assert_eq!(h[0].symbol, "CL1!");
    assert!(h[0].exchange.contains("NYMEX"), "{}", h[0].exchange);
    let h = search_local("us10", &[], now());
    assert_eq!(h[0].name, "US 10-Year Yield");
    let h = search_local("ms", &["MSFT".into(), "AAPL".into()], now());
    assert!(h.iter().any(|x| x.symbol == "MSFT"));
    assert!(!h.iter().any(|x| x.symbol == "AAPL"));
    assert!(search_local("  ", &[], now()).is_empty());
}

#[test]
fn yahoo_search_answer_becomes_hits() {
    let v = json!({"quotes": [
        {"symbol": "7203.T", "quoteType": "EQUITY", "shortname": "TOYOTA MOTOR CORP", "exchange": "JPX"},
        {"symbol": "BTC-USD", "quoteType": "CRYPTOCURRENCY", "shortname": "Bitcoin USD", "exchange": "CCC", "exchDisp": "CCC"},
        {"symbol": "MGC=F", "quoteType": "FUTURE", "shortname": "Micro Gold Futures,Feb-2027", "exchange": "CMX"},
        {"symbol": "AAPL250117C00150000", "quoteType": "OPTION"},
        {"symbol": "SPY", "quoteType": "ETF", "longname": "SPDR S&P 500"}
    ]});
    let h = parse_yahoo_search(&v, now());
    assert_eq!(h.len(), 4);
    assert_eq!((h[0].exchange.as_str(), h[0].kind.as_str()), ("🇯🇵 Tokyo", "stock"));
    assert_eq!(h[1].symbol, "COINBASE:BTCUSD");
    assert_eq!((h[2].symbol.as_str(), h[2].name.as_str(), h[2].exchange.as_str()), ("MGC1!", "Micro Gold Futures", "🇺🇸 COMEX"));
    assert_eq!((h[3].name.as_str(), h[3].kind.as_str()), ("SPDR S&P 500", "ETF"));
    assert!(is_continuous_future("cl1!") && is_continuous_future("6E2!") && !is_continuous_future("ABCDE1!"));
}
