mod common;
use chartizer_core::options::*;
use chartizer_core::presets::{self, MarketView};
use common::*;
use serde_json::Value;

fn opt(v: &Value) -> Option<f64> {
    if v.is_null() { None } else { Some(num(v)) }
}

fn greek_vec(g: &Greeks) -> Vec<f64> {
    vec![g.delta, g.gamma, g.theta, g.vega, g.rho]
}

fn right(c: &str) -> OptionRight {
    if c == "C" { OptionRight::Call } else { OptionRight::Put }
}

#[test]
fn pricing_matches_swift() {
    let g = golden("options.json");
    for c in g["ncdf"].as_array().unwrap() {
        let x = num(&c[0]);
        assert_eq!(ncdf(x), num(&c[1]), "ncdf({x})");
        assert_eq!(npdf(x), num(&c[2]), "npdf({x})");
    }
    for c in g["years"].as_array().unwrap() {
        assert_eq!(years(num(&c[0]), num(&c[1])), num(&c[2]));
    }
    for c in g["pricing"].as_array().unwrap() {
        let r = right(c["right"].as_str().unwrap());
        let x = nums(&c["x"]);
        let (s, k, t, rate, q, vol) = (x[0], x[1], x[2], x[3], x[4], x[5]);
        let tag = format!("{r:?} {x:?}");
        let p = price(r, s, k, t, rate, q, vol);
        assert_eq!(p, num(&c["price"]), "{tag}: price");
        assert_same(&format!("{tag}: greeks"), &greek_vec(&greeks(r, s, k, t, rate, q, vol)), &nums(&c["greeks"]));
        assert_eq!(implied_vol(r, p, s, k, t, rate, q), opt(&c["iv"]), "{tag}: iv");
        assert_eq!(implied_vol(r, p * 1.37 + 0.01, s, k, t, rate, q), opt(&c["iv2"]), "{tag}: iv2");
    }
    for c in g["views"].as_array().unwrap() {
        let i = c["in"].as_array().unwrap();
        let v = PayoffView::clamped(num(&i[0]), num(&i[1]), num(&i[2]), opt(&i[3]), opt(&i[4]));
        let o = c["out"].as_array().unwrap();
        assert_eq!((v.lo, v.hi, v.pnl_lo, v.pnl_hi), (num(&o[0]), num(&o[1]), opt(&o[2]), opt(&o[3])));
    }
}

#[test]
fn strategies_match_swift() {
    let g = golden("options.json");
    for c in g["strategies"].as_array().unwrap() {
        let mut st = OptionStrategy::new("X");
        st.model = if c["model"].as_str().unwrap() == "black76" { OptionModel::Black76 } else { OptionModel::Bsm };
        st.yield_ = num(&c["yield"]);
        st.rate = num(&c["rate"]);
        st.multiplier = num(&c["multiplier"]);
        st.legs = c["legs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|l| OptionLeg {
                kind: LegKind::from_code(l["kind"].as_str().unwrap()).unwrap(),
                quantity: l["q"].as_i64().unwrap(),
                strike: num(&l["k"]),
                expiry: num(&l["e"]),
                price: num(&l["p"]),
                iv: num(&l["iv"]),
            })
            .collect();
        let range = c["range"].as_array().map(|r| (num(&r[0]), num(&r[1])));
        let a = st.analyze(num(&c["spot"]), num(&c["date"]), num(&c["shift"]), range, c["points"].as_u64().unwrap() as usize);
        let tag = format!("{} #{}", c["preset"].as_str().unwrap(), c["variant"]);
        assert_eq!(a.cost, num(&c["cost"]), "{tag}: cost");
        assert_eq!(a.max_profit, opt(&c["max_profit"]), "{tag}: max profit");
        assert_eq!(a.max_loss, opt(&c["max_loss"]), "{tag}: max loss");
        assert_same(&format!("{tag}: breakevens"), &a.breakevens, &nums(&c["breakevens"]));
        assert_eq!(a.prob_profit, opt(&c["pop"]), "{tag}: probability of profit");
        assert_same(&format!("{tag}: greeks"), &greek_vec(&a.greeks), &nums(&c["greeks"]));
        assert_eq!(a.expiry, opt(&c["expiry"]), "{tag}: expiry");
        assert_same(&format!("{tag}: prices"), &a.prices, &nums(&c["prices"]));
        assert_same(&format!("{tag}: at expiry"), &a.at_expiry, &nums(&c["at_expiry"]));
        assert_same(&format!("{tag}: at date"), &a.at_date, &nums(&c["at_date"]));
    }
}

#[test]
fn presets_match_swift() {
    let g = golden("options.json");
    let want = g["presets"].as_array().unwrap();
    assert_eq!(presets::PRESETS.len(), want.len());
    for (p, w) in presets::PRESETS.iter().zip(want) {
        assert_eq!(p.name, w["name"].as_str().unwrap());
        assert_eq!(p.group, w["group"].as_str().unwrap(), "{}", p.name);
        assert_eq!(p.blurb, w["blurb"].as_str().unwrap(), "{}", p.name);
        let icon = match p.view {
            MarketView::Bullish => "arrow.up.right",
            MarketView::Bearish => "arrow.down.right",
            MarketView::BigMove => "arrow.up.and.down",
            MarketView::Range => "arrow.left.and.right",
            MarketView::Hedge => "shield",
            MarketView::Time => "calendar",
        };
        assert_eq!(icon, w["icon"].as_str().unwrap(), "{}", p.name);
        let legs = w["legs"].as_array().unwrap();
        assert_eq!(p.legs.len(), legs.len(), "{}", p.name);
        for (l, wl) in p.legs.iter().zip(legs) {
            assert_eq!(l.0.code(), wl[0].as_str().unwrap(), "{}", p.name);
            assert_eq!((l.1, l.2, l.3), (wl[1].as_i64().unwrap(), wl[2].as_i64().unwrap(), wl[3].as_bool().unwrap()), "{}", p.name);
            assert_eq!(l.4, wl[4].as_f64(), "{}", p.name);
        }
    }
    for c in g["lookups"].as_array().unwrap() {
        let q = c["q"].as_str().unwrap();
        assert_eq!(presets::named(q).map(|p| p.name), c["name"].as_str(), "named({q:?})");
    }
}
