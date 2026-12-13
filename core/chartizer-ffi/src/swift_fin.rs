//! Financials for the Swift apps (Financials.swift): Swift fetches Yahoo's timeseries and quoteSummary answers,
//! Nasdaq's forecasts and SEC company facts; reading them and merging them into the financials sheet's model is the
//! core's (chartizer_core::financials). Bodies come as base64 of the bytes fetched, numbers go back as bit patterns.

use crate::swift_call::{dec, enc, hex, num, R};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use chartizer_core::financials::{self as fin, Estimate, FinPeriod, Financials, Series};
use chartizer_core::swift_json;
use serde_json::{json, Map, Value};

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    Some(match f {
        "finSummaryOK" => Ok(json!({ "r": summary(&v["summary"]).is_some() })),
        "finSec" => sec(v),
        "finAssemble" => assemble(v),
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

fn fin_json(f: &Financials) -> Value {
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
