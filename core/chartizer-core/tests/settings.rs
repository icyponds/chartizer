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
    assert_eq!(back["studies"][0]["style"]["lines"]["basis"]["width"], 2);
    s.command(&json!({"cmd":"removeStudy","id":id}));
    assert_eq!(s.command(&json!({"cmd":"studies"})).as_array().unwrap().len(), 0);
}
