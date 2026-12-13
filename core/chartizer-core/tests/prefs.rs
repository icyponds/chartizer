use chartizer_core::model::Interval;
use chartizer_core::prefs::Prefs;
use chartizer_core::session::{demo_bars, Session};
use chartizer_core::timezones as tz;
use serde_json::json;

#[test]
fn exchange_zones() {
    assert_eq!(tz::exchange_zone("SPY").name(), "America/New_York");
    assert_eq!(tz::exchange_zone("7203.T").name(), "Asia/Tokyo");
    assert_eq!(tz::exchange_zone("BTC-USD").name(), "UTC");
    assert_eq!(tz::exchange_zone("EURUSD=X").name(), "UTC");
    assert_eq!(tz::exchange_zone("ES1!").name(), "America/Chicago");
    assert_eq!(tz::exchange_zone("VOD.L").name(), "Europe/London");
    assert_eq!(tz::exchange_zone("(NVDA+AMD)/2").name(), "America/New_York");
    assert_eq!(tz::city("America/New_York"), "New York");
    assert_eq!(tz::offset("Asia/Kolkata".parse().unwrap(), 1.7e9), "UTC+5:30");
    assert_eq!(tz::offset("America/New_York".parse().unwrap(), 1.7e9), "UTC−5");
    assert!(tz::search("tokyo").contains(&"Asia/Tokyo".to_string()));
    assert_eq!(tz::note_recent(&["A/B".into(), "Asia/Tokyo".into()], "Asia/Tokyo"), vec!["Asia/Tokyo".to_string(), "A/B".into()]);
}

#[test]
fn prefs_apply_clamp_and_merge() {
    let mut p = Prefs::default();
    p.apply(&json!({"chart.rightMargin": 99, "chart.timeZone": "Not/AZone", "appearance": "dark", "lightTheme": "nope", "chart.eth": false}));
    assert_eq!(p.right_margin, 50);
    assert_eq!(p.time_zone, "exchange");
    assert_eq!(p.appearance, "dark");
    assert_eq!(p.light_theme, "paper");
    assert!(!p.extended_hours);
    let merged: serde_json::Value = serde_json::from_str(&p.merge_into(r#"{"crypto.feeds":{"BTC":"kraken"},"chart.rightMargin":3}"#)).unwrap();
    assert_eq!(merged["crypto.feeds"]["BTC"], "kraken");
    assert_eq!(merged["chart.rightMargin"], 50);
}

#[test]
fn session_follows_prefs() {
    let mut s = Session::new(false);
    s.interval = Interval::D1;
    s.set_bars(demo_bars(100, 1, Interval::D1));
    assert_eq!(s.chart.theme.id, "paper");
    let fams = s.command(&json!({"cmd":"choices"}));
    let f = &fams["families"][1];
    s.command(&json!({"cmd":"applyPrefs","prefs":{"appearance":"dark","darkTheme": f["dark"], "chart.timeZone":"Asia/Tokyo","chart.rightMargin":12}}));
    assert_eq!(s.chart.theme.id, f["dark"].as_str().unwrap());
    assert_eq!(s.chart.tz.name(), "Asia/Tokyo");
    assert_eq!(s.chart.right_offset, -12.0);
    assert_eq!(s.prefs.time_zone_recents, vec!["Asia/Tokyo".to_string()]);
    // Light system, appearance "dark": still dark.
    s.set_dark(false);
    assert!(s.is_dark());
    let p = s.command(&json!({"cmd":"resetPrefs"}));
    assert_eq!(p["appearance"], "system");
    assert_eq!(s.chart.theme.id, "paper");
    assert_eq!(s.chart.tz.name(), "America/New_York");
    assert_eq!(s.chart.right_offset, -6.0);
    let z = s.command(&json!({"cmd":"choices","query":"kolkata"}));
    assert_eq!(z["timeZones"][0]["id"], "Asia/Kolkata");
}
