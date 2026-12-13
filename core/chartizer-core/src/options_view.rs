//! What the Options window shows (OptionsView.swift), ready for any shell: the chain table for one expiry (calls |
//! strike | puts, ITM shading, the spot line, the ATM row), the strategy presets and a strategy built from one around
//! the money, and the payoff chart (P&L at expiry and on a date, profit / loss areas, breakevens, spot) as a draw
//! list with its stats. `demo` generates a realistic chain for offline screenshots.

use crate::chart::{Anchor, Op, Rect, Rgba, Seg};
use crate::format::{compact, fmt};
use crate::option_chain::{self as oc, OptionChain, OptionContract};
use crate::options::{self, LegKind, OptionLeg, OptionModel, OptionRight, OptionStrategy, PayoffView, StrategyAnalysis};
use crate::presets::{self, MarketView, Preset};
use serde_json::{json, Value};

pub const GREEN: &str = "#089981";
pub const RED: &str = "#F23645";
pub const ORANGE: &str = "#EE8E3C";
pub const ACCENT: &str = "#2962FF";
/// Calls below the underlying and puts above it are in the money (the table tints those cells).
pub const ITM_TINT: &str = "#FFF5D1";
pub const ITM_TINT_DARK: &str = "#3A3420";

/// Chain columns (each side), in Swift's order: key, title.
pub const COLUMNS: &[(&str, &str)] = &[
    ("bid", "Bid"),
    ("ask", "Ask"),
    ("mid", "Mid"),
    ("last", "Last"),
    ("change", "Chg"),
    ("volume", "Vol"),
    ("oi", "Open int"),
    ("iv", "IV"),
    ("delta", "Delta"),
    ("gamma", "Gamma"),
    ("theta", "Theta"),
    ("vega", "Vega"),
    ("rho", "Rho"),
    ("theo", "Theo"),
];
pub const DEFAULT_COLUMNS: &[&str] = &["volume", "oi", "iv", "delta", "gamma", "theta", "vega", "bid", "ask"];
pub const DEFAULT_COLUMNS_PHONE: &[&str] = &["delta", "bid", "ask"];
pub const DEFAULT_COLUMNS_PHONE_GREEKS: &[&str] = &["gamma", "theta", "vega", "delta"];
pub const DEFAULT_STRIKES: usize = 15;
pub const DEFAULT_ALL_STRIKES: bool = false;
pub const DEFAULT_TWO_SIDED_ONLY: bool = true;
/// The first look at a symbol opens the expiry nearest this many days out.
pub const DEFAULT_DAYS: f64 = 30.0;
pub const DEFAULT_IV: f64 = 0.3;

/// Store.niceStep: 1 / 2 / 2.5 / 5 × 10ⁿ, at least `x`.
pub fn nice_step(x: f64) -> f64 {
    // Swift's `guard x > 0`: infinity gives infinity.
    if x.is_nan() || x <= 0.0 {
        return 1.0;
    }
    let p = 10f64.powf(x.log10().floor());
    [1.0, 2.0, 2.5, 5.0, 10.0].iter().map(|m| m * p).find(|v| *v >= x).unwrap_or(10.0 * p)
}

/// "1234.56" under 100 000, "123.5K" above (compactMoney).
pub fn compact_money(v: f64) -> String {
    if v >= 100_000.0 { compact(v) } else if v >= 100.0 { format!("{v:.0}") } else { format!("{v:.2}") }
}

/// "−$1.2K", "$350.00"; None is "Unlimited".
pub fn money(v: Option<f64>) -> String {
    match v {
        Some(x) => format!("{}${}", if x < 0.0 { "−" } else { "" }, compact_money(x.abs())),
        None => "Unlimited".into(),
    }
}

/// Axis labels of the payoff chart: "−1.2K", "350".
pub fn compact_signed(v: f64) -> String {
    if v == 0.0 {
        return "0".into();
    }
    format!("{}{}", if v < 0.0 { "−" } else { "" }, compact_money(v.abs()))
}

const DASH: &str = "–";

fn price_text(v: Option<f64>) -> String {
    v.map(|x| if x.abs() >= 1000.0 { format!("{x:.0}") } else { format!("{x:.2}") }).unwrap_or(DASH.into())
}

/// A chain cell's text for a column (OptionChainView.cell).
pub fn cell_text(col: &str, q: &OptionContract) -> String {
    let g = |f: fn(&options::Greeks) -> f64, d: usize| q.greeks.as_ref().map(|x| format!("{:.*}", d, f(x))).unwrap_or(DASH.into());
    match col {
        "bid" => price_text(q.bid),
        "ask" => price_text(q.ask),
        "mid" => price_text(q.mid()),
        "last" => price_text(q.last),
        "change" => q.change.map(|c| format!("{c:+.2}")).unwrap_or(DASH.into()),
        "volume" => q.volume.map(|v| compact(v as f64)).unwrap_or(DASH.into()),
        "oi" => q.open_interest.map(|v| compact(v as f64)).unwrap_or(DASH.into()),
        "iv" => q.iv.map(|v| format!("{:.1}%", v * 100.0)).unwrap_or(DASH.into()),
        "delta" => g(|x| x.delta, 2),
        "gamma" => g(|x| x.gamma, 4),
        "theta" => g(|x| x.theta, 2),
        "vega" => g(|x| x.vega, 2),
        "rho" => g(|x| x.rho, 2),
        "theo" => price_text(q.theo),
        _ => String::new(),
    }
}

fn cell_json(q: &OptionContract, in_strategy: bool) -> Value {
    let g = q.greeks;
    let text: serde_json::Map<String, Value> = COLUMNS.iter().map(|(k, _)| (k.to_string(), json!(cell_text(k, q)))).collect();
    json!({
        "id": q.id, "bid": q.bid, "ask": q.ask, "mid": q.mid(), "last": q.last, "change": q.change,
        "volume": q.volume, "oi": q.open_interest, "iv": q.iv, "sourceIv": q.source_iv,
        "delta": g.map(|x| x.delta), "gamma": g.map(|x| x.gamma), "theta": g.map(|x| x.theta),
        "vega": g.map(|x| x.vega), "rho": g.map(|x| x.rho), "theo": q.theo,
        "text": text, "inStrategy": in_strategy,
        "changeColor": if q.change.unwrap_or(0.0) >= 0.0 { GREEN } else { RED },
        "buyHint": format!("Buy 1 {} at {}", q.right.name().to_lowercase(), cell_text("ask", q)),
        "sellHint": format!("Sell 1 {} at {}", q.right.name().to_lowercase(), cell_text("bid", q)),
    })
}

fn expiry_json(t: f64, now: f64, selected: bool) -> Value {
    json!({"t": t, "day": oc::day(t), "label": oc::label(t), "dte": oc::dte(t, now), "dteText": format!("{}d", oc::dte(t, now)), "year": oc::year(t), "selected": selected})
}

/// Options for the chain table.
#[derive(Clone, Debug)]
pub struct ChainOptions {
    /// Columns each side (keys of `COLUMNS`); volume and open interest are dropped when the chain has none.
    pub columns: Vec<String>,
    /// ± strikes around the money.
    pub strikes: usize,
    pub all_strikes: bool,
    /// Hide strikes listed on one side only (unless that leaves fewer than five).
    pub two_sided_only: bool,
}

impl Default for ChainOptions {
    fn default() -> Self {
        ChainOptions { columns: DEFAULT_COLUMNS.iter().map(|s| s.to_string()).collect(), strikes: DEFAULT_STRIKES, all_strikes: DEFAULT_ALL_STRIKES, two_sided_only: DEFAULT_TWO_SIDED_ONLY }
    }
}

/// The strikes shown, the ATM one's index among them, and where the spot line goes (before row `spot_index`; the
/// row count when every strike is below the underlying).
pub fn shown_strikes(c: &OptionChain, o: &ChainOptions) -> (Vec<f64>, usize, usize) {
    let all = c.strikes();
    let calls: Vec<f64> = c.calls.iter().map(|x| x.strike).collect();
    let two: Vec<f64> = c.puts.iter().map(|x| x.strike).filter(|k| calls.contains(k)).collect();
    let ks: Vec<f64> = if o.two_sided_only && two.len() >= 5 { all.into_iter().filter(|k| two.contains(k)).collect() } else { all };
    if ks.is_empty() {
        return (ks, 0, 0);
    }
    let target = c.atm_strike().unwrap_or(c.underlying);
    let i = (0..ks.len()).reduce(|a, b| if (ks[b] - target).abs() < (ks[a] - target).abs() { b } else { a }).unwrap_or(0);
    let shown: Vec<f64> = if o.all_strikes { ks.clone() } else { ks[i.saturating_sub(o.strikes)..(i + o.strikes + 1).min(ks.len())].to_vec() };
    let atm = shown.iter().position(|k| *k == ks[i]).unwrap_or(0);
    let spot = shown.iter().position(|k| *k >= c.underlying).unwrap_or(shown.len());
    (shown, atm, spot)
}

/// The chain table for its expiry. `strategy`: legs in it mark their cells (`inStrategy`).
pub fn chain(c: &OptionChain, o: &ChainOptions, strategy: Option<&OptionStrategy>, now: f64) -> Value {
    let any = |f: fn(&OptionContract) -> bool| c.calls.iter().chain(c.puts.iter()).any(f);
    let cols: Vec<&str> = o
        .columns
        .iter()
        .map(String::as_str)
        .filter(|k| COLUMNS.iter().any(|(c, _)| c == k))
        .filter(|k| match *k {
            "volume" => any(|q| q.volume.is_some()),
            "oi" => any(|q| q.open_interest.is_some()),
            _ => true,
        })
        .collect();
    let (shown, atm, spot) = shown_strikes(c, o);
    let held = |r: LegKind, k: f64| strategy.is_some_and(|s| s.legs.iter().any(|l| l.kind == r && l.strike == k && oc::same_day(l.expiry, c.expiry)));
    let rows: Vec<Value> = shown
        .iter()
        .enumerate()
        .map(|(n, k)| {
            json!({
                "strike": k, "strikeText": fmt(*k), "atm": n == atm,
                "callItm": *k < c.underlying, "putItm": *k > c.underlying,
                "call": c.call(*k).map(|q| cell_json(q, held(LegKind::Call, *k))),
                "put": c.put(*k).map(|q| cell_json(q, held(LegKind::Put, *k))),
            })
        })
        .collect();
    let display = crate::symbols::display(&c.symbol);
    json!({
        "symbol": c.symbol, "display": display, "title": format!("{display} options"),
        "underlying": c.underlying, "underlyingText": fmt(c.underlying),
        "source": c.source, "asOf": c.as_of, "sourceLine": format!("{} · as of {}", c.source, oc::time_label(c.as_of)),
        "atmStrike": c.atm_strike(), "atmIv": c.atm_iv(), "atmIvText": c.atm_iv().map(|v| format!("ATM IV {:.1}%", v * 100.0)),
        "model": if c.model == OptionModel::Black76 { "black76" } else { "bsm" }, "multiplier": c.multiplier, "currency": c.currency,
        "rate": c.rate, "yield": c.yield_,
        "expiry": expiry_json(c.expiry, now, true),
        "expiries": c.expiries.iter().map(|e| expiry_json(*e, now, oc::same_day(*e, c.expiry))).collect::<Vec<_>>(),
        "columns": cols.iter().map(|k| json!({"key": k, "title": COLUMNS.iter().find(|(c, _)| c == k).map(|x| x.1).unwrap_or("")})).collect::<Vec<_>>(),
        "rows": rows, "atmIndex": atm, "spotIndex": spot,
        "spotText": format!("{display} {}", fmt(c.underlying)),
        "itmTint": ITM_TINT, "itmTintDark": ITM_TINT_DARK, "buyColor": GREEN, "sellColor": RED, "accent": ACCENT,
        "strikes": o.strikes, "allStrikes": o.all_strikes, "twoSidedOnly": o.two_sided_only,
    })
}

/// The column picker's content and its defaults ("Reset to defaults").
pub fn columns_catalog() -> Value {
    json!({
        "all": COLUMNS.iter().map(|(k, t)| json!({"key": k, "title": t})).collect::<Vec<_>>(),
        "defaults": DEFAULT_COLUMNS, "defaultsPhone": DEFAULT_COLUMNS_PHONE, "defaultsPhoneGreeks": DEFAULT_COLUMNS_PHONE_GREEKS,
        "strikes": DEFAULT_STRIKES, "allStrikes": DEFAULT_ALL_STRIKES, "twoSidedOnly": DEFAULT_TWO_SIDED_ONLY,
    })
}

// MARK: - Strategies

fn view_icon(v: MarketView) -> &'static str {
    match v {
        MarketView::Bullish => "up",
        MarketView::Bearish => "down",
        MarketView::BigMove => "bigMove",
        MarketView::Range => "range",
        MarketView::Hedge => "hedge",
        MarketView::Time => "calendar",
    }
}

/// The Strategies menu: `[{"group","presets":[{"name","blurb","view"}]}]`.
pub fn presets_json() -> Value {
    Value::Array(
        presets::GROUPS
            .iter()
            .map(|g| json!({"group": g, "presets": presets::PRESETS.iter().filter(|p| p.group == *g).map(|p| json!({"name": p.name, "blurb": p.blurb, "view": view_icon(p.view)})).collect::<Vec<_>>()}))
            .collect(),
    )
}

/// A preset with a later-expiry leg (calendars, diagonals) needs the chain two expiries after this one (the last one
/// when there are fewer). The chain's expiry must be one of its listed expiries.
pub fn later_expiry(p: &Preset, c: &OptionChain) -> Option<f64> {
    if !p.legs.iter().any(|l| l.3) {
        return None;
    }
    let i = c.expiries.iter().position(|e| *e == c.expiry)?;
    (i + 1 < c.expiries.len()).then(|| c.expiries[(i + 2).min(c.expiries.len() - 1)])
}

/// A new strategy for `c`'s symbol with its pricing settings.
pub fn strategy_for(c: &OptionChain) -> OptionStrategy {
    let mut s = OptionStrategy::new(&c.symbol);
    s.model = c.model;
    s.multiplier = c.multiplier;
    s.rate = c.rate;
    s.yield_ = c.yield_;
    s
}

fn q_of(s: &OptionStrategy) -> f64 {
    if s.model == OptionModel::Black76 { s.rate } else { s.yield_ }
}

/// What adding a leg did to the list (the Swift app keeps its legs' ids by it).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LegEdit {
    /// A new leg at the end.
    Appended,
    /// The leg at this index on the same contract took the quantity.
    Merged(usize),
    /// The leg at this index on the same contract came to 0 and went.
    Removed(usize),
}

/// Adds a leg from the chain (Store.addOptionLeg): buy at the ask, sell at the bid; merges with a leg on the same
/// contract.
pub fn add_option_leg(s: &mut OptionStrategy, c: &OptionContract, quantity: i64, default_iv: f64) {
    add_option_leg_edit(s, c, quantity, default_iv);
}

/// `add_option_leg`, saying what it did.
pub fn add_option_leg_edit(s: &mut OptionStrategy, c: &OptionContract, quantity: i64, default_iv: f64) -> LegEdit {
    let kind = if c.right == OptionRight::Call { LegKind::Call } else { LegKind::Put };
    if let Some(i) = s.legs.iter().position(|l| l.kind == kind && l.strike == c.strike && l.expiry == c.expiry) {
        s.legs[i].quantity += quantity;
        if s.legs[i].quantity == 0 {
            s.legs.remove(i);
            return LegEdit::Removed(i);
        }
        LegEdit::Merged(i)
    } else {
        s.legs.push(OptionLeg { kind, quantity, strike: c.strike, expiry: c.expiry, price: c.fill_price(quantity), iv: c.iv.or(c.source_iv).unwrap_or(default_iv) });
        LegEdit::Appended
    }
}

/// A leg priced by the model unless the chain lists that contract (Store.addTheoreticalLeg). "Same expiry" is the
/// same New York day.
#[allow(clippy::too_many_arguments)]
pub fn add_theoretical_leg(s: &mut OptionStrategy, chain: Option<&OptionChain>, kind: LegKind, quantity: i64, strike: f64, expiry: f64, iv: Option<f64>, spot: f64, default_iv: f64, now: f64) {
    add_theoretical_leg_in(s, chain, kind, quantity, strike, expiry, iv, spot, default_iv, now, chrono_tz::America::New_York);
}

/// `add_theoretical_leg` with "same expiry" meaning the same day in `zone` (the Mac and iPhone: the device's).
#[allow(clippy::too_many_arguments)]
pub fn add_theoretical_leg_in(s: &mut OptionStrategy, chain: Option<&OptionChain>, kind: LegKind, quantity: i64, strike: f64, expiry: f64, iv: Option<f64>, spot: f64, default_iv: f64, now: f64, zone: chrono_tz::Tz) -> LegEdit {
    let Some(r) = kind.right() else {
        s.legs.push(OptionLeg { kind, quantity, strike, expiry, price: strike, iv: 0.0 });
        return LegEdit::Appended;
    };
    if let (Some(c), None) = (chain, iv) {
        if oc::same_day_in(c.expiry, expiry, zone) {
            if let Some(k) = c.contract(r, strike) {
                return add_option_leg_edit(s, &k.clone(), quantity, default_iv);
            }
        }
    }
    let v = iv.unwrap_or(default_iv);
    let px = options::price(r, spot, strike, options::years(expiry, now), s.rate, q_of(s), v);
    s.legs.push(OptionLeg { kind, quantity, strike, expiry, price: px, iv: v });
    LegEdit::Appended
}

/// Builds a preset around the money of `chain` (Store.applyPreset). `next`: the chain of `later_expiry` for
/// calendars and diagonals (else those legs are priced 28 days later by the model). `width`: strike steps per offset;
/// at 1, short strikes are picked by delta when the chain has greeks.
pub fn build_preset(p: &Preset, chain: &OptionChain, next: Option<&OptionChain>, width: i64, now: f64) -> OptionStrategy {
    let mut s = strategy_for(chain);
    s.name = p.name.to_string();
    let default_iv = chain.atm_iv().unwrap_or(DEFAULT_IV);
    s.legs = preset_legs(p, &s, Some(chain), next, chain.underlying, default_iv, width, now, chrono_tz::America::New_York);
    s
}

/// The legs of preset `p` for strategy `s`'s pricing settings, around `spot`: on `chain`'s strikes, or without one
/// (futures) on round strikes every ~1% of the price, expiring in 30 days. "Same expiry" is the same day in `zone`.
#[allow(clippy::too_many_arguments)]
pub fn preset_legs(p: &Preset, s0: &OptionStrategy, chain: Option<&OptionChain>, next: Option<&OptionChain>, spot: f64, default_iv: f64, width: i64, now: f64, zone: chrono_tz::Tz) -> Vec<OptionLeg> {
    let mut s = s0.clone();
    let strikes = match chain {
        Some(c) => c.strikes(),
        None => {
            let step = nice_step(spot * 0.01);
            let atm = (spot / step).round() * step;
            (-20..=20).map(|i| atm + i as f64 * step).collect()
        }
    };
    if strikes.is_empty() || spot.is_nan() || spot <= 0.0 {
        return s.legs;
    }
    let atm_idx = (0..strikes.len()).reduce(|a, b| if (strikes[b] - spot).abs() < (strikes[a] - spot).abs() { b } else { a }).unwrap_or(0) as i64;
    let first_expiry = chain.map(|c| c.expiry).unwrap_or(now + 30.0 * 86400.0);
    for &(kind, q, off, later, target) in p.legs {
        let mut k = strikes[(atm_idx + off * width).clamp(0, strikes.len() as i64 - 1) as usize];
        // By delta when the chain has greeks (e.g. the 20-delta short strikes of a strangle), on the side the offset
        // points to, keeping the leg off the money.
        if let (1, Some(target), Some(r), Some(c)) = (width, target, kind.right(), chain) {
            let side = if r == OptionRight::Call { &c.calls } else { &c.puts };
            let best = side
                .iter()
                .filter(|c| if off > 0 { c.strike > spot } else { c.strike < spot })
                .filter(|c| c.greeks.is_some() && c.bid.unwrap_or(0.0) + c.ask.unwrap_or(0.0) > 0.0)
                .reduce(|a, b| {
                    let d = |c: &OptionContract| (c.greeks.unwrap().delta.abs() - target).abs();
                    if d(b) < d(a) { b } else { a }
                });
            if let Some(b) = best {
                k = b.strike;
            }
        }
        if kind == LegKind::Underlying {
            let mult = q * (crate::ta::max2(s.multiplier, 1.0) as i64) / 100;
            add_theoretical_leg_in(&mut s, chain, kind, mult, spot, first_expiry, None, spot, default_iv, now, zone);
            continue;
        }
        let r = kind.right().unwrap();
        match (later, next.and_then(|nc| nc.contract(r, k).map(|c| (nc, c)))) {
            (true, Some((nc, c))) => {
                let px = (if q > 0 { c.ask } else { c.bid }).filter(|v| *v > 0.0).or_else(|| c.mid()).unwrap_or(0.0);
                s.legs.push(OptionLeg { kind, quantity: q, strike: k, expiry: nc.expiry, price: px, iv: c.iv.unwrap_or(default_iv) });
            }
            (true, None) => {
                add_theoretical_leg_in(&mut s, chain, kind, q, k, first_expiry + 28.0 * 86400.0, None, spot, default_iv, now, zone);
            }
            _ => {
                add_theoretical_leg_in(&mut s, chain, kind, q, k, first_expiry, None, spot, default_iv, now, zone);
            }
        }
    }
    s.legs
}

/// Annualized volatility of the last 30 daily closes (positive ones), over 1% (Store.realizedVol: the volatility
/// futures legs start from).
pub fn realized_vol(closes: &[f64]) -> Option<f64> {
    let c: Vec<f64> = closes[closes.len().saturating_sub(31)..].iter().copied().filter(|x| *x > 0.0).collect();
    if c.len() <= 10 {
        return None;
    }
    let r: Vec<f64> = c.windows(2).map(|w| (w[1] / w[0]).ln()).collect();
    let m = r.iter().fold(0.0, |a, x| a + x) / r.len() as f64;
    let v = (r.iter().map(|x| (x - m) * (x - m)).fold(0.0, |a, x| a + x) / (r.len() - 1) as f64).sqrt() * 252f64.sqrt();
    (v > 0.01).then_some(v)
}

/// Round strikes around `k` for a leg without a chain (futures): 41 steps of ~1% of the price, the positive ones.
pub fn round_strikes(k: f64, spot: f64) -> Vec<f64> {
    let step = nice_step(crate::ta::max2(spot, k) * 0.01);
    let mid = (k / step).round() * step;
    (-20..=20).map(|i| mid + i as f64 * step).filter(|v| *v > 0.0).collect()
}

/// Leg `l` moved to strike `k`: the chain's fill and IV when it lists that contract on the leg's day (in `zone`), else
/// the model's price at the leg's IV.
pub fn set_strike(l: &OptionLeg, k: f64, s: &OptionStrategy, chain: Option<&OptionChain>, spot: f64, now: f64, zone: chrono_tz::Tz) -> OptionLeg {
    let mut l = l.clone();
    l.strike = k;
    let listed = match (chain, l.kind.right()) {
        (Some(c), Some(r)) if oc::same_day_in(c.expiry, l.expiry, zone) => c.contract(r, k),
        _ => None,
    };
    if let Some(q) = listed {
        l.price = (if l.quantity > 0 { q.ask } else { q.bid }).filter(|v| *v > 0.0).or_else(|| q.mid()).unwrap_or(l.price);
        l.iv = q.iv.unwrap_or(l.iv);
    } else if let Some(r) = l.kind.right() {
        l.price = options::price(r, spot, k, options::years(l.expiry, now), s.rate, q_of(s), l.iv);
    }
    l
}

/// A leg's quantity after its − / + buttons: steps of 100 shares or 1 contract, skipping 0.
pub fn bumped(quantity: i64, kind: LegKind, d: i64) -> i64 {
    let step = if kind == LegKind::Underlying { 100 } else { 1 };
    let q = quantity + d * step;
    if q == 0 { d * step } else { q }
}

/// Where "Add leg" puts an at-the-money leg: strike (the spot for shares; the chain's ATM strike, else the price
/// rounded to ~1% steps) and expiry (the chain's, the strategy's first, else in 30 days).
pub fn atm_target(kind: LegKind, chain: Option<&OptionChain>, s: &OptionStrategy, spot: f64, now: f64) -> (f64, f64) {
    let k = chain.and_then(|c| c.atm_strike()).unwrap_or_else(|| nice_step(spot * 0.01) * (spot / nice_step(spot * 0.01)).round());
    let e = chain.map(|c| c.expiry).or_else(|| s.first_expiry()).unwrap_or(now + 30.0 * 86400.0);
    (if kind == LegKind::Underlying { spot } else { k }, e)
}

/// Legs as the shells send them: `[{"kind":"C"|"P"|"U","quantity"(or "qty"),"strike","expiry"?,"price"?,"iv"?}]`.
/// `expiry`: unix seconds or "YYYY-MM-DD" (the chain's expiry when missing). A missing price or IV comes from the
/// chain's contract when it lists it, else the model at the chain's ATM volatility; shares default to the spot.
pub fn strategy_from_legs(legs: &Value, chain: &OptionChain, name: Option<&str>, now: f64) -> OptionStrategy {
    let mut s = strategy_for(chain);
    if let Some(n) = name {
        s.name = n.to_string();
    }
    let spot = chain.underlying;
    let default_iv = chain.atm_iv().unwrap_or(DEFAULT_IV);
    for l in legs.as_array().map(|a| a.as_slice()).unwrap_or_default() {
        let Some(kind) = l["kind"].as_str().and_then(|k| match k.trim().to_uppercase().chars().next() {
            Some('C') => Some(LegKind::Call),
            Some('P') => Some(LegKind::Put),
            Some('U' | 'S') => Some(LegKind::Underlying),
            _ => None,
        }) else { continue };
        let q = l["quantity"].as_i64().or_else(|| l["qty"].as_i64()).unwrap_or(1);
        if q == 0 {
            continue;
        }
        let expiry = oc::num(&l["expiry"]).filter(|t| *t > 1e8).or_else(|| l["expiry"].as_str().and_then(oc::parse_day)).unwrap_or(chain.expiry);
        let strike = oc::num(&l["strike"]).unwrap_or(if kind == LegKind::Underlying { spot } else { chain.atm_strike().unwrap_or(spot) });
        let (price, iv) = (oc::num(&l["price"]), oc::num(&l["iv"]));
        match (kind.right(), price) {
            (None, p) => s.legs.push(OptionLeg { kind, quantity: q, strike, expiry, price: p.unwrap_or(strike), iv: 0.0 }),
            (Some(r), Some(px)) => {
                let iv = iv.or_else(|| oc::same_day(chain.expiry, expiry).then(|| chain.contract(r, strike).and_then(|c| c.iv)).flatten()).unwrap_or(default_iv);
                s.legs.push(OptionLeg { kind, quantity: q, strike, expiry, price: px, iv });
            }
            (Some(_), None) => add_theoretical_leg(&mut s, Some(chain), kind, q, strike, expiry, iv, spot, default_iv, now),
        }
    }
    s
}

pub fn strategy_json(s: &OptionStrategy) -> Value {
    json!({
        "name": s.name, "symbol": s.symbol, "multiplier": s.multiplier, "rate": s.rate, "yield": s.yield_,
        "model": if s.model == OptionModel::Black76 { "black76" } else { "bsm" },
        "firstExpiry": s.first_expiry(), "firstExpiryLabel": s.first_expiry().map(oc::label),
        "legs": s.legs.iter().map(|l| {
            let opt = l.kind != LegKind::Underlying;
            json!({
                "kind": l.kind.code(), "kindName": l.kind.name(), "quantity": l.quantity,
                "quantityText": format!("{}{}", if l.quantity > 0 { "+" } else { "" }, l.quantity),
                "quantityColor": if l.quantity > 0 { GREEN } else { RED },
                "strike": l.strike, "strikeText": if opt { fmt(l.strike) } else { String::new() },
                "expiry": l.expiry, "expiryDay": oc::day(l.expiry), "expiryLabel": if opt { oc::label(l.expiry) } else { String::new() },
                "price": l.price, "priceText": format!("{:.2}", l.price),
                "iv": l.iv, "ivText": if opt { format!("{:.1}", l.iv * 100.0) } else { String::new() },
            })
        }).collect::<Vec<_>>(),
    })
}

// MARK: - Payoff

fn primary(dark: bool) -> Rgba {
    Rgba::hex(if dark { "#D1D4DC" } else { "#131722" })
}
fn secondary(dark: bool) -> Rgba {
    Rgba::hex(if dark { "#9598A1" } else { "#787B86" })
}

/// The plot area inside a `w` × `h` payoff chart (P&L labels on the left, prices underneath).
pub fn payoff_rect(w: f64, h: f64) -> Rect {
    Rect { x: 52.0, y: 8.0, w: (w - 60.0).max(10.0), h: (h - 30.0).max(10.0) }
}

/// Visible P&L range: the user's, or fitted to the curves (always including zero).
pub fn pnl_range(a: &StrategyAnalysis, view: Option<&PayoffView>) -> (f64, f64) {
    if let Some((l, h)) = view.and_then(|v| v.pnl_lo.zip(v.pnl_hi)) {
        return (l, h);
    }
    let ys = a.at_expiry.iter().chain(a.at_date.iter());
    let lo0 = ys.clone().cloned().fold(f64::INFINITY, f64::min).min(0.0);
    let hi0 = ys.cloned().fold(f64::NEG_INFINITY, f64::max).max(0.0);
    let (lo0, hi0) = (if lo0.is_finite() { lo0 } else { -1.0 }, if hi0.is_finite() { hi0 } else { 1.0 });
    let pad = ((hi0 - lo0) * 0.08).max(1.0);
    (lo0 - pad, hi0 + pad)
}

/// Rough width of a label, for placing the legend from the right edge.
fn text_w(s: &str, size: f64) -> f64 {
    s.chars().count() as f64 * size * 0.56
}

/// The payoff chart (PayoffChart): profit / loss areas under the expiry curve, round ticks on both axes, the zero line,
/// the spot (dashed accent), the curve on the chosen date (dashed orange) and at expiry (solid), breakeven dots, a
/// legend, and the readout at `hover` (x in points).
pub fn payoff_ops(a: &StrategyAnalysis, spot: f64, view: Option<&PayoffView>, w: f64, h: f64, dark: bool, hover: Option<f64>) -> Vec<Op> {
    let rect = payoff_rect(w, h);
    let (lo, hi) = pnl_range(a, view);
    let (x0, x1) = (a.prices.first().copied().unwrap_or(0.0), a.prices.last().copied().unwrap_or(1.0));
    let fx = |v: f64| rect.x + (v - x0) / (x1 - x0).max(1e-9) * rect.w;
    let fy = |v: f64| rect.max_y() - (v - lo) / (hi - lo).max(1e-9) * rect.h;
    let (pri, sec) = (primary(dark), secondary(dark));
    let text = |t: String, x: f64, y: f64, anchor: Anchor, size: f64, color: Rgba| Op::Text { text: t, x, y, anchor, size, bold: false, mono: false, color };
    let mut ops = vec![];
    // Grid and P&L labels (round values).
    let ystep = nice_step((hi - lo) / 5.0);
    let mut v = (lo / ystep).ceil() * ystep;
    while v <= hi && ystep > 0.0 {
        ops.push(Op::Stroke { path: vec![Seg::Move(rect.x, fy(v)), Seg::Line(rect.max_x(), fy(v))], color: sec.opacity(0.12), width: 0.5, dash: vec![] });
        ops.push(text(compact_signed(if v.abs() < ystep * 1e-9 { 0.0 } else { v }), 4.0, fy(v), Anchor::Leading, 9.0, sec));
        v += ystep;
    }
    let xstep = nice_step((x1 - x0) / 5.0);
    let mut x = (x0 / xstep).ceil() * xstep;
    while x <= x1 && xstep > 0.0 {
        ops.push(text(fmt(x), fx(x), rect.max_y() + 10.0, Anchor::Center, 9.0, sec));
        x += xstep;
    }
    ops.push(Op::Clip(rect));
    // Profit / loss areas under the expiry curve.
    for (positive, color) in [(true, GREEN), (false, RED)] {
        let mut p = vec![Seg::Move(fx(x0), fy(0.0))];
        for (x, y) in a.prices.iter().zip(&a.at_expiry) {
            p.push(Seg::Line(fx(*x), fy(if positive { y.max(0.0) } else { y.min(0.0) })));
        }
        p.push(Seg::Line(fx(x1), fy(0.0)));
        p.push(Seg::Close);
        ops.push(Op::Fill { path: p, color: Rgba::hex(color).opacity(0.12) });
    }
    ops.push(Op::Stroke { path: vec![Seg::Move(rect.x, fy(0.0)), Seg::Line(rect.max_x(), fy(0.0))], color: sec.opacity(0.6), width: 1.0, dash: vec![] });
    if spot > x0 && spot < x1 {
        ops.push(Op::Stroke { path: vec![Seg::Move(fx(spot), rect.y), Seg::Line(fx(spot), rect.max_y())], color: Rgba::hex(ACCENT).opacity(0.6), width: 1.0, dash: vec![3.0, 3.0] });
    }
    let line = |ys: &[f64]| -> Vec<Seg> {
        a.prices.iter().zip(ys).enumerate().map(|(i, (x, y))| if i == 0 { Seg::Move(fx(*x), fy(*y)) } else { Seg::Line(fx(*x), fy(*y)) }).collect()
    };
    ops.push(Op::Stroke { path: line(&a.at_date), color: Rgba::hex(ORANGE), width: 1.6, dash: vec![5.0, 3.0] });
    ops.push(Op::Stroke { path: line(&a.at_expiry), color: pri, width: 1.8, dash: vec![] });
    for b in a.breakevens.iter().filter(|b| **b > x0 && **b < x1) {
        ops.push(Op::Fill { path: vec![Seg::Ellipse(Rect { x: fx(*b) - 3.0, y: fy(0.0) - 3.0, w: 6.0, h: 6.0 })], color: pri });
    }
    // Hover readout.
    if let Some(hx) = hover.filter(|x| *x >= rect.x && *x <= rect.max_x() && a.prices.len() > 1) {
        let px = x0 + (hx - rect.x) / rect.w * (x1 - x0);
        let n = a.prices.len();
        let i = (((px - x0) / (x1 - x0) * (n - 1) as f64).round().max(0.0) as usize).min(n - 1);
        ops.push(Op::Stroke { path: vec![Seg::Move(hx, rect.y), Seg::Line(hx, rect.max_y())], color: sec.opacity(0.5), width: 1.0, dash: vec![] });
        let t = format!("{}   expiry {}   date {}", fmt(a.prices[i]), compact_signed(a.at_expiry[i]), compact_signed(a.at_date[i]));
        ops.push(Op::Text { text: t, x: rect.x + 6.0, y: rect.y + 8.0, anchor: Anchor::Leading, size: 10.0, bold: false, mono: true, color: pri });
    }
    ops.push(Op::Unclip);
    // Legend, bottom right of the plot.
    let ly = rect.max_y() - 10.0;
    let mut lx = rect.max_x() - 8.0;
    let lw = text_w("On date", 10.0) + text_w("At expiry", 10.0) + 2.0 * 27.0;
    let bg = Rect { x: lx - lw - 4.0, y: ly - 8.0, w: lw + 8.0, h: 16.0 };
    ops.push(Op::Fill { path: vec![Seg::Rect(bg)], color: Rgba::hex(if dark { "#131722" } else { "#FFFFFF" }).opacity(0.85) });
    for (label, color) in [("On date", Rgba::hex(ORANGE)), ("At expiry", pri)] {
        lx -= text_w(label, 10.0);
        ops.push(text(label.into(), lx, ly, Anchor::Leading, 10.0, sec));
        lx -= 17.0;
        ops.push(Op::Fill { path: vec![Seg::Rect(Rect { x: lx, y: ly - 1.0, w: 14.0, h: 2.0 })], color });
        lx -= 10.0;
    }
    ops
}

/// The analysis on `date` (unix seconds, before or at the first expiry) with `iv_shift` (−0.5…+0.5), its stats as the
/// builder shows them, and the payoff chart's draw list.
#[allow(clippy::too_many_arguments)]
pub fn payoff(s: &OptionStrategy, spot: f64, now: f64, date: f64, iv_shift: f64, w: f64, h: f64, dark: bool, hover: Option<f64>) -> (Value, Vec<Op>) {
    let a = s.analyze(spot, date, iv_shift, s.view.map(|v| (v.lo, v.hi)), 241);
    let ops = payoff_ops(&a, spot, s.view.as_ref(), w, h, dark, hover);
    let (lo, hi) = pnl_range(&a, s.view.as_ref());
    let g = a.greeks;
    let max_days = a.expiry.map(|e| oc::dte(e, now)).unwrap_or(0);
    let days = ((date - now) / 86400.0).round().max(0.0);
    let model = if s.model == OptionModel::Black76 { "Black-76" } else { "Black-Scholes" };
    let stats = json!({
        "cost": a.cost, "costLabel": if a.cost >= 0.0 { "Net debit" } else { "Net credit" }, "costText": money(Some(a.cost.abs())),
        "maxProfit": a.max_profit, "maxProfitText": money(a.max_profit),
        "maxLoss": a.max_loss, "maxLossText": money(a.max_loss),
        "breakevens": a.breakevens,
        "breakevensText": if a.breakevens.is_empty() { "None".to_string() } else { a.breakevens.iter().map(|b| fmt(*b)).collect::<Vec<_>>().join(", ") },
        "probProfit": a.prob_profit, "probProfitText": a.prob_profit.map(|p| format!("{:.0}%", p * 100.0)).unwrap_or(DASH.into()),
        "greeks": {"delta": g.delta, "gamma": g.gamma, "theta": g.theta, "vega": g.vega, "rho": g.rho},
        "greeksText": {
            "delta": format!("{:.2}", g.delta), "gamma": format!("{:.4}", g.gamma),
            "theta": money(Some(g.theta)), "vega": money(Some(g.vega)), "rho": money(Some(g.rho)),
        },
        "rows": [
            [if a.cost >= 0.0 { "Net debit" } else { "Net credit" }, money(Some(a.cost.abs()))],
            ["Prob. of profit", a.prob_profit.map(|p| format!("{:.0}%", p * 100.0)).unwrap_or(DASH.into())],
            ["Max profit", money(a.max_profit)], ["Max loss", money(a.max_loss)],
            ["Delta", format!("{:.2}", g.delta)], ["Gamma", format!("{:.4}", g.gamma)],
            ["Theta / day", money(Some(g.theta))], ["Vega / vol pt", money(Some(g.vega))], ["Rho / rate pt", money(Some(g.rho))],
        ],
        "profitColor": GREEN, "lossColor": RED,
        "note": format!("Position greeks in dollars per contract set (× {}). {model} at {:.2}% risk-free; probability log-normal at the legs' average IV.", s.multiplier as i64, s.rate * 100.0),
        "expiry": a.expiry, "expiryLabel": a.expiry.map(oc::label),
        "date": date, "dateLabel": if days == 0.0 { "Today".to_string() } else { oc::label(date) }, "daysForward": days, "maxDays": max_days,
        "ivShift": iv_shift, "ivShiftText": format!("{:+.0}%", iv_shift * 100.0),
        "spot": spot, "width": w, "height": h,
        "rect": [payoff_rect(w, h).x, payoff_rect(w, h).y, payoff_rect(w, h).w, payoff_rect(w, h).h],
        "priceRange": [a.prices.first(), a.prices.last()], "pnlRange": [lo, hi],
        "legend": [["At expiry", "primary"], ["On date", ORANGE]],
    });
    (stats, ops)
}

// MARK: - Demo

/// A tiny deterministic generator for the demo's noise.
struct Lcg(u64);
impl Lcg {
    fn next(&mut self) -> f64 {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((self.0 >> 33) as f64) / (1u64 << 31) as f64
    }
}

/// Expiries of the demo chain: the next five Fridays, the third Friday of the following months, and a January
/// a year or more out, each at 16:00 New York.
pub fn demo_expiries(now: f64) -> Vec<f64> {
    use chrono::{Datelike, Duration, NaiveDate, TimeZone, Weekday};
    let today = chrono_tz::America::New_York.timestamp_opt(now as i64, 0).single().map(|d| d.date_naive()).unwrap_or_default();
    let mut days: Vec<NaiveDate> = vec![];
    let mut d = today;
    while days.len() < 5 {
        if d.weekday() == Weekday::Fri {
            days.push(d);
        }
        d += Duration::days(1);
    }
    let third_friday = |y: i32, m: u32| {
        let first = NaiveDate::from_ymd_opt(y, m, 1).unwrap();
        let off = (Weekday::Fri.num_days_from_monday() + 7 - first.weekday().num_days_from_monday()) % 7;
        first + Duration::days(off as i64 + 14)
    };
    for k in 1..=8 {
        let m0 = today.month0() + k;
        days.push(third_friday(today.year() + (m0 / 12) as i32, m0 % 12 + 1));
    }
    days.push(third_friday(today.year() + 2, 1));
    let mut out: Vec<f64> = days.iter().map(|d| oc::parse_day(&d.format("%Y-%m-%d").to_string()).unwrap_or(0.0)).filter(|t| *t > now).collect();
    out.sort_by(f64::total_cmp);
    out.dedup_by(|a, b| oc::same_day(*a, *b));
    out
}

/// A generated chain for offline screenshots and tests: an index ETF near 590 with a volatility smile and term
/// structure, quotes around the model price with a realistic spread, volume and open interest peaking at the money.
/// `expiry`: the expiry nearest it (else the one nearest a month out). Priced (IV and greeks from the mids).
pub fn demo(symbol: &str, expiry: Option<f64>, now: f64) -> OptionChain {
    let symbol = if symbol.trim().is_empty() { "SPY".to_string() } else { symbol.trim().to_uppercase() };
    let spot: f64 = 590.37;
    let (rate, yield_) = (0.04, 0.012);
    let expiries = demo_expiries(now);
    let exp = match expiry {
        Some(e) => expiries.iter().copied().reduce(|a, b| if (b - e).abs() < (a - e).abs() { b } else { a }).unwrap_or(e),
        None => oc::nearest_expiry(&expiries, now, DEFAULT_DAYS).unwrap_or(now + 30.0 * 86400.0),
    };
    let t = options::years(exp, now).max(1.0 / 365.0);
    let step = if t < 0.1 { 1.0 } else if t < 0.5 { 5.0 } else { 10.0 };
    let half = (spot * 0.22 / step).round() as i64;
    let atm = (spot / step).round() * step;
    let base = 0.13 + 0.035 * t.sqrt();
    let ymd = oc::day(exp).replace('-', "");
    let mut rng = Lcg(exp as u64 ^ 0x5eed);
    let mut calls = vec![];
    let mut puts = vec![];
    for i in -half..=half {
        let k = atm + i as f64 * step;
        let m = (k / spot).ln() / t.sqrt();
        let vol = (base - 0.045 * m + 0.03 * m * m).clamp(0.07, 1.2);
        let money = (-(m * m) * 6.0).exp();
        for right in [OptionRight::Call, OptionRight::Put] {
            let theo = options::price(right, spot, k, t, rate, yield_, vol);
            let spread = ((theo * 0.025 + 0.02) * 100.0).round() / 100.0;
            let r2 = |v: f64| (v * 100.0).round() / 100.0;
            let (bid, ask) = if theo < 0.02 { (0.0, 0.03) } else { (r2((theo - spread / 2.0).max(0.01)), r2(theo + spread / 2.0)) };
            let noise = rng.next() - 0.5;
            let vol_n = (money * 9000.0 * (0.4 + rng.next())).round() as i64;
            let oi = (money * 30000.0 * (0.5 + rng.next()) + 40.0 * rng.next()).round() as i64;
            let c = OptionContract {
                id: format!("{}{}{}{:08}", symbol.trim_start_matches('^'), &ymd[2..], right.code(), (k * 1000.0).round() as i64),
                right,
                strike: k,
                expiry: exp,
                bid: Some(bid),
                ask: Some(ask),
                last: Some(r2((theo * (1.0 + noise * 0.03)).max(0.01))),
                change: Some(r2(noise * theo.max(0.1) * 0.12)),
                volume: Some(vol_n),
                open_interest: Some(oi),
                source_iv: Some(vol),
                iv: None,
                greeks: None,
                theo: None,
            };
            if right == OptionRight::Call { calls.push(c) } else { puts.push(c) }
        }
    }
    let mut c = OptionChain {
        symbol,
        underlying: spot,
        expiries,
        expiry: exp,
        calls,
        puts,
        source: "Demo data".into(),
        as_of: now,
        rate,
        yield_,
        model: OptionModel::Bsm,
        multiplier: 100.0,
        currency: "USD".into(),
    };
    c.price(now);
    c
}
