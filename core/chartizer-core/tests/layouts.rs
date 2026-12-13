use chartizer_core::layouts::*;
use chartizer_core::session::{demo_bars, Session};
use chartizer_core::Interval;
use serde_json::json;

#[test]
fn presets_and_frames() {
    let p = GridPreset::parse("2x2").unwrap();
    assert_eq!((p.count(), p.name()), (4, "2 × 2".to_string()));
    let f = p.frames(1000.0, 600.0, 4.0, &[], &[]);
    assert_eq!(f.len(), 4);
    assert_eq!(f[0], (0.0, 0.0, 498.0, 298.0));
    assert_eq!(f[3], (502.0, 302.0, 498.0, 298.0));
    let c = GridPreset::new(&[1, 2], true);
    assert_eq!(c.name(), "1 | 2");
    let f = c.frames(900.0, 600.0, 0.0, &[2.0, 1.0], &[]);
    assert_eq!(f[0], (0.0, 0.0, 600.0, 600.0));
    assert_eq!(f[2], (600.0, 300.0, 300.0, 300.0));
    assert_eq!(GridPreset::parse("1 / 2"), Some(GridPreset::new(&[1, 2], false)));
    assert_eq!(GridPreset::from_json(&p.to_json()), Some(p));
    assert_eq!(GridPreset::presets().iter().map(|(_, v)| v.len()).sum::<usize>(), 23);
}

#[test]
fn layouts_capture_apply_and_edit() {
    let mut s = Session::new(false);
    s.interval = Interval::D1;
    s.set_bars(demo_bars(300, 1, Interval::D1));
    s.set_studies("RSI");
    s.add_compare("QQQ");
    let l = s.capture_layout("Swing", true);
    assert_eq!(l["interval"], "D");
    assert_eq!(l["percentScale"], true);
    assert_eq!(l["compares"], json!(["QQQ"]));
    assert_eq!(l["chartStyle"]["type"], "Candles");
    let mut t = Session::new(false);
    t.apply_layout(&l);
    assert_eq!((t.interval, t.symbol.as_str(), t.studies.len(), t.chart.options.percent), (Interval::D1, "SPY", 1, true));
    assert!(same_setup(&t.capture_layout("x", false), &s.capture_layout("y", false)));
    assert!(!same_setup(&Session::new(false).capture_layout("", false), &l));

    let mut f = LayoutFile::parse("");
    assert_eq!(f.current_id(), DEFAULT_LAYOUT_ID);
    assert!(f.apply(&json!({"op":"saveAs","layout": l})));
    let id = l["id"].as_str().unwrap();
    assert_eq!(f.current_id(), id);
    assert!(f.apply(&json!({"op":"rename","id": id, "name": "Swing 2"})));
    assert!(!f.apply(&json!({"op":"rename","id": id, "name": "  "})));
    let m = f.menu();
    assert_eq!(m["layouts"][1]["name"], "Swing 2");
    assert!(f.apply(&json!({"op":"select","id": DEFAULT_LAYOUT_ID})));
    let back = LayoutFile::parse(&f.to_json().to_string());
    assert_eq!(back, f);
    assert!(f.apply(&json!({"op":"delete","id": id})));
    assert!(f.layouts.is_empty());
}
