//! The chart's time zone setting (TimeZones.swift ChartTimeZone): "exchange" (the symbol's market), "utc", "local"
//! (this device's) or a zone id, with the names the pickers show.

use crate::futures::Now;
use crate::symbols;
use chrono::{Offset, TimeZone, Utc};
use chrono_tz::Tz;

pub const EXCHANGE: &str = "exchange";
pub const UTC: &str = "utc";
pub const LOCAL: &str = "local";

fn now() -> f64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)
}

/// This device's zone (New York when the system doesn't say).
pub fn local_zone() -> Tz {
    iana_time_zone::get_timezone().ok().and_then(|id| id.parse().ok()).unwrap_or(chrono_tz::America::New_York)
}

/// The exchange's zone for a symbol.
pub fn exchange_zone(symbol: &str) -> Tz {
    use chrono_tz::*;
    if symbol.is_empty() {
        return America::New_York;
    }
    let up = symbol.to_uppercase();
    if symbols::crypto_product(symbol).is_some()
        || symbols::dvol_currency(symbol).is_some()
        || symbols::fred_series(symbol).is_some()
        || up.starts_with("CRYPTOCAP:")
    {
        return UTC;
    }
    if crate::expr::Expr::parse(symbol).is_some() {
        // A formula: the zone of its first symbol.
        let first = symbol.split(|c: char| "+-*/() ".contains(c)).find(|s| !s.is_empty()).unwrap_or("");
        return if first.is_empty() || first == symbol { America::New_York } else { exchange_zone(first) };
    }
    let y = symbols::yahoo(symbol, Now::new(now(), America::New_York));
    if y.ends_with("=X") {
        return UTC;
    }
    if y.ends_with("=F") || crate::futures::FuturesInfo::of(symbol, Now::new(now(), America::New_York)).is_some() {
        return America::Chicago;
    }
    let index = [
        ("^N225", "Asia/Tokyo"),
        ("^KS11", "Asia/Seoul"),
        ("^FTSE", "Europe/London"),
        ("^GDAXI", "Europe/Berlin"),
        ("^FCHI", "Europe/Paris"),
        ("^HSI", "Asia/Hong_Kong"),
        ("^STOXX50E", "Europe/Berlin"),
        ("^AXJO", "Australia/Sydney"),
    ];
    if let Some((_, z)) = index.iter().find(|(s, _)| *s == y) {
        return z.parse().unwrap_or(America::New_York);
    }
    if let Some(dot) = y.rfind('.') {
        let suffixes = [
            ("L", "Europe/London"), ("TO", "America/Toronto"), ("V", "America/Toronto"), ("DE", "Europe/Berlin"),
            ("F", "Europe/Berlin"), ("PA", "Europe/Paris"), ("AS", "Europe/Amsterdam"), ("BR", "Europe/Brussels"),
            ("MI", "Europe/Rome"), ("MC", "Europe/Madrid"), ("SW", "Europe/Zurich"), ("ST", "Europe/Stockholm"),
            ("OL", "Europe/Oslo"), ("CO", "Europe/Copenhagen"), ("HE", "Europe/Helsinki"), ("T", "Asia/Tokyo"),
            ("HK", "Asia/Hong_Kong"), ("SS", "Asia/Shanghai"), ("SZ", "Asia/Shanghai"), ("KS", "Asia/Seoul"),
            ("KQ", "Asia/Seoul"), ("TW", "Asia/Taipei"), ("SI", "Asia/Singapore"), ("AX", "Australia/Sydney"),
            ("NZ", "Pacific/Auckland"), ("NS", "Asia/Kolkata"), ("BO", "Asia/Kolkata"), ("SA", "America/Sao_Paulo"),
            ("MX", "America/Mexico_City"), ("JO", "Africa/Johannesburg"), ("TA", "Asia/Jerusalem"),
        ];
        if let Some((_, z)) = suffixes.iter().find(|(s, _)| *s == &y[dot + 1..]) {
            return z.parse().unwrap_or(America::New_York);
        }
    }
    America::New_York
}

/// The zone a setting means for a symbol.
pub fn zone(setting: &str, symbol: &str) -> Tz {
    match setting {
        EXCHANGE => exchange_zone(symbol),
        UTC => chrono_tz::UTC,
        LOCAL => local_zone(),
        id => id.parse().unwrap_or_else(|_| exchange_zone(symbol)),
    }
}

pub fn is_valid(setting: &str) -> bool {
    [EXCHANGE, UTC, LOCAL].contains(&setting) || setting.parse::<Tz>().is_ok()
}

fn seconds_from_gmt(tz: Tz, t: f64) -> i32 {
    Utc.timestamp_opt(t as i64, 0).single().map(|d| d.with_timezone(&tz).offset().fix().local_minus_utc()).unwrap_or(0)
}

/// "UTC−5", "UTC+5:30", "UTC".
pub fn offset(tz: Tz, t: f64) -> String {
    let s = seconds_from_gmt(tz, t);
    if s == 0 {
        return "UTC".into();
    }
    let (h, m) = (s.abs() / 3600, s.abs() % 3600 / 60);
    format!("UTC{}{h}{}", if s < 0 { "−" } else { "+" }, if m > 0 { format!(":{m:02}") } else { String::new() })
}

/// A zone id's city: "America/New_York" → "New York".
pub fn city(id: &str) -> String {
    id.rsplit('/').next().unwrap_or(id).replace('_', " ")
}

/// The setting's name in menus: "Exchange (New York, UTC−5)", "UTC", "Local (Berlin, UTC+1)", "Tokyo (UTC+9)".
pub fn title(setting: &str, symbol: &str) -> String {
    let tz = zone(setting, symbol);
    let t = now();
    match setting {
        EXCHANGE => {
            if tz == chrono_tz::UTC {
                "Exchange (UTC)".into()
            } else {
                format!("Exchange ({}, {})", city(tz.name()), offset(tz, t))
            }
        }
        UTC => "UTC".into(),
        LOCAL => format!("Local ({}, {})", city(tz.name()), offset(tz, t)),
        _ => format!("{} ({})", city(tz.name()), offset(tz, t)),
    }
}

/// Every zone id, or those matching a search (city, id, abbreviation-free offset like "utc+9").
pub fn search(query: &str) -> Vec<String> {
    let q = query.trim().to_lowercase();
    let t = now();
    chrono_tz::TZ_VARIANTS
        .iter()
        .filter(|z| {
            let n = z.name();
            n.contains('/') && !n.starts_with("Etc/") && !n.starts_with("SystemV/") && !n.starts_with("US/") && n.chars().next().is_some_and(|c| c.is_ascii_uppercase())
        })
        .filter(|z| q.is_empty() || z.name().to_lowercase().replace('_', " ").contains(&q) || offset(**z, t).to_lowercase().replace('−', "-").contains(&q))
        .map(|z| z.name().to_string())
        .collect()
}

/// Recently picked zones, newest first, at most 6 (prefs "chart.timeZoneRecents").
pub fn note_recent(recents: &[String], id: &str) -> Vec<String> {
    if [EXCHANGE, UTC, LOCAL].contains(&id) {
        return recents.to_vec();
    }
    std::iter::once(id.to_string()).chain(recents.iter().filter(|r| *r != id).cloned()).take(6).collect()
}
