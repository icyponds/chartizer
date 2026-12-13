//! Three-way JSON merge for synced config files (CloudSync.swift): watchlists.json, layouts.json, strategies.json,
//! portfolios.json, themes.json, settings.json, prefs.json. Each device keeps working on its local files; when a file
//! changed on both sides since the last sync (`base`), objects are merged key by key, arrays of objects with an "id"
//! item by item, arrays of strings by additions and removals; anything else takes the newer side.

use serde_json::{Map, Value};
use std::collections::{HashMap, HashSet};

/// The synced files and the keys that stay on each device.
pub const FILES: &[(&str, &[&str])] = &[
    ("watchlists.json", &["selectedListID"]),
    ("layouts.json", &["current"]),
    ("strategies.json", &[]),
    ("portfolios.json", &[]),
    ("themes.json", &[]),
    ("settings.json", &["symbol", "interval", "watchlistWidth", "compareSymbols", "provider", "zoom"]),
    ("prefs.json", &["watchlist.colWidths", "aiControl", "sync.enabled", "sync.bookmark", "options.columns", "options.columns.phone", "fin.tab"]),
];

/// Equality as Foundation's `isEqual` sees parsed JSON: numbers by value, and true / false equal to 1 / 0.
pub fn same(a: Option<&Value>, b: Option<&Value>) -> bool {
    match (a, b) {
        (None, None) => true,
        (Some(x), Some(y)) => equal(x, y),
        _ => false,
    }
}

fn as_number(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => n.as_f64(),
        Value::Bool(b) => Some(if *b { 1.0 } else { 0.0 }),
        _ => None,
    }
}

pub fn equal(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Null, Value::Null) => true,
        (Value::String(x), Value::String(y)) => x == y,
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| equal(p, q)),
        (Value::Object(x), Value::Object(y)) => x.len() == y.len() && x.iter().all(|(k, v)| y.get(k).is_some_and(|w| equal(v, w))),
        _ => match (as_number(a), as_number(b)) {
            (Some(x), Some(y)) => x == y,
            _ => false,
        },
    }
}

/// Merges `local` and `remote` (JSON text) against `base`, the version both started from. `local_only` keys of a
/// top-level object keep the local value.
pub fn merge_json(base: Option<&str>, local: &str, remote: &str, local_newer: bool, local_only: &[&str]) -> serde_json::Result<String> {
    let b: Option<Value> = base.and_then(|s| serde_json::from_str(s).ok());
    let l: Value = serde_json::from_str(local)?;
    let r: Value = serde_json::from_str(remote)?;
    let mut m = merge(b.as_ref(), &l, &r, local_newer);
    if let (Value::Object(d), Value::Object(ld)) = (&mut m, &l) {
        for k in local_only {
            match ld.get(*k) {
                Some(v) => {
                    d.insert(k.to_string(), v.clone());
                }
                None => {
                    d.remove(*k);
                }
            }
        }
    }
    serde_json::to_string_pretty(&m)
}

pub fn merge(b: Option<&Value>, l: &Value, r: &Value, local_newer: bool) -> Value {
    if equal(l, r) {
        return l.clone();
    }
    if same(Some(l), b) {
        return r.clone();
    }
    if same(Some(r), b) {
        return l.clone();
    }
    // Both changed.
    if let (Value::Object(ld), Value::Object(rd)) = (l, r) {
        let empty = Map::new();
        let bd = match b {
            Some(Value::Object(m)) => m,
            _ => &empty,
        };
        let mut out = Map::new();
        let keys: HashSet<&String> = ld.keys().chain(rd.keys()).collect();
        for k in keys {
            let bk = bd.get(k);
            match (ld.get(k), rd.get(k)) {
                // Deleted on one side: kept if edited on the other.
                (None, Some(rv)) => {
                    if !same(Some(rv), bk) || bk.is_none() {
                        out.insert(k.clone(), rv.clone());
                    }
                }
                (Some(lv), None) => {
                    if !same(Some(lv), bk) || bk.is_none() {
                        out.insert(k.clone(), lv.clone());
                    }
                }
                (Some(lv), Some(rv)) => {
                    out.insert(k.clone(), merge(bk, lv, rv, local_newer));
                }
                (None, None) => {}
            }
        }
        return Value::Object(out);
    }
    if let (Value::Array(la), Value::Array(ra)) = (l, r) {
        let empty = vec![];
        let ba = match b {
            Some(Value::Array(a)) => a,
            _ => &empty,
        };
        if let Some(m) = merge_by_id(ba, la, ra, local_newer) {
            return Value::Array(m);
        }
        if let Some(m) = merge_strings(ba, la, ra, local_newer) {
            return Value::Array(m);
        }
    }
    if local_newer { l.clone() } else { r.clone() }
}

fn by_id(a: &[Value]) -> Option<Vec<(String, Value)>> {
    a.iter()
        .map(|x| match x.get("id") {
            Some(Value::String(id)) if x.is_object() => Some((id.clone(), x.clone())),
            _ => None,
        })
        .collect()
}

fn sans_id(x: &Value) -> Option<Value> {
    let mut d = x.as_object()?.clone();
    d.remove("id");
    Some(Value::Object(d))
}

/// Arrays of objects with an "id" (watchlists, layouts, strategies): merged item by item.
fn merge_by_id(b: &[Value], l: &[Value], r: &[Value], local_newer: bool) -> Option<Vec<Value>> {
    let mut lb = by_id(l)?;
    let rb = by_id(r)?;
    let mut bb: HashMap<String, Value> = HashMap::new();
    for (id, v) in by_id(b).unwrap_or_default() {
        bb.entry(id).or_insert(v);
    }
    // First sync between two devices: items with the same name but different ids (each device's starter "Watchlist")
    // are the same item and take the folder's id; items without a name (moving averages) are the same item when
    // everything but the id is equal.
    if bb.is_empty() {
        let r_ids: HashSet<&String> = rb.iter().map(|x| &x.0).collect();
        for k in 0..lb.len() {
            let (id, item) = lb[k].clone();
            if r_ids.contains(&id) {
                continue;
            }
            let name = item.get("name").and_then(|n| n.as_str());
            let found = rb.iter().find(|(_, rv)| match name {
                Some(n) => rv.get("name").and_then(|x| x.as_str()) == Some(n),
                None => match (sans_id(rv), sans_id(&item)) {
                    (Some(a), Some(c)) => equal(&a, &c),
                    _ => false,
                },
            });
            let Some((mid, _)) = found else { continue };
            if lb.iter().any(|x| &x.0 == mid) {
                continue;
            }
            let Value::Object(mut d) = item else { continue };
            d.insert("id".into(), Value::String(mid.clone()));
            lb[k] = (mid.clone(), Value::Object(d));
        }
    }
    let first = |v: &[(String, Value)]| {
        let mut m: HashMap<String, Value> = HashMap::new();
        for (id, x) in v {
            m.entry(id.clone()).or_insert(x.clone());
        }
        m
    };
    let (lm, rm) = (first(&lb), first(&rb));
    let order: Vec<&String> =
        if local_newer { lb.iter().chain(rb.iter()).map(|x| &x.0).collect() } else { rb.iter().chain(lb.iter()).map(|x| &x.0).collect() };
    let mut seen = HashSet::new();
    let mut out = vec![];
    for id in order {
        if !seen.insert(id.clone()) {
            continue;
        }
        let bv = bb.get(id);
        match (lm.get(id), rm.get(id)) {
            (Some(lv), Some(rv)) => out.push(merge(bv, lv, rv, local_newer)),
            // Removed on the other side unless edited here.
            (Some(lv), None) => {
                if bv.is_none() || !same(Some(lv), bv) {
                    out.push(lv.clone())
                }
            }
            (None, Some(rv)) => {
                if bv.is_none() || !same(Some(rv), bv) {
                    out.push(rv.clone())
                }
            }
            (None, None) => {}
        }
    }
    Some(out)
}

fn strings(a: &[Value]) -> Option<Vec<String>> {
    a.iter().map(|x| x.as_str().map(String::from)).collect()
}

/// Arrays of strings (a watchlist's symbols): additions and removals from both sides.
fn merge_strings(b: &[Value], l: &[Value], r: &[Value], local_newer: bool) -> Option<Vec<Value>> {
    let ls = strings(l)?;
    let rs = strings(r)?;
    let bs: HashSet<String> = strings(b).unwrap_or_default().into_iter().collect();
    let (first, other) = if local_newer { (&ls, &rs) } else { (&rs, &ls) };
    let other_set: HashSet<&String> = other.iter().collect();
    let first_set: HashSet<&String> = first.iter().collect();
    // Drop what the other side removed.
    let mut out: Vec<String> = first.iter().filter(|s| !(bs.contains(*s) && !other_set.contains(s))).cloned().collect();
    // Add what the other side added, after the symbol it follows there.
    for (i, s) in other.iter().enumerate() {
        if first_set.contains(s) || bs.contains(s) {
            continue;
        }
        let anchor = if i > 0 { out.iter().position(|x| *x == other[i - 1]).map(|p| p + 1) } else { Some(0) };
        let at = anchor.unwrap_or(out.len()).min(out.len());
        out.insert(at, s.clone());
    }
    Some(out.into_iter().map(Value::String).collect())
}
