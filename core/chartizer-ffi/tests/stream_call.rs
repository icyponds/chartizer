//! The live-quote functions of `cz_call` (stream_call): a demo tick with a pre / post-market price, as the watchlist
//! reads it from streamPoll.
use chartizer_ffi::call;
use serde_json::json;

#[test]
fn injected_extended_hours_price_reaches_the_poll() {
    call(&json!({"fn":"streamSet","symbols":["ZZEXT"],"demo":true,"active":false}));
    call(&json!({"fn":"streamInject","symbol":"ZZEXT","price":101.25,"previousClose":100.0,"ext":102.5,"extLabel":"post"}));
    let q = call(&json!({"fn":"streamPoll"}))["quotes"]["ZZEXT"].clone();
    assert_eq!(q, json!([101.25, 100.0, 102.5, "post"]));
    call(&json!({"fn":"streamInject","symbol":"ZZEXT","price":101.5,"ext":0,"extLabel":""}));
    let q = call(&json!({"fn":"streamPoll"}))["quotes"]["ZZEXT"].clone();
    assert_eq!(q[2], json!(null));
    call(&json!({"fn":"streamSet","symbols":[],"demo":true,"active":false}));
}
