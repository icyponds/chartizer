use chartizer_core::events::{index_events, ChartEvent, EventKind};
use chartizer_core::model::Interval;
use chartizer_core::session::{demo_bars, Session};
use serde_json::json;

#[test]
fn one_marker_per_kind_per_bar() {
    let bars = demo_bars(10, 1, Interval::D1);
    let t = bars[3].time;
    let e = |dt: f64, kind| ChartEvent { time: t + dt, kind, value: Some(1.0), estimate: None };
    let evs = vec![e(10.0, EventKind::Dividend), e(20.0, EventKind::Dividend), e(30.0, EventKind::Earnings), e(-1e9, EventKind::Earnings)];
    let idx = index_events(&bars, &evs, f64::MAX);
    assert_eq!(idx.len(), 2);
    assert!(idx.iter().all(|(i, _)| *i == 3));
    assert_eq!(idx.iter().find(|(_, e)| e.kind == EventKind::Dividend).unwrap().1.time, t + 20.0);
}

#[test]
fn bubbles_stack_and_hit_test() {
    let mut s = Session::new(false);
    s.interval = Interval::D1;
    s.set_bars(demo_bars(300, 7, Interval::D1));
    s.render(1000.0, 700.0);
    let r = s.command(&json!({"cmd":"demoEvents"}));
    assert!(r["events"].as_array().unwrap().len() > 4);
    let spots = s.command(&json!({"cmd":"eventSpots"}));
    let spots = spots.as_array().unwrap();
    assert!(!spots.is_empty());
    // Earnings and the dividend 35 days later don't overlap at this zoom, so all sit on the bottom row.
    let y0 = spots[0]["y"].as_f64().unwrap();
    assert!(spots.iter().filter(|s| s["kind"] != "upcoming").all(|s| (s["y"].as_f64().unwrap() - y0).abs() < 1e-9 || s["y"].as_f64().unwrap() < y0));
    let first = &spots[0];
    let hit = s.command(&json!({"cmd":"eventAt","x":first["x"],"y":first["y"]}));
    assert_eq!(hit["time"], first["time"]);
    assert!(s.command(&json!({"cmd":"eventAt","x":5.0,"y":5.0})).is_null());
    // A beat is green, a miss red.
    let colors: Vec<_> = spots.iter().filter(|s| s["kind"] == "earnings").map(|s| s["color"].as_str().unwrap().to_string()).collect();
    assert!(colors.contains(&"#089981".to_string()) && colors.contains(&"#F23645".to_string()), "{colors:?}");
    // A new symbol drops the old one's events.
    s.symbol = "QQQ".into();
    s.set_bars(demo_bars(300, 8, Interval::D1));
    assert!(s.command(&json!({"cmd":"events"}))["events"].as_array().unwrap().is_empty());
}

#[test]
fn markers_stack_in_rows_and_take_the_reported_quarter() {
    use chartizer_core::events::{layout_markers, marker_hit, MarkerItem, Tone};
    use chartizer_core::financials::{Estimate, FinPeriod};
    let q = FinPeriod { end: 1_000_000.0, eps_gaap: Some(1.0), eps_est: Some(Estimate { avg: Some(1.2), ..Default::default() }), ..Default::default() };
    let item = |x: f64, kind: EventKind, value: Option<f64>| MarkerItem { x, kind, value, estimate: None, time: 1_000_000.0 + 30.0 * 86400.0 };
    let items = vec![item(50.0, EventKind::Dividend, Some(0.2)), item(50.0, EventKind::Earnings, None), item(52.0, EventKind::Upcoming, None), item(100.0, EventKind::Earnings, Some(2.0))];
    let spots = layout_markers(&items, &[q], 300.0, 8.0);
    // Earnings before the dividend on the same x; the overlapping ones go up a row each.
    assert_eq!(spots.iter().map(|s| s.0).collect::<Vec<_>>(), vec![1, 0, 2, 3]);
    assert_eq!(spots.iter().map(|s| s.1).collect::<Vec<_>>(), vec![289.0, 271.0, 253.0, 289.0]);
    // GAAP 1.0 against 1.2: a miss; 2.0 against 1.2 a beat.
    assert_eq!(spots.iter().map(|s| s.2).collect::<Vec<_>>(), vec![Tone::Down, Tone::Blue, Tone::Guide, Tone::Up]);
    let pts: Vec<(f64, f64)> = spots.iter().map(|s| (items[s.0].x, s.1)).collect();
    assert_eq!(marker_hit(&pts, 51.0, 272.0, 10.0), Some(1));
    assert_eq!(marker_hit(&pts, 200.0, 272.0, 10.0), None);
}
