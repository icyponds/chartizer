//! Chart grids and saved layouts (Grid.swift, Layouts.swift): grid presets and cell frames, what the charts of a
//! grid follow from each other, and layouts.json edits in the Swift app's shapes.

use serde_json::{json, Value};

/// Cells per row, top to bottom; or per column, left to right, when `columns` is on.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct GridPreset {
    pub groups: Vec<usize>,
    pub columns: bool,
}

pub const MAX_CELLS: usize = 32;

impl GridPreset {
    pub fn single() -> GridPreset {
        GridPreset { groups: vec![1], columns: false }
    }

    pub fn new(groups: &[usize], columns: bool) -> GridPreset {
        GridPreset { groups: groups.to_vec(), columns }
    }

    pub fn custom(rows: usize, cols: usize) -> GridPreset {
        GridPreset { groups: vec![cols.max(1); rows.max(1)], columns: false }
    }

    pub fn count(&self) -> usize {
        self.groups.iter().sum()
    }

    /// "2 × 2", "1 / 2", "1 | 3".
    pub fn name(&self) -> String {
        let mut set = self.groups.clone();
        set.dedup();
        if self.groups.len() > 1 && set.len() == 1 && !self.columns {
            return format!("{} × {}", self.groups.len(), self.groups[0]);
        }
        self.groups.iter().map(|g| g.to_string()).collect::<Vec<_>>().join(if self.columns { " | " } else { " / " })
    }

    /// The presets offered, by number of charts (GridPreset.presets).
    pub fn presets() -> Vec<(usize, Vec<GridPreset>)> {
        let p = GridPreset::new;
        vec![
            (1, vec![GridPreset::single()]),
            (2, vec![p(&[2], false), p(&[1, 1], false)]),
            (3, vec![p(&[3], false), p(&[1, 1, 1], false), p(&[1, 2], false), p(&[2, 1], false), p(&[1, 2], true), p(&[2, 1], true)]),
            (4, vec![p(&[2, 2], false), p(&[4], false), p(&[1, 1, 1, 1], false), p(&[1, 3], false), p(&[3, 1], false), p(&[1, 3], true)]),
            (6, vec![p(&[3, 3], false), p(&[2, 2, 2], false)]),
            (8, vec![p(&[4, 4], false), p(&[2, 2, 2, 2], false)]),
            (9, vec![p(&[3, 3, 3], false)]),
            (12, vec![p(&[4, 4, 4], false), p(&[3, 3, 3, 3], false)]),
            (16, vec![p(&[4, 4, 4, 4], false)]),
        ]
    }

    /// From "2x2" / "3x3" (a debug hook) or a preset's name.
    pub fn parse(s: &str) -> Option<GridPreset> {
        let t = s.trim().to_lowercase().replace(' ', "");
        if let Some((r, c)) = t.split_once(['x', '×']) {
            let (r, c) = (r.parse::<usize>().ok()?, c.parse::<usize>().ok()?);
            if r * c >= 1 && r * c <= MAX_CELLS {
                return Some(GridPreset::custom(r, c));
            }
        }
        GridPreset::presets().into_iter().flat_map(|(_, v)| v).find(|p| p.name().replace(' ', "") == t)
    }

    pub fn to_json(&self) -> Value {
        json!({"groups": self.groups, "columns": self.columns})
    }

    pub fn from_json(v: &Value) -> Option<GridPreset> {
        let groups: Vec<usize> = v["groups"].as_array()?.iter().filter_map(|g| g.as_u64().map(|g| g as usize)).filter(|g| *g > 0).collect();
        if groups.is_empty() || groups.iter().sum::<usize>() > MAX_CELLS {
            return None;
        }
        Some(GridPreset { groups, columns: v["columns"].as_bool().unwrap_or(false) })
    }

    /// Each cell's frame (x, y, width, height) in a `w` × `h` area with `gap` between cells. `outer`: each row's
    /// (or column's) share; `inner`: each cell's share within its row. Missing or mismatched shares are even.
    pub fn frames(&self, w: f64, h: f64, gap: f64, outer: &[f64], inner: &[Vec<f64>]) -> Vec<(f64, f64, f64, f64)> {
        let n = self.groups.len();
        let shares = |given: Option<&[f64]>, k: usize| -> Vec<f64> {
            match given {
                Some(g) if g.len() == k && g.iter().all(|x| *x > 0.0) => {
                    let s: f64 = g.iter().sum();
                    g.iter().map(|x| x / s).collect()
                }
                _ => vec![1.0 / k as f64; k],
            }
        };
        let o = shares(Some(outer), n);
        let (major, minor) = if self.columns { (w, h) } else { (h, w) };
        let mut out = vec![];
        let mut at = 0.0;
        for (gi, &k) in self.groups.iter().enumerate() {
            let len = (major - gap * (n as f64 - 1.0)) * o[gi];
            let ii = shares(inner.get(gi).map(|v| v.as_slice()), k);
            let mut at2 = 0.0;
            for share in ii {
                let len2 = (minor - gap * (k as f64 - 1.0)) * share;
                out.push(if self.columns { (at, at2, len, len2) } else { (at2, at, len2, len) });
                at2 += len2 + gap;
            }
            at += len + gap;
        }
        out
    }
}

/// What the charts of one grid follow from each other (Defaults.gridSync).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GridSync {
    pub symbol: bool,
    pub interval: bool,
    pub crosshair: bool,
    pub time: bool,
}

impl Default for GridSync {
    fn default() -> Self {
        GridSync { symbol: false, interval: false, crosshair: true, time: false }
    }
}

impl GridSync {
    pub fn to_json(&self) -> Value {
        json!({"symbol": self.symbol, "interval": self.interval, "crosshair": self.crosshair, "time": self.time})
    }

    pub fn from_json(v: &Value) -> GridSync {
        let d = GridSync::default();
        let b = |k: &str, d: bool| v[k].as_bool().unwrap_or(d);
        GridSync { symbol: b("symbol", d.symbol), interval: b("interval", d.interval), crosshair: b("crosshair", d.crosshair), time: b("time", d.time) }
    }
}

/// The built-in "Default" layout's id (ChartLayout.defaultID).
pub const DEFAULT_LAYOUT_ID: &str = "00000000-0000-0000-0000-000000000001";

/// layouts.json: `{"layouts": […], "current": id, "includeSymbol": bool}` (LayoutFile.Contents).
#[derive(Clone, Debug, Default, PartialEq)]
pub struct LayoutFile {
    pub layouts: Vec<Value>,
    pub current: Option<String>,
    pub include_symbol: bool,
}

impl LayoutFile {
    pub fn parse(text: &str) -> LayoutFile {
        let v: Value = serde_json::from_str(text).unwrap_or(Value::Null);
        LayoutFile {
            layouts: v["layouts"].as_array().cloned().unwrap_or_default().into_iter().filter(|l| l["id"].is_string() && l["name"].is_string()).collect(),
            current: v["current"].as_str().map(str::to_string),
            include_symbol: v["includeSymbol"].as_bool().unwrap_or(false),
        }
    }

    pub fn to_json(&self) -> Value {
        let mut o = json!({"layouts": self.layouts, "includeSymbol": self.include_symbol});
        if let Some(c) = &self.current {
            o["current"] = json!(c);
        }
        o
    }

    pub fn current_id(&self) -> String {
        self.current.clone().filter(|c| c == DEFAULT_LAYOUT_ID || self.layouts.iter().any(|l| l["id"] == c.as_str())).unwrap_or(DEFAULT_LAYOUT_ID.into())
    }

    /// The names for the menu: Default first, then the saved ones, each with its id.
    pub fn menu(&self) -> Value {
        let mut v = vec![json!({"id": DEFAULT_LAYOUT_ID, "name": "Default", "builtIn": true})];
        v.extend(self.layouts.iter().map(|l| json!({"id": l["id"], "name": l["name"], "charts": l["grid"]["cells"].as_array().map(|c| c.len()).unwrap_or(1)})));
        json!({"layouts": v, "current": self.current_id(), "includeSymbol": self.include_symbol})
    }

    pub fn get(&self, id: &str) -> Option<&Value> {
        self.layouts.iter().find(|l| l["id"] == id)
    }

    /// One edit: `{"op":"saveAs","layout":{…}}` (with its id and name), `{"op":"save","id","layout"}` (keeps id and
    /// name), `{"op":"rename","id","name"}`, `{"op":"delete","id"}`, `{"op":"select","id"}`, `{"op":"includeSymbol","on"}`.
    /// False when nothing changed.
    pub fn apply(&mut self, op: &Value) -> bool {
        let id = op["id"].as_str().unwrap_or("");
        match op["op"].as_str().unwrap_or("") {
            "saveAs" => {
                let l = op["layout"].clone();
                let Some(lid) = l["id"].as_str().map(str::to_string) else { return false };
                if l["name"].as_str().map(str::trim).unwrap_or("").is_empty() {
                    return false;
                }
                self.layouts.push(l);
                self.current = Some(lid);
                true
            }
            "save" => {
                let Some(i) = self.layouts.iter().position(|l| l["id"] == id) else { return false };
                let mut l = op["layout"].clone();
                l["id"] = self.layouts[i]["id"].clone();
                l["name"] = self.layouts[i]["name"].clone();
                let changed = self.layouts[i] != l;
                self.layouts[i] = l;
                changed
            }
            "rename" => {
                let name = op["name"].as_str().unwrap_or("").trim().to_string();
                match self.layouts.iter_mut().find(|l| l["id"] == id) {
                    Some(l) if !name.is_empty() && l["name"] != name.as_str() => {
                        l["name"] = json!(name);
                        true
                    }
                    _ => false,
                }
            }
            "delete" => {
                let n = self.layouts.len();
                self.layouts.retain(|l| l["id"] != id);
                if self.current.as_deref() == Some(id) {
                    self.current = Some(DEFAULT_LAYOUT_ID.into());
                }
                self.layouts.len() != n
            }
            "select" => {
                if id != DEFAULT_LAYOUT_ID && self.get(id).is_none() || self.current.as_deref() == Some(id) {
                    return false;
                }
                self.current = Some(id.to_string());
                true
            }
            "includeSymbol" => {
                let on = op["on"].as_bool().unwrap_or(false);
                let changed = on != self.include_symbol;
                self.include_symbol = on;
                changed
            }
            _ => false,
        }
    }
}

/// The same chart setup, ignoring id and name and the ids inside (ChartLayout.sameSetup), for the "modified" dot.
pub fn same_setup(a: &Value, b: &Value) -> bool {
    fn strip(v: &Value) -> Value {
        let mut v = v.clone();
        if let Some(o) = v.as_object_mut() {
            o.remove("id");
            o.remove("name");
            o.remove("grid");
            for k in ["studies", "movingAverages"] {
                if let Some(a) = o.get_mut(k).and_then(Value::as_array_mut) {
                    for x in a {
                        if let Some(x) = x.as_object_mut() {
                            x.remove("id");
                        }
                    }
                }
            }
            if o.get("layers").map(|l| l.as_array().map(|a| a.is_empty()).unwrap_or(true)).unwrap_or(false) {
                o.remove("layers");
            }
        }
        v
    }
    let (mut x, y) = (strip(a), strip(b));
    // A layout without a symbol matches any symbol.
    for k in ["symbol", "compares"] {
        if y.get(k).is_none() {
            if let Some(o) = x.as_object_mut() {
                o.remove(k);
            }
        }
    }
    let mut y2 = y;
    for k in ["symbol", "compares"] {
        if x.get(k).is_none() {
            if let Some(o) = y2.as_object_mut() {
                o.remove(k);
            }
        }
    }
    x == y2
}
