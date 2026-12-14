//! `cz_call` functions for the crypto Feed menu (CryptoFeedMenu.swift). The choice per symbol lives in prefs.json
//! ("crypto.feeds"), which the shell owns: it passes the file's text and writes back what it gets.
//!
//! `{"fn":"cryptoFeedsLoad","prefs","cacheDir"?}` (at start: the choices bars and quotes follow; the cache folder:
//! the exchanges' market lists, financials, events, SEC series) → null;
//! `{"fn":"cryptoFeeds","symbol"}` → `{"default","current","source","spot":[{symbol,label,…}],"perp":[…]}` (blocks:
//! the exchanges' market lists may download); `{"fn":"cryptoFeedSet","prefs","symbol","feed"}` (feed null: back to the
//! default) → prefs.json's new text.

use serde_json::{json, Value};

pub fn call(v: &Value) -> Value {
    let prefs = v["prefs"].as_str().unwrap_or("");
    let sym = v["symbol"].as_str().unwrap_or("").trim();
    match v["fn"].as_str().unwrap_or("") {
        "cryptoFeedsLoad" => {
            // The feeds' whole cache folder (market lists, financials, events, SEC series), not only the crypto lists.
            chartizer_data::net::set_cache_dir(v["cacheDir"].as_str().unwrap_or(""));
            chartizer_data::crypto::load_feeds(prefs);
            Value::Null
        }
        "cryptoFeeds" => {
            if chartizer_core::symbols::crypto_product(sym).is_none() {
                return Value::Null;
            }
            chartizer_data::crypto::feed_menu(sym)
        }
        "cryptoFeedSet" => {
            let next = chartizer_core::crypto::set_feed_in_prefs(prefs, sym, v["feed"].as_str());
            chartizer_data::crypto::load_feeds(&next);
            Value::String(next)
        }
        other => json!({"error": format!("unknown fn {other}")}),
    }
}
