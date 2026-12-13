//! FRED's CSV read as the Swift app read it (FREDProvider, recorded in tests/fixtures/fred/swift-answers.json from a
//! saved download and a file of odd rows: CR LF, missing values, signs, hexadecimal and infinite values, short dates).

use serde_json::Value;

mod common;
use common::{fixture, hexes};

#[test]
fn reads_as_swift_did() {
    let answers: Value = serde_json::from_slice(&fixture("fred", "swift-answers.json")).unwrap();
    for name in ["DGS10.csv", "edge.csv"] {
        let got = hexes(&chartizer_data::fred::parse(&fixture("fred", name)));
        let want: Vec<Vec<String>> = serde_json::from_value(answers[name].clone()).unwrap();
        assert_eq!(got.len(), want.len(), "{name}");
        for (i, (g, w)) in got.iter().zip(&want).enumerate() {
            assert_eq!(g, w, "{name} row {i}");
        }
    }
}

#[test]
fn swift_doubles() {
    use chartizer_data::net::swift_double as d;
    assert_eq!(d("0x1p3"), Some(8.0));
    assert_eq!(d("-0x1.8p1"), Some(-3.0));
    assert_eq!(d("0x.8"), Some(0.5));
    assert_eq!(d("+-1"), None);
    assert_eq!(d(" 1"), None);
    assert_eq!(d("."), None);
}

/// Live: `cargo test -p chartizer-data --test fred -- --ignored` (FRED answers only some TLS stacks: on the Mac and
/// iOS the request goes through URLSession).
#[test]
#[ignore]
fn live() {
    let b = chartizer_data::fred::bars("FRED:DGS10", chartizer_core::Interval::D1).unwrap();
    assert!(b.len() > 1000);
}
