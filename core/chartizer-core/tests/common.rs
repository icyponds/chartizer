//! Golden-file helpers shared by the tests.
#![allow(dead_code)]
use chartizer_core::Bar;
use serde_json::Value;

pub fn golden(name: &str) -> Value {
    let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../golden").join(name);
    serde_json::from_str(&std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{}: {e}", p.display()))).unwrap()
}

/// A number written as its bit pattern (16 hex digits) by the Swift exporter.
pub fn num(v: &Value) -> f64 {
    f64::from_bits(u64::from_str_radix(v.as_str().expect("hex number"), 16).unwrap())
}

pub fn nums(v: &Value) -> Vec<f64> {
    v.as_array().unwrap().iter().map(num).collect()
}

pub fn bars(v: &Value) -> Vec<Bar> {
    v.as_array()
        .unwrap()
        .iter()
        .map(|b| Bar {
            time: num(&b["t"]),
            open: num(&b["o"]),
            high: num(&b["h"]),
            low: num(&b["l"]),
            close: num(&b["c"]),
            volume: num(&b["v"]),
        })
        .collect()
}

/// Exact match, NaN equal to NaN. Reports the first difference.
pub fn assert_same(what: &str, got: &[f64], want: &[f64]) {
    assert_eq!(got.len(), want.len(), "{what}: length");
    for (i, (g, w)) in got.iter().zip(want).enumerate() {
        let same = (g.is_nan() && w.is_nan()) || g == w;
        assert!(same, "{what}[{i}]: got {g:?}, Swift {w:?}");
    }
}
