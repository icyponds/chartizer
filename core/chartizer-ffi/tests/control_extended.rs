//! AI control of the extended-hours price line: get_state reads the price, set_setting (chart, extended_price_line)
//! toggles the line with undo; the Mac's settings path (state.macSettings) hands the change back to its Store.

use chartizer_core::session::{demo_bars, Session};
use chartizer_core::symbols::LiveQuote;
use chartizer_core::Interval;
use chartizer_ffi::control::run;
use serde_json::{json, Value};

fn go(s: &mut Session, cmd: &str, args: Value, state: Value) -> Value {
    run(Some(s), &json!({"command": cmd, "args": args, "state": state}))
}

#[test]
fn read_and_toggle_with_undo() {
    let mut s = Session::new(false);
    s.size = (1000.0, 700.0);
    s.symbol = "AVGO".into();
    s.interval = Interval::D1;
    s.set_bars(demo_bars(300, 3, Interval::D1));
    let close = s.chart.bars.last().unwrap().close;
    let ext = (close * 1.01 * 100.0).round() / 100.0;
    s.set_live_quote("AVGO", Some(LiveQuote { price: close, time: Some(1.0), ext: Some(ext), ext_time: Some(2.0), session: Some("post".into()) }));
    let st = json!({"demo": true});

    let r = go(&mut s, "get_state", json!({}), st.clone());
    assert_eq!(r["result"]["extended_price"], json!({"price": ext, "session": "post", "shown": true}), "{r}");
    let r = go(&mut s, "get_settings", json!({"section": "chart"}), st.clone());
    assert_eq!(r["result"]["chart"]["settings"]["extended_price_line"]["value"], json!(true), "{r}");

    let r = go(&mut s, "set_setting", json!({"section": "chart", "key": "extended_price_line", "value": false}), st.clone());
    assert_eq!(r["ok"], true, "{r}");
    assert_eq!(r["mutates"], true);
    assert_eq!(r["changes"]["prefs"], true);
    assert!(!s.prefs.ext_price_line);
    assert_eq!(go(&mut s, "get_state", json!({}), st.clone())["result"]["extended_price"]["shown"], json!(false));
    assert_eq!(go(&mut s, "undo", json!({}), st.clone())["ok"], true);
    assert!(s.prefs.ext_price_line, "undo turns it back on");

    // Intraday: none to read.
    s.interval = Interval::H1;
    assert_eq!(go(&mut s, "get_state", json!({}), st.clone())["result"]["extended_price"], Value::Null);

    // The Mac: its Store keeps the setting; the change comes back for its setter.
    let mac = json!({"shellUndo": true, "macSettings": {"extended_price_line": true}, "macThemes": {"custom": []}});
    let r = run(None, &json!({"command": "set_setting", "args": {"section": "chart", "key": "extended_price_line", "value": "false"}, "state": mac}));
    assert_eq!(r["changes"]["macSettings"], json!({"extended_price_line": false}), "{r}");
}
