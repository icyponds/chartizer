//! The user's files are never written over when they don't read (userfile.rs), and the sync never takes, sends or
//! merges a copy that doesn't read (sync.rs `plan`).
use chartizer_core::sync::{plan, Versions};
use chartizer_core::userfile::{self, Loaded};
use std::path::PathBuf;
use std::time::SystemTime;

fn temp(tag: &str) -> PathBuf {
    let d = std::env::temp_dir().join(format!("cz-userfile-{tag}-{}-{}", std::process::id(), SystemTime::now().duration_since(SystemTime::UNIX_EPOCH).unwrap().as_nanos()));
    std::fs::create_dir_all(&d).unwrap();
    d
}

fn names(d: &std::path::Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(d).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
    v.sort();
    v
}

#[test]
fn whole_files_read_and_missing_or_empty_ones_are_missing() {
    let d = temp("ok");
    let p = d.join("layouts.json");
    assert_eq!(userfile::load(&p), Loaded::Missing);
    std::fs::write(&p, "  \n").unwrap();
    assert_eq!(userfile::load(&p), Loaded::Missing, "an empty file has nothing to lose");
    userfile::save(&p, "{\"a\":1}").unwrap();
    assert_eq!(userfile::load(&p), Loaded::Text("{\"a\":1}".into()));
    assert_eq!(names(&d), vec!["layouts.json"], "no temporary file is left behind");
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn a_damaged_file_is_moved_aside_with_a_notice_and_never_written_over() {
    let d = temp("damaged");
    let p = d.join("watchlists.json");
    let cut = "{\"version\":1,\"watchlists\":[{\"id\":\"A\",\"name\":\"Mine\",\"sym";
    std::fs::write(&p, cut).unwrap();
    let Loaded::Damaged(Some(kept)) = userfile::load(&p) else { panic!("not set aside") };
    assert!(!p.exists(), "the damaged file isn't left where the app saves");
    assert_eq!(std::fs::read_to_string(&kept).unwrap(), cut, "kept byte for byte");
    let kn = kept.file_name().unwrap().to_string_lossy().into_owned();
    assert!(kn.starts_with("watchlists-damaged-") && kn.ends_with(".json"), "{kn}");
    // (Tests run in parallel: only this test's file is looked at.)
    let mine = |n: Vec<String>| n.into_iter().filter(|t| t.starts_with("watchlists.json")).collect::<Vec<_>>();
    let notices = mine(userfile::take_notices());
    assert_eq!(notices.len(), 1);
    assert!(notices[0].contains(&kn), "{}", notices[0]);
    assert!(mine(userfile::take_notices()).is_empty(), "each notice is given once");
    // The app saves its defaults: the damaged copy stays.
    userfile::save(&p, "{\"version\":1,\"watchlists\":[]}").unwrap();
    assert_eq!(std::fs::read_to_string(&kept).unwrap(), cut);
    // A second damage the same second gets its own name.
    std::fs::write(&p, "not json").unwrap();
    let Loaded::Damaged(Some(k2)) = userfile::load(&p) else { panic!() };
    assert_ne!(k2, kept);
    assert_eq!(std::fs::read_to_string(&kept).unwrap(), cut);
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn what_counts_as_damaged() {
    assert!(!userfile::valid("prefs.json", "{\"a\":"), "cut short");
    assert!(userfile::valid("prefs.json", "{}"));
    assert!(userfile::valid("themes.json", "[]"));
    assert!(!userfile::valid("watchlists.json", "{}"), "a watchlists file without its lists");
    assert!(!userfile::valid("watchlists.json", "[]"));
    assert!(userfile::valid("curve-overlays.txt", "1M,3M"), "plain text isn't checked");
    let d = temp("utf8");
    let p = d.join("portfolios.json");
    std::fs::write(&p, [0x7b, 0xff, 0xfe, 0x7d]).unwrap();
    assert!(matches!(userfile::load(&p), Loaded::Damaged(Some(_))), "bytes that aren't UTF-8");
    let _ = std::fs::remove_dir_all(&d);
}

#[test]
fn the_sync_never_takes_sends_or_merges_a_copy_that_does_not_read() {
    let good = "{\"version\":1,\"watchlists\":[]}";
    let cut = "{\"version\":1,\"watch";
    let v = |l: Option<&str>, r: Option<&str>, b: Option<&str>| Versions { local: l.map(Into::into), remote: r.map(Into::into), base: b.map(Into::into), local_newer: false };
    // The folder's copy is cut short and this device's is unchanged: before, it was taken over the good one.
    assert!(plan("watchlists.json", &v(Some(good), Some(cut), Some(good))).is_err());
    // This device's copy is cut short: it isn't sent to the folder.
    assert!(plan("watchlists.json", &v(Some(cut), Some(good), Some(good))).is_err());
    assert!(plan("watchlists.json", &v(Some(cut), None, None)).is_err());
    // Both the same damaged text: not written as the base either.
    assert!(plan("watchlists.json", &v(Some(cut), Some(cut), None)).is_err());
    // A damaged base is only forgotten.
    let p = plan("watchlists.json", &v(Some(good), None, Some(cut))).unwrap();
    assert_eq!(p.remote.as_deref(), Some(good));
}

#[test]
fn a_failed_save_is_told_once_and_leaves_the_file_whole() {
    let d = temp("fail");
    let p = d.join("themes.json");
    userfile::save(&p, "[1]").unwrap();
    // A folder where the temporary file goes makes the write fail.
    std::fs::create_dir_all(d.join(".themes.json.tmp")).unwrap();
    assert!(userfile::save(&p, "[2]").is_err());
    assert!(userfile::save(&p, "[3]").is_err());
    let mine = |n: Vec<String>| n.into_iter().filter(|t| t.contains("themes.json")).collect::<Vec<_>>();
    assert_eq!(mine(userfile::take_notices()).len(), 1, "told once");
    assert_eq!(std::fs::read_to_string(&p).unwrap(), "[1]", "the old file is still whole");
    std::fs::remove_dir_all(d.join(".themes.json.tmp")).unwrap();
    userfile::save(&p, "[4]").unwrap();
    assert_eq!(userfile::read(&p).as_deref(), Some("[4]"));
    let _ = std::fs::remove_dir_all(&d);
}
