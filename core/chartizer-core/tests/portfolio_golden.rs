mod common;
use chartizer_core::expr::bucket;
use chartizer_core::net_volume as nv;
use chartizer_core::portfolio::*;
use chartizer_core::{Bar, Interval};
use common::*;
use serde_json::Value;
use std::collections::{BTreeMap, HashMap};

const NY: chrono_tz::Tz = chrono_tz::America::New_York;

fn same_bars(tag: &str, got: &[Bar], want: &[Bar]) {
    assert_eq!(got.len(), want.len(), "{tag}: count");
    for (i, (g, w)) in got.iter().zip(want).enumerate() {
        assert_same(&format!("{tag}[{i}]"), &[g.time, g.open, g.high, g.low, g.close, g.volume], &[w.time, w.open, w.high, w.low, w.close, w.volume]);
    }
}

fn opt(v: &Value) -> Option<f64> {
    if v.is_null() { None } else { Some(num(v)) }
}

fn check(tag: &str, r: &PortfolioResult, w: &Value) {
    same_bars(&format!("{tag} bars"), &r.bars, &bars(&w["bars"]));
    same_bars(&format!("{tag} geometric"), &r.geometric, &bars(&w["geometric"]));
    let ww = w["weights"].as_array().unwrap();
    assert_eq!(r.weights.len(), ww.len(), "{tag}: weights");
    for (i, (g, x)) in r.weights.iter().zip(ww).enumerate() {
        assert_same(&format!("{tag} weights[{i}]"), g, &nums(x));
    }
    assert_same(&format!("{tag} pnl"), &r.pnl, &nums(&w["pnl"]));
    assert_eq!(r.cash.to_bits(), num(&w["cash"]).to_bits(), "{tag}: cash");
    assert_eq!(r.started_at, opt(&w["started_at"]), "{tag}: started");
    assert_same(&format!("{tag} rebalances"), &r.rebalances, &nums(&w["rebalances"]));
    assert_same(&format!("{tag} shares"), &r.shares, &nums(&w["shares"]));
    assert_same(&format!("{tag} fx"), &r.fx_rates, &nums(&w["fx_rates"]));
    let ws = w["states"].as_array().unwrap();
    assert_eq!(r.states.len(), ws.len(), "{tag}: states");
    for (s, x) in r.states.iter().zip(ws) {
        assert_same(tag, &s.shares, &nums(&x["shares"]));
        assert_same(tag, &s.paid, &nums(&x["paid"]));
        assert_same(tag, &s.geo_base, &nums(&x["geo_base"]));
        assert_eq!((s.cash.to_bits(), s.period), (num(&x["cash"]).to_bits(), x["period"].as_i64().unwrap()), "{tag}: state");
    }
}

fn holdings(v: &Value) -> Vec<Holding> {
    v.as_array()
        .unwrap()
        .iter()
        .map(|h| Holding {
            symbol: h["symbol"].as_str().unwrap().into(),
            weight: num(&h["weight"]),
            short: h["short"].as_bool().unwrap(),
            currency: h.get("currency").and_then(|c| c.as_str()).map(String::from),
        })
        .collect()
}

#[test]
fn portfolios_match_swift() {
    let g = golden("portfolio.json");
    let input = |n: &str| bars(&g["inputs"][n]);
    let divs: Vec<Dividend> = g["dividends"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|d| d["kind"] == "dividend")
        .map(|d| Dividend { time: num(&d["t"]), value: opt(&d["value"]) })
        .collect();
    for c in g["cases"].as_array().unwrap() {
        let name = c["name"].as_str().unwrap();
        let p = Portfolio {
            name: name.into(),
            holdings: holdings(&c["holdings"]),
            start: num(&c["start"]),
            start_value: num(&c["start_value"]),
            rebalance: Rebalance::from_name(c["rebalance"].as_str().unwrap()).unwrap(),
            dividends: c["dividends"].as_bool().unwrap(),
            base: "USD".into(),
        };
        let inp = Input {
            bars: p.holdings.iter().map(|h| input(&h.symbol)).collect(),
            fx: p.holdings.iter().map(|h| h.currency.as_ref().map(|_| input("fx"))).collect(),
            dividends: p.holdings.iter().map(|h| if h.symbol == "a" || h.symbol == "c" { divs.clone() } else { vec![] }).collect(),
        };
        let daily = build(&p, &inp, Interval::D1, NY, None);
        check(&format!("{name} 1D"), &daily, &c["d1"]);
        for iv in ["W", "M", "3M"] {
            check(&format!("{name} {iv}"), &longer(&daily, Interval::from_name(iv).unwrap()), &c[iv]);
        }
    }

    let hp = Portfolio {
        name: "Hourly".into(),
        holdings: vec![
            Holding { symbol: "ha".into(), weight: 70.0, short: false, currency: None },
            Holding { symbol: "hb".into(), weight: 20.0, short: true, currency: None },
        ],
        start: 1_709_900_000.0,
        start_value: 10_000.0,
        rebalance: Rebalance::Monthly,
        dividends: false,
        base: "USD".into(),
    };
    let hb = [input("ha"), input("hb")];
    let daily_in = Input { bars: hb.iter().map(|b| chartizer_core::bars::resample(b, Interval::D1, NY)).collect(), fx: vec![None, None], dividends: vec![vec![], vec![]] };
    let daily = build(&hp, &daily_in, Interval::D1, NY, None);
    check("hourly daily", &daily, &g["hourly"]["daily"]);
    let h_in = Input { bars: hb.to_vec(), fx: vec![None, None], dividends: vec![vec![], vec![]] };
    let resume = |t: f64| intraday_resume(&daily, t, NY);
    check("hourly", &build(&hp, &h_in, Interval::H1, NY, Some(&resume)), &g["hourly"]["h1"]);

    for n in g["names"].as_array().unwrap() {
        assert_eq!(Portfolio::symbol_name(n["name"].as_str().unwrap()), n["symbol"].as_str().unwrap(), "{:?}", n["name"]);
    }
    for c in g["problems"].as_array().unwrap() {
        let p = Portfolio {
            name: c["name"].as_str().unwrap().into(),
            holdings: holdings(&c["holdings"]),
            start: 0.0,
            start_value: num(&c["start_value"]),
            rebalance: Rebalance::Never,
            dividends: false,
            base: "USD".into(),
        };
        let want: Vec<&str> = c["problems"].as_array().unwrap().iter().map(|x| x.as_str().unwrap()).collect();
        assert_eq!(p.problems(), want, "{:?}", c["name"]);
        assert_eq!(p.cash_weight(), num(&c["cash_weight"]));
    }
    for m in g["majors"].as_array().unwrap() {
        assert_eq!(major_currency(m["raw"].as_str().unwrap()), (m["cur"].as_str().unwrap().to_string(), num(&m["scale"])));
    }
    for p in g["periods"].as_array().unwrap() {
        let got: Vec<i64> = Rebalance::ALL.iter().map(|r| period(num(&p["t"]), *r, NY)).collect();
        let want: Vec<i64> = p["p"].as_array().unwrap().iter().map(|x| x.as_i64().unwrap()).collect();
        assert_eq!(got, want);
    }
}

fn sorted(m: &nv::Series) -> Vec<f64> {
    let mut v: Vec<(f64, f64)> = m.iter().map(|(k, v)| (f64::from_bits(*k), *v)).collect();
    v.sort_by(|a, b| a.0.partial_cmp(&b.0).unwrap());
    v.into_iter().flat_map(|(t, x)| [t, x]).collect()
}

fn pairs(v: &Value) -> Vec<f64> {
    v.as_array().unwrap().iter().flat_map(|p| [num(&p[0]), num(&p[1])]).collect()
}

#[test]
fn net_volume_matches_swift() {
    let g = golden("portfolio.json");
    let w = &g["net_volume"];
    let leg = |n: &str| -> nv::Series {
        let mut m = nv::Series::new();
        for b in bars(&g["inputs"][n]) {
            m.insert(bucket(b.time, Interval::D1, NY).to_bits(), nv::dollars(&b));
        }
        m
    };
    let (a, c) = (leg("a"), leg("c"));
    let (net, gross) = nv::combine(&[a, c.clone()], &[1.0, -1.0]);
    assert_same("net", &sorted(&net), &pairs(&w["net"]));
    assert_same("gross", &sorted(&gross), &pairs(&w["gross"]));
    let fx: Vec<Bar> = bars(&g["inputs"]["fx"]).into_iter().skip(30).collect();
    assert_same("converted", &sorted(&nv::convert(&c, &fx, Interval::D1, NY)), &pairs(&w["converted"]));
    let mut venues: BTreeMap<String, HashMap<u64, (f64, f64)>> = BTreeMap::new();
    for (v, rows) in w["venues"].as_object().unwrap() {
        venues.insert(v.clone(), rows.as_array().unwrap().iter().map(|r| (num(&r[0]).to_bits(), (num(&r[1]), num(&r[2])))).collect());
    }
    for (key, drop) in [("filtered", true), ("unfiltered", false)] {
        let (sum, dropped) = nv::filtered(&venues, drop);
        assert_same(key, &sorted(&sum), &pairs(&w[key]["sum"]));
        let want: BTreeMap<String, usize> =
            w[key]["dropped"].as_object().unwrap().iter().map(|(k, v)| (k.clone(), v.as_u64().unwrap() as usize)).collect();
        assert_eq!(dropped, want, "{key}: dropped");
    }
    for m in w["medians"].as_array().unwrap() {
        assert_eq!(nv::median(&nums(&m["x"])), num(&m["m"]));
    }
}
