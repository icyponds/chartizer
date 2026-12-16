//! Folder sync (CloudSync.swift's engine): two devices sharing a temp folder converge, conflicts resolve as on the
//! Mac, and a folder the Mac wrote (tests/sync_mac, made with the Mac's own merge code) syncs to the same result.
use chartizer_core::sync::{self, local_name, sync_folder, FILES};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};

/// A fresh temp folder for one test, removed when the test ends (also when it fails).
struct Temp(PathBuf);
impl std::ops::Deref for Temp {
    type Target = std::path::Path;
    fn deref(&self) -> &std::path::Path {
        &self.0
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn temp(tag: &str) -> Temp {
    let d = std::env::temp_dir().join(format!("cz-sync-{tag}-{}-{:?}", std::process::id(), SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap().as_nanos()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    Temp(d)
}

fn at(secs: u64) -> SystemTime {
    SystemTime::UNIX_EPOCH + Duration::from_secs(secs)
}

fn touch(p: &Path, t: SystemTime) {
    std::fs::File::options().write(true).open(p).unwrap().set_modified(t).unwrap();
}

fn put(dir: &Path, name: &str, v: &Value, t: SystemTime) {
    let p = dir.join(name);
    std::fs::write(&p, serde_json::to_string_pretty(v).unwrap()).unwrap();
    touch(&p, t);
}

fn get(dir: &Path, name: &str) -> Value {
    serde_json::from_str(&std::fs::read_to_string(dir.join(name)).unwrap_or_else(|e| panic!("{name}: {e}"))).unwrap()
}

/// Same JSON: numbers by value, everything else exactly.
fn strict(a: &Value, b: &Value) -> bool {
    match (a, b) {
        (Value::Number(x), Value::Number(y)) => x.as_f64() == y.as_f64(),
        (Value::Array(x), Value::Array(y)) => x.len() == y.len() && x.iter().zip(y).all(|(p, q)| strict(p, q)),
        (Value::Object(x), Value::Object(y)) => x.len() == y.len() && x.iter().all(|(k, v)| y.get(k).is_some_and(|w| strict(v, w))),
        _ => a == b,
    }
}

fn sync(dev: &Path, folder: &Path) -> sync::Report {
    let (r, _, _) = sync_folder(dev, Some(folder), None);
    assert!(r.error.is_none(), "{:?}", r.error);
    r
}

fn symbols(v: &Value, name: &str) -> Vec<String> {
    v["watchlists"].as_array().unwrap().iter().find(|l| l["name"] == name).unwrap_or_else(|| panic!("no list {name} in {v}"))["symbols"]
        .as_array()
        .unwrap()
        .iter()
        .map(|s| s.as_str().unwrap().to_string())
        .collect()
}

fn list(id: &str, name: &str, syms: &[&str]) -> Value {
    json!({"id": id, "name": name, "symbols": syms})
}

#[test]
fn mac_folder_syncs_like_the_mac() {
    let fx = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/sync_mac");
    let (dev, folder) = (temp("mac-dev"), temp("mac-folder"));
    for e in std::fs::read_dir(fx.join("folder")).unwrap() {
        let e = e.unwrap();
        let p = folder.join(e.file_name());
        std::fs::copy(e.path(), &p).unwrap();
        touch(&p, at(1_700_000_060));
    }
    // The ports keep settings.json's chart part as chart.json.
    for e in std::fs::read_dir(fx.join("device")).unwrap() {
        let e = e.unwrap();
        let name = e.file_name().into_string().unwrap();
        let p = dev.join(local_name(&name));
        std::fs::copy(e.path(), &p).unwrap();
        touch(&p, at(1_700_000_100));
    }
    let r = sync(&dev, &folder);
    assert_eq!(
        r.changes,
        ["watchlists.json merged", "layouts.json ← folder", "portfolios.json ← folder", "themes.json merged", "settings.json merged", "prefs.json merged"],
    );
    for (name, _) in FILES {
        for (dir, sub, local) in [(&dev, "local", true), (&folder, "folder", false)] {
            let want = fx.join("expected").join(sub).join(name);
            let file = if local { local_name(name) } else { name };
            if !want.exists() {
                assert!(!dir.join(file).exists(), "{sub}/{file} shouldn't exist");
                continue;
            }
            let want: Value = serde_json::from_str(&std::fs::read_to_string(&want).unwrap()).unwrap();
            let got = get(dir, file);
            assert!(strict(&got, &want), "{sub}/{name}\n got {got}\nwant {want}");
        }
    }
    // The folder's previous copies are kept.
    for name in ["watchlists.json", "settings.json", "prefs.json", "themes.json"] {
        assert!(folder.join(format!("{name}.bak")).exists(), "{name}.bak");
    }
    // Device-only keys stay: this device's compares and the folder's per-device settings.
    let s = get(&dev, "chart.json");
    assert_eq!(s["compareSymbols"], json!(["IWM"]));
    assert!(s.get("symbol").is_none());
    // A second pass changes nothing.
    assert!(sync(&dev, &folder).changes.is_empty());
}

#[test]
fn two_devices_converge() {
    let (a, b, folder) = (temp("a"), temp("b"), temp("shared"));
    // Each device's first-run list (another id, the same name) and its own moving averages.
    put(&a, "watchlists.json", &json!({"version": 1, "selectedListID": "A", "watchlists": [list("A", "Watchlist", &["SPY", "QQQ", "AAPL"])]}), at(100));
    put(&b, "watchlists.json", &json!({"version": 1, "selectedListID": "B", "watchlists": [list("B", "Watchlist", &["SPY", "QQQ", "MSFT"]), list("B2", "Crypto", &["BTCUSD"])]}), at(110));
    put(&a, "prefs.json", &json!({"chart.rightMargin": 6, "aiControl": true}), at(100));
    put(&b, "prefs.json", &json!({"chart.rightMargin": 6, "appearance": "dark"}), at(110));
    put(&a, "chart.json", &json!({"studies": [], "movingAverages": [{"id": "MA", "kind": "ema", "length": 20, "colorHex": "#2962FF"}], "compareSymbols": ["QQQ"]}), at(100));
    put(&b, "chart.json", &json!({"studies": [], "movingAverages": [{"id": "MB", "kind": "ema", "length": 20, "colorHex": "#2962FF"}], "compareSymbols": []}), at(110));

    let ra = sync(&a, &folder);
    assert_eq!(ra.changes, ["watchlists.json → folder", "settings.json → folder", "prefs.json → folder"]);
    assert!(folder.join("settings.json").exists() && !folder.join("chart.json").exists());
    let rb = sync(&b, &folder);
    assert!(rb.reload.contains(&"watchlists.json".to_string()) && rb.reload.contains(&"chart.json".to_string()));
    sync(&a, &folder);
    for name in ["watchlists.json", "prefs.json"] {
        let (x, y) = (get(&a, name), get(&b, name));
        let f = get(&folder, name);
        // Same content apart from what stays on each device.
        let lo = sync::local_only(name);
        let strip = |mut v: Value| {
            for k in lo {
                v.as_object_mut().unwrap().remove(*k);
            }
            v
        };
        assert!(strict(&strip(x.clone()), &strip(y.clone())), "{name}: {x} vs {y}");
        assert!(strict(&strip(x), &strip(f)), "{name} folder");
    }
    // The starter lists became one (the folder's id), with both devices' symbols; the moving average isn't doubled.
    let w = get(&a, "watchlists.json");
    assert_eq!(w["watchlists"].as_array().unwrap().len(), 2);
    assert_eq!(w["watchlists"][0]["id"], "A");
    let mut s = symbols(&w, "Watchlist");
    s.sort();
    assert_eq!(s, ["AAPL", "MSFT", "QQQ", "SPY"]);
    assert_eq!(get(&b, "chart.json")["movingAverages"].as_array().unwrap().len(), 1);
    // Device-only keys: the selected list, the AI switch, compares.
    assert_eq!(get(&a, "watchlists.json")["selectedListID"], "A");
    assert_eq!(get(&b, "watchlists.json")["selectedListID"], "B");
    assert_eq!(get(&a, "prefs.json")["aiControl"], true);
    assert_eq!(get(&b, "chart.json")["compareSymbols"], json!([]));
    assert_eq!(get(&a, "chart.json")["compareSymbols"], json!(["QQQ"]));
    assert_eq!(get(&a, "prefs.json")["appearance"], "dark");

    // Edits on both sides: A adds NVDA, B removes MSFT from the same list; both change the right margin, B later
    // (newer than the folder's copy A's sync writes).
    let later = SystemTime::now() + Duration::from_secs(3600);
    let mut wa = get(&a, "watchlists.json");
    wa["watchlists"][0]["symbols"].as_array_mut().unwrap().push(json!("NVDA"));
    put(&a, "watchlists.json", &wa, at(200));
    let mut pa = get(&a, "prefs.json");
    pa["chart.rightMargin"] = json!(10);
    put(&a, "prefs.json", &pa, at(200));
    let mut wb = get(&b, "watchlists.json");
    let i = wb["watchlists"].as_array().unwrap().iter().position(|l| l["name"] == "Watchlist").unwrap();
    wb["watchlists"][i]["symbols"].as_array_mut().unwrap().retain(|s| s != "MSFT");
    put(&b, "watchlists.json", &wb, later);
    let mut pb = get(&b, "prefs.json");
    pb["chart.rightMargin"] = json!(12);
    put(&b, "prefs.json", &pb, later);
    sync(&a, &folder);
    let r = sync(&b, &folder);
    assert!(r.changes.contains(&"watchlists.json merged".to_string()), "{:?}", r.changes);
    sync(&a, &folder);
    for d in [&a, &b] {
        let s = symbols(&get(d, "watchlists.json"), "Watchlist");
        assert!(s.contains(&"NVDA".to_string()) && !s.contains(&"MSFT".to_string()), "{s:?}");
        // Both changed the same setting: the newer file (B's) wins.
        assert_eq!(get(d, "prefs.json")["chart.rightMargin"], 12);
    }

    // A deletes the Crypto list while B renames it: the edit is kept.
    let mut wa = get(&a, "watchlists.json");
    wa["watchlists"].as_array_mut().unwrap().retain(|l| l["name"] != "Crypto");
    put(&a, "watchlists.json", &wa, at(300));
    let mut wb = get(&b, "watchlists.json");
    for l in wb["watchlists"].as_array_mut().unwrap() {
        if l["name"] == "Crypto" {
            l["name"] = json!("Coins");
        }
    }
    put(&b, "watchlists.json", &wb, at(305));
    sync(&a, &folder);
    sync(&b, &folder);
    sync(&a, &folder);
    for d in [&a, &b] {
        assert_eq!(symbols(&get(d, "watchlists.json"), "Coins"), ["BTCUSD"]);
    }
    // A plain deletion on one side goes through.
    let mut wa = get(&a, "watchlists.json");
    wa["watchlists"].as_array_mut().unwrap().retain(|l| l["name"] != "Coins");
    put(&a, "watchlists.json", &wa, at(400));
    sync(&a, &folder);
    let r = sync(&b, &folder);
    assert_eq!(r.changes, ["watchlists.json ← folder"]);
    assert_eq!(get(&b, "watchlists.json")["watchlists"].as_array().unwrap().len(), 1);
    // Nothing left to do.
    assert!(sync(&a, &folder).changes.is_empty() && sync(&b, &folder).changes.is_empty());
}

/// Android's picked folders: the caller reads and writes the folder; the bases are saved only once that worked.
#[test]
fn remote_mode_retries_a_failed_write() {
    let (dev, folder) = (temp("saf-dev"), temp("saf-folder"));
    put(&dev, "prefs.json", &json!({"chart.rightMargin": 6}), at(100));
    let remote = |folder: &Path| -> HashMap<String, (Option<String>, SystemTime)> {
        FILES
            .iter()
            .map(|(n, _)| {
                let p = folder.join(n);
                (n.to_string(), (std::fs::read_to_string(&p).ok(), std::fs::metadata(&p).and_then(|m| m.modified()).unwrap_or(SystemTime::UNIX_EPOCH)))
            })
            .collect()
    };
    // The write fails: nothing saved as synced, so the next pass writes again.
    let (r, writes, _bases) = sync_folder(&dev, None, Some(&remote(&folder)));
    assert_eq!(r.changes, ["prefs.json → folder"]);
    assert_eq!(writes.len(), 1);
    let (_, writes, bases) = sync_folder(&dev, None, Some(&remote(&folder)));
    assert_eq!(writes.len(), 1, "retried");
    for (n, t) in &writes {
        sync::write_remote(&folder.join(n), t).unwrap();
    }
    sync::save_bases(&dev, &bases).unwrap();
    let (r, writes, _) = sync_folder(&dev, None, Some(&remote(&folder)));
    assert!(r.changes.is_empty() && writes.is_empty());
    // A change in the folder comes back as a local write.
    put(&folder, "prefs.json", &json!({"chart.rightMargin": 9}), at(500));
    let (r, writes, bases) = sync_folder(&dev, None, Some(&remote(&folder)));
    assert_eq!(r.reload, ["prefs.json"]);
    assert!(writes.is_empty());
    sync::save_bases(&dev, &bases).unwrap();
    assert_eq!(get(&dev, "prefs.json")["chart.rightMargin"], 9);
}

#[test]
fn overlay_keeps_other_devices_keys() {
    let t = sync::overlay(r##"{"chartStyle": {"up": "#FFF"}, "studies": [1]}"##, &json!({"studies": [], "magnet": true}));
    let v: Value = serde_json::from_str(&t).unwrap();
    // The keys the Mac's settings.json needs are added when missing, so the Mac can read the file.
    let mac = json!({"locked": false, "logScale": false, "percentScale": false, "inverted": false, "autoScale": true, "compareSymbols": [], "drawings": {}});
    let mut want = mac.clone();
    for (k, x) in [("chartStyle", json!({"up": "#FFF"})), ("studies", json!([])), ("magnet", json!(true))] {
        want[k] = x;
    }
    assert_eq!(v, want);
    let mut a = mac.clone();
    a["a"] = json!(1);
    assert_eq!(serde_json::from_str::<Value>(&sync::overlay("", &json!({"a": 1}))).unwrap(), a);
}

#[test]
fn unreachable_folder_is_an_error() {
    let dev = temp("gone");
    put(&dev, "prefs.json", &json!({}), at(1));
    let (r, _, _) = sync_folder(&dev, Some(&dev.join("no-such-drive/Chartizer")), None);
    assert!(r.error.is_some());
    assert!(!dev.join("no-such-drive").exists());
}

/// Settings export, then import of that fresh export: nothing changes, whatever way the files here were written (the
/// Mac's files keep "0.15" where the merge writes 0.14999999999999999, keys in their own order, other spacing). A real
/// difference still comes in, the file's value winning, and device-only keys stay this device's.
#[test]
fn reimporting_a_fresh_export_changes_nothing() {
    let dev = temp("reimport");
    let settings = "{\n  \"chartStyle\" : {\n    \"thickness\" : 0.7,\n    \"areaOpacity\" : 0.15\n  },\n  \"symbol\" : \"AAPL\",\n  \"interval\" : \"D\"\n}";
    let layouts = "{\"layouts\":[{\"name\":\"L1\",\"style\":{\"areaOpacity\":0.15}}],\"current\":\"L1\"}";
    let prefs = "{\n  \"aiControl\" : true,\n  \"flashTicks\" : false\n}";
    std::fs::write(dev.join(local_name("settings.json")), settings).unwrap();
    std::fs::write(dev.join("layouts.json"), layouts).unwrap();
    std::fs::write(dev.join("prefs.json"), prefs).unwrap();
    let export = sync::export_dir(&dev);
    assert_eq!(sync::import_dir(&dev, &export).unwrap(), Vec::<String>::new(), "a round trip changes no file");
    assert_eq!(std::fs::read_to_string(dev.join("layouts.json")).unwrap(), layouts, "and rewrites none");
    // One file by itself, as the Mac imports.
    assert_eq!(sync::import_file("settings.json", Some(settings), &sync::import_bundle(&export).unwrap().iter().find(|f| f.0 == "settings.json").unwrap().1).unwrap(), None);
    assert_eq!(sync::import_file("watchlists.json", None, "{}").unwrap().as_deref(), Some("{}"), "a file not here yet is taken as is");
    // A real change: the file's value comes in; this device's own keys (aiControl) stay.
    let other: Value = serde_json::from_str(&sync::export_bundle(&[
        ("prefs.json".into(), "{\"aiControl\": false, \"flashTicks\": true}".into()),
        ("settings.json".into(), settings.into()),
    ]))
    .unwrap();
    let changed = sync::import_dir(&dev, &other.to_string()).unwrap();
    assert_eq!(changed, vec!["prefs.json".to_string()]);
    let p = get(&dev, "prefs.json");
    assert_eq!(p["flashTicks"], json!(true));
    assert_eq!(p["aiControl"], json!(true), "device-only");
}
