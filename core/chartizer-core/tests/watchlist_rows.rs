//! One row per instrument: two names of the same continuous future (USOIL and CL1!) are one row in a list.
use chartizer_core::watchlist::{instrument_key, one_row_each, Watchlist};

#[test]
fn names_of_one_future_share_a_row() {
    assert_eq!(instrument_key("USOIL").as_deref(), Some("CL=F"));
    assert_eq!(instrument_key("NYMEX:CL1!").as_deref(), Some("CL=F"));
    assert_eq!(instrument_key("NATURALGAS"), instrument_key("NG1!"));
    assert_eq!(instrument_key("SOYBEAN"), instrument_key("ZS1!"));
    // The second contract, a stock, an index name with its own choice of feed: rows of their own.
    for s in ["CL2!", "AAPL", "NAS100", "NDX", "###FUTURES", "1!"] {
        assert_eq!(instrument_key(s), None, "{s}");
    }
    let rows = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    assert_eq!(
        one_row_each(rows(&["###MACRO", "USOIL", "GOLD", "###FUTURES", "CL1!", "NG1!", "CL2!", "NATURALGAS", "AAPL", "AAPL"])),
        rows(&["###MACRO", "USOIL", "GOLD", "###FUTURES", "NG1!", "CL2!", "AAPL", "AAPL"])
    );
    let mut w = Watchlist { id: "x".into(), name: "L".into(), symbols: rows(&["USOIL"]) };
    w.add("CL1!", None);
    w.add("ES1!", None);
    assert_eq!(w.symbols, rows(&["USOIL", "ES1!"]));
}
