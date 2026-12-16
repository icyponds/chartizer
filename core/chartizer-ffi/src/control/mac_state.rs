//! get_state as the Mac answers it (Control.swift's `state`), for a shell that sends `state.macShell`: what only its
//! windows know (`grid`: the live window's grid as get_grid shows it, `event_card`, `windows`, `zoom_bars`: the
//! active chart's saved width, `options`: the Options panel's summary). The chart's part is the live session's (after
//! it took the Store's settings), the rest comes from the shell's files in the request (`macThemes`, `macLayouts`,
//! `watchlists`). Without `state.macShell` get_state is the core's own (control.rs).

use super::*;
use chartizer_core::layouts::swift_same_setup;

pub(super) fn run(ctx: &mut Ctx, name: &str, _a: &Args) -> Option<R> {
    (name == "get_state" && ctx.state["macShell"].is_object()).then(|| state(ctx))
}

/// Whether the layout on screen differs from the current one (Store.layoutModified): the chart captured without
/// its symbol, compares and grid, against the current layout (or the built-in Default).
fn layout_info(m: &Value) -> (Value, bool, Vec<Value>) {
    let all: Vec<&Value> = std::iter::once(&m["builtIn"]).chain(m["layouts"].as_array().into_iter().flatten()).collect();
    let cur_id = m["current"].as_str().unwrap_or(DEFAULT_LAYOUT_ID).to_ascii_uppercase();
    let cur = all.iter().find(|l| l["id"].as_str().map(str::to_ascii_uppercase) == Some(cur_id.clone())).copied().unwrap_or(&m["builtIn"]);
    let mut now = m["capture"].clone();
    if let Some(o) = now.as_object_mut() {
        for k in ["symbol", "compares", "grid"] {
            o.remove(k);
        }
        o.insert("name".into(), json!(""));
    }
    (cur["name"].clone(), !swift_same_setup(&now, cur), all.iter().map(|l| l["name"].clone()).collect())
}

fn state(ctx: &mut Ctx) -> R {
    let st = ctx.state;
    let order = more::layers(ctx, "get_visual_order", &Args(&json!({})))?;
    let defaults = more::prefs_map(ctx).get("indicator.defaults").and_then(Value::as_object).cloned().unwrap_or_default();
    let l = lists::load(ctx);
    let lists = (l.current().map(|i| json!(l.lists[i].name)).unwrap_or(Value::Null), l.lists.iter().map(|w| w.name.clone()).collect::<Vec<_>>());
    let s = ctx.s()?;
    s.sync_drawings();
    let snap = snapshot(s);
    let hidden: Vec<String> = {
        let mut v: Vec<String> = snap["prefs"]["chart.hidden"].as_array().into_iter().flatten().filter_map(|x| x.as_str().map(String::from)).collect();
        v.sort();
        v
    };
    let indicators: Vec<Value> = s
        .studies
        .iter()
        .map(|r| {
            let mut i = r.agent_info(defaults.contains_key(r.study.kind.name()));
            i["visible"] = json!(!hidden.contains(&format!("st:{}", r.id)));
            i
        })
        .collect();
    let symbol = if s.symbol.is_empty() { Value::Null } else { json!(s.symbol) };
    let name = symbol.as_str().and_then(|x| chartizer_core::names::legend_label(x, chartizer_core::names::now())).map(Value::String).unwrap_or(Value::Null);
    let (layout, modified, layouts) = layout_info(&st["macLayouts"]);
    let th = &st["macThemes"];
    let dark = match th["appearance"].as_str() {
        Some("dark") => true,
        Some("light") => false,
        _ => th["systemDark"].as_bool().unwrap_or(false),
    };
    let shell = &st["macShell"];
    let last = s.chart.bars.last().map(|b| {
        json!({"time": chartizer_core::strategies::iso(b.time.floor() as i64), "open": b.open, "high": b.high, "low": b.low, "close": b.close, "volume": b.volume})
    });
    Ok(json!({
        "symbol": symbol, "symbol_name": name,
        "timeframe": s.interval.name(), "chart_type": s.chart.style.kind.name(),
        "magnet_mode": snap["settings"]["magnet"],
        "visual_order": order["back_to_front"], "time_zone": s.prefs.time_zone,
        "theme": if dark { &th["dark"] } else { &th["light"] }, "appearance": th["appearance"], "light_theme": th["light"], "dark_theme": th["dark"],
        "chart_style": snap["style"],
        "indicators": indicators,
        "moving_averages": averages_answer(s),
        "volume": s.volume,
        "hidden": hidden,
        "compares": s.compare_symbols,
        "toggles": toggles(s),
        "layout": layout, "layout_modified": modified, "layouts": layouts,
        "watchlist": lists.0, "watchlists": lists.1,
        "drawings": s.chart.drawings.len(),
        "grid": shell["grid"], "event_card": shell["event_card"], "windows": shell["windows"], "zoom_bars": shell["zoom_bars"],
        "options": shell["options"],
        "last_bar": last,
        "extended_price": s.extended_json(),
    }))
}
