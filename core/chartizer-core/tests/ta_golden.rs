mod common;
use chartizer_core::ta;
use common::*;

#[test]
fn ta_matches_swift() {
    let g = golden("ta.json");
    let b = bars(&g["bars"]);
    let x = nums(&g["x"]);
    assert_same("true_range", &ta::true_range(&b), &nums(&g["true_range"]));
    for c in g["cases"].as_array().unwrap() {
        let n = c["n"].as_u64().unwrap() as usize;
        let check = |name: &str, got: Vec<f64>| assert_same(&format!("{name}({n})"), &got, &nums(&c[name]));
        check("sma", ta::sma(&x, n));
        check("ema", ta::ema(&x, n));
        check("rma", ta::rma(&x, n));
        check("wma", ta::wma(&x, n));
        check("stdev", ta::stdev(&x, n));
        check("highest", ta::highest(&x, n));
        check("lowest", ta::lowest(&x, n));
        check("rsi", ta::rsi(&x, n));
        check("change", ta::change(&x, n));
        check("atr", ta::atr(&b, n));
    }
}
