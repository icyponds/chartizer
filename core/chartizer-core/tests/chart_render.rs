//! The draw list for every chart type and scale mode: no NaN or infinite coordinates, text where expected.
use chartizer_core::chart::{Chart, ChartOptions, Op, Pane, Seg};
use chartizer_core::indicators::{Study, StudyKind};
use chartizer_core::theme::{self, ChartType};
use chartizer_core::Bar;

fn bars(n: usize) -> Vec<Bar> {
    (0..n)
        .map(|i| {
            let c = 100.0 + (i as f64 * 0.3).sin() * 10.0 + i as f64 * 0.05;
            Bar { time: 1_700_000_000.0 + i as f64 * 3600.0, open: c - 0.5, high: c + 1.0, low: c - 1.2, close: c + (i % 3) as f64 * 0.4 - 0.4, volume: (i % 7) as f64 * 1000.0 }
        })
        .collect()
}

fn finite(ops: &[Op]) -> bool {
    let seg_ok = |s: &Seg| match s {
        Seg::Move(x, y) | Seg::Line(x, y) => x.is_finite() && y.is_finite(),
        Seg::Rect(r) | Seg::Ellipse(r) => r.x.is_finite() && r.y.is_finite() && r.w.is_finite() && r.h.is_finite(),
        Seg::Close => true,
    };
    ops.iter().all(|o| match o {
        Op::Fill { path, .. } | Op::Stroke { path, .. } | Op::Gradient { path, .. } => path.iter().all(seg_ok),
        Op::Text { x, y, .. } => x.is_finite() && y.is_finite(),
        _ => true,
    })
}

#[test]
fn every_type_and_mode_renders() {
    for th in theme::builtin() {
        for t in ChartType::ALL {
            for (log, percent, inverted) in [(false, false, false), (true, false, false), (false, true, false), (true, true, true)] {
                let mut ch = Chart::new(th.clone());
                ch.bars = bars(300);
                ch.interval = chartizer_core::Interval::H1;
                ch.style.kind = t;
                ch.options = ChartOptions { log, percent, inverted, auto_scale: true };
                let st = Study::new(StudyKind::Macd);
                ch.panes.push(Pane { out: st.compute(&ch.bars, true), color: st.color.clone(), height: 100.0, scale: 1.0, precision: None, level_fill: None });
                ch.overlays.push(Study::new(StudyKind::Bb).compute(&ch.bars, true));
                ch.hover = Some((300.0, 200.0));
                let ops = ch.render(900.0, 600.0);
                assert!(finite(&ops), "{} {:?} log {log} pct {percent}", th.id, t);
                let texts = ops.iter().filter(|o| matches!(o, Op::Text { .. })).count();
                assert!(texts >= 6, "{} {:?}: only {texts} labels", th.id, t);
            }
        }
    }
}

#[test]
fn empty_and_tiny_charts() {
    let mut ch = Chart::new(theme::named("paper").clone());
    assert_eq!(ch.render(500.0, 300.0).len(), 1); // background only
    ch.bars = bars(1);
    assert!(finite(&ch.render(500.0, 300.0)));
    ch.bars = bars(3);
    assert!(finite(&ch.render(20.0, 20.0)));
    ch.bars[1].low = -5.0; // log of a negative price
    ch.options.log = true;
    assert!(finite(&ch.render(500.0, 300.0)));
}

#[test]
fn pan_and_zoom_stay_in_range() {
    let mut ch = Chart::new(theme::named("paper").clone());
    ch.bars = bars(500);
    ch.zoom(100.0, 800.0);
    assert!(ch.visible_count <= 800.0);
    ch.zoom(0.0001, 800.0);
    assert!(ch.visible_count >= 5.0);
    ch.pan(1e9, 800.0);
    assert!(ch.right_offset <= 495.0);
    ch.pan(-1e9, 800.0);
    assert!(ch.right_offset >= -ch.visible_count * 0.8 - 1e-9);
}

#[test]
fn watchlist_file_round_trip() {
    use chartizer_core::watchlist::*;
    // As the Swift app writes it.
    let swift = r####"{
      "version" : 1,
      "watchlists" : [ { "id" : "6F9619FF-8B86-4011-B42D-00C04FC964FF", "name" : "Main", "symbols" : [ "###STOCKS", "AAPL" ] } ],
      "selectedListID" : "6F9619FF-8B86-4011-B42D-00C04FC964FF"
    }"####;
    let f = WatchlistFile::parse(swift).unwrap();
    assert_eq!(f.watchlists[0].symbols[0], "###STOCKS");
    assert_eq!(section(&f.watchlists[0].symbols[0]), Some("STOCKS"));
    let back: serde_json::Value = serde_json::from_str(&f.to_json()).unwrap();
    assert_eq!(back, serde_json::from_str::<serde_json::Value>(swift).unwrap());
    assert!(WatchlistFile::parse(r#"{"watchlists": []}"#).is_none());
    let id = uuid_from([0xAB; 16]);
    assert_eq!(id.len(), 36);
    assert_eq!(&id[14..15], "4");
    assert_eq!(defaults(id).first().unwrap().symbols.len(), 23);
}

#[test]
fn session_and_ops_json() {
    use chartizer_core::session::*;
    let mut s = Session::new(false);
    s.set_bars(demo_bars(400, 7, chartizer_core::Interval::D1));
    s.set_studies("BB, rsi,MACD,nope");
    assert_eq!(s.studies.len(), 3);
    assert_eq!((s.chart.overlays.len(), s.chart.panes.len(), s.chart.averages.len()), (1, 2, 8));
    s.toggle_study(StudyKind::Rsi, false);
    assert_eq!(s.chart.panes.len(), 1);
    assert!(s.legend().starts_with("SPY  ·  W    O "));
    let ops = s.render(900.0, 600.0);
    let v: serde_json::Value = serde_json::from_str(&ops_json(&ops)).unwrap();
    assert_eq!(v.as_array().unwrap().len(), ops.len());
    assert!(v.as_array().unwrap().iter().any(|o| o["k"] == "t"));
}
