//! Net dollar volume (NetVolume.swift): volume turned into dollars (volume × typical price) so different assets add
//! up; signed by side for portfolios; a coin's volume summed across venues with a wash-trade filter.

use crate::expr::bucket;
use crate::model::Interval;
use crate::ta::max2;
use crate::Bar;
use chrono_tz::Tz;
use std::collections::{BTreeMap, HashMap};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Net,
    Gross,
    Holdings,
}

#[derive(Clone, Debug, PartialEq)]
pub struct NetVolumeOptions {
    pub mode: Mode,
    /// Crypto: sum every venue's volume (off: the chart's own feed only).
    pub all_venues: bool,
    pub perps: bool,
    pub drop_outliers: bool,
    pub excluded: Vec<String>,
}

impl Default for NetVolumeOptions {
    fn default() -> Self {
        NetVolumeOptions { mode: Mode::Net, all_venues: true, perps: false, drop_outliers: true, excluded: vec![] }
    }
}

/// Times are keyed by their f64 bits.
pub type Series = HashMap<u64, f64>;

pub fn dollars(b: &Bar) -> f64 {
    b.volume * (b.high + b.low + b.close) / 3.0
}

/// Net (signed by side) and gross sums over the legs.
pub fn combine(legs: &[Series], signs: &[f64]) -> (Series, Series) {
    let (mut net, mut gross) = (Series::new(), Series::new());
    for (i, l) in legs.iter().enumerate() {
        for (t, v) in l {
            *net.entry(*t).or_insert(0.0) += signs[i] * v;
            *gross.entry(*t).or_insert(0.0) += v;
        }
    }
    (net, gross)
}

/// Multiplies by the FX rate of each time (the last one at or before it).
pub fn convert(dv: &Series, fx: &[Bar], interval: Interval, tz: Tz) -> Series {
    let mut rates: Vec<(f64, f64)> = fx.iter().map(|b| (bucket(b.time, interval, tz), b.close)).collect();
    // Swift's sort isn't stable for equal times; feeds have no duplicate times after cleaning.
    rates.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap());
    if rates.is_empty() {
        return dv.clone();
    }
    dv.iter()
        .map(|(t, v)| {
            let tt = f64::from_bits(*t);
            let r = rates.iter().rev().find(|x| x.0 <= tt).map(|x| x.1).unwrap_or(rates[0].1);
            (*t, v * r)
        })
        .collect()
}

pub fn median(a: &[f64]) -> f64 {
    let mut s = a.to_vec();
    s.sort_by(|x, y| x.partial_cmp(y).unwrap());
    if s.is_empty() {
        return 0.0;
    }
    if s.len() % 2 == 1 { s[s.len() / 2] } else { (s[s.len() / 2 - 1] + s[s.len() / 2]) / 2.0 }
}

/// Sums the venues per time (in venue order), leaving out a venue's bar whose log(dollar volume ÷ range) is more than
/// 3 robust standard deviations (1.4826 × MAD, at least 0.25) above the venues' median then. Returns the sum and the
/// bars dropped per venue.
pub fn filtered(data: &BTreeMap<String, HashMap<u64, (f64, f64)>>, drop_outliers: bool) -> (Series, BTreeMap<String, usize>) {
    let mut times: Vec<u64> = data.values().flat_map(|m| m.keys().copied()).collect();
    times.sort();
    times.dedup();
    let (mut sum, mut dropped) = (Series::new(), BTreeMap::new());
    for t in times {
        let here: Vec<(&String, (f64, f64))> = data.iter().filter_map(|(v, m)| m.get(&t).map(|e| (v, *e))).collect();
        let mut drop: Vec<&String> = vec![];
        if drop_outliers && here.len() >= 3 {
            let x: Vec<(&String, f64)> =
                here.iter().filter(|e| e.1 .0 > 0.0).map(|e| (e.0, e.1 .0.ln() - max2(e.1 .1, 1e-4).ln())).collect();
            if x.len() >= 3 {
                let med = median(&x.iter().map(|e| e.1).collect::<Vec<_>>());
                let mad = median(&x.iter().map(|e| (e.1 - med).abs()).collect::<Vec<_>>());
                let sigma = max2(1.4826 * mad, 0.25);
                drop = x.iter().filter(|e| e.1 > med + 3.0 * sigma).map(|e| e.0).collect();
            }
        }
        for (v, e) in here {
            if drop.contains(&v) {
                *dropped.entry(v.clone()).or_insert(0) += 1;
            } else {
                *sum.entry(t).or_insert(0.0) += e.0;
            }
        }
    }
    (sum, dropped)
}
