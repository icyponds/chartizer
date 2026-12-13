//! FeedDelay and IndexCFD for the Swift apps (FeedDelay.swift, IndexCFD.swift): the rules are chartizer_core::feeds and
//! symbols.rs; Swift passes the saved pick (prefs.json "index.feeds") and whether a connected broker carries the future.

use crate::swift_call::{num, st, zone, R};
use chartizer_core::feeds::{self, FeedDelay};
use chartizer_core::futures::Now;
use chartizer_core::symbols::{self, IndexFamily, HIP3_PERPS, INDEX_FAMILIES};
use serde_json::{json, Value};

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    Some(match f {
        "feedDelay" => now(v).map(|n| delay_json(feeds::feed_delay(st(&v["raw"]), v["effective"].as_str(), n))),
        "indexFamilies" => Ok(json!({
            "families": INDEX_FAMILIES.iter().map(|f| json!({ "name": f.name, "aliases": f.aliases, "cash": f.cash, "futures": f.futures, "perp": f.perp })).collect::<Vec<_>>(),
            "hip3": HIP3_PERPS.iter().map(|(a, b)| json!([a, b])).collect::<Vec<_>>(),
        })),
        "indexFamily" => Ok(json!({ "r": symbols::index_family(st(&v["raw"])).map(|f| f.name) })),
        "indexAutomatic" => family(v).map(|f| json!({ "r": feeds::index_automatic(f, v["live"].as_bool().unwrap_or(false)).name() })),
        "indexKind" => Ok(json!({ "r": feeds::index_kind(st(&v["raw"]), v["choice"].as_str(), v["live"].as_bool().unwrap_or(false)).map(|k| k.name()) })),
        "indexTitle" => family(v).and_then(|f| Ok(json!({ "r": symbols::index_source_title(f, kind(v)?) }))),
        "indexFreshness" => family(v).and_then(|f| Ok(json!({ "r": feeds::index_freshness(f, kind(v)?, v["via"].as_str(), now(v)?) }))),
        _ => return None,
    })
}

fn now(v: &Value) -> Result<Now, String> {
    Ok(Now::new(num(&v["t"])?, zone(&v["tz"])?))
}

fn family(v: &Value) -> Result<&'static IndexFamily, String> {
    INDEX_FAMILIES.iter().find(|f| f.name == st(&v["family"])).ok_or_else(|| "family".to_string())
}

fn kind(v: &Value) -> Result<symbols::IndexKind, String> {
    feeds::index_kind_named(st(&v["kind"])).ok_or_else(|| "kind".to_string())
}

fn delay_json(d: Option<FeedDelay>) -> Value {
    match d {
        Some(FeedDelay::Delayed { minutes, ref source }) => json!({ "kind": "delayed", "minutes": minutes, "source": source, "tooltip": d.as_ref().unwrap().tooltip() }),
        Some(FeedDelay::EndOfDay { ref source }) => json!({ "kind": "eod", "source": source, "tooltip": d.as_ref().unwrap().tooltip() }),
        None => json!({ "kind": null }),
    }
}
