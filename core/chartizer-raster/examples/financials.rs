//! The Financials window's charts on demo data:
//! `cargo run -p chartizer-raster --example financials -- out.png [font] [eps|estimates|dividends]`.
use chartizer_core::fin_view;
use chartizer_raster::Painter;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let out = args.get(1).cloned().unwrap_or("/tmp/fin.png".into());
    let font = std::fs::read(args.get(2).cloned().unwrap_or("/System/Library/Fonts/Helvetica.ttc".into())).expect("font");
    let now = 1.765e9;
    let f = fin_view::demo(now);
    let (ops, h) = match args.get(3).map(String::as_str).unwrap_or("eps") {
        "estimates" => (fin_view::estimates_parts(&f, false, false, 760.0, false, Some(7), false).1, 260.0),
        "dividends" => {
            let (d, s) = fin_view::demo_dividends(now);
            (fin_view::dividends_parts(&f, &d, &s, false, 0, 0, 10, 760.0, false, None, now).1, 210.0)
        }
        _ => {
            let groups = fin_view::groups(&f.quarterly, false, false, |p| (p.eps_actual, p.eps_est.as_ref().and_then(|e| e.avg)));
            (fin_view::bar_chart(&groups[groups.len() - 10..], fin_view::Format::Eps, 760.0, 210.0, false, Some(9), false), 210.0)
        }
    };
    let mut p = Painter::new(760.0, h, 2.0, &font, None);
    p.paint(&ops);
    p.save_png(&out).unwrap();
}
