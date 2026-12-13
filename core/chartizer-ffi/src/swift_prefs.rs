//! The Swift apps' preferences (`cz_swift_call`, `{"fn":"swift.<name>", …}`): the shipped defaults (Defaults.swift),
//! prefs.json's keys as the app reads them, and the file's text (chartizer_core::prefs). Swift keeps the file I/O and
//! the dictionary of what was saved; every typed read comes from the `resolved` map returned here.

use crate::swift_call::{st, R};
use chartizer_core::prefs;
use serde_json::{json, Map, Value};

pub fn dispatch(f: &str, v: &Value) -> Option<R> {
    let r = match f {
        "prefsDefaults" => Ok(prefs::shipped()),
        // {text} → {map: the file's contents or null when unreadable, resolved: every key as read}
        "prefsLoad" => {
            let m = prefs::parse_file(st(&v["text"]));
            let resolved = prefs::resolved(m.as_ref().unwrap_or(&Map::new()));
            Ok(json!({"map": m.map(Value::Object), "resolved": resolved}))
        }
        // {map} → {text: prefs.json's text, resolved}
        "prefsSave" => {
            let m = v["map"].as_object().cloned().unwrap_or_default();
            Ok(json!({"text": prefs::file_text(&m), "resolved": prefs::resolved(&m)}))
        }
        _ => return None,
    };
    Some(r)
}
