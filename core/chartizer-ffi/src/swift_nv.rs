//! Net dollar volume for the Swift apps (NetVolume.swift): Swift fetches the bars (its providers, brokers first) and
//! the crypto markets; the legs, the venue plan, the dollar sums, the wash-trade filter, FX conversion, adding the
//! legs up and the indicator's lines and note are the core's (chartizer_core::net_volume). Series cross as
//! `{"t","v"}` (base64 doubles, in time order).

use crate::swift_call::{dec, dec_bars, enc, flag, interval, st, zone, R};
use chartizer_core::net_volume::{self as nv, Leg, NetVolumeData, NetVolumeOptions, PairRef, Series, Source, VenueReport};
use serde_json::{json, Value};
use std::collections::BTreeMap;

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    Some(match f {
        "nvLegs" => Ok(legs(v)),
        "nvPlan" => Ok(plan(v)),
        "nvOwn" => own(v),
        "nvConvert" => convert(v),
        "nvVenues" => venues(v),
        "nvFiltered" => filtered(v),
        "nvAssemble" => assemble(v),
        "nvMedian" => dec(&v["a"]).map(|a| json!({ "r": crate::swift_call::hex(nv::median(&a)) })),
        "nvLines" => lines(v),
        _ => return None,
    })
}

pub(crate) fn ser(s: &Series) -> Value {
    let mut e: Vec<(f64, f64)> = s.iter().map(|(t, x)| (f64::from_bits(*t), *x)).collect();
    e.sort_by(|a, b| a.0.total_cmp(&b.0));
    json!({ "t": enc(&e.iter().map(|x| x.0).collect::<Vec<_>>()), "v": enc(&e.iter().map(|x| x.1).collect::<Vec<_>>()) })
}

fn de(v: &Value) -> Result<Series, String> {
    let (t, x) = (dec(&v["t"])?, dec(&v["v"])?);
    Ok(t.into_iter().zip(x).map(|(t, x)| (t.to_bits(), x)).collect())
}

fn options(v: &Value) -> NetVolumeOptions {
    NetVolumeOptions::from_json(v)
}

/// `{"symbol", "portfolio": null | {"base", "holdings": [[symbol, short, currency|null]]}}`.
fn legs(v: &Value) -> Value {
    let hs: Vec<(String, bool, Option<String>)> = v["portfolio"]["holdings"]
        .as_array()
        .map(|a| a.iter().map(|h| (st(&h[0]).to_string(), flag(&h[1]), h[2].as_str().map(str::to_string))).collect())
        .unwrap_or_default();
    let refs: Vec<nv::HoldingRef> = hs.iter().map(|(s, b, c)| (s.as_str(), *b, c.as_deref())).collect();
    let p = (!v["portfolio"].is_null()).then(|| (refs.as_slice(), st(&v["portfolio"]["base"])));
    json!({ "r": nv::legs(st(&v["symbol"]), p).iter().map(|l| json!([l.name, l.symbol, l.sign, l.fx])).collect::<Vec<_>>() })
}

/// `{"pairs": [[venue, title, base, quote, perp, symbol]], "base", "options"}` → `{"fetch": [[name, symbol]], "leftOut"}`.
fn plan(v: &Value) -> Value {
    let raw = v["pairs"].as_array().cloned().unwrap_or_default();
    let pairs: Vec<PairRef> =
        raw.iter().map(|p| PairRef { venue: st(&p[0]), title: st(&p[1]), base: st(&p[2]), quote: st(&p[3]), perp: flag(&p[4]), symbol: st(&p[5]) }).collect();
    let (fetch, left_out) = nv::venue_plan(&pairs, st(&v["base"]), &options(&v["options"]));
    json!({ "fetch": fetch.iter().map(|(n, s)| json!([n, s])).collect::<Vec<_>>(), "leftOut": left_out })
}

fn own(v: &Value) -> R {
    Ok(ser(&nv::own_dollars(&dec_bars(&v["bars"])?, interval(&v["interval"])?, zone(&v["tz"])?)))
}

fn convert(v: &Value) -> R {
    Ok(ser(&nv::convert(&de(&v["dv"])?, &dec_bars(&v["fx"])?, interval(&v["interval"])?, zone(&v["tz"])?)))
}

/// `{"fetched": [[name, bars|null]], "interval", "tz", "drop"}` → `{"sum", "counted", "filtered"}`.
fn venues(v: &Value) -> R {
    let fetched = v["fetched"]
        .as_array()
        .cloned()
        .unwrap_or_default()
        .iter()
        .map(|e| Ok((st(&e[0]).to_string(), if e[1].is_null() { None } else { Some(dec_bars(&e[1])?) })))
        .collect::<Result<Vec<_>, String>>()?;
    let (sum, counted, filtered) = nv::venue_sum(&fetched, interval(&v["interval"])?, zone(&v["tz"])?, flag(&v["drop"]));
    Ok(json!({ "sum": ser(&sum), "counted": counted, "filtered": filtered }))
}

/// `{"data": {venue: {"t", "dv", "range"}}, "drop"}` → `{"sum", "filtered"}` (the filter on its own).
fn filtered(v: &Value) -> R {
    let mut data: BTreeMap<String, std::collections::HashMap<u64, (f64, f64)>> = BTreeMap::new();
    for (k, m) in v["data"].as_object().cloned().unwrap_or_default() {
        let (t, d, r) = (dec(&m["t"])?, dec(&m["dv"])?, dec(&m["range"])?);
        data.insert(k, t.iter().zip(d.iter().zip(r)).map(|(t, (d, r))| (t.to_bits(), (*d, r))).collect());
    }
    let (sum, dropped) = nv::filtered(&data, flag(&v["drop"]));
    Ok(json!({ "sum": ser(&sum), "filtered": dropped }))
}

/// `{"legs": [series], "signs", "names"}` → `{"net", "gross", "holdings": [series]}`.
fn assemble(v: &Value) -> R {
    let per: Vec<Series> = v["legs"].as_array().cloned().unwrap_or_default().iter().map(de).collect::<Result<_, _>>()?;
    let signs = dec(&v["signs"])?;
    let names: Vec<String> = v["names"].as_array().cloned().unwrap_or_default().iter().map(|n| st(n).to_string()).collect();
    if signs.len() != per.len() || names.len() != per.len() {
        return Err("nvAssemble: lengths".into());
    }
    let legs: Vec<Leg> = names.into_iter().zip(signs).map(|(name, sign)| Leg { name, symbol: String::new(), sign, fx: None }).collect();
    let (net, gross, holdings) = nv::assemble(&per, &legs);
    Ok(json!({ "net": ser(&net), "gross": ser(&gross), "holdings": holdings.iter().map(|h| ser(&h.1)).collect::<Vec<_>>() }))
}

/// `{"options", "color", "symbol", "holdings": null (not loaded) | [name], "venues": [{"coin","counted","leftOut",
/// "filtered"}]}` → `{"lines": [[name, color, histogram, source, index]], "down", "note", "detail"}`; the values come
/// from `cz_nv_line` (source: 0 series, 1 own, 2 own per bucketed time; the series is net, gross or holding `index`).
fn lines(v: &Value) -> R {
    let names: Option<Vec<String>> = v["holdings"].as_array().map(|a| a.iter().map(|n| st(n).to_string()).collect());
    let specs = nv::line_specs(&options(&v["options"]), st(&v["color"]), names.as_deref(), names.is_some(), st(&v["symbol"]));
    let venues: Vec<VenueReport> = v["venues"]
        .as_array()
        .cloned()
        .unwrap_or_default()
        .iter()
        .map(|r| {
            let names = |k: &str| -> Vec<String> { r[k].as_array().cloned().unwrap_or_default().iter().map(|x| st(x).to_string()).collect() };
            let filtered: BTreeMap<String, usize> =
                r["filtered"].as_object().map(|o| o.iter().map(|(k, n)| (k.clone(), n.as_u64().unwrap_or(0) as usize)).collect()).unwrap_or_default();
            VenueReport { coin: st(&r["coin"]).to_string(), counted: names("counted"), left_out: names("leftOut"), filtered }
        })
        .collect();
    let note = NetVolumeData { venues, ..Default::default() }.note();
    let line = |l: &nv::LineSpec| {
        let (src, i) = match l.source {
            Source::Net => ("net", 0),
            Source::Gross => ("gross", 0),
            Source::Holding(i) => ("holding", i),
            Source::Own => ("own", 0),
            Source::OwnFirst => ("ownFirst", 0),
        };
        json!([l.name, l.color, l.histogram, src, i])
    };
    Ok(json!({
        "lines": specs.iter().map(line).collect::<Vec<_>>(), "down": chartizer_core::theme::palette::DOWN,
        "note": note.as_ref().map(|n| &n.0), "detail": note.as_ref().map(|n| &n.1),
    }))
}
