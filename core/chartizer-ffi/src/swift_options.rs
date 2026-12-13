//! Option chains for the Swift apps (Options.swift): Swift fetches Yahoo's v7 answer and Deribit's book summary;
//! reading them into chains, pricing a chain, the venue of a chart symbol and the expiry-day helpers are the core's
//! (chartizer_core::option_chain). Bodies come as base64 of the bytes fetched, numbers go back as bit patterns.

use crate::swift_call::{hex, num, zone, R};
use base64::engine::general_purpose::STANDARD as B64;
use base64::Engine;
use chartizer_core::futures::Now;
use chartizer_core::option_chain::{self as oc, OptionChain, OptionContract, OptionVenue};
use chartizer_core::options::{OptionModel, OptionRight};
use chartizer_core::swift_json;
use serde_json::{json, Value};

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    Some(match f {
        "optYahoo" => yahoo(v),
        "optDeribit" => deribit(v),
        "optPrice" => price(v),
        "optVenue" => venue(v),
        "optDay" => day(v),
        _ => return None,
    })
}

/// Bytes Swift fetched (base64) read as `JSONSerialization` reads them.
fn body(v: &Value) -> Option<Value> {
    let bytes = B64.decode(v.as_str()?).ok()?;
    swift_json::parse_serialization(std::str::from_utf8(&bytes).ok()?)
}

fn opt(x: Option<f64>) -> Value {
    x.map(hex).unwrap_or(Value::Null)
}

fn opt_num(v: &Value) -> Result<Option<f64>, String> {
    if v.is_null() { Ok(None) } else { num(v).map(Some) }
}

fn contract_json(c: &OptionContract) -> Value {
    json!({
        "id": c.id, "right": if c.right == OptionRight::Call { "C" } else { "P" }, "strike": hex(c.strike), "expiry": hex(c.expiry),
        "bid": opt(c.bid), "ask": opt(c.ask), "last": opt(c.last), "change": opt(c.change), "volume": c.volume,
        "openInterest": c.open_interest, "sourceIV": opt(c.source_iv),
    })
}

fn chain_json(c: &OptionChain) -> Value {
    json!({
        "symbol": c.symbol, "underlying": hex(c.underlying), "expiries": c.expiries.iter().map(|t| hex(*t)).collect::<Vec<_>>(),
        "expiry": hex(c.expiry), "calls": c.calls.iter().map(contract_json).collect::<Vec<_>>(),
        "puts": c.puts.iter().map(contract_json).collect::<Vec<_>>(), "source": c.source, "asOf": hex(c.as_of),
        "rate": hex(c.rate), "yield": hex(c.yield_), "model": if c.model == OptionModel::Black76 { "black76" } else { "bsm" },
        "multiplier": hex(c.multiplier),
    })
}

fn chain_or_error(r: Result<OptionChain, String>) -> R {
    Ok(match r {
        Ok(c) => json!({ "chain": chain_json(&c) }),
        Err(e) => json!({ "failed": e }),
    })
}

/// `{"body", "symbol", "rate", "t"}` → `{"chain"}` (not priced) or `{"failed"}` (the message).
fn yahoo(v: &Value) -> R {
    let o = body(&v["body"]).unwrap_or(Value::Null);
    chain_or_error(oc::parse_yahoo(&o, v["symbol"].as_str().unwrap_or(""), num(&v["rate"])?, num(&v["t"])?))
}

/// `{"body", "symbol", "cur", "expiry"?, "t"}` → `{"chain"}` (not priced) or `{"failed"}`.
fn deribit(v: &Value) -> R {
    let o = body(&v["body"]).unwrap_or(Value::Null);
    let rows: &[Value] = o.get("result").and_then(Value::as_array).map(Vec::as_slice).unwrap_or(&[]);
    let cur = v["cur"].as_str().unwrap_or("");
    chain_or_error(oc::parse_deribit(rows, v["symbol"].as_str().unwrap_or(""), cur, opt_num(&v["expiry"])?, num(&v["t"])?))
}

/// `{"underlying", "rate", "carry", "t", "contracts": [[right "C"/"P", strike, expiry, bid, ask, last, sourceIV]]}` →
/// per contract `[iv, delta, gamma, theta, vega, rho, theo]` (null where there is none; the greeks and theo only when
/// the IV is above 0).
fn price(v: &Value) -> R {
    let mut cs = vec![];
    for c in v["contracts"].as_array().into_iter().flatten() {
        let f = |i: usize| opt_num(&c[i]);
        cs.push(OptionContract {
            id: String::new(),
            right: if c[0].as_str() == Some("C") { OptionRight::Call } else { OptionRight::Put },
            strike: num(&c[1])?,
            expiry: num(&c[2])?,
            bid: f(3)?,
            ask: f(4)?,
            last: f(5)?,
            change: None,
            volume: None,
            open_interest: None,
            source_iv: f(6)?,
            iv: None,
            greeks: None,
            theo: None,
        });
    }
    // The carry is the chain's (the yield, or the rate for Black-76): pricing takes it from the model.
    let mut chain = OptionChain {
        symbol: String::new(),
        underlying: num(&v["underlying"])?,
        expiries: vec![],
        expiry: 0.0,
        calls: cs,
        puts: vec![],
        source: String::new(),
        as_of: 0.0,
        rate: num(&v["rate"])?,
        yield_: num(&v["carry"])?,
        model: OptionModel::Bsm,
        multiplier: 1.0,
        currency: String::new(),
    };
    chain.price(num(&v["t"])?);
    let out: Vec<Value> = chain
        .calls
        .iter()
        .map(|c| {
            let g = c.greeks.as_ref();
            json!([opt(c.iv), opt(g.map(|g| g.delta)), opt(g.map(|g| g.gamma)), opt(g.map(|g| g.theta)), opt(g.map(|g| g.vega)), opt(g.map(|g| g.rho)), opt(c.theo)])
        })
        .collect();
    Ok(json!({ "r": out }))
}

/// `{"raw", "dir": crypto directory base or null, "t", "tz"}` → `{"kind": yahoo|deribit|futures|none, "value"}`.
fn venue(v: &Value) -> R {
    let now = Now::new(num(&v["t"])?, zone(&v["tz"])?);
    let r = match OptionVenue::with_directory(v["raw"].as_str().unwrap_or(""), now, v["dir"].as_str(), false) {
        OptionVenue::Yahoo(s) => json!({ "kind": "yahoo", "value": s }),
        OptionVenue::Deribit(s) => json!({ "kind": "deribit", "value": s }),
        OptionVenue::Futures(s) => json!({ "kind": "futures", "value": s }),
        OptionVenue::None => json!({ "kind": "none" }),
    };
    Ok(r)
}

/// `{"op": "closeOf"|"closeOfNy"|"utcDay", "t"}`.
fn day(v: &Value) -> R {
    let t = num(&v["t"])?;
    let r = match v["op"].as_str().unwrap_or("") {
        "closeOf" => oc::close_of(t),
        "closeOfNy" => oc::close_of_ny_day(t),
        "utcDay" => oc::utc_day(t),
        other => return Err(format!("optDay op {other}")),
    };
    Ok(json!({ "r": hex(r) }))
}
