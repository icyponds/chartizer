//! What a chart fetches beside its bars (`chartizer_core::session::ExtrasRequest`): finer bars for the volume
//! profiles (VolumeProfile.source: Yahoo keeps 1 minute bars for a week, 5 and 15 minute bars for 60 days, hourly bars
//! for two years), and net dollar volume (NetVolumeService.compute): each leg's dollar volume (a portfolio's holdings
//! signed by side, or the symbol), a coin summed across every venue that lists it in USD or a dollar stablecoin
//! (perpetuals optional) with the wash-trade filter, converted to the portfolio's base currency. Blocks.

use chartizer_core::expr::bucket;
use chartizer_core::net_volume::{self as nv, NetVolumeData, NetVolumeOptions, Series, VenueReport};
use chartizer_core::session::{Extras, ExtrasRequest};
use chartizer_core::{symbols, Bar, Interval};
use std::collections::{BTreeMap, HashMap};

/// Fetches what `req` asks for. `demo`: no network (the chart's own bars stand in, so nothing is fetched).
pub fn fetch(req: &ExtrasRequest, demo: bool) -> Extras {
    let mut out = Extras { symbol: req.symbol.clone(), interval: req.interval, fine: vec![], net_volume: vec![] };
    if demo {
        return out;
    }
    std::thread::scope(|s| {
        let fine: Vec<_> = req
            .fine
            .iter()
            .map(|iv| {
                let (sym, iv, eth) = (req.symbol.clone(), *iv, req.extended);
                s.spawn(move || (iv, crate::bars(&sym, iv, eth).unwrap_or_default()))
            })
            .collect();
        let vols: Vec<_> = req
            .net_volume
            .iter()
            .map(|o| {
                let (sym, iv) = (req.symbol.clone(), req.interval);
                s.spawn(move || (o.data_key(&sym, iv), net_volume(&sym, iv, o)))
            })
            .collect();
        for h in fine {
            if let Ok((iv, b)) = h.join() {
                if !b.is_empty() {
                    out.fine.push((iv, b));
                }
            }
        }
        for h in vols {
            if let Ok(r) = h.join() {
                out.net_volume.push(r);
            }
        }
    });
    out
}

/// One leg: name, symbol, side (+1 / −1) and the FX symbol to the base currency when it trades in another.
struct Leg {
    name: String,
    symbol: String,
    sign: f64,
    fx: Option<String>,
}

fn legs(symbol: &str) -> Vec<Leg> {
    if chartizer_core::portfolio::Portfolio::is_portfolio(symbol) {
        if let Some(p) = crate::portfolio::portfolio(symbol) {
            let base = p.base.to_uppercase();
            return p
                .holdings
                .iter()
                .map(|h| {
                    let cur = h.holding.currency.as_ref().map(|c| c.to_uppercase()).filter(|c| !c.is_empty() && *c != base);
                    Leg { name: symbols::display(&h.holding.symbol), symbol: h.holding.symbol.clone(), sign: h.holding.sign(), fx: cur.map(|c| format!("FX:{c}{base}")) }
                })
                .collect();
        }
    }
    vec![Leg { name: symbols::display(symbol), symbol: symbol.to_string(), sign: 1.0, fx: None }]
}

/// Net dollar volume of a symbol or portfolio at a timeframe.
pub fn net_volume(symbol: &str, interval: Interval, o: &NetVolumeOptions) -> NetVolumeData {
    compute(symbol, interval, o, &|s, iv| crate::bars(s, iv, false), false, chrono_tz::America::New_York)
}

/// Every leg's and venue's bars through `bars` (a shell's routing: brokers, extended hours, each venue's market as its
/// charts get it), bucketed in `tz`.
pub fn net_volume_with(
    symbol: &str,
    interval: Interval,
    o: &NetVolumeOptions,
    bars: &(dyn Fn(&str, Interval) -> Result<Vec<Bar>, crate::DataError> + Sync),
    tz: chrono_tz::Tz,
) -> NetVolumeData {
    compute(symbol, interval, o, bars, true, tz)
}

type BarsFn<'a> = &'a (dyn Fn(&str, Interval) -> Result<Vec<Bar>, crate::DataError> + Sync);

fn compute(symbol: &str, interval: Interval, o: &NetVolumeOptions, bars: BarsFn, venue_bars: bool, tz: chrono_tz::Tz) -> NetVolumeData {
    let legs = legs(symbol);
    let per_leg: Vec<(Series, Option<VenueReport>)> = std::thread::scope(|s| {
        let hs: Vec<_> = legs
            .iter()
            .map(|leg| {
                s.spawn(move || {
                    let mut dv = Series::new();
                    let mut report = None;
                    if o.all_venues && !symbols::is_perp(&leg.symbol) {
                        if let Some((_, base, _)) = symbols::crypto_parts(&leg.symbol) {
                            let (d, r) = venues(&base, interval, o, venue_bars.then_some(bars), tz);
                            dv = d;
                            report = Some(r);
                        }
                    }
                    if dv.is_empty() {
                        for b in bars(&leg.symbol, interval).unwrap_or_default() {
                            *dv.entry(bucket(b.time, interval, tz).to_bits()).or_insert(0.0) += nv::dollars(&b);
                        }
                    }
                    if let Some(fx) = &leg.fx {
                        let fiv = if interval.is_intraday() { interval } else { Interval::D1 };
                        if let Ok(f) = bars(fx, fiv) {
                            dv = nv::convert(&dv, &f, interval, tz);
                        }
                    }
                    (dv, report)
                })
            })
            .collect();
        hs.into_iter().map(|h| h.join().unwrap_or_default()).collect()
    });
    let mut out = NetVolumeData::default();
    let series: Vec<Series> = per_leg.iter().map(|p| p.0.clone()).collect();
    out.venues = per_leg.into_iter().filter_map(|p| p.1).collect();
    out.venues.sort_by(|a, b| a.coin.cmp(&b.coin));
    let signs: Vec<f64> = legs.iter().map(|l| l.sign).collect();
    (out.net, out.gross) = nv::combine(&series, &signs);
    out.holdings = legs.iter().zip(series.iter()).map(|(l, s)| (l.name.clone(), s.iter().map(|(t, v)| (*t, v * l.sign)).collect())).collect();
    out
}

/// A coin's dollar volume summed across venues (USD and dollar-stablecoin markets), with the wash-trade filter.
fn venues(base: &str, interval: Interval, o: &NetVolumeOptions, bars: Option<BarsFn>, tz: chrono_tz::Tz) -> (Series, VenueReport) {
    let dir = crate::crypto::directory();
    let mut report = VenueReport { coin: base.to_string(), ..Default::default() };
    let pairs: Vec<chartizer_core::crypto::Pair> =
        dir.search(base).into_iter().filter(|p| p.base == base && ["USD", "USDT", "USDC"].contains(&p.quote.as_str()) && (o.perps || !p.perp)).collect();
    let mut wanted = vec![];
    for p in pairs {
        let name = format!("{}{}", p.venue.title(), if p.perp { " perp" } else { "" });
        if o.excluded.iter().any(|x| x.eq_ignore_ascii_case(p.venue.code()) || x.eq_ignore_ascii_case(p.venue.title())) {
            report.left_out.push(name);
            continue;
        }
        wanted.push((name, p));
    }
    let fetched: Vec<(String, Vec<Bar>)> = std::thread::scope(|s| {
        let hs: Vec<_> = wanted.iter().map(|(n, p)| s.spawn(move || {
            let b = match bars {
                Some(f) => f(&p.symbol(), interval),
                None => crate::crypto::market_bars(p, interval),
            };
            (n.clone(), b.unwrap_or_default())
        })).collect();
        hs.into_iter().filter_map(|h| h.join().ok()).collect()
    });
    let mut data: BTreeMap<String, HashMap<u64, (f64, f64)>> = BTreeMap::new();
    for (name, bars) in fetched {
        if bars.is_empty() {
            continue;
        }
        let m: HashMap<u64, (f64, f64)> =
            bars.iter().filter(|b| b.close > 0.0).map(|b| (bucket(b.time, interval, tz).to_bits(), (nv::dollars(b), (b.high - b.low) / b.close))).collect();
        // Two markets on one venue (USD and USDT) add up under the venue's name.
        let e = data.entry(name).or_default();
        for (t, (d, r)) in m {
            let x = e.entry(t).or_insert((0.0, r));
            x.0 += d;
        }
    }
    report.counted = data.keys().cloned().collect();
    let (sum, dropped) = nv::filtered(&data, o.drop_outliers);
    report.filtered = dropped;
    (sum, report)
}
