mod common;
use chartizer_core::sync::merge_json;
use common::*;
use serde_json::Value;

/// Same JSON: numbers by value, everything else exactly (true is not 1 here).
fn strict(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => x.as_f64() == y.as_f64(),
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| strict(p, q)),
        (Value::Object(x), Value::Object(y)) => x.len() == y.len() && x.iter().all(|(k, v)| y.get(k).is_some_and(|w| strict(v, w))),
        _ => a == b,
    }
}

#[test]
fn merge_matches_swift() {
    let g = golden("sync.json");
    for c in g["cases"].as_array().unwrap() {
        let lo: Vec<&str> = c["local_only"].as_array().unwrap().iter().map(|x| x.as_str().unwrap()).collect();
        let got = merge_json(c["base"].as_str(), c["local"].as_str().unwrap(), c["remote"].as_str().unwrap(), c["local_newer"].as_bool().unwrap(), &lo)
            .unwrap();
        // Byte for byte the text the Mac wrote.
        assert_eq!(got, c["out"].as_str().unwrap(), "merge {c}");
        let got: Value = serde_json::from_str(&got).unwrap();
        let want: Value = serde_json::from_str(c["out"].as_str().unwrap()).unwrap();
        assert!(strict(&got, &want), "merge {c}\n got {got}\nwant {want}");
    }
}
