//! CFD index names (NAS100, US500 …) on every platform (IndexCFD.swift): the market picked for each in prefs.json
//! ("index.feeds", loaded with the crypto feed picks), else futures when a connected broker carries them, else the
//! perpetual, else the cash index (chartizer_core::feeds). Bars and quotes of an index name are its market's.

use chartizer_core::feeds::{self, FeedDelay};
use chartizer_core::futures::Now;
use chartizer_core::symbols::{self, IndexFamily};
use serde_json::{json, Value};
use std::sync::{Mutex, OnceLock};

fn picks() -> &'static Mutex<Value> {
    static P: OnceLock<Mutex<Value>> = OnceLock::new();
    P.get_or_init(|| Mutex::new(json!({})))
}

/// The picks from prefs.json's parsed text (crypto::load_feeds calls this).
pub fn load(prefs: &Value) {
    if let Ok(mut p) = picks().lock() {
        *p = prefs.get("index.feeds").filter(|x| x.is_object()).cloned().unwrap_or_else(|| json!({}));
    }
}

/// The market picked for an index name, if any.
pub fn choice(raw: &str) -> Option<String> {
    picks().lock().ok()?.get(raw.to_uppercase())?.as_str().map(String::from)
}

/// The connected broker that carries a family's future, if any.
pub fn futures_broker(f: &IndexFamily) -> Option<&'static str> {
    let fut = f.futures?;
    let now = Now::new(crate::net::now(), chrono_tz::America::New_York);
    crate::broker::active(crate::broker::Capability::Bars).into_iter().find(|(b, _)| crate::broker::broker_symbol(fut, *b, now).is_some()).map(|(b, _)| b.title())
}

/// The symbol whose prices an index name shows, or None for any other symbol.
pub fn effective(raw: &str) -> Option<&'static str> {
    let f = symbols::index_family(raw)?;
    feeds::index_effective(raw, choice(raw).as_deref(), futures_broker(f).is_some())
}

/// A symbol's delay badge.
pub fn feed_delay(raw: &str) -> Option<FeedDelay> {
    let now = Now::new(crate::net::now(), chrono_tz::America::New_York);
    crate::fred::badge(raw, feeds::feed_delay(raw, effective(raw), now))
}
