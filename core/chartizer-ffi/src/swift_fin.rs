//! Financials for the Swift apps (Financials.swift): Swift fetches Yahoo's timeseries and quoteSummary answers,
//! Nasdaq's forecasts and SEC company facts; reading them and merging them into the financials sheet's model is the
//! core's (chartizer_core::financials). Bodies come as base64 of the bytes fetched, numbers go back as bit patterns.

use crate::swift_call::{dec, enc, hex, num, R};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use chartizer_core::events::{ChartEvent, EventKind};
use chartizer_core::fin_view as fv;
use chartizer_core::financials::{self as fin, Estimate, FinPeriod, Financials, Series, Split};
use chartizer_core::swift_json;
use serde_json::{json, Map, Value};

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    Some(match f {
        "finSummaryOK" => Ok(json!({ "r": summary(&v["summary"]).is_some() })),
        "finSec" => sec(v),
        "finAssemble" => assemble(v),
        "finGroups" => groups(v),
        "finPeriodLabel" => num(&v["t"]).map(|t| json!({ "r": fv::period_label(t, flag(&v["annual"]), flag(&v["phone"])) })),
        "finFan" => fan(v),
        "finSourceNote" => Ok(json!({ "r": fv::source_note(&Financials { from_sec: flag(&v["fromSEC"]), ..Default::default() }) })),
        "finDivGroups" => div_groups(v),
        "finAsPaid" => as_paid(v),
        "finSpecials" => specials(v),
        "finAxis" => axis(v),
        "finQuarterOf" => quarter_of(v),
        "finUpcoming" => upcoming(v),
        _ => return None,
    })
}

/// Bytes Swift fetched (base64) read as `JSONSerialization` reads them.
fn body(v: &Value) -> Option<Value> {
    let bytes = B64.decode(v.as_str()?).ok()?;
    swift_json::parse_serialization(std::str::from_utf8(&bytes).ok()?)
}

/// quoteSummary's `result[0]` as the summary, None when the answer has none.
fn summary(v: &Value) -> Option<Financials> {
    let o = body(v)?;
    let res = o.as_object()?.get("quoteSummary")?.as_object()?.get("result")?.as_array()?;
    if !res.iter().all(Value::is_object) {
        return None;
    }
    res.first().map(fin::parse_summary)
}

fn series_json(s: &Series) -> Value {
    let m: Map<String, Value> = s.iter().map(|(k, pts)| (k.clone(), enc(&pts.iter().flat_map(|&(d, x)| [d, x]).collect::<Vec<_>>()))).collect();
    Value::Object(m)
}

fn series_from(v: &Value) -> Result<Series, String> {
    let mut out = Series::new();
    for (k, x) in v.as_object().into_iter().flatten() {
        let flat = dec(x)?;
        out.insert(k.clone(), flat.chunks_exact(2).map(|c| (c[0], c[1])).collect());
    }
    Ok(out)
}

/// `{"body", "t"}` → the SEC series, null when the facts have no us-gaap part (or don't read).
fn sec(v: &Value) -> R {
    let now = num(&v["t"])?;
    let o = body(&v["body"]);
    let ok = o.as_ref().is_some_and(|o| o.get("facts").and_then(|f| f.get("us-gaap")).is_some_and(Value::is_object));
    Ok(json!({ "r": if ok { series_json(&fin::parse_sec_facts(o.as_ref().unwrap(), now)) } else { Value::Null } }))
}

fn assemble(v: &Value) -> R {
    let ts = body(&v["timeseries"]).filter(Value::is_object).map(|o| fin::parse_timeseries(&o)).unwrap_or_default();
    let forecasts = body(&v["nasdaq"]).filter(Value::is_object).map(|o| fin::parse_nasdaq(&o)).unwrap_or_default();
    let f = fin::assemble(summary(&v["summary"]), ts, series_from(&v["sec"])?, &forecasts);
    Ok(json!({ "r": f.as_ref().map(fin_json) }))
}

fn opt(x: Option<f64>) -> Value {
    x.map(hex).unwrap_or(Value::Null)
}

fn est_json(e: &Estimate) -> Value {
    json!({ "avg": opt(e.avg), "high": opt(e.high), "low": opt(e.low), "count": e.count })
}

fn period_json(p: &FinPeriod) -> Value {
    json!({
        "key": p.key, "end": hex(p.end), "isEstimate": p.is_estimate, "epsActual": opt(p.eps_actual), "epsGAAP": opt(p.eps_gaap),
        "epsEst": p.eps_est.as_ref().map(est_json), "revenue": opt(p.revenue), "revEst": p.rev_est.as_ref().map(est_json),
        "revenueFromRelease": p.revenue_from_release,
    })
}

pub(crate) fn fin_json(f: &Financials) -> Value {
    json!({
        "name": f.name, "currency": f.currency, "marketCap": opt(f.market_cap), "trailingPE": opt(f.trailing_pe),
        "forwardPE": opt(f.forward_pe), "trailingEPS": opt(f.trailing_eps), "forwardEPS": opt(f.forward_eps),
        "nextEarnings": opt(f.next_earnings), "nextEarningsIsEstimate": f.next_earnings_is_estimate,
        "dividendYield": opt(f.dividend_yield), "dividendRate": opt(f.dividend_rate), "exDividendDate": opt(f.ex_dividend_date),
        "dividendPayDate": opt(f.dividend_pay_date), "payoutRatio": opt(f.payout_ratio),
        "quarterly": f.quarterly.iter().map(period_json).collect::<Vec<_>>(), "annual": f.annual.iter().map(period_json).collect::<Vec<_>>(),
        "statements": series_json(&f.statements), "fromSEC": f.from_sec, "releaseRevenue": enc(&f.release_revenue),
        "estimateSources": f.estimate_sources,
    })
}

// MARK: The model from Swift (the shape `fin_json` writes)

fn flag(v: &Value) -> bool {
    v.as_bool().unwrap_or(false)
}

fn opt_num(v: &Value) -> Result<Option<f64>, String> {
    if v.is_null() { Ok(None) } else { num(v).map(Some) }
}

fn est_from(v: &Value) -> Result<Option<Estimate>, String> {
    if !v.is_object() {
        return Ok(None);
    }
    Ok(Some(Estimate { avg: opt_num(&v["avg"])?, high: opt_num(&v["high"])?, low: opt_num(&v["low"])?, count: v["count"].as_i64() }))
}

fn period_from(v: &Value) -> Result<FinPeriod, String> {
    Ok(FinPeriod {
        key: v["key"].as_str().unwrap_or_default().to_string(),
        end: num(&v["end"])?,
        is_estimate: flag(&v["isEstimate"]),
        eps_actual: opt_num(&v["epsActual"])?,
        eps_gaap: opt_num(&v["epsGAAP"])?,
        eps_est: est_from(&v["epsEst"])?,
        revenue: opt_num(&v["revenue"])?,
        rev_est: est_from(&v["revEst"])?,
        revenue_from_release: flag(&v["revenueFromRelease"]),
    })
}

fn periods_from(v: &Value) -> Result<Vec<FinPeriod>, String> {
    v.as_array().into_iter().flatten().map(period_from).collect()
}

/// The parts of the model the sheet's logic reads: periods, sources, release revenue, next earnings.
pub fn fin_from(v: &Value) -> Result<Financials, String> {
    Ok(Financials {
        quarterly: periods_from(&v["quarterly"])?,
        annual: periods_from(&v["annual"])?,
        from_sec: flag(&v["fromSEC"]),
        estimate_sources: v["estimateSources"].as_array().into_iter().flatten().filter_map(|s| s.as_str().map(String::from)).collect(),
        release_revenue: if v["releaseRevenue"].is_null() { vec![] } else { dec(&v["releaseRevenue"])? },
        next_earnings: opt_num(&v["nextEarnings"])?,
        ..Default::default()
    })
}

fn group_json(g: &fv::BarGroup) -> Value {
    json!({ "label": g.label, "reported": opt(g.reported), "estimate": opt(g.estimate), "forecast": g.forecast, "surprise": opt(g.surprise()) })
}

/// `{"periods": [{end, isEstimate, r, e}], annual, phone}` → bar groups (oldest first, surprise included).
fn groups(v: &Value) -> R {
    let mut ps = vec![];
    for p in v["periods"].as_array().into_iter().flatten() {
        let e = opt_num(&p["e"])?;
        ps.push(FinPeriod { end: num(&p["end"])?, is_estimate: flag(&p["isEstimate"]), revenue: opt_num(&p["r"])?, rev_est: e.map(|a| Estimate { avg: Some(a), ..Default::default() }), ..Default::default() });
    }
    let gs = fv::groups(&ps, flag(&v["annual"]), flag(&v["phone"]), |p| (p.revenue, p.rev_est.as_ref().and_then(|e| e.avg)));
    Ok(json!({ "r": gs.iter().map(group_json).collect::<Vec<_>>() }))
}

/// `{"fin", revenue, annual, phone}` → the estimates fan's points and its footnote.
fn fan(v: &Value) -> R {
    let f = fin_from(&v["fin"])?;
    let (revenue, annual) = (flag(&v["revenue"]), flag(&v["annual"]));
    let pts: Vec<Value> = fv::fan_points(&f, revenue, annual, flag(&v["phone"]))
        .iter()
        .map(|p| json!({ "label": p.label, "actual": opt(p.actual), "est": p.est.as_ref().map(est_json) }))
        .collect();
    Ok(json!({ "points": pts, "footnote": fv::estimates_footnote(&f, revenue, annual) }))
}

/// Dividends as `[time, value]` pairs (a missing amount as 0).
fn dividends(v: &Value) -> Result<Vec<ChartEvent>, String> {
    Ok(dec(v)?.chunks_exact(2).map(|c| ChartEvent { time: c[0], kind: EventKind::Dividend, value: Some(c[1]), estimate: None }).collect())
}

fn div_groups(v: &Value) -> R {
    let gs = fv::dividend_groups(&dividends(&v["divs"])?, flag(&v["annual"]), num(&v["t"])?);
    Ok(json!({ "r": gs.iter().map(group_json).collect::<Vec<_>>() }))
}

/// `{"divs", "splits": [date, factor] pairs}` → the amounts as paid.
fn as_paid(v: &Value) -> R {
    let splits: Vec<Split> = dec(&v["splits"])?.chunks_exact(2).map(|c| Split { date: c[0], factor: c[1], ratio: String::new() }).collect();
    let paid = fv::as_paid(&dividends(&v["divs"])?, &splits);
    Ok(json!({ "r": enc(&paid.iter().map(|d| d.value.unwrap_or(0.0)).collect::<Vec<_>>()) }))
}

/// `{"divs"}` → the indices of the special dividends.
fn specials(v: &Value) -> R {
    Ok(json!({ "r": fv::special_indices(&dividends(&v["divs"])?) }))
}

fn axis(v: &Value) -> R {
    let (lo, hi, ticks) = fv::axis_scale(num(&v["lo"])?, num(&v["hi"])?, v["count"].as_i64().unwrap_or(1).max(1) as usize);
    Ok(json!({ "lo": hex(lo), "hi": hex(hi), "ticks": enc(&ticks) }))
}

/// The index into `fin.quarterly` of the period `p` (a reference into that list), or null.
fn index_in(f: &Financials, p: Option<&FinPeriod>) -> Value {
    p.and_then(|p| f.quarterly.iter().position(|q| std::ptr::eq(q, p))).map_or(Value::Null, |i| json!(i))
}

/// `{"fin", "t"}` → the index of the quarter an earnings release on `t` reports.
fn quarter_of(v: &Value) -> R {
    let f = fin_from(&v["fin"])?;
    let t = num(&v["t"])?;
    Ok(json!({ "r": index_in(&f, f.quarter_reported_on(t)) }))
}

/// `{"fin"}` → the index of the period with the next report's consensus.
fn upcoming(v: &Value) -> R {
    let f = fin_from(&v["fin"])?;
    Ok(json!({ "r": index_in(&f, f.upcoming_quarter()) }))
}
