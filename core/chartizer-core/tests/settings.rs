use chartizer_core::session::Session;
use serde_json::json;

#[test]
fn study_settings_and_averages_round_trip() {
    let mut s = Session::new(false);
    s.set_bars(chartizer_core::session::demo_bars(300, 7, chartizer_core::model::Interval::D1));
    let id = s.command(&json!({"cmd":"addStudy","kind":"RSI"}))["id"].as_str().unwrap().to_string();
    let d = s.command(&json!({"cmd":"studies"}));
    assert_eq!(d[0]["params"][0]["value"], 14.0);
    assert_eq!(d[0]["source"], "close");
    s.command(&json!({"cmd":"updateStudy","id":id,"params":[7.0],"color":"#112233","source":"hl2"}));
    let d = s.command(&json!({"cmd":"studies"}));
    assert_eq!(d[0]["params"][0]["value"], 7.0);
    assert_eq!(d[0]["color"], "#112233");
    assert_eq!(d[0]["source"], "hl2");
    assert_eq!(s.chart.panes.len(), 1);
    assert_eq!(s.chart.panes[0].color, "#112233");
    // Saved shape matches the Swift app's Study Codable, and reads back.
    let saved = s.settings_json();
    assert_eq!(saved["studies"][0]["kind"], "RSI");
    assert_eq!(saved["studies"][0]["style"]["source"], "hl2");
    assert_eq!(saved["movingAverages"].as_array().unwrap().len(), 8);
    let mut t = Session::new(false);
    t.apply_settings(&saved);
    assert_eq!(t.settings_json(), saved);
    // Reset, MA editing, MA reset.
    s.command(&json!({"cmd":"updateStudy","id":id,"reset":true}));
    assert_eq!(s.command(&json!({"cmd":"studies"}))[0]["params"][0]["value"], 14.0);
    let r = s.command(&json!({"cmd":"setAverages","averages":[{"kind":"WMA","length":9,"colorHex":"#ff0000"},{"kind":"EMA","length":0,"colorHex":"#00ff00"}]}));
    assert_eq!(r.as_array().unwrap().len(), 1, "invalid length dropped");
    assert!(!r[0]["id"].as_str().unwrap().is_empty());
    assert_eq!(s.chart.averages.len(), 1);
    assert_eq!(s.command(&json!({"cmd":"resetAverages"})).as_array().unwrap().len(), 8);
    // Unknown fields from other platforms survive.
    let mut u = Session::new(false);
    u.apply_settings(&json!({"studies":[{"id":"X","kind":"Bollinger Bands","params":[20,2],"colorHex":"#2962FF","paneHeight":120,"abovePrice":true,"style":{"lines":{"basis":{"width":2}}}}]}));
    let back = u.settings_json();
    assert_eq!(back["studies"][0]["abovePrice"], true);
    assert_eq!(back["studies"][0]["style"]["lines"]["basis"]["width"], 2.0);
    s.command(&json!({"cmd":"removeStudy","id":id}));
    assert_eq!(s.command(&json!({"cmd":"studies"})).as_array().unwrap().len(), 0);
}

#[test]
fn study_style_applies_and_round_trips() {
    let mut s = Session::new(false);
    s.set_bars(chartizer_core::session::demo_bars(300, 7, chartizer_core::model::Interval::D1));
    let bb = s.command(&json!({"cmd":"addStudy","kind":"BB"}))["id"].as_str().unwrap().to_string();
    let rsi = s.command(&json!({"cmd":"addStudy","kind":"RSI"}))["id"].as_str().unwrap().to_string();
    let d = s.command(&json!({"cmd":"studies"}));
    assert_eq!(d[0]["maType"], "SMA");
    assert_eq!(d[0]["offset"], 0);
    let names: Vec<&str> = d[0]["lines"].as_array().unwrap().iter().map(|l| l["name"].as_str().unwrap()).collect();
    assert!(names.len() >= 3, "{names:?}");
    assert_eq!(d[1]["levels"], json!([30.0, 50.0, 70.0]));
    assert_eq!(d[1]["offset"], serde_json::Value::Null);
    s.command(&json!({"cmd":"updateStudy","id":bb,"maType":"EMA","offset":3,"lines":{names[0]:{"color":"#00FF00","width":2.5,"dashed":true,"hidden":true}}}));
    s.command(&json!({"cmd":"updateStudy","id":rsi,"levels":[20,80],"levelFill":false,"precision":1}));
    let d = s.command(&json!({"cmd":"studies"}));
    assert_eq!(d[0]["maType"], "EMA");
    assert_eq!(d[0]["offset"], 3);
    assert_eq!(d[0]["lines"][0]["hidden"], true);
    assert_eq!(d[0]["lines"][0]["dashed"], true);
    assert_eq!(d[1]["levels"], json!([20.0, 80.0]));
    assert_eq!(s.chart.panes[0].precision, Some(1));
    assert_eq!(s.chart.panes[0].level_fill, Some(false));
    assert!(s.chart.overlays[0].lines[0].hidden);
    // Swift's StudyStyle shape, and back.
    let saved = s.settings_json();
    assert_eq!(saved["studies"][0]["style"]["maType"], "EMA");
    assert_eq!(saved["studies"][0]["style"]["lines"][names[0]]["width"], 2.5);
    assert_eq!(saved["studies"][1]["style"]["levels"], json!([20.0, 80.0]));
    let mut t = Session::new(false);
    t.apply_settings(&saved);
    assert_eq!(t.settings_json(), saved);
    // Back to the default MA type clears it; showLevels false hides guides.
    s.command(&json!({"cmd":"updateStudy","id":bb,"maType":"SMA","offset":0}));
    assert!(s.settings_json()["studies"][0]["style"].get("maType").is_none());
    s.command(&json!({"cmd":"updateStudy","id":rsi,"showLevels":false}));
    assert!(s.chart.panes[0].out.levels.is_empty());
}

#[test]
fn chart_style_commands_and_saved_with_settings() {
    let mut s = Session::new(false);
    let r = s.command(&json!({"cmd":"setChartStyle","style":{"thickness":0.4,"areaOpacity":0.3,"type":"Area"}}));
    assert_eq!(r["style"]["thickness"], 0.4);
    assert_eq!(r["style"]["type"], "Area");
    assert_eq!(r["defaults"]["baselineLevel"], 0.5);
    let saved = s.settings_json();
    assert_eq!(saved["chartStyle"]["areaOpacity"], 0.3);
    let mut t = Session::new(false);
    t.apply_settings(&saved);
    assert_eq!(t.command(&json!({"cmd":"chartStyle"}))["style"], r["style"]);
    let back = s.command(&json!({"cmd":"setChartStyle","reset":true,"keepType":true}));
    assert_eq!(back["style"]["thickness"], 0.7);
    assert_eq!(back["style"]["type"], "Area");
    let back = s.command(&json!({"cmd":"setChartStyle","reset":true}));
    assert_eq!(back["style"]["type"], "Candles");
}

#[test]
fn pane_axis_drag_stretches_and_saves_pane_scale() {
    let mut s = Session::new(false);
    s.set_bars(chartizer_core::session::demo_bars(300, 7, chartizer_core::model::Interval::D1));
    s.command(&json!({"cmd":"addStudy","kind":"RSI"}));
    s.render(1000.0, 700.0);
    // On the price chart's axis: no pane.
    assert!(s.command(&json!({"cmd":"paneScaleBegin","x":980.0,"y":100.0}))["pane"].is_null());
    s.command(&json!({"cmd":"paneScaleEnd"}));
    // The RSI pane's axis, near the bottom above the time axis.
    assert_eq!(s.command(&json!({"cmd":"paneScaleBegin","x":980.0,"y":620.0}))["pane"], 0);
    let r = s.command(&json!({"cmd":"paneScaleTo","dy":-150.0}));
    assert!((r["scale"].as_f64().unwrap() - (-1.0f64).exp()).abs() < 1e-9);
    s.command(&json!({"cmd":"paneScaleEnd"}));
    assert!((s.chart.panes[0].scale - (-1.0f64).exp()).abs() < 1e-9);
    assert!(s.settings_json()["studies"][0]["paneScale"].as_f64().is_some());
    assert_eq!(s.command(&json!({"cmd":"paneScaleReset","x":980.0,"y":620.0}))["pane"], 0);
    assert_eq!(s.chart.panes[0].scale, 1.0);
    assert!(s.settings_json()["studies"][0].get("paneScale").is_none());
}
