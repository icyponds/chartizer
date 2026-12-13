use chartizer_core::fin_view::{self, axis_scale, period_label};

#[test]
fn labels_and_axis() {
    // 2025-09-27 (a fiscal quarter end) → Q3 '25; a fiscal year ending then → FY 2025 / FY'25.
    let t = 1_758_931_200.0;
    assert_eq!(period_label(t, false, false), "Q3 '25");
    assert_eq!(period_label(t, true, false), "FY 2025");
    assert_eq!(period_label(t, true, true), "FY'25");
    let (lo, hi, ticks) = axis_scale(0.0, 2.36, 4);
    assert_eq!((lo, hi), (0.0, 3.0));
    assert_eq!(ticks, vec![0.0, 1.0, 2.0, 3.0]);
}

#[test]
fn metric_cards_from_demo() {
    let f = fin_view::demo(1.765e9);
    let eps = fin_view::metric(&f, "eps", false, 0, 0, 10, 700.0, false, None, false);
    let g = eps["groups"].as_array().unwrap();
    assert_eq!(g.len(), 10);
    assert_eq!(eps["bases"], serde_json::json!(["Adjusted", "GAAP"]));
    assert!(g.last().unwrap()["forecast"].as_bool().unwrap());
    assert!(g.iter().any(|x| x["surprise"].as_f64().is_some_and(|s| s < 0.0)));
    // Scrolled back: the window ends 4 periods earlier.
    let back = fin_view::metric(&f, "eps", false, 0, 4, 10, 700.0, false, None, false);
    assert_eq!(back["shift"], 4);
    assert!(!back["groups"].as_array().unwrap().last().unwrap()["forecast"].as_bool().unwrap());
    let rev = fin_view::metric(&f, "revenue", true, 0, 0, 7, 700.0, true, Some(1), false);
    assert!(rev["groups"].as_array().unwrap()[0]["label"].as_str().unwrap().starts_with("FY "));
    assert!(!rev["ops"].as_str().unwrap().is_empty());
    let o = fin_view::overview(&f, 400.0, false, false);
    assert_eq!(o["stats"][0], serde_json::json!(["Market cap", "2.41T"]));
    assert!(o["next"]["lines"][0].as_str().unwrap().starts_with("EPS consensus"));
}

#[test]
fn draw_list_json_round_trip() {
    use chartizer_core::session::{ops_from_str, ops_json};
    let f = fin_view::demo(1.765e9);
    let g = fin_view::groups(&f.quarterly, false, false, |p| {
        (p.eps_actual, p.eps_est.as_ref().and_then(|e| e.avg))
    });
    let ops = fin_view::bar_chart(
        &g,
        fin_view::Format::Eps,
        700.0,
        210.0,
        true,
        Some(2),
        false,
    );
    let back = ops_from_str(&ops_json(&ops));
    assert_eq!(back.len(), ops.len());
    // Numbers are rounded to 0.01 and colors to 4 decimals on the way out: a second trip is exact.
    assert_eq!(ops_json(&back), ops_json(&ops));
}
