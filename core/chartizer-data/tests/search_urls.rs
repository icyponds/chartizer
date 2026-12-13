//! The search's request URLs as searchSymbols built them (URLComponents query items for Yahoo's search,
//! `.urlPathAllowed` for the continuous future's chart), recorded in tests/fixtures/search-urls/swift-answers.json:
//! [typed text, search URL, chart URL of the text uppercased].

mod common;
use chartizer_data::net::{path_encode, query_encode};
use common::fixture;
use serde_json::Value;

#[test]
fn as_swift_built_them() {
    let a: Value = serde_json::from_slice(&fixture("search-urls", "swift-answers.json")).unwrap();
    for row in a.as_array().unwrap() {
        let raw = row[0].as_str().unwrap();
        let search = format!("https://query2.finance.yahoo.com/v1/finance/search?q={}&quotesCount=20&newsCount=0", query_encode(&raw.replace('!', "")));
        assert_eq!(search, row[1].as_str().unwrap(), "{raw}");
        let chart = format!("https://query1.finance.yahoo.com/v8/finance/chart/{}?range=5d&interval=1d", path_encode(&raw.to_uppercase()));
        assert_eq!(chart, row[2].as_str().unwrap(), "{raw}");
    }
}
