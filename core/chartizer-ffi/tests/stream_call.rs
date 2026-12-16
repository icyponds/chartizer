//! The live-quote functions of `cz_call` (stream_call): a demo tick with a pre / post-market price, as the watchlist
//! reads it from streamPoll.
use chartizer_ffi::call;
use serde_json::json;
use std::sync::Mutex;

/// The stream is one per process: the tests take turns.
static TURN: Mutex<()> = Mutex::new(());

#[test]
fn injected_extended_hours_price_reaches_the_poll() {
    let _turn = TURN.lock().unwrap_or_else(|e| e.into_inner());
    call(&json!({"fn":"streamSet","symbols":["ZZEXT"],"demo":true,"active":false}));
    call(&json!({"fn":"streamInject","symbol":"ZZEXT","price":101.25,"previousClose":100.0,"ext":102.5,"extLabel":"post"}));
    let q = call(&json!({"fn":"streamPoll"}))["quotes"]["ZZEXT"].clone();
    assert_eq!(q, json!([101.25, 100.0, 102.5, "post"]));
    call(&json!({"fn":"streamInject","symbol":"ZZEXT","price":101.5,"ext":0,"extLabel":""}));
    let q = call(&json!({"fn":"streamPoll"}))["quotes"]["ZZEXT"].clone();
    assert_eq!(q[2], json!(null));
    call(&json!({"fn":"streamSet","symbols":[],"demo":true,"active":false}));
}

/// A FRED series where FRED needs a key (Linux, Windows, Android) and none is set: the row's reason in "missing".
#[test]
fn fred_row_without_a_key_says_why() {
    let _turn = TURN.lock().unwrap_or_else(|e| e.into_inner());
    call(&json!({"fn":"fredSetKey","key":null}));
    call(&json!({"fn":"streamSet","symbols":["FRED:UNRATE","ZZFRED"],"demo":true,"active":false}));
    call(&json!({"fn":"streamInject","symbol":"ZZFRED","price":10.0,"previousClose":9.0}));
    let p = call(&json!({"fn":"streamPoll"}));
    assert_eq!(p["missing"], json!({"FRED:UNRATE": "FRED key needed"}), "{p}");
    call(&json!({"fn":"streamSet","symbols":[],"demo":true,"active":false}));
}
