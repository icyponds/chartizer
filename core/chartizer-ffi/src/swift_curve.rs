//! The futures curve for the Swift apps (FuturesCurve.swift): which curve a symbol charts, its contract months, their
//! labels and what the curve window shows (chartizer_core::curve_view::model). Swift still fetches the contracts.

use crate::swift_call::{dec, enc, hex, num, opt_hex, st, zone, R};
use chartizer_core::curve_view::{self as cv, CurveContract, Overlay};
use chartizer_core::futures::{CurveSpec, Now, CURVES};
use serde_json::{json, Value};

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    Some(match f {
        "curveSpec" => spec(v),
        "curveContracts" => contracts(v),
        "curveLabel" => num(&v["t"]).map(|t| json!({ "r": cv::label_of(t) })),
        "curveModel" => model(v),
        _ => return None,
    })
}

fn spec_json(s: &CurveSpec) -> Value {
    json!({ "root": s.root, "exchange": s.exchange, "name": s.name, "months": s.months, "count": s.count })
}

/// `{"raw","t","tz"}` → the spec, or `{"r": null}`.
fn spec(v: &Value) -> R {
    let now = Now::new(num(&v["t"])?, zone(&v["tz"])?);
    Ok(CurveSpec::of(st(&v["raw"]), now).map(|s| spec_json(&s)).unwrap_or_else(|| json!({ "r": null })))
}

/// `{"root","t"}` → `{"r": [[symbol, month bits], …]}`.
fn contracts(v: &Value) -> R {
    let root = st(&v["root"]);
    let s = CURVES.iter().find(|c| c.root == root).ok_or_else(|| format!("no curve {root}"))?;
    Ok(json!({ "r": s.contracts(num(&v["t"])?).into_iter().map(|(sym, m)| json!([sym, hex(m)])).collect::<Vec<_>>() }))
}

fn cell(c: &cv::Cell) -> Value {
    json!([c.text, c.color])
}

/// `{"contracts": [{"s","m","l","t"(times),"c"(closes)}], "shown": ["1W", …], "now"}` → the model.
fn model(v: &Value) -> R {
    let cs = v["contracts"]
        .as_array()
        .cloned()
        .unwrap_or_default()
        .iter()
        .map(|c| {
            let (t, x) = (dec(&c["t"])?, dec(&c["c"])?);
            Ok(CurveContract { symbol: st(&c["s"]).to_string(), month: num(&c["m"])?, last: num(&c["l"])?, closes: t.into_iter().zip(x).collect() })
        })
        .collect::<Result<Vec<_>, String>>()?;
    let shown: Vec<Overlay> = v["shown"].as_array().cloned().unwrap_or_default().iter().filter_map(|o| Overlay::from_id(st(o))).collect();
    let m = cv::model(&cs, &shown, num(&v["now"])?);
    Ok(json!({
        "tiles": m.tiles.iter().map(|t| json!([t.title, t.value, t.color, t.help])).collect::<Vec<_>>(),
        "labels": m.labels,
        "past": m.past.iter().map(|p| p.iter().map(|x| opt_hex(*x)).collect::<Vec<_>>()).collect::<Vec<_>>(),
        "lo": hex(m.lo), "hi": hex(m.hi), "ticks": enc(&m.ticks),
        "tips": m.tips.iter().map(|t| t.iter().map(cell).collect::<Vec<_>>()).collect::<Vec<_>>(),
        "table": m.table.iter().map(|t| t.iter().map(cell).collect::<Vec<_>>()).collect::<Vec<_>>(),
    }))
}
