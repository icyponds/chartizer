//! Leaf routing as the Mac's RoutedProvider did it (DataProvider.swift; the Swift copy remains only as the
//! CHARTIZER_RUST_CORE_OFF fallback): which source serves a plain symbol, the fallbacks between them, the connected
//! brokers in front of Yahoo, the WTI roll fix, and each series' cleaning. Every platform routes through here.
//!
//! What the Mac and iPhone keep for themselves comes back in `Notes`: the names and currencies Yahoo answered (their
//! SymbolNames) and where each crypto chart's bars came from (describe_symbol's bar_sources).

use crate::{broker, cap, cnbc, crypto, dvol, fred, index, wti, yahoo_quote_meta, yahoo_raw, DataError, Quote};
use chartizer_core::bars::{clean, resample};
use chartizer_core::{symbols, Bar, Interval};
use serde_json::Value;
use std::collections::HashMap;

/// How a call routes: `extended` pre- and post-market bars on intraday charts (the chart's ETH setting), `brokers`
/// the connected brokers first (the Mac's data check asks Yahoo alone).
#[derive(Clone, Copy, Debug)]
pub struct Route {
    pub extended: bool,
    pub brokers: bool,
}

/// What a call learnt besides the data.
#[derive(Clone, Debug, Default)]
pub struct Notes {
    /// symbol → currency, from Yahoo's chart answers.
    pub currencies: Vec<(String, String)>,
    /// symbol → (name, exchange, currency), from Yahoo's quote answers.
    pub names: Vec<(String, Option<String>, Option<String>, Option<String>)>,
    /// symbol → `{"sources", "seams", "note"?}` for a crypto chart.
    pub crypto: Vec<(String, Value)>,
}

impl Notes {
    fn extend(&mut self, o: Notes) {
        self.currencies.extend(o.currencies);
        self.names.extend(o.names);
        self.crypto.extend(o.crypto);
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Source {
    Crypto,
    Cnbc,
    Fred,
    Dvol,
    Cap,
    None,
    Yahoo,
}

fn source(s: &str) -> Source {
    if symbols::cap_series(s).is_some() {
        Source::Cap
    } else if symbols::crypto_product(s).is_some() {
        Source::Crypto
    } else if symbols::cnbc_symbol(s).is_some() {
        Source::Cnbc
    } else if symbols::fred_series(s).is_some() {
        Source::Fred
    } else if symbols::dvol_currency(s).is_some() {
        Source::Dvol
    } else if symbols::unsupported(s) {
        Source::None
    } else {
        Source::Yahoo
    }
}

fn cap_symbol(s: &str) -> String {
    format!("CRYPTOCAP:{}", symbols::cap_series(s).unwrap_or_default())
}

/// A plain symbol's bars: times in order without duplicates, candles that contain their open and close, spikes
/// repaired for market feeds (not FRED's rates, the stablecoins' supply or DVOL, whose one-day jumps are real), and
/// Yahoo's intraday stray zero-volume prints pulled back into line.
pub fn leaf_bars(symbol: &str, interval: Interval, r: Route, notes: &mut Notes) -> Result<Vec<Bar>, DataError> {
    // An index name (NAS100, US500) shows the market picked for it: a perpetual, the future or the cash index.
    if let Some(e) = index::effective(symbol) {
        return leaf_bars(e, interval, r, notes);
    }
    let raw = raw_leaf_bars(symbol, interval, r, notes)?;
    let src = source(symbol);
    let stable = matches!(symbols::cap_series(symbol), Some("USDT" | "USDC"));
    Ok(clean(&raw, src == Source::Yahoo || src == Source::Cnbc || (src == Source::Cap && !stable), src == Source::Yahoo && interval.is_intraday()))
}

fn raw_leaf_bars(symbol: &str, interval: Interval, r: Route, notes: &mut Notes) -> Result<Vec<Bar>, DataError> {
    match source(symbol) {
        Source::Crypto => {
            let _ = crypto::directory();
            let picked = crypto::feed(symbol);
            let (b, info) = crypto::bars_with_sources(picked.as_deref().unwrap_or(symbol), interval, picked.is_some())?;
            if info.is_object() {
                notes.crypto.push((symbol.to_string(), info));
            }
            Ok(b)
        }
        // CNBC, else FRED or Yahoo (^TNX …) when CNBC is down.
        Source::Cnbc => match cnbc::bars(symbol, interval) {
            Ok(b) if !b.is_empty() => Ok(b),
            _ if symbols::fred_series(symbol).is_some() => fred::bars(symbol, interval),
            _ => stocks_bars(symbol, interval, r, notes),
        },
        Source::Fred => fred::bars(symbol, interval),
        Source::Dvol => dvol::bars(symbol, interval),
        Source::Cap => cap::bars(&cap_symbol(symbol), interval),
        Source::None => Err(DataError::BadResponse(format!("No free data source for {} yet", symbols::display(symbol)))),
        Source::Yahoo => {
            // CL=F's daily and longer charts with the dislocated expiry days taken from the second month.
            if wti::applies(symbol) && !interval.is_intraday() {
                let daily = stocks_bars(symbol, Interval::D1, r, notes)?;
                let fixed = if daily.len() > 1 { wti::fix(&daily) } else { daily };
                return Ok(if interval == Interval::D1 { fixed } else { resample(&fixed, interval, chrono_tz::America::New_York) });
            }
            stocks_bars(symbol, interval, r, notes)
        }
    }
}

/// Stocks, ETFs, indices, futures, FX: the first connected broker that has the symbol, else Yahoo (resampled, not
/// yet cleaned).
fn stocks_bars(symbol: &str, interval: Interval, r: Route, notes: &mut Notes) -> Result<Vec<Bar>, DataError> {
    if r.brokers {
        if let Some(b) = broker::route_bars(symbol, interval) {
            return Ok(b);
        }
    }
    let (out, currency) = yahoo_raw(symbol, interval, r.extended)?;
    if let Some(c) = currency {
        notes.currencies.push((symbol.to_string(), c));
    }
    if r.brokers {
        broker::note_fallback(symbol, broker::Capability::Bars);
    }
    Ok(if out.len() > 1 { resample(&out, interval, chrono_tz::America::New_York) } else { out })
}

fn spawn_map<T: Send + 'static>(syms: Vec<String>, f: fn(&str) -> Option<T>) -> Vec<(String, T)> {
    let handles: Vec<_> = syms.into_iter().map(|s| std::thread::spawn(move || f(&s).map(|q| (s, q)))).collect();
    handles.into_iter().filter_map(|h| h.join().ok().flatten()).collect()
}

/// Plain symbols' quotes, grouped by source and fetched side by side; a symbol nothing answers is left out.
pub fn leaf_quotes(symbols0: &[String], r: Route, notes: &mut Notes) -> HashMap<String, Quote> {
    let index: Vec<(String, &'static str)> = symbols0.iter().filter_map(|s| index::effective(s).map(|e| (s.clone(), e))).collect();
    if !index.is_empty() {
        let mut ask: Vec<String> = symbols0.iter().filter(|s| !index.iter().any(|(k, _)| k == *s)).cloned().collect();
        for (_, e) in &index {
            if !ask.iter().any(|a| a == e) {
                ask.push(e.to_string());
            }
        }
        let mut out = leaf_quotes(&ask, r, notes);
        for (s, e) in index {
            if let Some(q) = out.get(e).cloned() {
                out.insert(s, q);
            }
        }
        return out;
    }
    let mut by: HashMap<Source, Vec<String>> = HashMap::new();
    for s in symbols0 {
        by.entry(source(s)).or_default().push(s.clone());
    }
    let take = |by: &mut HashMap<Source, Vec<String>>, k| by.remove(&k).unwrap_or_default();
    let (cr, fr, cn, dv, ca, ya) =
        (take(&mut by, Source::Crypto), take(&mut by, Source::Fred), take(&mut by, Source::Cnbc), take(&mut by, Source::Dvol), take(&mut by, Source::Cap), take(&mut by, Source::Yahoo));
    let (yahoo, parts) = std::thread::scope(|sc| {
        let cq = sc.spawn(move || {
            if cr.is_empty() {
                return vec![];
            }
            let _ = crypto::directory();
            let jobs: Vec<String> = cr;
            spawn_map(jobs, |s| {
                let raw = crypto::feed(s).unwrap_or_else(|| s.to_string());
                crypto::pair_now(&raw).and_then(|p| crypto::market_quote(&p).ok())
            })
        });
        let fq = sc.spawn(move || spawn_map(fr, fred::quote));
        let bq = sc.spawn(move || if cn.is_empty() { vec![] } else { cnbc::quotes(&cn).into_iter().collect::<Vec<_>>() });
        let dq = sc.spawn(move || spawn_map(dv, dvol::quote));
        let kq = sc.spawn(move || spawn_map(ca, |s| cap::quote(&cap_symbol(s)).ok()));
        let sq = sc.spawn(move || stocks_quotes(&ya, r));
        let j = |h: std::thread::ScopedJoinHandle<'_, Vec<(String, Quote)>>| h.join().unwrap_or_default();
        let yahoo = sq.join().unwrap_or_default();
        (yahoo, [j(cq), j(fq), j(dq), j(bq), j(kq)])
    });
    let (mut out, n) = yahoo;
    notes.extend(n);
    for part in parts {
        for (k, q) in part {
            out.entry(k).or_insert(q);
        }
    }
    out
}

/// Brokers first, in order, for what they carry; Yahoo for the rest (its names and currencies noted).
fn stocks_quotes(syms: &[String], r: Route) -> (HashMap<String, Quote>, Notes) {
    let mut notes = Notes::default();
    if syms.is_empty() {
        return (HashMap::new(), notes);
    }
    let mut out = if r.brokers { broker::route_quotes(syms) } else { HashMap::new() };
    let left: Vec<String> = syms.iter().filter(|s| !out.contains_key(*s)).cloned().collect();
    let got = spawn_map(left, |s| yahoo_quote_meta(s).ok());
    for (s, (q, m)) in got {
        notes.names.push((s.clone(), m.name, m.exchange, m.currency));
        if r.brokers {
            broker::note_fallback(&s, broker::Capability::Quotes);
        }
        out.insert(s, q);
    }
    (out, notes)
}

