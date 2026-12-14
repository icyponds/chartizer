//! Reading and writing the user's own files (watchlists, layouts, settings and prefs, portfolios, themes,
//! strategies, the grid): one rule for every app.
//!
//! - A file that is there but can't be read, or doesn't hold what its kind holds (half written, cut short by a
//!   crash or a full disk, a sync conflict), is never written over: it is moved aside next to itself as
//!   `<stem>-damaged-<local date and time>.<ext>`, a notice is kept for the app to show (`take_notices`), and the app
//!   carries on as if the file weren't there. If it can't be moved aside, saving to that file is refused instead.
//! - Saving writes a temporary file next to the target and renames it over, so the file is always whole; a save that
//!   fails leaves a notice too. Each app shows the notices (`take_notices`, `userFileNotices` over the C ABI).

use std::collections::HashSet;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use serde_json::Value;

/// What `load` found.
#[derive(Clone, Debug, PartialEq)]
pub enum Loaded {
    /// The file's text.
    Text(String),
    /// No file (or an empty one: nothing to lose).
    Missing,
    /// The file didn't read; it was moved to the path given (None: it couldn't be moved, and stays where it was).
    Damaged(Option<PathBuf>),
}

impl Loaded {
    pub fn text(self) -> Option<String> {
        match self {
            Loaded::Text(t) => Some(t),
            _ => None,
        }
    }
}

static NOTICES: Mutex<Vec<String>> = Mutex::new(Vec::new());
/// Files that didn't read and couldn't be moved aside: not to be written over.
static HELD: Mutex<Option<HashSet<PathBuf>>> = Mutex::new(None);
/// Files whose last save failed (its notice given).
static FAILING: Mutex<Option<HashSet<PathBuf>>> = Mutex::new(None);

/// Whether `text` holds what a file named `name` holds: JSON, and for the watchlists an object with its lists.
/// Files that aren't JSON (the curve's overlay list) aren't checked.
pub fn valid(name: &str, text: &str) -> bool {
    if !name.ends_with(".json") {
        return true;
    }
    match serde_json::from_str::<Value>(text) {
        Ok(v) if name == "watchlists.json" => v.get("watchlists").is_some_and(Value::is_array),
        Ok(_) => true,
        Err(_) => false,
    }
}

/// Reads a user file. See the module notes for what happens to one that doesn't read.
pub fn load(path: &Path) -> Loaded {
    let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
    let text = match std::fs::read(path) {
        Ok(b) => String::from_utf8(b).ok(),
        Err(e) if e.kind() == ErrorKind::NotFound => return Loaded::Missing,
        Err(_) => None,
    };
    match text {
        Some(t) if t.trim().is_empty() => Loaded::Missing,
        Some(t) if valid(name, &t) => Loaded::Text(t),
        _ => set_aside(path),
    }
}

/// `load`'s text, or None (missing or damaged).
pub fn read(path: &Path) -> Option<String> {
    load(path).text()
}

/// Writes a user file whole (a temporary file renamed over it), making its folder if needed. Refused for a file
/// that didn't read and couldn't be moved aside.
pub fn save(path: &Path, text: &str) -> std::io::Result<()> {
    if HELD.lock().unwrap().as_ref().is_some_and(|h| h.contains(path)) {
        return Err(std::io::Error::other(format!("{} didn't read and couldn't be moved aside, so it is left as it is", file_name(path))));
    }
    let r = (|| {
        if let Some(d) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
            std::fs::create_dir_all(d)?;
        }
        crate::sync::write_atomic(path, text)
    })();
    // A failed save is told once (not at every later save that fails the same way), and again after one succeeds.
    let mut failing = FAILING.lock().unwrap();
    let failing = failing.get_or_insert_with(HashSet::new);
    match &r {
        Ok(()) => {
            failing.remove(path);
        }
        Err(e) => {
            if failing.insert(path.to_path_buf()) {
                NOTICES.lock().unwrap().push(format!("Couldn't save {}: {e}", file_name(path)));
            }
        }
    }
    r
}

/// The notices since the last call (files moved aside or held, saves that failed), for the app to show.
pub fn take_notices() -> Vec<String> {
    std::mem::take(&mut *NOTICES.lock().unwrap())
}

fn file_name(p: &Path) -> String {
    p.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default()
}

/// `<stem>-damaged-<YYYY-MM-DD-HHMMSS>[-n].<ext>` next to `path`, not taken yet.
pub fn aside_path(path: &Path, stamp: &str) -> PathBuf {
    let stem = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let ext = path.extension().map(|e| format!(".{}", e.to_string_lossy())).unwrap_or_default();
    let mut n = 1;
    loop {
        let suffix = if n == 1 { String::new() } else { format!("-{n}") };
        let p = path.with_file_name(format!("{stem}-damaged-{stamp}{suffix}{ext}"));
        if !p.exists() {
            return p;
        }
        n += 1;
    }
}

fn stamp() -> String {
    use chrono::TimeZone;
    let secs = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0);
    let Some(now) = chrono::DateTime::from_timestamp(secs, 0) else { return secs.to_string() };
    match iana_time_zone::get_timezone().ok().and_then(|z| z.parse::<chrono_tz::Tz>().ok()) {
        Some(tz) => tz.from_utc_datetime(&now.naive_utc()).format("%Y-%m-%d-%H%M%S").to_string(),
        None => now.format("%Y-%m-%d-%H%M%S").to_string(),
    }
}

fn set_aside(path: &Path) -> Loaded {
    let to = aside_path(path, &stamp());
    let name = file_name(path);
    match std::fs::rename(path, &to) {
        Ok(()) => {
            NOTICES.lock().unwrap().push(format!("{name} couldn't be read, so Chartizer started without it. The damaged file was kept as {} in the same folder.", file_name(&to)));
            Loaded::Damaged(Some(to))
        }
        Err(e) => {
            let mut held = HELD.lock().unwrap();
            if held.get_or_insert_with(HashSet::new).insert(path.to_path_buf()) {
                NOTICES.lock().unwrap().push(format!("{name} couldn't be read ({e}). Chartizer won't save over it until it is fixed or moved."));
            }
            Loaded::Damaged(None)
        }
    }
}
