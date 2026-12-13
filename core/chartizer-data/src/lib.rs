//! Market data for the non-Apple apps (DataProvider.swift): Yahoo Finance charts and quotes, routed by symbol, with
//! every series passed through the core's cleaning. Blocking calls: run them off the UI thread.
//!
//! Market data only: no accounts, keys or broker connections here.

use chartizer_core::bars::{clean, resample};
use chartizer_core::futures::Now;
use chartizer_core::symbols;
use chartizer_core::ta::{max2, min2};
use chartizer_core::{Bar, Interval};
use serde_json::Value;
use std::time::Duration;

#[derive(Debug)]
pub enum DataError {
    Network(String),
    BadResponse(String),
}

impl std::fmt::Display for DataError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            DataError::Network(e) => write!(f, "network: {e}"),
            DataError::BadResponse(e) => write!(f, "{e}"),
        }
    }
}

impl std::error::Error for DataError {}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Quote {
    pub price: f64,
    pub previous_close: f64,
}

impl Quote {
    pub fn change(&self) -> f64 {
        self.price - self.previous_close
    }
    pub fn change_percent(&self) -> f64 {
        if self.previous_close == 0.0 { 0.0 } else { self.change() / self.previous_close * 100.0 }
    }
}

fn now() -> Now {
    let t = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0);
    Now::new(t, chrono_tz::America::New_York)
}

fn agent() -> ureq::Agent {
    ureq::AgentBuilder::new().timeout(Duration::from_secs(20)).user_agent("Mozilla/5.0").build()
}

fn get_json(url: &str) -> Result<Value, DataError> {
    let r = agent().get(url).call().map_err(|e| match e {
        ureq::Error::Status(code, resp) => {
            let body = resp.into_string().unwrap_or_default();
            DataError::BadResponse(yahoo_error(&body).unwrap_or_else(|| format!("HTTP {code}")))
        }
        e => DataError::Network(e.to_string()),
    })?;
    r.into_json::<Value>().map_err(|e| DataError::BadResponse(e.to_string()))
}

fn yahoo_error(body: &str) -> Option<String> {
    let v: Value = serde_json::from_str(body).ok()?;
    v["chart"]["error"]["description"].as_str().map(String::from)
}

fn num(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.parse().ok(),
        _ => None,
    }
}

/// The range and interval to ask Yahoo for, for a chart timeframe.
pub fn yahoo_request(interval: Interval) -> (&'static str, &'static str) {
    if let Some(m) = interval.minutes() {
        let base = [1, 2, 5, 15, 30, 60].into_iter().filter(|s| m % s == 0).max().unwrap_or(1);
        return match base {
            1 => ("7d", "1m"),
            2 => ("7d", "2m"),
            5 => ("60d", "5m"),
            15 => ("60d", "15m"),
            30 => ("60d", "30m"),
            _ => ("730d", "60m"),
        };
    }
    match interval {
        Interval::W1 | Interval::W2 => ("max", "1wk"),
        // Yahoo's monthly series is shorter than its daily one, so months are built from days.
        _ => ("max", "1d"),
    }
}

/// Bars from a Yahoo v8 chart result (`chart.result[0]`): rows with a missing price are skipped.
pub fn parse_yahoo_bars(result: &Value) -> Vec<Bar> {
    let ts = result["timestamp"].as_array().cloned().unwrap_or_default();
    let q = &result["indicators"]["quote"][0];
    let col = |k: &str| q[k].as_array().cloned().unwrap_or_default();
    let (o, h, l, c, v) = (col("open"), col("high"), col("low"), col("close"), col("volume"));
    let mut out = Vec::with_capacity(ts.len());
    for i in 0..ts.len().min(c.len()) {
        let get = |a: &Vec<Value>| a.get(i).and_then(num);
        let (Some(t), Some(oo), Some(hh), Some(ll), Some(cc)) = (num(&ts[i]), get(&o), get(&h), get(&l), get(&c)) else { continue };
        out.push(Bar { time: t, open: oo, high: hh, low: ll, close: cc, volume: get(&v).unwrap_or(0.0) });
    }
    out
}

/// Yahoo's daily FX bars carry the day's open as their close; a day closes where the next one opens, the last day at
/// the live price.
pub fn fix_fx_daily_closes(bars: &[Bar], last: Option<f64>) -> Vec<Bar> {
    if bars.len() <= 1 {
        return bars.to_vec();
    }
    (0..bars.len())
        .map(|i| {
            let b = bars[i];
            let c = if i + 1 < bars.len() { Some(bars[i + 1].open) } else { last };
            match c {
                Some(c) if c > 0.0 => Bar { high: max2(b.high, c), low: min2(b.low, c), close: c, ..b },
                _ => b,
            }
        })
        .collect()
}

fn chart(symbol: &str, range: &str, interval: &str, pre_post: bool) -> Result<Value, DataError> {
    let ys = symbols::yahoo(symbol, now());
    let span = if range == "max" {
        // range=max is silently downsampled; explicit periods return the interval asked for.
        format!("period1=-2208988800&period2={}", now().t as i64 + 86_400)
    } else {
        format!("range={range}")
    };
    let url = format!(
        "https://query1.finance.yahoo.com/v8/finance/chart/{}?{span}&interval={interval}&includePrePost={pre_post}",
        encode(&ys)
    );
    let v = get_json(&url)?;
    let r = &v["chart"]["result"][0];
    if r.is_null() {
        let msg = v["chart"]["error"]["description"].as_str().map(String::from);
        return Err(DataError::BadResponse(msg.unwrap_or_else(|| format!("No data for {symbol}"))));
    }
    Ok(r.clone())
}

fn encode(s: &str) -> String {
    s.bytes()
        .map(|b| match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'.' | b'_' | b'~' | b'=' => (b as char).to_string(),
            _ => format!("%{b:02X}"),
        })
        .collect()
}

/// A symbol's bars for a timeframe, cleaned and resampled. `extended`: pre- and post-market bars on intraday charts.
pub fn bars(symbol: &str, interval: Interval, extended: bool) -> Result<Vec<Bar>, DataError> {
    let (range, iv) = yahoo_request(interval);
    let r = chart(symbol, range, iv, interval.is_intraday() && extended)?;
    let mut out = parse_yahoo_bars(&r);
    if iv == "1d" && symbols::yahoo(symbol, now()).ends_with("=X") {
        out = fix_fx_daily_closes(&out, num(&r["meta"]["regularMarketPrice"]));
    }
    let out = clean(&out, true, interval.is_intraday());
    Ok(resample(&out, interval, chrono_tz::America::New_York))
}

/// The latest price and previous close.
pub fn quote(symbol: &str) -> Result<Quote, DataError> {
    let r = chart(symbol, "1d", "1d", false)?;
    let m = &r["meta"];
    let price = num(&m["regularMarketPrice"]).ok_or_else(|| DataError::BadResponse(format!("No price for {symbol}")))?;
    let prev = num(&m["chartPreviousClose"]).or_else(|| num(&m["previousClose"])).unwrap_or(price);
    Ok(Quote { price, previous_close: prev })
}

/// Quotes for many symbols, fetched in parallel; symbols that fail are left out.
pub fn quotes(syms: &[String]) -> Vec<(String, Quote)> {
    let handles: Vec<_> = syms
        .iter()
        .cloned()
        .map(|s| std::thread::spawn(move || quote(&s).ok().map(|q| (s, q))))
        .collect();
    handles.into_iter().filter_map(|h| h.join().ok().flatten()).collect()
}
