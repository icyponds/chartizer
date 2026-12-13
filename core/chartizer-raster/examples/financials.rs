//! The Financials window's EPS chart on demo data: `cargo run -p chartizer-raster --example financials -- out.png [font]`.
use chartizer_core::fin_view;
use chartizer_raster::Painter;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let out = args.get(1).cloned().unwrap_or("/tmp/fin.png".into());
    let font = std::fs::read(args.get(2).cloned().unwrap_or("/System/Library/Fonts/Helvetica.ttc".into())).expect("font");
    let f = fin_view::demo(1.765e9);
    let groups = fin_view::groups(&f.quarterly, false, false, |p| (p.eps_actual, p.eps_est.as_ref().and_then(|e| e.avg)));
    let ops = fin_view::bar_chart(&groups[groups.len() - 10..], fin_view::Format::Eps, 760.0, 210.0, false, Some(9), false);
    let mut p = Painter::new(760.0, 210.0, 2.0, &font, None);
    p.paint(&ops);
    p.save_png(&out).unwrap();
}
