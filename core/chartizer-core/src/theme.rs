//! Themes and chart styles (Theme.swift, ChartTypes.swift). The built-in themes come from the Swift app's own
//! definitions, exported to `core/golden/themes.json`.

use crate::ta::{max2, min2};
use crate::Bar;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::OnceLock;

/// The app's base colors (Paper theme); other themes map these to their own.
pub mod palette {
    pub const BLUE: &str = "#2962FF";
    pub const ORANGE: &str = "#FF6D00";
    pub const PURPLE: &str = "#7E57C2";
    pub const TEAL: &str = "#00897B";
    pub const SKY: &str = "#2196F3";
    pub const MAGENTA: &str = "#9C27B0";
    pub const DARK_RED: &str = "#B71C1C";
    pub const GREEN: &str = "#43A047";
    pub const CORAL: &str = "#FF5252";
    pub const PINK: &str = "#EC407A";
    pub const VIOLET: &str = "#7B1FA2";
    pub const CYAN: &str = "#0091EA";
    pub const ROSE: &str = "#C51162";
    pub const AQUA: &str = "#00BFA5";
    pub const BROWN: &str = "#6D4C41";
    pub const UP: &str = "#089981";
    pub const DOWN: &str = "#F23645";
    pub const HIST_UP: &str = "#26A69A";
    pub const HIST_DOWN: &str = "#EF5350";
    pub const HIST_UP_SOFT: &str = "#B2DFDB";
    pub const HIST_DOWN_SOFT: &str = "#FFCDD2";
    pub const GRAY: &str = "#787B86";
    pub const SERIES: [&str; 15] = [BLUE, ORANGE, PURPLE, TEAL, SKY, MAGENTA, DARK_RED, GREEN, CORAL, PINK, VIOLET, CYAN, ROSE, AQUA, BROWN];
    /// Default moving average colors (EMA 20/50/100/200, SMA 20/50/100/200).
    pub const MOVING_AVERAGES: [&str; 8] = ["#7FE85A", "#EE8E3C", "#80EFF2", "#8E8E8E", "#3A8A26", "#DD3333", "#14147F", "#111111"];
    /// Compare lines, in order.
    pub const COMPARES: [&str; 6] = [ORANGE, VIOLET, CYAN, ROSE, AQUA, BROWN];
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ChartTheme {
    pub id: String,
    pub name: String,
    pub dark: bool,
    #[serde(default)]
    pub monospaced: bool,
    pub background: String,
    pub text: String,
    pub axis: String,
    pub separator: String,
    pub guide: String,
    pub tag: String,
    pub hover: String,
    pub up_body: String,
    pub down_body: String,
    pub up_border: String,
    pub down_border: String,
    pub up_wick: String,
    pub down_wick: String,
    pub line: String,
    pub up: String,
    pub down: String,
    pub vol_up: String,
    pub vol_down: String,
    pub vol_opacity: f64,
    pub hist_up_soft: String,
    pub hist_down_soft: String,
    pub change_up: String,
    pub change_down: String,
    pub series: Vec<String>,
    pub moving_averages: Vec<String>,
    pub profile_up: String,
    pub profile_down: String,
    pub profile_outline: String,
    pub poc: String,
    pub value_area: String,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
pub struct ThemeFamily {
    pub id: String,
    pub name: String,
    pub light: String,
    pub dark: String,
}

#[derive(Deserialize)]
struct ThemeData {
    themes: Vec<ChartTheme>,
    families: Vec<ThemeFamily>,
}

fn data() -> &'static ThemeData {
    static D: OnceLock<ThemeData> = OnceLock::new();
    D.get_or_init(|| serde_json::from_str(include_str!("../../golden/themes.json")).expect("themes.json"))
}

/// The built-in themes, light and dark variants.
pub fn builtin() -> &'static [ChartTheme] {
    &data().themes
}

/// The built-in families, in the order the picker shows them.
pub fn families() -> &'static [ThemeFamily] {
    &data().families
}

/// A built-in theme by id (Paper when unknown).
pub fn named(id: &str) -> &'static ChartTheme {
    builtin().iter().find(|t| t.id == id).unwrap_or(&builtin()[0])
}

impl ChartTheme {
    /// Extended-hours shading: a quiet warm gray, lighter on dark themes.
    pub fn session_tint(&self) -> &'static str {
        if self.dark { "#C9BBA8" } else { "#8A7A66" }
    }

    /// The family's id: every family has a light and a dark variant.
    pub fn family(&self) -> &str {
        if self.dark {
            self.id.strip_suffix("-dark").unwrap_or(&self.id)
        } else {
            self.id.strip_suffix("-light").unwrap_or(&self.id)
        }
    }

    /// This theme's color for a Paper color; any other color (the user's own) passes through.
    pub fn resolve(&self, hex: &str) -> String {
        if self.id == "paper" {
            return hex.to_string();
        }
        let h = hex.to_uppercase();
        let cycled = |v: &[String], k: usize| v[k % v.len().max(1)].clone();
        let mut hit: Option<String> = None;
        // Later entries win, as in the Swift dictionary.
        for (k, base) in palette::SERIES.iter().enumerate() {
            if *base == h && !self.series.is_empty() {
                hit = Some(cycled(&self.series, k));
            }
        }
        for (k, base) in palette::MOVING_AVERAGES.iter().enumerate() {
            if *base == h && !self.moving_averages.is_empty() {
                hit = Some(cycled(&self.moving_averages, k));
            }
        }
        for (base, v) in [
            (palette::UP, &self.up),
            (palette::DOWN, &self.down),
            (palette::HIST_UP, &self.vol_up),
            (palette::HIST_DOWN, &self.vol_down),
            (palette::HIST_UP_SOFT, &self.hist_up_soft),
            (palette::HIST_DOWN_SOFT, &self.hist_down_soft),
            (palette::GRAY, &self.guide),
        ] {
            if base == h {
                hit = Some(v.clone());
            }
        }
        hit.unwrap_or_else(|| hex.to_string())
    }

    /// The candle colors to draw with: a style field still at its shipped default takes the theme's color.
    pub fn apply(&self, s: &ChartStyle) -> ChartStyle {
        let d = ChartStyle::default();
        let mut o = s.clone();
        let pick = |cur: &str, def: &str, v: &str| if cur.to_uppercase() == def.to_uppercase() { v.to_string() } else { cur.to_string() };
        o.up_body = pick(&s.up_body, &d.up_body, &self.up_body);
        o.down_body = pick(&s.down_body, &d.down_body, &self.down_body);
        o.up_border = pick(&s.up_border, &d.up_border, &self.up_border);
        o.down_border = pick(&s.down_border, &d.down_border, &self.down_border);
        o.up_wick = pick(&s.up_wick, &d.up_wick, &self.up_wick);
        o.down_wick = pick(&s.down_wick, &d.down_wick, &self.down_wick);
        o.line_color = pick(&s.line_color, &d.line_color, &self.line);
        o.up_color = pick(&s.up_color, &d.up_color, &self.up);
        o.down_color = pick(&s.down_color, &d.down_color, &self.down);
        o
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum ChartType {
    #[serde(rename = "Bars")]
    Bars,
    #[serde(rename = "Candles")]
    Candles,
    #[serde(rename = "Hollow candles")]
    Hollow,
    #[serde(rename = "Heikin-Ashi")]
    HeikinAshi,
    #[serde(rename = "Volume candles")]
    VolumeCandles,
    #[serde(rename = "Line")]
    Line,
    #[serde(rename = "Line with markers")]
    LineMarkers,
    #[serde(rename = "Step line")]
    Step,
    #[serde(rename = "Area")]
    Area,
    #[serde(rename = "HLC area")]
    HlcArea,
    #[serde(rename = "Baseline")]
    Baseline,
    #[serde(rename = "Columns")]
    Columns,
    #[serde(rename = "High-low")]
    HighLow,
}

impl ChartType {
    pub const ALL: [ChartType; 13] = [
        ChartType::Bars,
        ChartType::Candles,
        ChartType::Hollow,
        ChartType::HeikinAshi,
        ChartType::VolumeCandles,
        ChartType::Line,
        ChartType::LineMarkers,
        ChartType::Step,
        ChartType::Area,
        ChartType::HlcArea,
        ChartType::Baseline,
        ChartType::Columns,
        ChartType::HighLow,
    ];
    pub fn name(self) -> &'static str {
        match self {
            ChartType::Bars => "Bars",
            ChartType::Candles => "Candles",
            ChartType::Hollow => "Hollow candles",
            ChartType::HeikinAshi => "Heikin-Ashi",
            ChartType::VolumeCandles => "Volume candles",
            ChartType::Line => "Line",
            ChartType::LineMarkers => "Line with markers",
            ChartType::Step => "Step line",
            ChartType::Area => "Area",
            ChartType::HlcArea => "HLC area",
            ChartType::Baseline => "Baseline",
            ChartType::Columns => "Columns",
            ChartType::HighLow => "High-low",
        }
    }
    pub fn from_name(s: &str) -> Option<ChartType> {
        Self::ALL.into_iter().find(|t| t.name() == s)
    }
    /// Types drawn from candle bodies (whose colors the candle settings control).
    pub fn uses_candles(self) -> bool {
        matches!(self, ChartType::Candles | ChartType::Hollow | ChartType::HeikinAshi | ChartType::VolumeCandles)
    }
    pub fn uses_line(self) -> bool {
        matches!(self, ChartType::Line | ChartType::LineMarkers | ChartType::Step | ChartType::Area | ChartType::HlcArea | ChartType::Baseline)
    }
}

/// The price series' look; saved in settings.json and in each layout.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ChartStyle {
    #[serde(rename = "type")]
    pub kind: ChartType,
    pub up_body: String,
    pub down_body: String,
    pub up_border: String,
    pub down_border: String,
    pub up_wick: String,
    pub down_wick: String,
    pub show_body: bool,
    pub show_border: bool,
    pub show_wick: bool,
    /// Bars, columns, hollow candles, high-low and baseline use these.
    pub up_color: String,
    pub down_color: String,
    /// Bars, high-low and baseline in the line color with gray fills instead of up/down colors.
    pub mono_bars: bool,
    /// Width of candle bodies and bars as a share of the space per bar.
    pub thickness: f64,
    pub line_color: String,
    pub line_width: f64,
    /// Fill under area / HLC area / baseline charts.
    pub area_opacity: f64,
    /// Baseline level as a share of the visible price range (0.5 = middle).
    pub baseline_level: f64,
}

impl Default for ChartStyle {
    fn default() -> Self {
        ChartStyle {
            kind: ChartType::Candles,
            up_body: "#FFFFFF".into(),
            down_body: "#000000".into(),
            up_border: "#000000".into(),
            down_border: "#000000".into(),
            up_wick: "#000000".into(),
            down_wick: "#000000".into(),
            show_body: true,
            show_border: true,
            show_wick: true,
            up_color: "#089981".into(),
            down_color: "#F23645".into(),
            mono_bars: true,
            thickness: 0.7,
            line_color: "#000000".into(),
            line_width: 1.5,
            area_opacity: 0.15,
            baseline_level: 0.5,
        }
    }
}

impl ChartStyle {
    /// Old settings files may lack newer keys, or hold a value of the wrong type: what's there and valid is used,
    /// defaults for the rest.
    pub fn from_value(v: &Value) -> ChartStyle {
        let mut s = ChartStyle::default();
        let st = |k: &str, d: &mut String| {
            if let Some(x) = v.get(k).and_then(|x| x.as_str()) {
                *d = x.to_string();
            }
        };
        let b = |k: &str, d: &mut bool| {
            if let Some(x) = v.get(k).and_then(|x| x.as_bool()) {
                *d = x;
            }
        };
        let n = |k: &str, d: &mut f64| {
            if let Some(x) = v.get(k).and_then(|x| x.as_f64()) {
                *d = x;
            }
        };
        if let Some(t) = v.get("type").and_then(|x| x.as_str()).and_then(ChartType::from_name) {
            s.kind = t;
        }
        st("upBody", &mut s.up_body);
        st("downBody", &mut s.down_body);
        st("upBorder", &mut s.up_border);
        st("downBorder", &mut s.down_border);
        st("upWick", &mut s.up_wick);
        st("downWick", &mut s.down_wick);
        b("showBody", &mut s.show_body);
        b("showBorder", &mut s.show_border);
        b("showWick", &mut s.show_wick);
        st("upColor", &mut s.up_color);
        st("downColor", &mut s.down_color);
        n("thickness", &mut s.thickness);
        st("lineColor", &mut s.line_color);
        n("lineWidth", &mut s.line_width);
        n("areaOpacity", &mut s.area_opacity);
        n("baselineLevel", &mut s.baseline_level);
        b("monoBars", &mut s.mono_bars);
        s
    }
}

impl<'de> Deserialize<'de> for ChartStyle {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        Ok(ChartStyle::from_value(&Value::deserialize(d)?))
    }
}

/// Heikin-Ashi bars: averaged candles that smooth out noise (drawing only; the axis keeps the real close).
pub fn heikin_ashi(b: &[Bar]) -> Vec<Bar> {
    let mut out: Vec<Bar> = Vec::with_capacity(b.len());
    for (i, x) in b.iter().enumerate() {
        let c = (x.open + x.high + x.low + x.close) / 4.0;
        let o = if i == 0 { (x.open + x.close) / 2.0 } else { (out[i - 1].open + out[i - 1].close) / 2.0 };
        out.push(Bar { time: x.time, open: o, high: max2(max2(x.high, o), c), low: min2(min2(x.low, o), c), close: c, volume: x.volume });
    }
    out
}

/// True when most of the last 200 bars have no range: a close-only feed, drawn as a line whatever the type.
/// `real_candles`: crypto and perpetual markets, whose single-trade minutes are real candles.
pub fn is_close_only(bars: &[Bar], real_candles: bool) -> bool {
    let n = bars.len().min(200);
    if n == 0 || real_candles {
        return false;
    }
    let flat = bars[bars.len() - n..].iter().filter(|b| b.high == b.low).count();
    flat as f64 / n as f64 > 0.8
}

/// A fixed price range as a stretch and shift of the auto-fitted one.
#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct PriceScale {
    pub stretch: f64,
    #[serde(default)]
    pub shift: f64,
}

impl PriceScale {
    pub fn apply(&self, lo: f64, hi: f64) -> (f64, f64) {
        let h = hi - lo;
        let mid = (hi + lo) / 2.0 + self.shift * h;
        let half = h * self.stretch / 2.0;
        (mid - half, mid + half)
    }
}
