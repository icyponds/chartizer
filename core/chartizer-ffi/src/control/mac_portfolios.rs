//! The portfolio commands for a shell that keeps its portfolios as the Swift app does (Store.portfolios), sent as
//! `state.macPortfolios` = `{text, currencies, fx}`: `text` portfolios.json's text, `currencies` the currency the app's
//! quotes gave each holding's symbol (SymbolNames), `fx` each portfolio's last FX rates to its base (by id, from the
//! series it last computed). Answers as PortfolioCommands.swift's; the edited list comes back as
//! `changes.macPortfolios` (the file's text), a portfolio to chart as `changes.selectSymbol`. Without
//! `state.macPortfolios` the commands use the core's shapes (control.rs).

use super::*;
use chartizer_core::portfolio::{Holding, Rebalance};
use chartizer_core::portfolios::{a_year_before, PortfoliosFile, SavedHolding, SavedPortfolio};

const NAMES: [&str; 4] = ["list_portfolios", "create_portfolio", "update_portfolio", "delete_portfolio"];

/// Whether a command is one of these and the shell keeps the Swift shape (they need no chart then).
pub(super) fn handles(name: &str, state: &Value) -> bool {
    NAMES.contains(&name) && state["macPortfolios"].is_object()
}

pub(super) fn run(ctx: &mut Ctx, name: &str, a: &Args) -> Option<R> {
    handles(name, ctx.state).then(|| exec(ctx, name, a))
}

/// "yyyy-MM-dd" (UTC midnight) or ISO-8601, as PortfolioCommands.date.
fn date(s: &str) -> Option<f64> {
    let p: Vec<&str> = s.split('-').collect();
    if let [y, m, d] = p[..] {
        if y.len() == 4 && (1..=2).contains(&m.len()) && (1..=2).contains(&d.len()) {
            let (y, m, d) = (y.parse::<i64>().ok()?, m.parse::<i64>().ok()?, d.parse::<i64>().ok()?);
            if (1..=12).contains(&m) && (1..=31).contains(&d) {
                // Days from 1970-01-01 (proleptic Gregorian).
                let (y, m) = if m <= 2 { (y - 1, m + 9) } else { (y, m - 3) };
                let era = y.div_euclid(400);
                let yoe = y - era * 400;
                let doy = (153 * m + 2) / 5 + d - 1;
                let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
                return Some(((era * 146_097 + doe - 719_468) * 86_400) as f64);
            }
        }
    }
    chartizer_core::strategies::parse_iso(s).filter(|_| !s.contains('.')).map(|t| t as f64)
}

/// PortfolioEditor.find: by "PF:" / "PFGEO:" symbol, name (as its symbol) or id.
fn find(f: &PortfoliosFile, n: &str) -> Option<usize> {
    let (u, k) = (n.to_uppercase(), chartizer_core::portfolio::Portfolio::symbol_name(n));
    f.portfolios.iter().position(|p| p.symbol() == u || p.geo_symbol() == u || chartizer_core::portfolio::Portfolio::symbol_name(&p.name) == k || p.id == u)
}

/// PortfolioCommands.info.
fn info(p: &SavedPortfolio, state: &Value) -> Value {
    let e = p.engine();
    let fx = &state["macPortfolios"]["fx"][&p.id];
    let holdings: Vec<Value> = p
        .holdings
        .iter()
        .enumerate()
        .map(|(k, h)| {
            let h = &h.holding;
            let known = state["macPortfolios"]["currencies"][h.symbol.to_uppercase()].as_str().map(str::to_string);
            let mut d = json!({"symbol": h.symbol, "weight": h.weight, "side": if h.short { "short" } else { "long" },
                               "currency": h.currency.clone().or(known).unwrap_or_else(|| "unknown until quoted".into()),
                               "currency_source": if h.currency.is_none() { "quotes" } else { "set" }});
            if let Some(r) = fx.get(k).filter(|r| r.is_number()) {
                d["fx_rate_to_base"] = r.clone();
            }
            d
        })
        .collect();
    let mut d = json!({"id": p.id, "name": p.name, "symbol": p.symbol(), "geometric_symbol": p.geo_symbol(), "start": chartizer_core::portfolios::start_day(p.start, chartizer_core::timezones::local_zone()),
                       "start_value": p.start_value, "base_currency": p.base, "rebalance": p.rebalance.name(), "dividends": p.dividends,
                       "holdings": holdings, "long_percent": e.long_weight(), "short_percent": e.short_weight(), "cash_percent": e.cash_weight()});
    let problems = e.problems();
    if !problems.is_empty() {
        d["problems"] = json!(problems);
    }
    d
}

/// PortfolioCommands.apply: the arguments' edits, refused when the portfolio couldn't be charted.
fn apply(a: &Args, p: &mut SavedPortfolio) -> Result<(), String> {
    if let Some(n) = a.str("new_name").or_else(|| if p.name.is_empty() { a.str("name") } else { None }) {
        p.name = n;
    }
    if let Some(hs) = a.0["holdings"].as_array() {
        const BAD: &str = "Each holding needs symbol and weight (percent of the starting value)";
        let mut out = vec![];
        for h in hs {
            let (Some(s), Some(w)) = (h["symbol"].as_str(), h["weight"].as_f64().or_else(|| h["weight"].as_str().and_then(|w| w.parse::<f64>().ok()))) else {
                return Err(BAD.into());
            };
            let short = h["side"].as_str().map(str::to_lowercase).as_deref() == Some("short") || w < 0.0;
            out.push(SavedHolding {
                id: watchlist::new_id(),
                holding: Holding { symbol: s.to_uppercase(), weight: w.abs(), short, currency: h["currency"].as_str().map(str::to_uppercase) },
            });
        }
        p.holdings = out;
    }
    if let Some(s) = a.str("start") {
        p.start = date(&s).ok_or("start as YYYY-MM-DD")?;
    }
    if let Some(v) = a.f64("start_value") {
        p.start_value = v;
    }
    if let Some(b) = a.str("base_currency") {
        p.base = b.to_uppercase();
    }
    if let Some(r) = a.str("rebalance") {
        p.rebalance = Rebalance::from_name(&r.to_lowercase()).ok_or("rebalance: never, monthly, quarterly or yearly")?;
    }
    if let Some(d) = a.bool("dividends") {
        p.dividends = d;
    }
    match p.engine().problems().first() {
        Some(why) => Err(why.to_string()),
        None => Ok(()),
    }
}

fn exec(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    let text = ctx.changes.get("macPortfolios").and_then(Value::as_str).or_else(|| ctx.state["macPortfolios"]["text"].as_str()).unwrap_or("[]").to_string();
    let mut f = PortfoliosFile::parse_swift(&text).unwrap_or_default();
    let state = ctx.state;
    let out = match name {
        "list_portfolios" => return Ok(Value::Array(f.portfolios.iter().map(|p| info(p, state)).collect())),
        "create_portfolio" => {
            let n = a.need("name")?;
            if find(&f, &n).is_some() {
                return Err(format!("There's already a portfolio {n}: use update_portfolio"));
            }
            let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0);
            let mut p = SavedPortfolio::new(watchlist::new_id(), &n, now);
            p.holdings.clear();
            p.start = a_year_before(now);
            // from_watchlist: the list's symbols, equally weighted (holdings, when given too, replace them).
            if let Some(want) = a.str("from_watchlist") {
                let lists = ctx.lists();
                let l = lists.watchlists.iter().find(|l| l.name.eq_ignore_ascii_case(want.trim()) || l.id.eq_ignore_ascii_case(want.trim())).ok_or_else(|| format!("No watchlist {want}"))?;
                p.holdings = chartizer_core::portfolios::equal_holdings(&l.symbols)
                    .into_iter()
                    .map(|(symbol, weight)| SavedHolding { id: watchlist::new_id(), holding: Holding { symbol, weight, short: false, currency: None } })
                    .collect();
            }
            apply(a, &mut p)?;
            let out = info(&p, state);
            if a.bool("chart") == Some(true) {
                ctx.changes.insert("selectSymbol".into(), json!(p.symbol()));
            }
            f.portfolios.push(p);
            out
        }
        _ => {
            let n = a.need("name")?;
            let Some(i) = find(&f, &n) else {
                return Err(format!("No portfolio {n}; there are: {}", f.portfolios.iter().map(|p| p.name.as_str()).collect::<Vec<_>>().join(", ")));
            };
            if name == "delete_portfolio" {
                let p = f.portfolios.remove(i);
                json!({"deleted": p.name})
            } else {
                let mut p = f.portfolios[i].clone();
                apply(a, &mut p)?;
                let out = info(&p, state);
                f.portfolios[i] = p;
                out
            }
        }
    };
    ctx.changes.insert("macPortfolios".into(), json!(f.to_json()));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn start_dates_as_the_mac_reads_them() {
        assert_eq!(date("2024-01-01"), Some(1_704_067_200.0));
        assert_eq!(date("2000-03-01"), Some(951_868_800.0));
        assert_eq!(date("2024-02-29T12:00:00Z"), Some(1_709_208_000.0));
        assert_eq!(date("soon"), None);
        // The day a start names: a UTC midnight is that day in any zone (New York doesn't show the day before).
        use chartizer_core::portfolios::start_day;
        assert_eq!(start_day(1_704_067_200.0, chrono_tz::America::New_York), "2024-01-01");
        assert_eq!(start_day(1_704_067_200.0, chrono_tz::Asia::Tokyo), "2024-01-01");
    }
}
