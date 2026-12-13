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

/// A fresh random id (upper-case UUID) for lists, indicators and moving averages.
pub fn new_id() -> String {
    use std::hash::{BuildHasher, Hasher};
    use std::sync::atomic::{AtomicU64, Ordering};
    static N: AtomicU64 = AtomicU64::new(0);
    let mut b = [0u8; 16];
    for (k, chunk) in b.chunks_mut(8).enumerate() {
        let mut h = std::collections::hash_map::RandomState::new().build_hasher();
        h.write_u64(N.fetch_add(1, Ordering::Relaxed) ^ (k as u64) << 32);
        h.write_u128(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));
        chunk.copy_from_slice(&h.finish().to_le_bytes());
    }
    uuid_from(b)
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

// MARK: - Editing (WatchlistEdit.swift and Store's list editing). Sections are "###NAME" rows; a section holds every
// ticker below its header until the next header.

pub fn is_header(s: &str) -> bool {
    s.starts_with("###")
}

pub fn header(name: &str) -> String {
    format!("###{}", name.trim().to_uppercase())
}

impl Watchlist {
    pub fn is_portfolios(&self) -> bool {
        self.id == PORTFOLIOS_ID
    }

    pub fn sections(&self) -> Vec<String> {
        self.symbols.iter().filter_map(|s| section(s).map(String::from)).collect()
    }

    pub fn section_of(&self, symbol: &str) -> Option<String> {
        let i = self.symbols.iter().position(|s| s == symbol)?;
        self.symbols[..i].iter().rev().find(|s| is_header(s)).map(|s| s[3..].to_string())
    }

    fn end_of_section(&self, name: &str) -> Option<usize> {
        let h = self.symbols.iter().position(|s| *s == format!("###{name}"))?;
        Some(self.symbols[h + 1..].iter().position(|s| is_header(s)).map(|k| h + 1 + k).unwrap_or(self.symbols.len()))
    }

    /// Adds a ticker at the end of a section, or at the very end when `section` is None. No duplicates.
    pub fn add(&mut self, symbol: &str, section: Option<&str>) {
        if symbol.is_empty() || self.symbols.iter().any(|s| s == symbol) {
            return;
        }
        match section.and_then(|n| self.end_of_section(n)) {
            Some(at) => self.symbols.insert(at, symbol.to_string()),
            None => self.symbols.push(symbol.to_string()),
        }
    }

    pub fn remove(&mut self, symbol: &str) {
        self.symbols.retain(|s| s != symbol);
    }

    pub fn move_to_section(&mut self, symbol: &str, section: Option<&str>) {
        if !self.symbols.iter().any(|s| s == symbol) {
            return;
        }
        self.remove(symbol);
        self.add(symbol, section);
    }

    /// Moves the row at `from` so it lands at `to` (an index in the list after removal, as SwiftUI's move does
    /// with `to` counted before removal: `to` may be `len`).
    pub fn move_row(&mut self, from: usize, to: usize) {
        if from >= self.symbols.len() || to > self.symbols.len() {
            return;
        }
        let s = self.symbols.remove(from);
        let at = if to > from { to - 1 } else { to };
        self.symbols.insert(at.min(self.symbols.len()), s);
    }

    /// A new section at the end, or right above the row `before`.
    pub fn add_section(&mut self, name: &str, before: Option<&str>) {
        let h = header(name);
        if h.len() <= 3 || self.symbols.contains(&h) {
            return;
        }
        match before.and_then(|b| self.symbols.iter().position(|s| s == b)) {
            Some(i) => self.symbols.insert(i, h),
            None => self.symbols.push(h),
        }
    }

    pub fn rename_section(&mut self, old: &str, new: &str) {
        let h = header(new);
        if h.len() <= 3 || self.symbols.contains(&h) {
            return;
        }
        if let Some(i) = self.symbols.iter().position(|s| *s == format!("###{old}")) {
            self.symbols[i] = h;
        }
    }

    /// Removes the header only; its tickers join the section above.
    pub fn remove_section(&mut self, name: &str) {
        let h = format!("###{name}");
        self.symbols.retain(|s| *s != h);
    }

    /// Removes the header and every ticker in the section.
    pub fn delete_section_and_tickers(&mut self, name: &str) {
        let Some(h) = self.symbols.iter().position(|s| *s == format!("###{name}")) else { return };
        let end = self.end_of_section(name).unwrap_or(self.symbols.len());
        self.symbols.drain(h..end);
    }
}

/// A ticker as typed: trimmed and upper-cased (spaces inside formulas kept).
pub fn normalize(raw: &str) -> String {
    raw.trim().to_uppercase()
}

impl WatchlistFile {
    pub fn current_index(&self) -> usize {
        self.selected_list_id
            .as_ref()
            .and_then(|id| self.watchlists.iter().position(|w| &w.id == id))
            .unwrap_or(0)
    }

    pub fn current(&self) -> &Watchlist {
        &self.watchlists[self.current_index()]
    }

    /// Applies one edit, given as JSON (the shells' common format):
    /// `{"op":"add","symbol":"AAPL","section":"STOCKS"?,"list":id?}`, `remove`, `move` (`from`, `to`),
    /// `moveToSection` (`symbol`, `section`?), `addSection` (`name`, `before`?), `renameSection` (`old`, `name`),
    /// `removeSection` (`name`), `deleteSection` (`name`), `newList` (`name`, `id`), `renameList` (`id`, `name`),
    /// `deleteList` (`id`), `moveList` (`id`, `by`), `select` (`id`). Edits to the Portfolios list are ignored.
    /// Returns whether anything changed.
    pub fn apply(&mut self, op: &serde_json::Value) -> bool {
        let before = self.clone();
        let st = |k: &str| op.get(k).and_then(|v| v.as_str()).map(String::from);
        let target = st("list").and_then(|id| self.watchlists.iter().position(|w| w.id == id)).unwrap_or(self.current_index());
        let editable = !self.watchlists[target].is_portfolios();
        let w = &mut self.watchlists[target];
        match op.get("op").and_then(|v| v.as_str()).unwrap_or("") {
            "add" if editable => w.add(&normalize(&st("symbol").unwrap_or_default()), st("section").as_deref()),
            "remove" if editable => w.remove(&st("symbol").unwrap_or_default()),
            "move" if editable => {
                let n = |k: &str| op.get(k).and_then(|v| v.as_u64()).map(|x| x as usize);
                if let (Some(f), Some(t)) = (n("from"), n("to")) {
                    w.move_row(f, t)
                }
            }
            "moveToSection" if editable => w.move_to_section(&st("symbol").unwrap_or_default(), st("section").as_deref()),
            "addSection" if editable => w.add_section(&st("name").unwrap_or_default(), st("before").as_deref()),
            "renameSection" if editable => w.rename_section(&st("old").unwrap_or_default(), &st("name").unwrap_or_default()),
            "removeSection" if editable => w.remove_section(&st("name").unwrap_or_default()),
            "deleteSection" if editable => w.delete_section_and_tickers(&st("name").unwrap_or_default()),
            "newList" => {
                let name = st("name").map(|n| n.trim().to_string()).filter(|n| !n.is_empty()).unwrap_or("New list".into());
                if let Some(id) = st("id") {
                    self.watchlists.push(Watchlist { id: id.clone(), name, symbols: vec![] });
                    self.selected_list_id = Some(id);
                }
            }
            "renameList" => {
                let name = st("name").unwrap_or_default().trim().to_string();
                if let Some(w) = self.watchlists.iter_mut().find(|w| Some(&w.id) == st("id").as_ref() && !w.is_portfolios()) {
                    if !name.is_empty() {
                        w.name = name;
                    }
                }
            }
            "deleteList" => {
                if let Some(id) = st("id") {
                    if self.watchlists.len() > 1 && id != PORTFOLIOS_ID {
                        self.watchlists.retain(|w| w.id != id);
                        if self.selected_list_id.as_ref() == Some(&id) || !self.watchlists.iter().any(|w| Some(&w.id) == self.selected_list_id.as_ref()) {
                            self.selected_list_id = self.watchlists.first().map(|w| w.id.clone());
                        }
                    }
                }
            }
            "moveList" => {
                if let Some(i) = st("id").and_then(|id| self.watchlists.iter().position(|w| w.id == id)) {
                    let j = i as i64 + op.get("by").and_then(|v| v.as_i64()).unwrap_or(0);
                    if j >= 0 && (j as usize) < self.watchlists.len() {
                        self.watchlists.swap(i, j as usize);
                    }
                }
            }
            "select" => {
                if let Some(id) = st("id").filter(|id| self.watchlists.iter().any(|w| &w.id == id)) {
                    self.selected_list_id = Some(id);
                }
            }
            _ => {}
        }
        *self != before
    }
}
