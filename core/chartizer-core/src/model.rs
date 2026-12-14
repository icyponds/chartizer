//! Market data types (Models.swift).

/// One OHLCV bar. `time` is seconds since 1970 (UTC), as Swift's `Date.timeIntervalSince1970`.
/// `repr(C)`: the Swift apps hand their `[Bar]` storage (six doubles a bar) to the direct calls as it is.
#[derive(Clone, Copy, Debug, PartialEq)]
#[repr(C)]
pub struct Bar {
    pub time: f64,
    pub open: f64,
    pub high: f64,
    pub low: f64,
    pub close: f64,
    pub volume: f64,
}

/// Chart timeframes (Models.swift, `Interval`). The names are what the toolbar shows and what settings save.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Interval {
    M1, M2, M3, M5, M10, M15, M30, M45,
    H1, H2, H3, H4, H6, H8, H12,
    D1, D2, D3, W1, W2, Mo1, Mo3, Mo6, Mo12,
}

impl Interval {
    pub const ALL: &'static [Interval] = &[
        Interval::M1, Interval::M2, Interval::M3, Interval::M5, Interval::M10, Interval::M15, Interval::M30, Interval::M45,
        Interval::H1, Interval::H2, Interval::H3, Interval::H4, Interval::H6, Interval::H8, Interval::H12,
        Interval::D1, Interval::D2, Interval::D3, Interval::W1, Interval::W2, Interval::Mo1, Interval::Mo3, Interval::Mo6, Interval::Mo12,
    ];

    pub fn name(self) -> &'static str {
        use Interval::*;
        match self {
            M1 => "1m", M2 => "2m", M3 => "3m", M5 => "5m", M10 => "10m", M15 => "15m", M30 => "30m", M45 => "45m",
            H1 => "1h", H2 => "2h", H3 => "3h", H4 => "4h", H6 => "6h", H8 => "8h", H12 => "12h",
            D1 => "D", D2 => "2D", D3 => "3D", W1 => "W", W2 => "2W", Mo1 => "M", Mo3 => "3M", Mo6 => "6M", Mo12 => "12M",
        }
    }

    pub fn from_name(s: &str) -> Option<Interval> {
        Self::ALL.iter().copied().find(|i| i.name() == s)
    }

    /// Minutes per bar for intraday timeframes.
    pub fn minutes(self) -> Option<i64> {
        use Interval::*;
        Some(match self {
            M1 => 1, M2 => 2, M3 => 3, M5 => 5, M10 => 10, M15 => 15, M30 => 30, M45 => 45,
            H1 => 60, H2 => 120, H3 => 180, H4 => 240, H6 => 360, H8 => 480, H12 => 720,
            _ => return None,
        })
    }

    pub fn days(self) -> Option<i64> {
        match self { Interval::D1 => Some(1), Interval::D2 => Some(2), Interval::D3 => Some(3), _ => None }
    }

    pub fn weeks(self) -> Option<i64> {
        match self { Interval::W1 => Some(1), Interval::W2 => Some(2), _ => None }
    }

    pub fn months(self) -> Option<u32> {
        match self { Interval::Mo1 => Some(1), Interval::Mo3 => Some(3), Interval::Mo6 => Some(6), Interval::Mo12 => Some(12), _ => None }
    }

    pub fn is_intraday(self) -> bool {
        self.minutes().is_some()
    }

    /// Largest base resolution (in minutes) from `supported` that divides this timeframe evenly (Interval.base): the
    /// largest supported one for daily and longer, 1 when none divides it.
    pub fn base(self, supported: &[i64]) -> i64 {
        match self.minutes() {
            None => supported.iter().copied().max().unwrap_or(1),
            Some(m) => supported.iter().copied().filter(|s| *s != 0 && m % s == 0).max().unwrap_or(1),
        }
    }

    /// Long name for the picker ("6 hours", "3 months (quarterly)"), as Interval.longName.
    pub fn long_name(self) -> String {
        let pl = |n: i64| if n == 1 { "" } else { "s" };
        if let Some(m) = self.minutes() {
            return if m < 60 { format!("{m} minute{}", pl(m)) } else { format!("{} hour{}", m / 60, if m == 60 { "" } else { "s" }) };
        }
        if let Some(d) = self.days() {
            return format!("{d} day{}", pl(d));
        }
        if let Some(w) = self.weeks() {
            return format!("{w} week{}", pl(w));
        }
        match self.months().unwrap_or(1) {
            3 => "3 months (quarterly)".into(),
            6 => "6 months (half-year)".into(),
            12 => "12 months (1 year)".into(),
            n => format!("{n} month{}", pl(n as i64)),
        }
    }

    /// The timeframe picker's groups (Interval.groups).
    pub const GROUPS: [(&'static str, &'static [Interval]); 5] = [
        ("Minutes", &[Interval::M1, Interval::M2, Interval::M3, Interval::M5, Interval::M10, Interval::M15, Interval::M30, Interval::M45]),
        ("Hours", &[Interval::H1, Interval::H2, Interval::H3, Interval::H4, Interval::H6, Interval::H8, Interval::H12]),
        ("Days", &[Interval::D1, Interval::D2, Interval::D3]),
        ("Weeks", &[Interval::W1, Interval::W2]),
        ("Months", &[Interval::Mo1, Interval::Mo3, Interval::Mo6, Interval::Mo12]),
    ];
}

/// The first instant of a local day, as Foundation's `Calendar.startOfDay` gives it: midnight, or where a clock change
/// skips midnight (Havana, Tehran, São Paulo in some years) the first time that exists that day.
pub fn day_start(d: chrono::NaiveDate, tz: chrono_tz::Tz) -> i64 {
    use chrono::TimeZone;
    let midnight = d.and_hms_opt(0, 0, 0).unwrap_or_default();
    for m in 0..=24 * 60 {
        if let Some(x) = tz.from_local_datetime(&(midnight + chrono::Duration::minutes(m))).earliest() {
            return x.timestamp();
        }
    }
    chrono::Utc.from_utc_datetime(&midnight).timestamp()
}
