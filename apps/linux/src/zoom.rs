//! Each chart's zoom, remembered as a candle width (points per bar), the same on every timeframe and across restarts
//! (Store.zoomWidth): saved in zoom.json, this device's own ("<chart>" and "*" for a chart without one of its own),
//! once the person stops zooming; put back whenever a chart gets new bars (another symbol or timeframe, a restart).
//! The core converts (`candleWidth`, `setCandleWidth`, applied at the next render when the plot's width is known).

use crate::{config_dir, Shared};
use chartizer_core::session::Session;
use gtk::glib;
use serde_json::{json, Value};
use std::cell::RefCell;

thread_local! {
    static PENDING: RefCell<Option<glib::SourceId>> = const { RefCell::new(None) };
}

fn path() -> std::path::PathBuf {
    config_dir().join("zoom.json")
}

fn read() -> Value {
    std::fs::read_to_string(path()).ok().and_then(|t| serde_json::from_str(&t).ok()).filter(Value::is_object).unwrap_or_else(|| json!({}))
}

/// The saved candle width of chart `i` (else the last one saved for any chart).
pub fn saved(i: usize) -> Option<f64> {
    let v = read();
    v[i.to_string()].as_f64().or_else(|| v["*"].as_f64())
}

/// Zooms a chart that just got bars to its saved candle width.
pub fn restore(s: &mut Session, i: usize) {
    if let Some(w) = saved(i) {
        s.command(&json!({"cmd": "setCandleWidth", "width": w}));
    }
}

/// Saves the active chart's candle width now (0.2–80 points, two decimals).
pub fn save_now(state: &Shared) {
    let (w, i) = {
        let mut st = state.borrow_mut();
        let i = st.grid.active;
        (st.s.command(&json!({"cmd": "candleWidth"}))["width"].as_f64(), i)
    };
    let Some(w) = w else { return };
    let w = (w.clamp(0.2, 80.0) * 100.0).round() / 100.0;
    let mut v = read();
    if v[i.to_string()].as_f64() == Some(w) && v["*"].as_f64() == Some(w) {
        return;
    }
    v[i.to_string()] = json!(w);
    v["*"] = json!(w);
    let _ = std::fs::create_dir_all(config_dir());
    let _ = std::fs::write(path(), v.to_string());
}

/// Saves the zoom once the person has stopped zooming for a moment.
pub fn remember(state: &Shared) {
    PENDING.with(|p| {
        if let Some(id) = p.borrow_mut().take() {
            id.remove();
        }
        let state = state.clone();
        *p.borrow_mut() = Some(glib::timeout_add_local_once(std::time::Duration::from_millis(600), move || {
            PENDING.with(|p| p.borrow_mut().take());
            save_now(&state);
        }));
    });
}
