//! Helpers for the tests that compare with recorded Swift answers (tests/fixtures/<source>/swift-answers.json).
#![allow(dead_code)]

use chartizer_core::Bar;

pub fn fixture(dir: &str, name: &str) -> Vec<u8> {
    std::fs::read(format!("{}/tests/fixtures/{dir}/{name}", env!("CARGO_MANIFEST_DIR"))).unwrap()
}

pub fn hex(x: f64) -> String {
    format!("{:016x}", x.to_bits())
}

/// Bars as the recorded answers hold them: time, open, high, low, close, volume as bit patterns.
pub fn hexes(b: &[Bar]) -> Vec<Vec<String>> {
    b.iter().map(|b| [b.time, b.open, b.high, b.low, b.close, b.volume].iter().map(|x| hex(*x)).collect()).collect()
}
