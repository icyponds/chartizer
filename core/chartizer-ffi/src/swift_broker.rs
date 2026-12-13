//! The Mac and iPhone apps' brokers (Brokers.swift and friends are thin wrappers over this): the core builds every
//! request and reads every answer (`chartizer_data::broker`), the shell sends the requests with URLSession.
//!
//! HTTP: the shell registers one C callback (`cz_broker_set_http`) that takes a request as JSON
//! (`{"call","method","url","headers":[[name, value]…],"body"?}`) and answers `{"status","body"}` or `{"error"}` as a
//! string allocated with `malloc` (the core frees it). The core's broker calls run synchronously, so the shell makes them
//! on a queue of its own (never Swift's cooperative pool) and answers each request from URLSession there. `call` is the
//! shell's id for the transport of this call (tests swap in a recording one).
//!
//! Secrets: the credential (`{"key": "value"…}`) comes from the Keychain with each call and is used for that call only;
//! nothing here writes it anywhere, puts it in an answer or an error, or logs it. Short-lived access tokens (Schwab,
//! tastytrade) and IBKR's conids live in memory (`TOKENS`), as `AccessTokens` did.
//!
//! Functions (through `cz_swift_call`, "swift." prefix): `brokerQuotes`, `brokerBars`, `brokerChain`, `brokerSearch`
//! (`{"broker","credential","call","now", …}` → the result, or `{"brokerError":{"kind","text"}}`), `brokerDxlinkPlan`
//! (tastytrade's quote token → the websocket address and the messages to send), `brokerDxlinkBars` (the FEED_DATA
//! messages received → bars), `brokerForget` (drop a broker's in-memory tokens), `brokerUsable`, `brokerSymbol`,
//! `brokerInfo` (titles, texts, capabilities). Read-only market data only.

use crate::swift_call::{enc_bars, hex, opt_hex};
use chartizer_core::option_chain::{OptionChain, OptionContract};
use chartizer_core::Interval;
use chartizer_data::broker::http::{Req, Resp, Transport};
use chartizer_data::broker::{self, etrade, tastytrade, BrokerError, BrokerId, Creds, Ctx, Tokens};
use serde_json::{json, Value};
use std::ffi::{c_char, c_void, CStr, CString};
use std::sync::{Arc, Mutex, OnceLock};

pub type HttpCallback = extern "C" fn(*const c_char) -> *mut c_char;

static HTTP: Mutex<Option<HttpCallback>> = Mutex::new(None);
static TOKENS: OnceLock<Arc<Tokens>> = OnceLock::new();

extern "C" {
    fn free(p: *mut c_void);
}

/// The shell's HTTP sender (NULL to forget it).
#[no_mangle]
pub extern "C" fn cz_broker_set_http(cb: Option<HttpCallback>) {
    if let Ok(mut h) = HTTP.lock() {
        *h = cb;
    }
}

fn tokens() -> Arc<Tokens> {
    TOKENS.get_or_init(|| Arc::new(Tokens::default())).clone()
}

/// Requests through the shell's callback.
struct Shell {
    call: Value,
}

impl Transport for Shell {
    fn send(&self, r: &Req) -> Result<Resp, String> {
        let cb = HTTP.lock().ok().and_then(|h| *h).ok_or("no HTTP sender")?;
        let mut o = json!({"call": self.call, "method": r.method, "url": r.url,
                           "headers": r.headers.iter().map(|(k, v)| json!([k, v])).collect::<Vec<_>>()});
        if let Some(b) = &r.body {
            o["body"] = json!(b);
        }
        let text = CString::new(o.to_string()).map_err(|_| "request")?;
        let p = cb(text.as_ptr());
        if p.is_null() {
            return Err("no answer".into());
        }
        // SAFETY: the shell returns a NUL-terminated string from malloc, ours to free.
        let answer = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
        unsafe { free(p as *mut c_void) };
        let a: Value = serde_json::from_str(&answer).map_err(|_| "answer")?;
        if let Some(e) = a["error"].as_str() {
            return Err(e.to_string());
        }
        Ok(Resp { status: a["status"].as_u64().unwrap_or(0) as u16, body: a["body"].as_str().unwrap_or("").to_string() })
    }
}

fn creds(v: &Value) -> Creds {
    let mut c = Creds::default();
    if let Some(o) = v["credential"].as_object() {
        for (k, x) in o {
            if let Some(s) = x.as_str() {
                c.set(k, s);
            }
        }
    }
    c
}

fn ctx(v: &Value) -> Ctx {
    let now = v["now"].as_f64().unwrap_or_else(|| {
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
    });
    Ctx { http: Arc::new(Shell { call: v["call"].clone() }), creds: creds(v), tokens: tokens(), now }
}

fn err(e: &BrokerError) -> Value {
    let (kind, text) = match e {
        BrokerError::Unsupported => ("unsupported", String::new()),
        BrokerError::NotConnected => ("notConnected", String::new()),
        BrokerError::Auth(s) => ("auth", s.clone()),
        BrokerError::Http(c, s) => return json!({"brokerError": {"kind": "http", "code": c, "text": s}}),
        BrokerError::Bad(s) => ("bad", s.clone()),
        BrokerError::Network(s) => ("network", s.clone()),
    };
    json!({"brokerError": {"kind": kind, "text": text}})
}

fn contract(c: &OptionContract) -> Value {
    json!({"id": c.id, "right": c.right.code(), "strike": hex(c.strike), "expiry": hex(c.expiry), "bid": opt_hex(c.bid),
           "ask": opt_hex(c.ask), "last": opt_hex(c.last), "change": opt_hex(c.change), "volume": c.volume,
           "openInterest": c.open_interest, "sourceIV": opt_hex(c.source_iv)})
}

pub fn chain_json(c: &OptionChain) -> Value {
    json!({"symbol": c.symbol, "underlying": hex(c.underlying), "expiries": c.expiries.iter().map(|x| hex(*x)).collect::<Vec<_>>(),
           "expiry": hex(c.expiry), "calls": c.calls.iter().map(contract).collect::<Vec<_>>(),
           "puts": c.puts.iter().map(contract).collect::<Vec<_>>(), "source": c.source, "multiplier": hex(c.multiplier)})
}

fn with_saved(ctx: &Ctx, mut out: Value) -> Value {
    // E*TRADE: the last use to save in the credential (the shell writes it to the Keychain).
    if let Some(t) = ctx.tokens.get(etrade::SAVE_LAST_USE, ctx.now) {
        ctx.tokens.clear_prefix(etrade::SAVE_LAST_USE);
        out["saveLastUse"] = json!(t);
    }
    out
}

pub fn call(f: &str, v: &Value) -> Result<Value, String> {
    let b = || v["broker"].as_str().and_then(BrokerId::from_id).ok_or_else(|| "broker".to_string());
    let s = |k: &str| v[k].as_str().unwrap_or("").to_string();
    Ok(match f {
        "brokerQuotes" => {
            let c = ctx(v);
            let syms: Vec<String> = v["symbols"].as_array().map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default();
            match broker::quotes(b()?, &c, &syms) {
                Ok(q) => with_saved(&c, json!({"quotes": q.iter().map(|(k, q)| (k.clone(), json!({"p": hex(q.price), "c": hex(q.previous_close),
                    "x": opt_hex(q.ext), "xl": q.ext_label}))).collect::<serde_json::Map<_, _>>()})),
                Err(e) => with_saved(&c, err(&e)),
            }
        }
        "brokerBars" => {
            let c = ctx(v);
            let i = Interval::from_name(&s("interval")).ok_or("interval")?;
            match broker::chart_bars(b()?, &c, &s("symbol"), i) {
                Ok(x) => json!({"bars": enc_bars(&x)}),
                Err(e) => err(&e),
            }
        }
        "brokerChain" => {
            let c = ctx(v);
            match broker::option_chain(b()?, &c, &s("underlying"), &s("chartSymbol"), v["expiry"].as_f64(), v["rate"].as_f64().unwrap_or(0.0)) {
                Ok(x) => with_saved(&c, json!({"chain": chain_json(&x)})),
                Err(e) => with_saved(&c, err(&e)),
            }
        }
        "brokerSearch" => {
            let c = ctx(v);
            match broker::search(b()?, &c, &s("query")) {
                Ok(h) => with_saved(&c, json!({"hits": h.iter().map(|x| json!([x.symbol, x.name, x.exchange, x.kind])).collect::<Vec<_>>()})),
                Err(e) => with_saved(&c, err(&e)),
            }
        }
        "brokerDxlinkPlan" => {
            let c = ctx(v);
            let i = Interval::from_name(&s("interval")).ok_or("interval")?;
            match tastytrade::dxlink_plan(&c, &s("symbol"), i) {
                Ok((url, msgs)) => json!({"url": url, "messages": msgs.iter().map(|m| m.to_string()).collect::<Vec<_>>()}),
                Err(e) => err(&e),
            }
        }
        "brokerDxlinkBars" => {
            let i = Interval::from_name(&s("interval")).ok_or("interval")?;
            let texts: Vec<String> = v["messages"].as_array().map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect()).unwrap_or_default();
            json!({"bars": enc_bars(&tastytrade::dxlink_bars(&texts, i))})
        }
        "brokerForget" => {
            tokens().clear_prefix(&format!("{}:", b()?.id()));
            json!({"ok": true})
        }
        "brokerUsable" => json!({"usable": broker::usable(b()?, &creds(v))}),
        "brokerSymbol" => {
            let now = chartizer_core::futures::Now::new(v["now"].as_f64().unwrap_or(0.0), chrono_tz::America::New_York);
            json!({"symbol": broker::broker_symbol(&s("symbol"), b()?, now)})
        }
        "brokerInfo" => json!({"brokers": BrokerId::ALL.iter().map(|b| json!({
            "id": b.id(), "title": b.title(), "blurb": b.blurb_apple(), "steps": b.setup_steps_apple(), "url": b.setup_url(),
            "capabilities": b.capabilities().iter().map(|c| c.id()).collect::<Vec<_>>(), "testedLive": b.tested_live()})).collect::<Vec<_>>()}),
        _ => return Err(format!("unknown fn {f}")),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    extern "C" {
        fn strdup(s: *const c_char) -> *mut c_char;
    }

    /// A shell that answers Tradier's quotes and refuses anything else (401), noting no secret anywhere.
    extern "C" fn fake_http(req: *const c_char) -> *mut c_char {
        let r: Value = serde_json::from_str(&unsafe { CStr::from_ptr(req) }.to_string_lossy()).unwrap();
        let ok = r["url"].as_str().unwrap().contains("/markets/quotes") && r["call"] == json!(7);
        let a = if ok {
            json!({"status": 200, "body": r#"{"quotes":{"quote":{"symbol":"SPY","last":705.29,"prevclose":703.5}}}"#})
        } else {
            json!({"status": 401, "body": "nope"})
        };
        let s = CString::new(a.to_string()).unwrap();
        unsafe { strdup(s.as_ptr()) }
    }

    #[test]
    fn calls_go_through_the_shells_sender() {
        cz_broker_set_http(Some(fake_http));
        let v = json!({"broker": "tradier", "credential": {"token": "fake-token"}, "call": 7, "symbols": ["SPY"], "now": 1.797e9});
        let r = call("brokerQuotes", &v).unwrap();
        assert_eq!(crate::swift_call::num(&r["quotes"]["SPY"]["p"]).unwrap(), 705.29);
        let r = call("brokerSearch", &v).unwrap();
        assert_eq!(r["brokerError"]["kind"], "auth");
        assert!(!r.to_string().contains("fake-token"), "no secret in an answer");
        let r = call("brokerQuotes", &json!({"broker": "alpaca", "credential": {}, "call": 7, "symbols": ["SPY"]})).unwrap();
        assert_eq!(r["brokerError"]["kind"], "notConnected");
        assert_eq!(call("brokerUsable", &json!({"broker": "etrade", "credential": {"consumerKey": "a", "consumerSecret": "b", "token": "c"}})).unwrap()["usable"], true);
    }
}
