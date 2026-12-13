//! CNBC (CNBCProvider in DataProvider.swift): government bond yields with real OHLC (every US tenor, the foreign
//! 10-years, China's), free, no key. Bars kept a minute per symbol and resolution.

use crate::{net, DataError, Quote};
use chartizer_core::bars::resample;
use chartizer_core::ta::{max2, min2};
use chartizer_core::{symbols, Bar, Interval};
use serde_json::Value;
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

const UA: &str = "Mozilla/5.0 (Macintosh) Chartizer";

/// A bars answer's rows (`barData.priceBars`); each candle made to hold its open and close.
pub fn parse_bars(body: &[u8]) -> Vec<Bar> {
    let Some(v) = net::json(body) else { return vec![] };
    let rows = net::objects(&v["barData"]["priceBars"]).unwrap_or_default();
    rows.iter()
        .filter_map(|r| {
            let n = |k: &str| r.get(k).and_then(net::swift_num);
            let (t, o, h, l, c) = (n("tradeTimeinMills")?, n("open")?, n("high")?, n("low")?, n("close")?);
            Some(Bar { time: t / 1000.0, open: o, high: max2(max2(h, o), c), low: min2(min2(l, o), c), close: c, volume: 0.0 })
        })
        .collect()
}

/// A quote answer read for `pairs` (the app's symbol, CNBC's symbol): last and previous close ("4.895%").
pub fn parse_quotes(body: &[u8], pairs: &[(String, String)]) -> HashMap<String, Quote> {
    let mut out = HashMap::new();
    let Some(v) = net::json(body) else { return out };
    let fq = &v["FormattedQuoteResult"]["FormattedQuote"];
    let list: Vec<&serde_json::Map<String, Value>> = match fq {
        Value::Object(o) => vec![o],
        _ => net::objects(fq).unwrap_or_default(),
    };
    let pct = |v: Option<&Value>| -> Option<f64> {
        let v = v?;
        match v {
            Value::String(s) => net::swift_double(&s.replace('%', "")),
            _ => net::swift_num(v),
        }
    };
    let mut by_sym: HashMap<String, Quote> = HashMap::new();
    for q in list {
        let (Some(s), Some(last)) = (q.get("symbol").and_then(|s| s.as_str()), pct(q.get("last"))) else { continue };
        by_sym.insert(s.to_uppercase(), Quote { price: last, previous_close: pct(q.get("previous_day_closing")).unwrap_or(last), ..Default::default() });
    }
    for (s, cs) in pairs {
        if let Some(q) = by_sym.get(&cs.to_uppercase()) {
            out.insert(s.clone(), *q);
        }
    }
    out
}

type Cache = Mutex<HashMap<String, (f64, Arc<Vec<Bar>>)>>;

fn cache() -> &'static Cache {
    static C: OnceLock<Cache> = OnceLock::new();
    C.get_or_init(|| Mutex::new(HashMap::new()))
}

fn fetch(sym: &str, tf: &str, start: f64) -> Result<Arc<Vec<Bar>>, DataError> {
    let key = format!("{sym}|{tf}");
    if let Some((t, b)) = cache().lock().ok().and_then(|c| c.get(&key).cloned()) {
        if net::now() - t < 60.0 {
            return Ok(b);
        }
    }
    let f = "%Y%m%d%H%M%S";
    let url = format!(
        "https://ts-api.cnbc.com/harmony/app/bars/{sym}/{tf}/{}/{}/adjusted/EST5EDT.json",
        net::ny_format(start, f),
        net::ny_format(net::now() + 86_400.0, f)
    );
    let body = net::get(&url, &[("User-Agent", UA), ("Accept", "application/json")], 15)?;
    if !net::json(&body).is_some_and(|v| v.is_object()) {
        return Err(DataError::BadResponse("Unexpected response".into()));
    }
    let b = parse_bars(&body);
    if b.is_empty() {
        return Err(DataError::BadResponse(format!("No CNBC data for {sym}")));
    }
    let b = Arc::new(b);
    if let Ok(mut c) = cache().lock() {
        c.insert(key, (net::now(), b.clone()));
    }
    Ok(b)
}

/// A bond yield's bars: intraday from 5-minute or hourly bars (about 3 months), daily and weekly since 1980.
pub fn bars(symbol: &str, interval: Interval) -> Result<Vec<Bar>, DataError> {
    let Some(sym) = symbols::cnbc_symbol(symbol) else { return Ok(vec![]) };
    let tz = chrono_tz::America::New_York;
    if let Some(m) = interval.minutes() {
        let tf = if m % 60 == 0 { "1H" } else { "5M" };
        return Ok(resample(&fetch(&sym, tf, net::now() - 95.0 * 86_400.0)?, interval, tz));
    }
    let tf = if interval.weeks().is_some() { "1W" } else { "1D" };
    Ok(resample(&fetch(&sym, tf, 315_532_800.0)?, interval, tz))
}

/// Quotes for the symbols CNBC carries, in one request.
pub fn quotes(symbols_in: &[String]) -> HashMap<String, Quote> {
    let pairs: Vec<(String, String)> = symbols_in.iter().filter_map(|s| symbols::cnbc_symbol(s).map(|c| (s.clone(), c))).collect();
    if pairs.is_empty() {
        return HashMap::new();
    }
    let list = pairs.iter().map(|p| p.1.as_str()).collect::<Vec<_>>().join("|");
    let url = format!(
        "https://quote.cnbc.com/quote-html-webservice/restQuote/symbolType/symbol?symbols={}&requestMethod=itv&noform=1&partnerId=2&fund=1&exthrs=1&output=json",
        net::query_encode(&list)
    );
    match net::get(&url, &[("User-Agent", "Mozilla/5.0 (Macintosh) Chartizer")], 15) {
        Ok(body) => parse_quotes(&body, &pairs),
        Err(_) => HashMap::new(),
    }
}
