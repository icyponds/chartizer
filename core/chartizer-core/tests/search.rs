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

#[test]
fn futures_names_lose_their_contract_month_as_swift_cut_it() {
    let cut = |s: &str| {
        let mut n = s.to_string();
        chartizer_core::search::strip_contract_month(&mut n);
        n
    };
    assert_eq!(cut("Micro Gold Futures,Feb-2027"), "Micro Gold Futures");
    assert_eq!(cut("Crude Oil, Jan-27"), "Crude Oil");
    assert_eq!(cut("Platinum,Apr-27\n"), "Platinum\n"); // ICU's `$` before a final line terminator
    assert_eq!(cut("Corn, Jul-٢٠٢٧"), "Corn"); // `\d` is any decimal digit
    assert_eq!(cut("Gold,Feb-20270"), "Gold,Feb-20270");
    assert_eq!(cut("Silver,feb-27"), "Silver,feb-27");
    assert_eq!(cut("Copper,Mar-27 "), "Copper,Mar-27 ");
    assert_eq!(cut("Soy,Aug-27,Sep-27"), "Soy,Aug-27");
}

#[test]
fn the_swift_search_steps_keep_swifts_order() {
    use chartizer_core::search::{assemble, local, matches};
    let m = matches("cl1!", &["CL1!".into(), "###x".into(), "CL1!".into()], now());
    assert_eq!(m.builtin.len(), 1);
    assert_eq!(m.watchlist.len(), 2);
    assert_eq!(m.continuous, None);
    assert_eq!(local(m.builtin.clone(), m.watchlist.clone()).len(), 1);
    let m = matches("6E2!", &[], now());
    assert_eq!(m.continuous.as_deref(), Some("6E2!"));
    assert!(matches("CL2!\n", &[], now()).continuous.is_none());
    assert!(matches(" \t ", &["A".into()], now()).watchlist.is_empty());
    let c = chartizer_core::search::continuous_hit("6E2!", &json!({"chart": {"result": [{"meta": {"exchangeName": "CME"}}]}}), now()).unwrap();
    assert_eq!(c.name, "6E continuous futures");
    let out = assemble(vec![], Some(c), vec![], vec![], vec![]);
    assert_eq!(out[0].symbol, "6E2!");
}
