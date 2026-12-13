//! FRED (St. Louis Fed) economic series (FREDProvider in DataProvider.swift): the free CSV download, no key, daily at
//! best. One fetch per series every 15 minutes.
//!
//! FRED sits behind Akamai's bot manager, which drops (HTTP/2 stream reset, or no answer on HTTP/1.1) requests whose
//! client fingerprint doesn't match the User-Agent: an honest app User-Agent ("Chartizer personal charting app") is
//! answered for Apple's URLSession and browsers, but not for ureq / rustls, curl or Python's urllib (checked
//! 2026-12-13: only a few command-line tool User-Agents get through from those, and passing as one would be getting
//! around the bot check, which the apps don't do). So on the Mac and iOS the request goes through URLSession (the
//! transport in net.rs); on Linux, Windows and Android a FRED series fails with the network error, and the bond yields
//! that have FRED as a fallback keep CNBC and Yahoo. FRED's official API (api.stlouisfed.org) would work everywhere
//! but needs each user's own free API key: a setting the apps don't have yet.

use crate::{net, DataError, Quote};
use chartizer_core::bars::resample;
use chartizer_core::{symbols, Bar, Interval};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

/// The CSV's rows as flat bars at New York midnight; a value FRED marks missing (".") or a row that doesn't read is
/// skipped, as is the header.
pub fn parse(csv: &[u8]) -> Vec<Bar> {
    let text = String::from_utf8_lossy(csv);
    let mut out = Vec::new();
    // Swift split the text on newlines (a CR LF pair counts as one) and each line on commas, dropping empty pieces.
    for line in text.split(['\n', '\r', '\u{0B}', '\u{0C}', '\u{85}', '\u{2028}', '\u{2029}']).filter(|l| !l.is_empty()).skip(1) {
        let cols: Vec<&str> = line.split(',').filter(|c| !c.is_empty()).collect();
        if cols.len() < 2 {
            continue;
        }
        let (Some(t), Some(v)) = (net::ny_day(cols[0]), net::swift_double(cols[1])) else { continue };
        out.push(Bar { time: t, open: v, high: v, low: v, close: v, volume: 0.0 });
    }
    out
}

type Cache = Mutex<HashMap<String, (f64, Arc<Vec<Bar>>)>>;

fn cache() -> &'static Cache {
    static C: OnceLock<Cache> = OnceLock::new();
    C.get_or_init(|| Mutex::new(HashMap::new()))
}

fn series(id: &str) -> Result<Arc<Vec<Bar>>, DataError> {
    if let Some((t, b)) = cache().lock().ok().and_then(|c| c.get(id).cloned()) {
        if net::now() - t < 15.0 * 60.0 {
            return Ok(b);
        }
    }
    let url = format!("https://fred.stlouisfed.org/graph/fredgraph.csv?id={id}");
    let body = net::get(&url, &[("User-Agent", "Chartizer personal charting app")], 15).map_err(|e| match e {
        DataError::BadResponse(m) if m.starts_with("HTTP ") => DataError::BadResponse(m.replace("from fred.stlouisfed.org", "from FRED")),
        e => e,
    })?;
    let b = Arc::new(parse(&body));
    if let Ok(mut c) = cache().lock() {
        c.insert(id.to_string(), (net::now(), b.clone()));
    }
    Ok(b)
}

/// A FRED symbol's bars (FRED:DGS10, US10Y's fallback …): daily and longer resampled in New York days, intraday as is.
pub fn bars(symbol: &str, interval: Interval) -> Result<Vec<Bar>, DataError> {
    let Some(id) = symbols::fred_series(symbol) else { return Ok(vec![]) };
    let b = series(&id)?;
    Ok(if interval.is_intraday() { b.to_vec() } else { resample(&b, interval, chrono_tz::America::New_York) })
}

/// The latest value and the one before.
pub fn quote(symbol: &str) -> Option<Quote> {
    let b = series(&symbols::fred_series(symbol)?).ok()?;
    let last = b.last()?;
    Some(Quote { price: last.close, previous_close: if b.len() > 1 { b[b.len() - 2].close } else { last.close }, ..Default::default() })
}
