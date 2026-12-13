//! The futures curve chart on demo data: `cargo run -p chartizer-raster --example curve -- out.png [font]`.
use chartizer_core::curve_view::{self, Overlay};
use chartizer_core::futures::{CurveSpec, Now};
use chartizer_raster::Painter;

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let out = args.get(1).cloned().unwrap_or("/tmp/curve.png".into());
    let font = std::fs::read(args.get(2).cloned().unwrap_or("/System/Library/Fonts/Helvetica.ttc".into())).expect("font");
    let now = 1.765e9;
    let spec = CurveSpec::of("CL1!", Now::new(now, chartizer_core::timezones::exchange_zone("CL1!"))).unwrap();
    let cs = curve_view::demo(&spec, now);
    let ops = curve_view::chart(&cs, &[Overlay::M1, Overlay::Y1], now, 860.0, 300.0, false, Some(5));
    let mut p = Painter::new(860.0, 300.0, 2.0, &font, None);
    p.paint(&ops);
    p.save_png(&out).unwrap();
    println!("{}", curve_view::summary(&cs));
}
