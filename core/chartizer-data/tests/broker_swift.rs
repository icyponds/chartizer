//! The broker adapters against the Swift adapters' recorded behaviour (Tests/ChartizerTests/fixtures/brokers/
//! swift-recorded.json, written by BrokerRecordTests before the Swift logic moved here): the same canned answers
//! replayed through a fake transport must give the same requests (method, URL, headers with secrets hashed, body) and
//! the same parsed results. `BROKER_DIFF=1` prints every difference instead of the count.
//!
//! Not yet at zero: the Swift app still runs its own adapters until it does (docs/port-plan.md, step 6). The count
//! below is a ratchet: a change may only lower it. What remains, by kind: the query encoding (Swift's URLComponents
//! leaves `,` `/` `:` `*` as they are), bars resampled inside the Swift adapters (the core leaves it to the caller),
//! the default expiry (Swift: the first one ahead; the core: about a month out), E*TRADE's last use (Swift reads it
//! from the credential, so it doesn't renew right after a sign-in), Alpaca's extra Accept header, IBKR's User-Agent
//! header and empty POST body, tastytrade's search symbols ("BRK/B" → "BRK.B") and chain requests, E*TRADE's
//! extended-hours price (the core's Quote has none), Schwab's start / end times (taken from the clock at request time
//! in Swift, to the millisecond) and IBKR's once-a-minute keep-alive (depends on the order the cases ran in).
const KNOWN_DIFFERENCES: usize = 102;

use chartizer_core::option_chain::{OptionChain, OptionContract};
use chartizer_core::search::SearchHit;
use chartizer_core::{Bar, Interval};
use chartizer_data::broker::http::{Fake, Req, Transport};
use chartizer_data::broker::{self, BrokerError, BrokerId, Creds, Ctx};
use chartizer_data::Quote;
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::sync::Arc;

fn recording() -> Value {
    let p = format!("{}/../../Tests/ChartizerTests/fixtures/brokers/swift-recorded.json", env!("CARGO_MANIFEST_DIR"));
    serde_json::from_str(&std::fs::read_to_string(p).expect("recording")).unwrap()
}

fn sha8(s: &str) -> String {
    let d = ring::digest::digest(&ring::digest::SHA256, s.as_bytes());
    format!("<h:{}>", d.as_ref()[..4].iter().map(|b| format!("{b:02x}")).collect::<String>())
}

/// The recorder's masking (BrokerRecordTests.maskHeader / maskBody).
fn mask_header(k: &str, v: &str) -> String {
    if k.eq_ignore_ascii_case("authorization") {
        if let Some(rest) = v.strip_prefix("OAuth ") {
            let parts: Vec<String> = rest
                .split(',')
                .map(|p| match p.split_once('=') {
                    Some((k, _)) if ["oauth_nonce", "oauth_timestamp", "oauth_signature"].contains(&k) => format!("{k}=*"),
                    Some((k, _)) if ["realm", "oauth_signature_method", "oauth_version"].contains(&k) => p.to_string(),
                    Some((k, v)) => format!("{k}={}", sha8(v)),
                    None => p.to_string(),
                })
                .collect();
            return format!("OAuth {}", parts.join(","));
        }
        return match v.split_once(' ') {
            Some((a, b)) => format!("{a} {}", sha8(b)),
            None => sha8(v),
        };
    }
    if k.to_ascii_lowercase().starts_with("apca-api-") {
        return sha8(v);
    }
    v.to_string()
}

fn mask_body(s: &str) -> String {
    s.split('&')
        .filter(|p| !p.is_empty())
        .map(|p| match p.split_once('=') {
            Some((k, v)) if ["refresh_token", "client_secret", "code", "access_token"].contains(&k) => format!("{k}={}", sha8(v)),
            _ => p.to_string(),
        })
        .collect::<Vec<_>>()
        .join("&")
}

fn describe(r: &Req) -> Value {
    let mut h: Vec<(String, String)> = r.headers.iter().map(|(k, v)| (k.clone(), mask_header(k, v))).collect();
    h.sort();
    let mut o = json!({"method": r.method, "url": r.url, "headers": h.iter().map(|(k, v)| json!([k, v])).collect::<Vec<_>>()});
    if let Some(b) = &r.body {
        o["body"] = json!(mask_body(b));
    }
    o
}

fn num(x: f64) -> Value {
    if x.is_finite() {
        json!(x)
    } else {
        json!(if x.is_nan() { "nan".to_string() } else if x > 0.0 { "inf".to_string() } else { "-inf".to_string() })
    }
}

fn enc_quotes(q: &HashMap<String, Quote>) -> Value {
    Value::Object(q.iter().map(|(k, v)| (k.clone(), json!({"price": v.price, "previousClose": v.previous_close, "ext": null, "extLabel": null}))).collect())
}
fn enc_bars(b: &[Bar]) -> Value {
    json!(b.iter().map(|x| json!([num(x.time), num(x.open), num(x.high), num(x.low), num(x.close), num(x.volume)])).collect::<Vec<_>>())
}
fn opt(x: Option<f64>) -> Value {
    x.map(num).unwrap_or(Value::Null)
}
fn enc_contract(c: &OptionContract) -> Value {
    json!({"id": c.id, "right": c.right.code(), "strike": c.strike, "expiry": c.expiry, "bid": opt(c.bid), "ask": opt(c.ask),
           "last": opt(c.last), "change": opt(c.change), "volume": c.volume, "openInterest": c.open_interest, "sourceIV": opt(c.source_iv)})
}
fn enc_chain(c: &OptionChain) -> Value {
    json!({"symbol": c.symbol, "underlying": c.underlying, "expiries": c.expiries, "expiry": c.expiry,
           "calls": c.calls.iter().map(enc_contract).collect::<Vec<_>>(), "puts": c.puts.iter().map(enc_contract).collect::<Vec<_>>(),
           "source": c.source, "rate": c.rate, "multiplier": c.multiplier})
}
fn enc_hits(h: &[SearchHit]) -> Value {
    json!(h.iter().map(|x| json!([x.symbol, x.name, x.exchange, x.kind])).collect::<Vec<_>>())
}

fn err_text(e: &BrokerError) -> String {
    match e {
        BrokerError::Auth(s) => format!("auth: {s}"),
        BrokerError::Http(c, s) => format!("http {c}: {s}"),
        BrokerError::Bad(s) => format!("bad: {s}"),
        BrokerError::Unsupported => "unsupported".into(),
        BrokerError::NotConnected => "notConnected".into(),
        BrokerError::Network(s) => format!("other: {s}"),
    }
}

/// One recorded case through the Rust adapters.
fn run(c: &Value) -> Value {
    let mut fake = Fake::new();
    for r in c["routes"].as_array().unwrap() {
        fake = fake.on(r[0].as_str().unwrap(), r[1].as_u64().unwrap() as u16, r[2].as_str().unwrap());
    }
    let fake = Arc::new(fake);
    let http: Arc<dyn Transport> = fake.clone();
    let mut creds = Creds::default();
    for (k, v) in c["creds"].as_object().unwrap() {
        creds.set(k, v.as_str().unwrap());
    }
    let b = BrokerId::from_id(c["broker"].as_str().unwrap()).unwrap();
    let ctx = Ctx::new(http, creds, c["now"].as_f64().unwrap());
    let a = &c["args"];
    let s = |k: &str| a[k].as_str().unwrap_or("").to_string();
    let res: Result<Value, BrokerError> = match c["call"].as_str().unwrap() {
        "quotes" => {
            let syms: Vec<String> = a["symbols"].as_array().unwrap().iter().map(|x| x.as_str().unwrap().to_string()).collect();
            broker::quotes(b, &ctx, &syms).map(|q| enc_quotes(&q))
        }
        "bars" => broker::bars(b, &ctx, &s("symbol"), Interval::from_name(&s("interval")).unwrap()).map(|x| enc_bars(&x)),
        "chain" => broker::option_chain(b, &ctx, &s("underlying"), &s("chartSymbol"), a["expiry"].as_f64(), a["rate"].as_f64().unwrap())
            .map(|x| enc_chain(&x)),
        _ => broker::search(b, &ctx, &s("query")).map(|x| enc_hits(&x)),
    };
    let mut o = Map::new();
    match res {
        Ok(v) => {
            o.insert("result".into(), v);
        }
        Err(e) => {
            o.insert("error".into(), json!(err_text(&e)));
        }
    }
    o.insert("requests".into(), json!(fake.requests().iter().map(describe).collect::<Vec<_>>()));
    Value::Object(o)
}

/// Numbers equal as f64; everything else structurally.
fn diff(path: &str, a: &Value, b: &Value, out: &mut Vec<String>) {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) if x.as_f64() == y.as_f64() => {}
        (Value::Object(x), Value::Object(y)) => {
            for k in x.keys().chain(y.keys().filter(|k| !x.contains_key(*k))) {
                diff(&format!("{path}.{k}"), x.get(k).unwrap_or(&Value::Null), y.get(k).unwrap_or(&Value::Null), out);
            }
        }
        (Value::Array(x), Value::Array(y)) if x.len() == y.len() => {
            for (i, (p, q)) in x.iter().zip(y).enumerate() {
                diff(&format!("{path}[{i}]"), p, q, out);
            }
        }
        _ if a == b => {}
        _ => out.push(format!("{path}: swift {} | rust {}", short(a), short(b))),
    }
}

fn short(v: &Value) -> String {
    let s = v.to_string();
    if s.len() > 300 { format!("{}…", &s[..300]) } else { s }
}

#[test]
fn adapters_match_the_recorded_swift_behaviour() {
    let rec = recording();
    let mut diffs = vec![];
    for c in rec["cases"].as_array().unwrap() {
        let name = c["name"].as_str().unwrap();
        let got = run(c);
        let want = json!({"result": c.get("result").cloned().unwrap_or(Value::Null), "error": c.get("error").cloned().unwrap_or(Value::Null),
                          "requests": c["requests"]});
        let got = json!({"result": got.get("result").cloned().unwrap_or(Value::Null), "error": got.get("error").cloned().unwrap_or(Value::Null),
                         "requests": got["requests"]});
        diff(name, &want, &got, &mut diffs);
    }
    if std::env::var("BROKER_DIFF").is_ok() {
        for d in &diffs {
            println!("{d}");
        }
    }
    assert!(diffs.len() <= KNOWN_DIFFERENCES, "{} differences from the Swift adapters; first: {:?}", diffs.len(), diffs.iter().take(10).collect::<Vec<_>>());
}
