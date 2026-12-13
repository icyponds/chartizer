//! cz_call's broker functions (Settings > Data sources), offline: no credential is set, so nothing touches the network.

use chartizer_ffi::call;
use serde_json::json;

#[test]
fn data_sources_page() {
    let dir = std::path::PathBuf::from(env!("CARGO_TARGET_TMPDIR")).join("broker-call");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let d = dir.display().to_string();

    let l = call(&json!({"fn": "brokerLoad", "localDir": d, "credentials": {}}));
    let rows = l["sources"].as_array().unwrap();
    assert_eq!(rows.len(), 6);
    assert_eq!(rows[0]["id"], "ibkr");
    assert!(rows.iter().all(|r| r["status"]["state"] == "notSetUp"));
    assert!(l["footer"].as_str().unwrap().contains("never places orders"));
    let schwab = rows.iter().find(|r| r["id"] == "schwab").unwrap();
    assert_eq!(schwab["flow"], "oauth2");
    assert_eq!(schwab["fields"][1]["kind"], "secret");

    let m = call(&json!({"fn": "brokerMove", "localDir": d, "broker": "schwab", "delta": -1}));
    assert_eq!(m["sources"][0]["id"], "schwab");
    let e = call(&json!({"fn": "brokerSetEnabled", "localDir": d, "broker": "alpaca", "enabled": false}));
    assert_eq!(e["sources"][5]["enabled"], false);
    let prefs = std::fs::read_to_string(dir.join("prefs.json")).unwrap();
    assert!(prefs.contains("\"data.sources\"") && prefs.contains("\"data.sources.off\""));
    let r = call(&json!({"fn": "brokerResetOrder", "localDir": d}));
    assert_eq!(r["sources"][0]["id"], "ibkr");

    let mobile = call(&json!({"fn": "brokerList", "mobile": true}));
    assert_eq!(mobile["sources"][5]["id"], "ibkr");
    assert_eq!(mobile["sources"][5]["available"], false);

    assert_eq!(call(&json!({"fn": "brokerStoreKey", "broker": "tradier"})), json!({"service": "Chartizer", "account": "broker.tradier"}));
    assert!(call(&json!({"fn": "brokerTest", "broker": "tradier"}))["error"].as_str().unwrap().contains("Not connected"));
    assert!(call(&json!({"fn": "brokerConnect", "broker": "nope"}))["error"].is_string());
    assert!(call(&json!({"fn": "brokerFinishOAuth", "broker": "schwab", "code": "x"}))["error"].as_str().unwrap().contains("Start"));
    assert!(call(&json!({"fn": "brokerConnect", "broker": "schwab", "values": {}}))["error"].is_string());
    let d2 = call(&json!({"fn": "brokerDisconnect", "broker": "tradier"}));
    assert_eq!(d2["deleteCredential"], true);
    assert_eq!(call(&json!({"fn": "brokerLabel", "symbol": "AAPL"}))["label"], serde_json::Value::Null);
    assert!(call(&json!({"fn": "brokerRoute", "symbol": "AAPL"}))["routes"]["quotes"].as_array().unwrap().is_empty());
}
