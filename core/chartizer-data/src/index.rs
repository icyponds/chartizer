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

/// An index name's sources for the Feed menu and AI control's list_index_feeds (Control.swift's answer): the pick
/// ("automatic" when none), what automatic means, the market in use and every source with its title and freshness.
pub fn info(raw: &str) -> Option<Value> {
    let f = symbols::index_family(raw)?;
    let live_via = futures_broker(f);
    let k = feeds::index_kind(raw, choice(raw).as_deref(), live_via.is_some())?;
    let now = Now::new(crate::net::now(), chrono_tz::America::New_York);
    let auto = feeds::index_automatic(f, live_via.is_some());
    let fresh = |k: symbols::IndexKind| feeds::index_freshness(f, k, if k == symbols::IndexKind::Futures { live_via } else { None }, now);
    Some(json!({
        "symbol": raw, "index": f.name,
        "choice": choice(raw).filter(|c| feeds::index_kind_named(c).is_some_and(|k| f.symbol(k).is_some())).unwrap_or_else(|| "automatic".into()),
        "automatic": auto.name(), "automatic_source": symbols::index_source_title(f, auto),
        "in_use": k.name(), "in_use_symbol": f.symbol(k),
        "in_use_source": symbols::index_source_title(f, k), "in_use_freshness": fresh(k),
        "feeds": f.kinds().into_iter().map(|k| json!({"feed": k.name(), "symbol": f.symbol(k).unwrap_or(""),
            "source": symbols::index_source_title(f, k), "freshness": fresh(k)})).collect::<Vec<_>>(),
    }))
}

/// prefs.json's text with an index name's pick set (`None`: automatic), and the picks loaded. Err with the reason
/// when the name has no such source.
pub fn set_choice(prefs_file: &str, raw: &str, kind: Option<&str>) -> Result<String, String> {
    let f = symbols::index_family(raw).ok_or_else(|| format!("{raw} isn't an index name with sources; see list_index_feeds"))?;
    let k = match kind.map(|k| k.trim().to_lowercase()).filter(|k| k != "automatic" && k != "default") {
        None => None,
        Some(k) => Some(feeds::index_kind_named(&k).filter(|k| f.symbol(*k).is_some()).ok_or_else(|| {
            format!("{} has {}", f.name, f.kinds().iter().map(|k| k.name()).collect::<Vec<_>>().join(", "))
        })?),
    };
    let mut m: serde_json::Map<String, Value> = serde_json::from_str(prefs_file).ok().and_then(|v: Value| v.as_object().cloned()).unwrap_or_default();
    let mut picks = m.get("index.feeds").and_then(Value::as_object).cloned().unwrap_or_default();
    let key = raw.trim().to_uppercase();
    match k {
        Some(k) => {
            picks.insert(key, json!(k.name()));
        }
        None => {
            picks.remove(&key);
        }
    }
    if picks.is_empty() {
        m.remove("index.feeds");
    } else {
        m.insert("index.feeds".into(), Value::Object(picks));
    }
    let v = Value::Object(m);
    load(&v);
    Ok(serde_json::to_string_pretty(&v).unwrap_or_default())
}

/// "funding 0.0013%/1h · OI $1.24B" under a perpetual's quote (CryptoFeedLabel's line).
pub fn perp_line(stats: &Value) -> String {
    let fr = stats["funding_rate"].as_f64().unwrap_or(0.0) * 100.0;
    let oi = stats["open_interest_usd"].as_f64().unwrap_or(0.0);
    let compact = if oi >= 1e9 { format!("{:.2}B", oi / 1e9) } else if oi >= 1e6 { format!("{:.1}M", oi / 1e6) } else { format!("{oi:.0}") };
    format!("funding {fr:.4}%/{} · OI ${compact}", stats["funding_period"].as_str().unwrap_or(""))
}

/// The perpetual an index name shows (its perp source picked or automatic), for the funding line.
pub fn perp_of(raw: &str) -> Option<&'static str> {
    effective(raw).filter(|s| symbols::crypto_product(s).is_some() && symbols::is_perp(s))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn picks_and_lines() {
        let t = set_choice("{}", "NAS100", Some("cash")).unwrap();
        assert_eq!(serde_json::from_str::<Value>(&t).unwrap()["index.feeds"]["NAS100"], "cash");
        assert_eq!(choice("nas100").as_deref(), Some("cash"));
        assert_eq!(info("NAS100").unwrap()["in_use_symbol"], "NDX");
        assert!(set_choice(&t, "US30", Some("perp")).unwrap_err().contains("Dow Jones 30 has futures, cash"));
        let t = set_choice(&t, "NAS100", Some("automatic")).unwrap();
        assert!(serde_json::from_str::<Value>(&t).unwrap().get("index.feeds").is_none());
        assert!(info("AAPL").is_none());
        let s = json!({"funding_rate": 0.0000125, "funding_period": "1h", "open_interest_usd": 1.24e9});
        assert_eq!(perp_line(&s), "funding 0.0013%/1h · OI $1.24B");
    }
}
