//! The sync functions of `cz_call` (sync_call.rs): switch, folder, a pass, status, reset; and the `remote` flow the
//! Android app uses for picked folders.
use chartizer_ffi::call;
use serde_json::{json, Value};
use std::path::PathBuf;

fn temp(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("cz-synccall-{tag}-{}-{:?}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn c(v: Value) -> Value {
    let r = call(&v);
    assert!(r.get("error").is_none_or(Value::is_null) || v["fn"] == "syncCommit", "{v} → {r}");
    r
}

#[test]
fn switch_folder_pass_and_reset() {
    let (dev, folder) = (temp("dev"), temp("folder"));
    let d = dev.to_str().unwrap();
    std::fs::write(dev.join("watchlists.json"), r#"{"version":1,"watchlists":[{"id":"A","name":"Watchlist","symbols":["SPY"]}]}"#).unwrap();
    let s = c(json!({"fn":"syncStatus","localDir": d}));
    assert_eq!(s["state"], "off");
    assert_eq!(s["enabled"], false);
    assert_eq!(s["files"].as_array().unwrap().len(), 7);
    // Off: a pass does nothing.
    let r = c(json!({"fn":"syncNow","localDir": d}));
    assert_eq!(r["changes"], json!([]));
    assert!(!folder.join("watchlists.json").exists());
    let s = c(json!({"fn":"syncSet","localDir": d, "enabled": true}));
    if s["envFolder"] == false {
        assert_eq!(s["state"], "needsFolder");
    }
    let s = c(json!({"fn":"syncSet","localDir": d, "folder": folder.to_str().unwrap()}));
    assert_eq!(s["pickedFolder"], folder.to_str().unwrap());
    let stamp = c(json!({"fn":"syncStamp","localDir": d}))["stamp"].clone();
    let r = c(json!({"fn":"syncNow","localDir": d, "dir": folder.to_str().unwrap()}));
    assert_eq!(r["changes"], json!(["watchlists.json → folder"]));
    assert_eq!(r["state"], "idle");
    assert!(r["lastSync"].as_f64().unwrap() > 0.0);
    assert_eq!(r["stamp"], stamp);
    assert!(folder.join("watchlists.json").exists());
    // The other device's change comes back as a reload.
    std::fs::write(folder.join("watchlists.json"), r#"{"version":1,"watchlists":[{"id":"A","name":"Watchlist","symbols":["SPY","QQQ"]}]}"#).unwrap();
    let r = c(json!({"fn":"syncNow","localDir": d, "dir": folder.to_str().unwrap()}));
    assert_eq!(r["reload"], json!(["watchlists.json"]));
    assert_ne!(r["stamp"], stamp);
    assert!(std::fs::read_to_string(dev.join("watchlists.json")).unwrap().contains("QQQ"));
    // Saved in sync.json, which never syncs.
    assert!(dev.join("sync.json").exists() && !folder.join("sync.json").exists());
    let s = c(json!({"fn":"syncStatus","localDir": d}));
    assert_eq!(s["lastChanges"], json!(["watchlists.json ← folder"]));
    let s = c(json!({"fn":"syncSet","localDir": d, "reset": true}));
    assert_eq!(s["enabled"], false);
    assert_eq!(s["state"], "off");
    assert_eq!(s["pickedFolder"], folder.to_str().unwrap());
}

#[test]
fn remote_flow() {
    let dev = temp("saf");
    let d = dev.to_str().unwrap();
    std::fs::write(dev.join("prefs.json"), r#"{"chart.rightMargin": 6}"#).unwrap();
    c(json!({"fn":"syncSet","localDir": d, "enabled": true, "folder": "content://tree/x"}));
    let r = c(json!({"fn":"syncNow","localDir": d, "remote": {"prefs.json": {"text": null, "modified": 0}}}));
    assert_eq!(r["writeRemote"]["prefs.json"].as_str().map(|t| t.contains("rightMargin")), Some(true));
    // The write failed: the error shows and the next pass writes again.
    let s = call(&json!({"fn":"syncCommit","localDir": d, "error": "Permission denied"}));
    assert_eq!(s["state"], "error");
    assert_eq!(s["error"], "Permission denied");
    // (the last error shows until a pass succeeds)
    let r = call(&json!({"fn":"syncNow","localDir": d, "remote": {}}));
    let text = r["writeRemote"]["prefs.json"].as_str().unwrap().to_string();
    let s = c(json!({"fn":"syncCommit","localDir": d}));
    assert_eq!(s["state"], "idle");
    let r = c(json!({"fn":"syncNow","localDir": d, "remote": {"prefs.json": {"text": text, "modified": 1}}}));
    assert_eq!(r["writeRemote"], json!({}));
    assert_eq!(r["changes"], json!([]));
    c(json!({"fn":"syncCommit","localDir": d}));
}

#[test]
fn overlay() {
    let r = c(json!({"fn":"syncOverlay","file": r#"{"chartStyle":{"x":1},"studies":[1]}"#, "value": {"studies": []}}));
    let v: Value = serde_json::from_str(r["text"].as_str().unwrap()).unwrap();
    // Another device's keys are kept, and the keys the Mac's settings.json needs are added.
    assert_eq!(v["chartStyle"], json!({"x":1}));
    assert_eq!(v["studies"], json!([]));
    assert_eq!(v["locked"], json!(false));
    assert_eq!(v["drawings"], json!({}));
}
