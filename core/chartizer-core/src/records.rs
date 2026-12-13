//! Indicators and moving averages as the apps save them, in the Swift app's Codable shapes (Study, MovingAverage), so
//! settings files and synced layouts read the same on every platform. Fields this port doesn't use yet are kept
//! as they were (`extra`), so a round trip through another platform loses nothing.

use crate::indicators::{MaKind, PriceSource, Study, StudyKind, StudyStyle};
use serde_json::{json, Map, Value};

/// A study with its id and the saved fields the Rust side doesn't model yet.
#[derive(Clone, Debug, PartialEq)]
pub struct StudyRecord {
    pub id: String,
    pub study: Study,
    pub pane_height: Option<f64>,
    pub extra: Map<String, Value>,
}

const STUDY_KEYS: [&str; 6] = ["id", "kind", "params", "colorHex", "paneHeight", "style"];

impl StudyRecord {
    pub fn new(kind: StudyKind, id: String) -> StudyRecord {
        StudyRecord { id, study: Study::new(kind), pane_height: None, extra: Map::new() }
    }

    pub fn from_json(v: &Value) -> Option<StudyRecord> {
        let kind = StudyKind::from_name(v.get("kind")?.as_str()?)?;
        let mut study = Study::new(kind);
        if let Some(p) = v.get("params").and_then(Value::as_array) {
            study.params = p.iter().filter_map(Value::as_f64).collect();
        }
        if let Some(c) = v.get("colorHex").and_then(Value::as_str) {
            study.color = c.to_string();
        }
        let mut extra = Map::new();
        if let Some(st) = v.get("style").and_then(Value::as_object) {
            let source = st.get("source").and_then(Value::as_str).and_then(PriceSource::from_name);
            let ma_type = st.get("maType").and_then(Value::as_str).and_then(MaKind::from_name);
            if source.is_some() || ma_type.is_some() {
                study.style = Some(StudyStyle { source, ma_type });
            }
            let rest: Map<String, Value> = st.iter().filter(|(k, _)| *k != "source" && *k != "maType").map(|(k, v)| (k.clone(), v.clone())).collect();
            if !rest.is_empty() {
                extra.insert("style".into(), Value::Object(rest));
            }
        }
        for (k, val) in v.as_object()? {
            if !STUDY_KEYS.contains(&k.as_str()) {
                extra.insert(k.clone(), val.clone());
            }
        }
        if kind == StudyKind::Vwap {
            if let Some(vw) = v.get("vw") {
                if let Ok(o) = crate::vwap::VwapOptions::from_json(vw) {
                    study.vwap = Some(o);
                }
            }
        }
        Some(StudyRecord {
            id: v.get("id").and_then(Value::as_str).unwrap_or_default().to_string(),
            study,
            pane_height: v.get("paneHeight").and_then(Value::as_f64),
            extra,
        })
    }

    pub fn to_json(&self) -> Value {
        let mut o = Map::new();
        o.insert("id".into(), json!(self.id));
        o.insert("kind".into(), json!(self.study.kind.name()));
        o.insert("params".into(), json!(self.study.params));
        o.insert("colorHex".into(), json!(self.study.color));
        if let Some(h) = self.pane_height {
            o.insert("paneHeight".into(), json!(h));
        }
        let mut style = self.extra.get("style").and_then(Value::as_object).cloned().unwrap_or_default();
        if let Some(st) = &self.study.style {
            if let Some(s) = st.source {
                style.insert("source".into(), json!(s.name()));
            }
            if let Some(m) = st.ma_type {
                style.insert("maType".into(), json!(m.name()));
            }
        }
        if !style.is_empty() {
            o.insert("style".into(), Value::Object(style));
        }
        for (k, v) in &self.extra {
            if k != "style" {
                o.insert(k.clone(), v.clone());
            }
        }
        Value::Object(o)
    }

    /// What a settings sheet shows: inputs with their names, color, source and MA type where the kind takes them.
    pub fn describe(&self) -> Value {
        let k = self.study.kind;
        json!({
            "id": self.id,
            "kind": k.name(),
            "short": k.short(),
            "overlay": k.overlay(),
            "color": self.study.color,
            "params": k.params().iter().enumerate().map(|(i, (name, def))| json!({"name": name, "value": self.study.p(i), "default": def})).collect::<Vec<_>>(),
            "source": k.default_source().map(|d| self.study.style.as_ref().and_then(|s| s.source).unwrap_or(d).name()),
            "sources": k.default_source().map(|_| PriceSource::ALL.iter().map(|s| s.name()).collect::<Vec<_>>()),
        })
    }

    /// Applies a settings sheet's changes: `{"params":[…],"color":"#…","source":"close"}` (each optional).
    pub fn update(&mut self, v: &Value) {
        if let Some(p) = v.get("params").and_then(Value::as_array) {
            let vals: Vec<f64> = p.iter().filter_map(Value::as_f64).collect();
            if vals.len() == self.study.kind.params().len() {
                self.study.params = vals;
            }
        }
        if let Some(c) = v.get("color").and_then(Value::as_str) {
            if c.starts_with('#') && (c.len() == 7 || c.len() == 9) {
                self.study.color = c.to_string();
            }
        }
        if let Some(src) = v.get("source").and_then(Value::as_str).and_then(PriceSource::from_name) {
            if self.study.kind.default_source().is_some() {
                let ma = self.study.style.as_ref().and_then(|s| s.ma_type);
                self.study.style = Some(StudyStyle { source: Some(src), ma_type: ma });
            }
        }
    }

    pub fn reset(&mut self) {
        let kind = self.study.kind;
        self.study = Study::new(kind);
        self.extra.remove("style");
    }
}

/// A moving average on the price chart (Models.swift `MovingAverage`).
#[derive(Clone, Debug, PartialEq)]
pub struct MovingAverage {
    pub id: String,
    pub kind: MaKind,
    pub length: usize,
    pub color: String,
    pub source: Option<PriceSource>,
    pub offset: Option<i64>,
    pub width: Option<f64>,
    pub dashed: Option<bool>,
}

impl MovingAverage {
    pub fn from_json(v: &Value) -> Option<MovingAverage> {
        Some(MovingAverage {
            id: v.get("id").and_then(Value::as_str).unwrap_or_default().to_string(),
            kind: MaKind::from_name(v.get("kind")?.as_str()?)?,
            length: v.get("length")?.as_u64()? as usize,
            color: v.get("colorHex")?.as_str()?.to_string(),
            source: v.get("source").and_then(Value::as_str).and_then(PriceSource::from_name),
            offset: v.get("offset").and_then(Value::as_i64),
            width: v.get("width").and_then(Value::as_f64),
            dashed: v.get("dashed").and_then(Value::as_bool),
        })
    }

    pub fn to_json(&self) -> Value {
        let mut o = Map::new();
        o.insert("id".into(), json!(self.id));
        o.insert("kind".into(), json!(self.kind.name()));
        o.insert("length".into(), json!(self.length));
        o.insert("colorHex".into(), json!(self.color));
        if let Some(s) = self.source {
            o.insert("source".into(), json!(s.name()));
        }
        if let Some(x) = self.offset {
            o.insert("offset".into(), json!(x));
        }
        if let Some(x) = self.width {
            o.insert("width".into(), json!(x));
        }
        if let Some(x) = self.dashed {
            o.insert("dashed".into(), json!(x));
        }
        Value::Object(o)
    }

    /// The shipped set (Defaults.swift), with ids made by `id(i)`.
    pub fn defaults(id: impl Fn(usize) -> String) -> Vec<MovingAverage> {
        crate::session::defaults::MOVING_AVERAGES
            .iter()
            .enumerate()
            .map(|(i, (k, n, c))| MovingAverage { id: id(i), kind: *k, length: *n, color: c.to_string(), source: None, offset: None, width: None, dashed: None })
            .collect()
    }

    pub fn label(&self) -> String {
        format!("{} {}", self.kind.name(), self.length)
    }
}
