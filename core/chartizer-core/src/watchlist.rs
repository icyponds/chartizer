//! Watchlists (Watchlists.swift, Models.swift `Watchlist`): watchlists.json in the same format on every platform, so
//! files can be synced or imported between devices. "###NAME" rows are section headers.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Watchlist {
    /// An upper-case UUID, as Swift writes them.
    pub id: String,
    pub name: String,
    pub symbols: Vec<String>,
}

/// The "Portfolios" list's fixed id (kept up to date by the app; read-only in the watchlist).
pub const PORTFOLIOS_ID: &str = "0F0F0F0F-0000-4000-8000-00000000F0F0";

/// A section header row ("###STOCKS").
pub fn section(s: &str) -> Option<&str> {
    s.strip_prefix("###")
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WatchlistFile {
    #[serde(default = "one")]
    pub version: i64,
    pub watchlists: Vec<Watchlist>,
    #[serde(default, skip_serializing_if = "Option::is_none", rename = "selectedListID")]
    pub selected_list_id: Option<String>,
}

fn one() -> i64 {
    1
}

/// The first-run watchlist. `id` is the new list's id (the caller makes a UUID).
pub fn defaults(id: String) -> Vec<Watchlist> {
    let s = [
        "###INDICES", "SPY", "QQQ", "DIA", "IWM", "###STOCKS", "AAPL", "MSFT", "NVDA", "AMZN", "GOOGL", "META", "TSLA", "COST", "WMT",
        "###CRYPTO", "COINBASE:BTCUSD", "COINBASE:ETHUSD", "###MACRO", "US10Y", "GOLD", "USOIL", "DXY",
    ];
    vec![Watchlist { id, name: "Watchlist".into(), symbols: s.iter().map(|x| x.to_string()).collect() }]
}

/// A random (version 4) UUID in Swift's upper-case form, from `bytes` of randomness.
pub fn uuid_from(bytes: [u8; 16]) -> String {
    let mut b = bytes;
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;
    let h: String = b.iter().map(|x| format!("{x:02X}")).collect();
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

impl WatchlistFile {
    pub fn parse(json: &str) -> Option<WatchlistFile> {
        let f: WatchlistFile = serde_json::from_str(json).ok()?;
        if f.watchlists.is_empty() { None } else { Some(f) }
    }
    pub fn to_json(&self) -> String {
        serde_json::to_string_pretty(self).unwrap_or_default()
    }
}
