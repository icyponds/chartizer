//! settings.json and the first-run check (ui_state.rs); the Swift app's answers are checked by SettingsModelTests.
use chartizer_core::ui_state as u;
use chartizer_core::watchlist;
use serde_json::json;

#[test]
fn settings_text_and_rules() {
    let t = u::settings_text(&json!({"locked": false, "compareSymbols": [], "zoom": {"b|w": 7.5, "a|ps": 1e20}}));
    assert_eq!(t, "{\n  \"compareSymbols\" : [\n\n  ],\n  \"locked\" : false,\n  \"zoom\" : {\n    \"a|ps\" : 1e+20,\n    \"b|w\" : 7.5\n  }\n}");
    let mas = [json!({"id": "A", "kind": "EMA", "length": 20, "colorHex": "#1"}), json!({"id": "B", "kind": "EMA", "length": 20, "colorHex": "#1"}),
               json!({"id": "C", "kind": "EMA", "length": 20, "colorHex": "#1", "width": 2})];
    assert_eq!(u::deduped_averages(&mas), vec![0, 2]);
    assert_eq!(u::resolved_appearance(None, None, None, None, false), ("paper".into(), "paper-dark".into(), "system".into()));
    assert_eq!(u::resolved_appearance(Some("paper"), None, Some(("x", "midnight")), Some("dark"), false).1, "paper-dark");
    assert_eq!(u::resolved_appearance(Some("paper"), None, Some(("x", "midnight")), None, true).1, "midnight");
    assert_eq!(u::price_scale(25.0, 0.00049), (20.0, 0.0));
    assert!(u::price_scale(f64::NAN, 1.0).0.is_nan());
    assert_eq!(u::price_scale(f64::NEG_INFINITY, f64::INFINITY), (0.05, 20.0));
    assert_eq!(u::saved_width(Some(149.9)), None);
    assert_eq!(u::saved_width(Some(150.0)), Some(150.0));
    let t = u::indicator_template(&json!({"id": "X", "paneHeight": 3, "abovePrice": true, "vw": {"anchor": "date:1", "fill": true}, "params": [1.5]}), "N");
    assert_eq!(t, "{\"id\":\"N\",\"params\":[1.5],\"vw\":{\"fill\":true}}");
}

#[test]
fn first_run_report() {
    let p = chartizer_core::prefs::shipped();
    let lists: Vec<Vec<String>> = watchlist::defaults(String::new()).into_iter().map(|w| std::iter::once(w.name).chain(w.symbols).collect()).collect();
    let mut s = json!({
        "symbol": p["symbol"], "interval": p["interval"], "movingAverages": p["movingAverages"], "studies": [], "watchlists": lists,
        "appearance": p["appearance"], "lightTheme": p["lightTheme"], "darkTheme": p["darkTheme"], "chartStyle": p["chartStyle"],
        "logScale": false, "percentScale": false, "inverted": false, "autoScale": true, "extendedHours": true,
        "chartTimeZone": p["chartTimeZone"], "showLocalTime": true, "rightMargin": 6, "layerOrder": [],
    });
    assert_eq!(u::first_run_report(&s, &lists)["ok"], true);
    s["layerOrder"] = json!(["a'b"]);
    s["rightMargin"] = json!(0);
    let r = u::first_run_report(&s, &lists);
    assert_eq!(r["differences"], json!(["right margin: 0", "visual order: [\"a\\'b\"]"]));
}
