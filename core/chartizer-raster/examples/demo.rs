//! Renders a demo chart to a PNG: `cargo run -p chartizer-raster --example demo -- out.png [theme] [type] [font.ttf]`.
use chartizer_core::chart::{moving_average, Chart, Pane, SeriesLine};
use chartizer_core::indicators::{MaKind, PriceSource, Study, StudyKind};
use chartizer_core::theme::{self, ChartType};
use chartizer_core::Bar;
use chartizer_raster::Painter;

fn demo_bars(n: usize) -> Vec<Bar> {
    let mut s: u64 = 42;
    let mut r = move || {
        s = s.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (s >> 11) as f64 / (1u64 << 53) as f64
    };
    let mut c = 100.0;
    (0..n)
        .map(|i| {
            let o = c * (1.0 + (r() - 0.5) * 0.004);
            c = f64::max(1.0, o * (1.0 + (r() - 0.48) * 0.03));
            let h = o.max(c) * (1.0 + r() * 0.01);
            let l = o.min(c) * (1.0 - r() * 0.01);
            Bar { time: 1_700_000_000.0 + i as f64 * 86_400.0, open: o, high: h, low: l, close: c, volume: (1e6 * (0.5 + r())).round() }
        })
        .collect()
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let out = args.get(1).cloned().unwrap_or("/tmp/chart.png".into());
    let th = theme::named(args.get(2).map(String::as_str).unwrap_or("paper")).clone();
    let font_path = args.get(4).cloned().unwrap_or("/System/Library/Fonts/Helvetica.ttc".into());
    let font = std::fs::read(&font_path).expect("font");
    let mut ch = Chart::new(th);
    if let Some(t) = args.get(3).and_then(|t| ChartType::from_name(t)) {
        ch.style.kind = t;
    }
    ch.bars = demo_bars(400);
    for (k, (kind, len)) in [(MaKind::Ema, 20), (MaKind::Ema, 50), (MaKind::Sma, 200)].into_iter().enumerate() {
        ch.averages.push(SeriesLine {
            name: format!("{len}"),
            values: moving_average(&ch.bars, kind, len, PriceSource::Close, 0),
            color: theme::palette::MOVING_AVERAGES[[0, 1, 7][k]].into(),
            width: 1.2,
            dashed: false,
        });
    }
    ch.overlays.push(Study::new(StudyKind::Bb).compute(&ch.bars, false));
    for kind in [StudyKind::Rsi, StudyKind::Macd] {
        let st = Study::new(kind);
        ch.panes.push(Pane { out: st.compute(&ch.bars, false), color: st.color.clone(), height: Some(110.0), scale: 1.0, precision: None, level_fill: None });
    }
    ch.hover = Some((700.0, 200.0));
    let (w, h) = (1100.0, 720.0);
    let ops = ch.render(w, h);
    let mut p = Painter::new(w, h, 2.0, &font, None);
    p.paint(&ops);
    p.save_png(&out).unwrap();
    println!("{} ops → {out}", ops.len());
}
