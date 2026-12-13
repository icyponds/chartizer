//! Symbol search (Store.swift searchSymbols): built-in instruments, the watchlists, then Yahoo's search, with
//! exchange names and country flags (ExchangeName). The network part lives in chartizer-data.

use crate::futures::{FuturesInfo, Now};
use crate::symbols;
use serde_json::{json, Value};

#[derive(Clone, Debug, PartialEq)]
pub struct SearchHit {
    pub symbol: String,
    pub name: String,
    pub exchange: String,
    pub kind: String,
}

impl SearchHit {
    pub fn to_json(&self) -> Value {
        json!({"symbol": self.symbol, "display": symbols::display(&self.symbol), "name": self.name, "exchange": self.exchange, "kind": self.kind})
    }
}

/// Common instruments, matched by symbol, name or keywords ("crude", "2 year", "euro"): symbol, name, kind, keywords.
pub const BUILT_IN: &[(&str, &str, &str, &str)] = &[
    ("CL1!", "Crude Oil WTI Futures", "futures", "crude oil wti usoil"),
    ("CRYPTOCAP:TOTAL", "Crypto total market cap", "index", "crypto total market cap"),
    ("CRYPTOCAP:TOTAL2", "Crypto market cap excluding BTC", "index", "crypto total2 altcoins market cap"),
    ("CRYPTOCAP:TOTAL3", "Crypto market cap excluding BTC and ETH", "index", "crypto total3 altcoins market cap"),
    ("CRYPTOCAP:OTHERS", "Crypto market cap excluding the top 10", "index", "crypto others market cap"),
    ("CRYPTOCAP:BTC.D", "Bitcoin dominance, %", "index", "bitcoin btc dominance"),
    ("CRYPTOCAP:ETH.D", "Ether dominance, %", "index", "ether eth dominance"),
    ("CRYPTOCAP:USDT.D", "Tether dominance, %", "index", "tether usdt dominance stablecoin"),
    ("CRYPTOCAP:USDT + CRYPTOCAP:USDC", "USDT + USDC market cap", "index", "stablecoin usdt usdc market cap"),
    ("UKOIL", "Brent Crude Oil", "futures", "brent crude oil"),
    ("NG1!", "Natural Gas Futures", "futures", "natural gas natgas"),
    ("RB1!", "RBOB Gasoline Futures", "futures", "gasoline rbob"),
    ("GC1!", "Gold Futures", "futures", "gold xau"),
    ("SI1!", "Silver Futures", "futures", "silver xag"),
    ("HG1!", "Copper Futures", "futures", "copper"),
    ("PL1!", "Platinum Futures", "futures", "platinum"),
    ("ZC1!", "Corn Futures", "futures", "corn"),
    ("ZW1!", "Wheat Futures", "futures", "wheat"),
    ("ZS1!", "Soybean Futures", "futures", "soybeans soy"),
    ("KC1!", "Coffee Futures", "futures", "coffee"),
    ("LE1!", "Live Cattle Futures", "futures", "cattle"),
    ("ES1!", "E-mini S&P 500 Futures", "futures", "s&p sp500 spx es"),
    ("NQ1!", "E-mini Nasdaq-100 Futures", "futures", "nasdaq ndx nq"),
    ("YM1!", "E-mini Dow Futures", "futures", "dow"),
    ("RTY1!", "E-mini Russell 2000 Futures", "futures", "russell"),
    ("ZT1!", "2-Year T-Note Futures", "futures", "2 year treasury note"),
    ("ZN1!", "10-Year T-Note Futures", "futures", "10 year treasury note"),
    ("ZB1!", "30-Year T-Bond Futures", "futures", "30 year treasury bond"),
    ("VX1!", "VIX Futures", "futures", "vix volatility"),
    ("SPX", "S&P 500 Index", "index", "s&p sp500"),
    ("NDX", "Nasdaq-100 Index", "index", "nasdaq"),
    ("DJI", "Dow Jones Industrial Average", "index", "dow"),
    ("VIX", "CBOE Volatility Index", "index", "volatility"),
    ("DXY", "US Dollar Index", "index", "dollar"),
    ("US03MY", "US 3-Month Yield", "bond", "3 month 3m treasury bill"),
    ("US01Y", "US 1-Year Yield", "bond", "1 year 1y treasury"),
    ("US02Y", "US 2-Year Yield", "bond", "2 year 2y treasury"),
    ("US05Y", "US 5-Year Yield", "bond", "5 year 5y treasury"),
    ("US10Y", "US 10-Year Yield", "bond", "10 year 10y treasury"),
    ("US20Y", "US 20-Year Yield", "bond", "20 year 20y treasury"),
    ("US30Y", "US 30-Year Yield", "bond", "30 year 30y treasury"),
    ("DE10Y", "Germany 10-Year Yield", "bond", "bund germany"),
    ("JP10Y", "Japan 10-Year Yield", "bond", "jgb japan"),
    ("GB10Y", "UK 10-Year Gilt Yield", "bond", "gilt uk"),
    ("CN10Y", "China 10-Year Yield", "bond", "china"),
    ("EURUSD=X", "Euro / US Dollar", "FX", "euro eur eurusd"),
    ("USDJPY=X", "US Dollar / Japanese Yen", "FX", "yen jpy usdjpy"),
    ("GBPUSD=X", "British Pound / US Dollar", "FX", "pound sterling gbp gbpusd cable"),
    ("COINBASE:BTCUSD", "Bitcoin / US Dollar", "crypto", "bitcoin btc"),
    ("COINBASE:ETHUSD", "Ethereum / US Dollar", "crypto", "ethereum eth"),
    ("COINBASE:SOLUSD", "Solana / US Dollar", "crypto", "solana sol"),
];

const BY_CODE: &[(&str, &str, &str)] = &[
    ("NMS", "🇺🇸", "NASDAQ"),
    ("NGM", "🇺🇸", "NASDAQ"),
    ("NCM", "🇺🇸", "NASDAQ"),
    ("NAS", "🇺🇸", "NASDAQ"),
    ("NYQ", "🇺🇸", "NYSE"),
    ("PCX", "🇺🇸", "NYSE Arca"),
    ("ASE", "🇺🇸", "NYSE American"),
    ("BTS", "🇺🇸", "Cboe BZX"),
    ("PNK", "🇺🇸", "OTC"),
    ("OQB", "🇺🇸", "OTC"),
    ("OQX", "🇺🇸", "OTC"),
    ("JPX", "🇯🇵", "Tokyo"),
    ("TYO", "🇯🇵", "Tokyo"),
    ("OSA", "🇯🇵", "Osaka"),
    ("TAI", "🇹🇼", "Taiwan"),
    ("TWO", "🇹🇼", "Taipei Exchange"),
    ("KSC", "🇰🇷", "Korea"),
    ("KOE", "🇰🇷", "KOSDAQ"),
    ("HKG", "🇭🇰", "Hong Kong"),
    ("SHH", "🇨🇳", "Shanghai"),
    ("SHZ", "🇨🇳", "Shenzhen"),
    ("LSE", "🇬🇧", "London"),
    ("IOB", "🇬🇧", "London IOB"),
    ("GER", "🇩🇪", "Xetra"),
    ("FRA", "🇩🇪", "Frankfurt"),
    ("XETRA", "🇩🇪", "Xetra"),
    ("STU", "🇩🇪", "Stuttgart"),
    ("PAR", "🇫🇷", "Euronext Paris"),
    ("AMS", "🇳🇱", "Euronext Amsterdam"),
    ("BRU", "🇧🇪", "Euronext Brussels"),
    ("MIL", "🇮🇹", "Milan"),
    ("MCE", "🇪🇸", "Madrid"),
    ("EBS", "🇨🇭", "SIX Swiss"),
    ("STO", "🇸🇪", "Stockholm"),
    ("CPH", "🇩🇰", "Copenhagen"),
    ("OSL", "🇳🇴", "Oslo"),
    ("HEL", "🇫🇮", "Helsinki"),
    ("TOR", "🇨🇦", "Toronto"),
    ("VAN", "🇨🇦", "TSX Venture"),
    ("CNQ", "🇨🇦", "CSE"),
    ("ASX", "🇦🇺", "ASX"),
    ("NZE", "🇳🇿", "NZX"),
    ("NSI", "🇮🇳", "India NSE"),
    ("BSE", "🇮🇳", "India BSE"),
    ("SES", "🇸🇬", "Singapore"),
    ("SAO", "🇧🇷", "B3 São Paulo"),
    ("MEX", "🇲🇽", "Mexico"),
    ("JNB", "🇿🇦", "Johannesburg"),
    ("TLV", "🇮🇱", "Tel Aviv"),
    ("SAU", "🇸🇦", "Saudi"),
    ("CME", "🇺🇸", "CME"),
    ("NYM", "🇺🇸", "NYMEX"),
    ("CMX", "🇺🇸", "COMEX"),
    ("CBT", "🇺🇸", "CBOT"),
    ("NYB", "🇺🇸", "ICE US"),
    ("ICE", "🇺🇸", "ICE"),
    ("CBO", "🇺🇸", "Cboe"),
    ("CCY", "🌐", "FX"),
    ("CCC", "🌐", "Crypto"),
    ("SNP", "🇺🇸", "S&P"),
    ("DJI", "🇺🇸", "Dow Jones"),
    ("WCB", "🇺🇸", "Cboe"),
    ("NIM", "🇺🇸", "NASDAQ"),
];

const BY_SUFFIX: &[(&str, &str, &str)] = &[
    ("T", "🇯🇵", "Tokyo"),
    ("TW", "🇹🇼", "Taiwan"),
    ("TWO", "🇹🇼", "Taipei Exchange"),
    ("KS", "🇰🇷", "Korea"),
    ("KQ", "🇰🇷", "KOSDAQ"),
    ("HK", "🇭🇰", "Hong Kong"),
    ("SS", "🇨🇳", "Shanghai"),
    ("SZ", "🇨🇳", "Shenzhen"),
    ("L", "🇬🇧", "London"),
    ("DE", "🇩🇪", "Xetra"),
    ("F", "🇩🇪", "Frankfurt"),
    ("PA", "🇫🇷", "Euronext Paris"),
    ("AS", "🇳🇱", "Euronext Amsterdam"),
    ("MI", "🇮🇹", "Milan"),
    ("MC", "🇪🇸", "Madrid"),
    ("SW", "🇨🇭", "SIX Swiss"),
    ("TO", "🇨🇦", "Toronto"),
    ("V", "🇨🇦", "TSX Venture"),
    ("AX", "🇦🇺", "ASX"),
    ("NS", "🇮🇳", "India NSE"),
    ("BO", "🇮🇳", "India BSE"),
    ("SI", "🇸🇬", "Singapore"),
    ("SA", "🇧🇷", "B3 São Paulo"),
    ("ST", "🇸🇪", "Stockholm"),
    ("CO", "🇩🇰", "Copenhagen"),
    ("OL", "🇳🇴", "Oslo"),
    ("HE", "🇫🇮", "Helsinki"),
    ("TA", "🇮🇱", "Tel Aviv"),
];
fn flag(p: &(&str, &str, &str)) -> String {
    format!("{} {}", p.1, p.2)
}

/// Where a symbol trades, as a short name with a country flag ("🇯🇵 Tokyo", "🇺🇸 NASDAQ"). `code` is Yahoo's
/// exchange code when known; otherwise it's worked out from the symbol.
pub fn exchange_name(symbol: &str, code: Option<&str>, display: Option<&str>, now: Now) -> String {
    if let Some(c) = code.map(str::to_uppercase) {
        if let Some(p) = BY_CODE.iter().find(|p| p.0 == c) {
            if c == "CCC" || c == "CCY" {
                return format!("{} {}", p.1, display.unwrap_or(p.2));
            }
            return flag(p);
        }
    }
    if symbols::cap_series(symbol).is_some() {
        return "🌐 CoinMarketCap".into();
    }
    if let Some((exch, _, _)) = symbols::crypto_parts(symbol) {
        let e = if exch.is_empty() { "Crypto".to_string() } else { titlecase(&exch).replace("Okx", "OKX") };
        return format!("🌐 {e}");
    }
    if symbols::dvol_currency(symbol).is_some() {
        return "🌐 Deribit".into();
    }
    if symbols::fred_series(symbol).is_some() {
        return "🇺🇸 FRED".into();
    }
    if symbols::cnbc_symbol(symbol).is_some() {
        return "🌐 Bonds (CNBC)".into();
    }
    let y = symbols::yahoo(symbol, now);
    let fut = FuturesInfo::of(symbol, now).or_else(|| y.strip_suffix("=F").and_then(|r| FuturesInfo::of(&format!("{r}1!"), now)));
    if let Some(f) = fut {
        return format!("🇺🇸 {}", f.exchange);
    }
    if y.ends_with("=F") || symbol.ends_with('!') {
        return format!("🇺🇸 Futures{}", display.map(|d| format!(" · {d}")).unwrap_or_default());
    }
    if y.ends_with("=X") {
        return "🌐 FX".into();
    }
    if let Some(dot) = y.rfind('.') {
        if let Some(p) = BY_SUFFIX.iter().find(|p| p.0 == &y[dot + 1..]) {
            return flag(p);
        }
    }
    if let Some(d) = display.filter(|d| !d.is_empty()) {
        return d.to_string();
    }
    if y.starts_with('^') { "Index".into() } else { String::new() }
}

fn titlecase(s: &str) -> String {
    let l = s.to_lowercase();
    let mut c = l.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

/// The kind of instrument a bare symbol is ("crypto", "bond", "futures", "FX", "index", "econ" or "").
pub fn instrument_kind(s: &str, now: Now) -> &'static str {
    if symbols::crypto_product(s).is_some() {
        return "crypto";
    }
    if symbols::cnbc_symbol(s).is_some() {
        return "bond";
    }
    if s.ends_with("1!") || s.ends_with("2!") || s.ends_with("=F") || FuturesInfo::of(s, now).is_some() {
        return "futures";
    }
    if s.ends_with("=X") {
        return "FX";
    }
    if symbols::yahoo(s, now).starts_with('^') {
        return "index";
    }
    if symbols::fred_series(s).is_some() {
        return "econ";
    }
    ""
}

/// Name of a built-in instrument, e.g. US10Y → "US 10-Year Yield".
pub fn built_in_name(s: &str) -> Option<&'static str> {
    let u = s.to_uppercase();
    BUILT_IN.iter().find(|r| r.0.to_uppercase() == u || symbols::display(r.0).to_uppercase() == u).map(|r| r.1)
}

/// Adds a hit, or gives a known one the name a later source has when it had none.
pub fn add_hit(out: &mut Vec<SearchHit>, h: SearchHit) {
    if let Some(e) = out.iter_mut().find(|e| e.symbol == h.symbol) {
        if e.name.is_empty() && !h.name.is_empty() {
            e.name = h.name;
            e.exchange = h.exchange;
            if e.kind.is_empty() {
                e.kind = h.kind;
            }
        }
    } else {
        out.push(h);
    }
}

/// The instant part of a search: built-in instruments and the watchlists' symbols, with no network.
pub fn search_local(q: &str, watchlist: &[String], now: Now) -> Vec<SearchHit> {
    let raw = q.trim();
    if raw.is_empty() {
        return vec![];
    }
    let lq = raw.to_lowercase();
    let mut out = vec![];
    for (sym, name, kind, words) in BUILT_IN {
        let disp = symbols::display(sym).to_lowercase();
        if disp.starts_with(&lq)
            || sym.to_lowercase().starts_with(&lq)
            || (lq.chars().count() >= 2 && (name.to_lowercase().contains(&lq) || words.contains(lq.as_str())))
        {
            add_hit(&mut out, SearchHit { symbol: sym.to_string(), name: name.to_string(), exchange: exchange_name(sym, None, None, now), kind: kind.to_string() });
        }
    }
    for s in watchlist {
        if s.starts_with("###") || !symbols::display(s).to_lowercase().starts_with(&lq) {
            continue;
        }
        // Futures by what the contract is ("Corn · Dec 2026"), as the watchlist shows them.
        let name = built_in_name(s).map(str::to_string).or_else(|| crate::names::futures_label(s, now)).unwrap_or_default();
        add_hit(&mut out, SearchHit { symbol: s.clone(), name, exchange: exchange_name(s, None, None, now), kind: instrument_kind(s, now).into() });
    }
    out
}

/// Yahoo's search answer (v1/finance/search) as hits: crypto as Coinbase pairs, futures as continuous 1! symbols,
/// option contracts left out.
pub fn parse_yahoo_search(v: &Value, now: Now) -> Vec<SearchHit> {
    let mut out = vec![];
    for q in v["quotes"].as_array().into_iter().flatten() {
        let Some(s) = q["symbol"].as_str() else { continue };
        let ty = q["quoteType"].as_str().unwrap_or("");
        if ty == "OPTION" {
            continue;
        }
        let mut sym = s.to_string();
        let kind = match ty {
            "CRYPTOCURRENCY" => {
                sym = format!("COINBASE:{}", s.replace('-', ""));
                "crypto".to_string()
            }
            "FUTURE" => {
                if let Some(r) = s.strip_suffix("=F") {
                    sym = format!("{r}1!");
                }
                "futures".into()
            }
            "INDEX" => "index".into(),
            "CURRENCY" => "FX".into(),
            "ETF" => "ETF".into(),
            "MUTUALFUND" => "fund".into(),
            "EQUITY" => "stock".into(),
            other => other.to_lowercase(),
        };
        let mut name = q["shortname"].as_str().or(q["longname"].as_str()).unwrap_or("").to_string();
        // "Micro Gold Futures,Feb-2027": the continuous 1! symbol has no fixed month; drop it.
        if kind == "futures" {
            if let Some(i) = name.rfind(',') {
                let tail = name[i + 1..].trim();
                let b = tail.as_bytes();
                if b.len() >= 6 && b[0].is_ascii_uppercase() && b[1].is_ascii_lowercase() && b[2].is_ascii_lowercase() && b[3] == b'-' && b[4..].iter().all(u8::is_ascii_digit) {
                    name.truncate(i);
                }
            }
        }
        let exchange = exchange_name(s, q["exchange"].as_str(), q["exchDisp"].as_str(), now);
        add_hit(&mut out, SearchHit { symbol: sym, name, exchange, kind });
    }
    out
}

/// "CL1!", "6E1!", "BTC1!": a continuous future typed as root + 1!/2!.
pub fn is_continuous_future(q: &str) -> bool {
    let u = q.to_uppercase();
    let Some(root) = u.strip_suffix("1!").or_else(|| u.strip_suffix("2!")) else { return false };
    (1..=4).contains(&root.len()) && root.chars().all(|c| c.is_ascii_alphanumeric())
}

/// Crypto search hits, one per exchange that lists the coin (Store.search, step 3b): "BTC / US Dollar" on
/// "🌐 Kraken", perpetuals as "perp".
pub fn crypto_hits(pairs: &[crate::crypto::Pair]) -> Vec<SearchHit> {
    pairs
        .iter()
        .map(|p| SearchHit {
            symbol: p.symbol(),
            name: format!("{} / {}{}", p.base, if p.quote == "USD" { "US Dollar" } else { &p.quote }, if p.perp { " perpetual" } else { "" }),
            exchange: format!("🌐 {}", p.venue.title()),
            kind: if p.perp { "perp" } else { "crypto" }.into(),
        })
        .collect()
}
