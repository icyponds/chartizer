//! Alpaca market data: an API key ID and secret (a free account, no funding needed). The free plan's live data is IEX
//! only; a paid plan's SIP feed is used when the person says they have it (TokenBrokers.swift). Only the market-data
//! host (data.alpaca.markets) is called.
//! Untested with a live account: written against Alpaca's API reference and recorded responses (dummy values).

use super::http::{json, Req};
use super::oauth::encode;
use super::{base_minutes, list, num, str_of, BrokerError, Ctx};
use crate::Quote;
use chartizer_core::{Bar, Interval};
use serde_json::Value;
use std::collections::HashMap;

const BASE: &str = "https://data.alpaca.markets";

fn feed(ctx: &Ctx) -> &'static str {
    if ctx.creds.get("feed") == Some("sip") { "sip" } else { "iex" }
}

fn get(ctx: &Ctx, path: &str, q: &[(&str, String)]) -> Result<Value, BrokerError> {
    let mut q = q.to_vec();
    q.sort();
    let qs = q.iter().map(|(k, v)| format!("{}={}", encode(k), encode(v))).collect::<Vec<_>>().join("&");
    let r = Req::get(format!("{BASE}{path}?{qs}"))
        .header("APCA-API-KEY-ID", ctx.need("keyID")?)
        .header("APCA-API-SECRET-KEY", ctx.need("secret")?)
        .header("Accept", "application/json");
    json(ctx.http.as_ref(), &r)
}

pub fn quotes(ctx: &Ctx, syms: &[String]) -> Result<HashMap<String, Quote>, BrokerError> {
    Ok(parse_snapshots(&get(ctx, "/v2/stocks/snapshots", &[("symbols", syms.join(",")), ("feed", feed(ctx).into())])?))
}

/// {SYM: {latestTrade: {p}, dailyBar: {c}, prevDailyBar: {c}}}.
pub fn parse_snapshots(v: &Value) -> HashMap<String, Quote> {
    let mut out = HashMap::new();
    if let Some(o) = v.as_object() {
        for (s, d) in o {
            let Some(last) = num(&d["latestTrade"]["p"]).or_else(|| num(&d["dailyBar"]["c"])) else { continue };
            out.insert(s.to_uppercase(), Quote { price: last, previous_close: num(&d["prevDailyBar"]["c"]).unwrap_or(last) });
        }
    }
    out
}

/// RFC 3339 in UTC, as Alpaca's `start` wants.
fn rfc3339(t: f64) -> String {
    use chrono::TimeZone;
    chrono::Utc.timestamp_opt(t as i64, 0).single().map(|d| d.format("%Y-%m-%dT%H:%M:%SZ").to_string()).unwrap_or_default()
}

pub fn bars(ctx: &Ctx, sym: &str, interval: Interval) -> Result<Vec<Bar>, BrokerError> {
    let (tf, years) = match interval.minutes() {
        Some(m) if m < 60 => {
            let b = base_minutes(interval, &[1, 5, 15, 30]);
            (format!("{b}Min"), if b == 1 { 0.04 } else { 0.3 })
        }
        Some(_) => ("1Hour".to_string(), 2.0),
        None => ("1Day".to_string(), 30.0),
    };
    let start = rfc3339(ctx.now - years * 365.0 * 86400.0);
    let mut q: Vec<(&str, String)> = vec![
        ("timeframe", tf),
        ("start", start),
        ("limit", "10000".into()),
        ("adjustment", "all".into()),
        ("feed", feed(ctx).into()),
    ];
    let mut out = vec![];
    for _ in 0..20 {
        let v = get(ctx, &format!("/v2/stocks/{}/bars", encode(sym)), &q)?;
        out.extend(parse_bars(&v));
        let Some(next) = str_of(&v["next_page_token"]) else { break };
        q.retain(|(k, _)| *k != "page_token");
        q.push(("page_token", next.to_string()));
    }
    Ok(out)
}

/// bars[] {t (RFC 3339), o, h, l, c, v}.
pub fn parse_bars(v: &Value) -> Vec<Bar> {
    list(&v["bars"])
        .into_iter()
        .filter_map(|d| {
            let t = chrono::DateTime::parse_from_rfc3339(d["t"].as_str()?).ok()?.timestamp() as f64;
            Some(Bar { time: t, open: num(&d["o"])?, high: num(&d["h"])?, low: num(&d["l"])?, close: num(&d["c"])?, volume: num(&d["v"]).unwrap_or(0.0) })
        })
        .collect()
}
