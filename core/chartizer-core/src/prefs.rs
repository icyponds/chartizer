//! Settings the person changes in the Settings window (Defaults.swift, Store.swift), each with its shipped default.
//! Saved as flat keys in prefs.json with the Mac's names ("chart.timeZone", "chart.eth", …), and the appearance and
//! themes as in the Mac's settings.json ("appearance", "lightTheme", "darkTheme").

use serde_json::{json, Map, Value};

pub mod defaults {
    pub const APPEARANCE: &str = "system";
    pub const LIGHT_THEME: &str = "paper";
    pub const DARK_THEME: &str = "paper-dark";
    pub const TIME_ZONE: &str = "exchange";
    pub const SHOW_LOCAL_TIME: bool = true;
    pub const RIGHT_MARGIN: i64 = 6;
    pub const EXTENDED_HOURS: bool = true;
    pub const EXT_HOURS_COLOR: &str = "";
    pub const EXT_HOURS_OPACITY: f64 = 8.0;
    pub const FLASH_TICKS: bool = true;
    /// Plain name under futures symbols in the watchlist ("Corn · Dec 2026").
    pub const SHOW_FUTURES_NAMES: bool = true;
    /// Starred timeframes (chips beside the picker), as Interval.defaultFavorites.
    pub const FAVORITE_INTERVALS: [&str; 10] = ["5m", "15m", "1h", "4h", "D", "W", "M", "3M", "6M", "12M"];
}

#[derive(Clone, Debug, PartialEq)]
pub struct Prefs {
    /// "system", "light" or "dark".
    pub appearance: String,
    pub light_theme: String,
    pub dark_theme: String,
    /// timezones: "exchange", "utc", "local" or a zone id.
    pub time_zone: String,
    pub time_zone_recents: Vec<String>,
    /// Also show this device's time under the chart's (intraday).
    pub show_local_time: bool,
    /// Empty bars past the last one (0–50).
    pub right_margin: i64,
    /// Pre- and post-market bars on intraday stock charts.
    pub extended_hours: bool,
    /// Shading of extended hours: "" for the theme's tint, and its opacity in percent.
    pub ext_hours_color: String,
    pub ext_hours_opacity: f64,
    /// The email SEC EDGAR requests carry (earnings dates, filings); sent to SEC only.
    pub sec_contact: String,
    pub flash_ticks: bool,
    /// "watchlist.futuresNames".
    pub show_futures_names: bool,
    /// "tf.favorites": starred timeframes, always in the picker's order.
    pub favorite_intervals: Vec<String>,
    /// "chart.hidden": series hidden from the chart ("volume", "ma", "ma:<id>", "st:<id>", "cmp:<symbol>").
    pub hidden: Vec<String>,
}

impl Default for Prefs {
    fn default() -> Self {
        use defaults::*;
        Prefs {
            appearance: APPEARANCE.into(),
            light_theme: LIGHT_THEME.into(),
            dark_theme: DARK_THEME.into(),
            time_zone: TIME_ZONE.into(),
            time_zone_recents: vec![],
            show_local_time: SHOW_LOCAL_TIME,
            right_margin: RIGHT_MARGIN,
            extended_hours: EXTENDED_HOURS,
            ext_hours_color: EXT_HOURS_COLOR.into(),
            ext_hours_opacity: EXT_HOURS_OPACITY,
            sec_contact: String::new(),
            flash_ticks: FLASH_TICKS,
            show_futures_names: SHOW_FUTURES_NAMES,
            favorite_intervals: FAVORITE_INTERVALS.iter().map(|s| s.to_string()).collect(),
            hidden: vec![],
        }
    }
}

impl Prefs {
    /// Reads the keys present (others keep their current value), clamped and checked as the Mac app does.
    pub fn apply(&mut self, v: &Value) {
        let s = |k: &str| v.get(k).and_then(Value::as_str).map(str::to_string);
        let b = |k: &str| v.get(k).and_then(Value::as_bool);
        if let Some(a) = s("appearance").filter(|a| ["system", "light", "dark"].contains(&a.as_str())) {
            self.appearance = a;
        }
        // Built-in ids, or a custom theme's variant (dropped later if that theme doesn't exist).
        let known = |t: &String| crate::theme::builtin().iter().any(|x| &x.id == t) || t.starts_with(crate::theme::CUSTOM_PREFIX);
        if let Some(t) = s("lightTheme").filter(known) {
            self.light_theme = t;
        }
        if let Some(t) = s("darkTheme").filter(known) {
            self.dark_theme = t;
        }
        if let Some(z) = s("chart.timeZone").filter(|z| crate::timezones::is_valid(z)) {
            self.time_zone = z;
        }
        if let Some(a) = v.get("chart.timeZoneRecents").and_then(Value::as_array) {
            self.time_zone_recents = a.iter().filter_map(|x| x.as_str().map(str::to_string)).filter(|z| crate::timezones::is_valid(z)).take(6).collect();
        }
        if let Some(x) = b("chart.showLocalTime") {
            self.show_local_time = x;
        }
        if let Some(m) = v.get("chart.rightMargin").and_then(Value::as_f64) {
            self.right_margin = (m.round() as i64).clamp(0, 50);
        }
        if let Some(x) = b("chart.eth") {
            self.extended_hours = x;
        }
        if let Some(c) = s("chart.extHoursColor") {
            self.ext_hours_color = c;
        }
        if let Some(o) = v.get("chart.extHoursOpacity").and_then(Value::as_f64) {
            self.ext_hours_opacity = o.clamp(0.0, 100.0);
        }
        if let Some(c) = s("secContact") {
            self.sec_contact = c.trim().to_string();
        }
        if let Some(x) = b("flashTicks") {
            self.flash_ticks = x;
        }
        if let Some(x) = b("watchlist.futuresNames") {
            self.show_futures_names = x;
        }
        if let Some(a) = v.get("chart.hidden").and_then(Value::as_array) {
            self.hidden = a.iter().filter_map(|x| x.as_str().map(str::to_string)).collect();
        }
        if let Some(a) = v.get("tf.favorites").and_then(Value::as_array) {
            // As the Mac reads it: every timeframe the list names, in the picker's order (unknown names dropped).
            let names: Vec<&str> = a.iter().filter_map(Value::as_str).collect();
            self.favorite_intervals = crate::Interval::ALL.iter().filter(|i| names.contains(&i.name())).map(|i| i.name().to_string()).collect();
        }
    }

    pub fn is_hidden(&self, key: &str) -> bool {
        self.hidden.iter().any(|k| k == key)
    }

    /// Shows or hides a series (Store.toggleHidden).
    pub fn set_hidden(&mut self, key: &str, hidden: bool) {
        self.hidden.retain(|k| k != key);
        if hidden {
            self.hidden.push(key.to_string());
        }
    }

    /// Stars or unstars a timeframe (Store.toggleFavorite); the list stays in the picker's order.
    pub fn toggle_favorite(&mut self, name: &str) -> bool {
        let Some(iv) = crate::Interval::from_name(name) else { return false };
        let mut set: Vec<String> = self.favorite_intervals.clone();
        if let Some(k) = set.iter().position(|s| s == iv.name()) {
            set.remove(k);
        } else {
            set.push(iv.name().to_string());
        }
        self.favorite_intervals = crate::Interval::ALL.iter().filter(|i| set.iter().any(|s| s == i.name())).map(|i| i.name().to_string()).collect();
        true
    }

    pub fn to_json(&self) -> Value {
        json!({
            "appearance": self.appearance,
            "lightTheme": self.light_theme,
            "darkTheme": self.dark_theme,
            "chart.timeZone": self.time_zone,
            "chart.timeZoneRecents": self.time_zone_recents,
            "chart.showLocalTime": self.show_local_time,
            "chart.rightMargin": self.right_margin,
            "chart.eth": self.extended_hours,
            "chart.extHoursColor": self.ext_hours_color,
            "chart.extHoursOpacity": self.ext_hours_opacity,
            "secContact": self.sec_contact,
            "flashTicks": self.flash_ticks,
            "watchlist.futuresNames": self.show_futures_names,
            "tf.favorites": self.favorite_intervals,
            "chart.hidden": self.hidden,
        })
    }

    /// prefs.json's text with these values written over it (keys this app doesn't know are kept, for sync).
    pub fn merge_into(&self, file: &str) -> String {
        let mut m: Map<String, Value> = serde_json::from_str(file).ok().and_then(|v: Value| v.as_object().cloned()).unwrap_or_default();
        if let Value::Object(o) = self.to_json() {
            for (k, v) in o {
                m.insert(k, v);
            }
        }
        serde_json::to_string_pretty(&Value::Object(m)).unwrap_or_default()
    }

    /// The theme to draw with when the system is (or isn't) dark.
    pub fn theme_id(&self, system_dark: bool) -> &str {
        if self.is_dark(system_dark) { &self.dark_theme } else { &self.light_theme }
    }

    pub fn is_dark(&self, system_dark: bool) -> bool {
        match self.appearance.as_str() {
            "light" => false,
            "dark" => true,
            _ => system_dark,
        }
    }
}
