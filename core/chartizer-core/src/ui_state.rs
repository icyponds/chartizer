//! settings.json, the Mac and iOS apps' view state (Store.UIState): scale switches, compares, drawings, indicators,
//! moving averages, chart style, themes and zoom. Swift keeps the typed mirror and the file I/O; the text, the rules
//! applied when it is read (averages de-duplicated, the themes an older file gives) and the saved price scale are here,
//! byte for byte what the Swift code wrote and decided (SettingsModelTests). Also the first-run check
//! (Store.firstRunReport): a fresh install's state against the shipped defaults.

use serde_json::{json, Value};

/// ChartStyle() as the Swift app encodes it (its shipped defaults).
pub fn chart_style_default() -> Value {
    json!({
        "type": "Candles", "upBody": "#FFFFFF", "downBody": "#000000", "upBorder": "#000000", "downBorder": "#000000",
        "upWick": "#000000", "downWick": "#000000", "showBody": true, "showBorder": true, "showWick": true,
        "upColor": "#089981", "downColor": "#F23645", "monoBars": true, "thickness": 0.7, "lineColor": "#000000",
        "lineWidth": 1.5, "areaOpacity": 0.15, "baselineLevel": 0.5,
    })
}

/// settings.json's text for the state as Swift's encoder gives it: `JSONEncoder` with `.prettyPrinted, .sortedKeys`.
pub fn settings_text(state: &Value) -> String {
    crate::swift_json::encoder(state, true)
}

/// Equal as Swift's synthesized `==` on decoded values: numbers by value, absent optionals equal to each other.
fn same(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => x.as_f64() == y.as_f64(),
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| same(p, q)),
        (Value::Object(x), Value::Object(y)) => {
            let keys = x.keys().chain(y.keys());
            keys.into_iter().all(|k| same(x.get(k).unwrap_or(&Value::Null), y.get(k).unwrap_or(&Value::Null)))
        }
        _ => a == b,
    }
}

/// Store.dedupedAverages: the indices of the moving averages kept, dropping any equal to an earlier one but for its id.
pub fn deduped_averages(list: &[Value]) -> Vec<usize> {
    let strip = |m: &Value| {
        let mut m = m.clone();
        if let Some(o) = m.as_object_mut() {
            o.remove("id");
        }
        m
    };
    let mut seen: Vec<Value> = Vec::new();
    let mut keep = Vec::new();
    for (i, m) in list.iter().enumerate() {
        let k = strip(m);
        if !seen.iter().any(|s| same(s, &k)) {
            seen.push(k);
            keep.push(i);
        }
    }
    keep
}

/// The light and dark themes and the mode a settings.json gives (Store.resolvedAppearance). `old`: the light and dark
/// variants of the family of the single theme files saved before there were two; `families`: prefs "themes.families" set.
pub fn resolved_appearance(light: Option<&str>, dark: Option<&str>, old: Option<(&str, &str)>, appearance: Option<&str>, families: bool) -> (String, String, String) {
    use crate::prefs::defaults as d;
    let l = light.or(old.map(|o| o.0)).unwrap_or(d::LIGHT_THEME).to_string();
    let mut k = dark.or(old.map(|o| o.1)).unwrap_or(d::DARK_THEME).to_string();
    // Paper with Midnight was the first default pair, before Paper had a dark variant: Paper Dark carries the look over.
    if l == "paper" && k == "midnight" && !families {
        k = "paper-dark".into();
    }
    (l, k, appearance.unwrap_or(d::APPEARANCE).to_string())
}

/// Swift's `max` and `min` (NaN handling included: `y >= x ? y : x`, `y < x ? y : x`).
fn smax(x: f64, y: f64) -> f64 {
    if y >= x { y } else { x }
}
fn smin(x: f64, y: f64) -> f64 {
    if y < x { y } else { x }
}

/// A fixed price scale as saved (Store.clampedPriceScale): stretch 0.05–20 and shift ±20, to three decimals.
pub fn price_scale(stretch: f64, shift: f64) -> (f64, f64) {
    let s = (smin(smax(stretch, 0.05), 20.0) * 1000.0).round() / 1000.0;
    let c = (smin(smax(shift, -20.0), 20.0) * 1000.0).round() / 1000.0;
    (s, c)
}

/// A saved watchlist width that can be used: a number, at least 150.
pub fn saved_width(w: Option<f64>) -> Option<f64> {
    w.filter(|w| w.is_finite() && *w >= 150.0)
}

/// Swift's `String.debugDescription`.
fn debug_string(s: &str) -> String {
    let mut o = String::from("\"");
    for c in s.chars() {
        match c {
            '\0' => o.push_str("\\0"),
            '\t' => o.push_str("\\t"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '"' => o.push_str("\\\""),
            '\'' => o.push_str("\\'"),
            '\\' => o.push_str("\\\\"),
            c if (c as u32) < 0x20 || c as u32 == 0x7f => o.push_str(&format!("\\u{{{:02x}}}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

/// `"\(array)"` for an array of strings.
fn describe_strings(a: &[String]) -> String {
    format!("[{}]", a.iter().map(|s| debug_string(s)).collect::<Vec<_>>().join(", "))
}

fn strings(v: &Value) -> Vec<String> {
    v.as_array().map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default()
}

/// MovingAverage.label: "EMA 20", "SMA 50 high", "EMA 20 +3".
fn ma_label(m: &Value) -> String {
    let mut s = format!("{} {}", m["kind"].as_str().unwrap_or(""), m["length"].as_i64().unwrap_or(0));
    if let Some(src) = m["source"].as_str().filter(|s| *s != "close") {
        s += &format!(" {src}");
    }
    if let Some(o) = m["offset"].as_i64().filter(|o| *o != 0) {
        s += &format!(" {}{o}", if o > 0 { "+" } else { "" });
    }
    s
}

/// Store.firstRunReport: `state` holds symbol, interval, movingAverages, studies (kinds), watchlists (`[name, symbols…]`
/// each), appearance, lightTheme, darkTheme, chartStyle, the five scale switches, chartTimeZone, showLocalTime,
/// rightMargin and layerOrder; `default_lists` the first-run watchlists in the same shape.
pub fn first_run_report(state: &Value, default_lists: &[Vec<String>]) -> Value {
    let p = crate::prefs::shipped();
    let mut diffs: Vec<String> = Vec::new();
    let mut check = |name: &str, ok: bool, got: String| {
        if !ok {
            diffs.push(format!("{name}: {got}"));
        }
    };
    let sym = state["symbol"].as_str();
    check("symbol", sym == p["symbol"].as_str(), sym.unwrap_or("nil").to_string());
    let iv = state["interval"].as_str().unwrap_or("");
    check("interval", Some(iv) == p["interval"].as_str(), iv.to_string());
    let mas = state["movingAverages"].as_array().cloned().unwrap_or_default();
    let key = |m: &Value| format!("{}{}{}", m["kind"].as_str().unwrap_or(""), m["length"].as_i64().unwrap_or(0), m["color"].as_str().or(m["colorHex"].as_str()).unwrap_or(""));
    let shipped_mas = p["movingAverages"].as_array().cloned().unwrap_or_default();
    check("moving averages", mas.iter().map(key).collect::<Vec<_>>() == shipped_mas.iter().map(key).collect::<Vec<_>>(),
          describe_strings(&mas.iter().map(ma_label).collect::<Vec<_>>()));
    let studies = strings(&state["studies"]);
    check("indicators", studies.is_empty(), describe_strings(&studies));
    let lists: Vec<Vec<String>> = state["watchlists"].as_array().map(|a| a.iter().map(strings).collect()).unwrap_or_default();
    check("watchlists", lists == default_lists, describe_strings(&lists.iter().map(|l| l.first().cloned().unwrap_or_default()).collect::<Vec<_>>()));
    let s = |k: &str| state[k].as_str().unwrap_or("").to_string();
    check("appearance", s("appearance") == p["appearance"], s("appearance"));
    check("light theme", s("lightTheme") == p["lightTheme"], s("lightTheme"));
    check("dark theme", s("darkTheme") == p["darkTheme"], s("darkTheme"));
    check("chart style", same(&state["chartStyle"], &chart_style_default()), "changed".into());
    let scales = ["logScale", "percentScale", "inverted", "autoScale", "extendedHours"];
    check("scales", scales.iter().all(|k| state[k] == p[k]), "changed".into());
    check("time zone", s("chartTimeZone") == p["chartTimeZone"], s("chartTimeZone"));
    let lt = state["showLocalTime"].as_bool().unwrap_or(false);
    check("show local time", Some(lt) == p["showLocalTime"].as_bool(), lt.to_string());
    let rm = state["rightMargin"].as_i64().unwrap_or(0);
    check("right margin", Some(rm) == p["rightMargin"].as_i64(), rm.to_string());
    let layers = strings(&state["layerOrder"]);
    check("visual order", layers.is_empty(), describe_strings(&layers));
    json!({
        "ok": diffs.is_empty(), "differences": diffs, "symbol": sym.unwrap_or(""), "interval": iv,
        "theme": [s("lightTheme"), s("darkTheme")], "moving_averages": mas.len(),
        "watchlists": lists.iter().map(|l| l.first().cloned().unwrap_or_default()).collect::<Vec<_>>(),
    })
}

/// IndicatorDefaults.save: a study kept as the person's default for its kind, without what belongs to one chart (its
/// id, which becomes `id`, its pane's height and side, a VWAP's date anchor); Swift's compact encoding of it.
pub fn indicator_template(study: &Value, id: &str) -> String {
    let mut t = study.clone();
    if let Some(o) = t.as_object_mut() {
        o.insert("id".into(), Value::from(id));
        o.remove("paneHeight");
        o.remove("abovePrice");
        if let Some(vw) = o.get_mut("vw").and_then(Value::as_object_mut) {
            if vw.get("anchor").and_then(Value::as_str).is_some_and(|a| a.starts_with("date:")) {
                vw.remove("anchor");
            }
        }
    }
    crate::swift_json::encoder_compact(&t)
}
