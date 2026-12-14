//! AI control (MCP): serves the core's command layer (`chartizer_ffi::control`) to the `chartizer-mcp` bridge over a
//! Unix socket, only while Settings > "Allow AI control (MCP)" is on (off by default; saved as "aiControl" in
//! prefs.json). The socket (mode 0600, in a 0700 folder) is `$XDG_RUNTIME_DIR/chartizer/control.sock`, else
//! `<config dir>/chartizer/control.sock`; `CHARTIZER_SOCKET` overrides it. Commands that touch the chart run on the GTK
//! main thread; network reads run on the connection's thread. Each change an agent makes shows a toast with Undo.
//! Debug hook: CHARTIZER_MCP=1 turns the server on at start without saving the setting (CI).

use crate::{config_dir, env, Shared, Ui};
use adw::prelude::*;
use chartizer_core::layouts::{GridPreset, GridSync, LayoutFile};
use chartizer_core::watchlist::WatchlistFile;
use chartizer_ffi::control;
use gtk::glib;
use serde_json::{json, Value};
use std::cell::RefCell;
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::PathBuf;
use std::rc::Rc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

thread_local! {
    /// The window's state, for requests handed to the main thread.
    static CTX: RefCell<Option<(Shared, Rc<Ui>)>> = const { RefCell::new(None) };
}

struct Server {
    path: PathBuf,
    running: Arc<AtomicBool>,
}

static SERVER: Mutex<Option<Server>> = Mutex::new(None);

const PREF_KEY: &str = "aiControl";

fn prefs_path() -> PathBuf {
    config_dir().join("prefs.json")
}

/// The saved switch (off unless the person turned it on).
pub fn saved() -> bool {
    std::fs::read_to_string(prefs_path()).ok().and_then(|s| serde_json::from_str::<Value>(&s).ok()).and_then(|v| v[PREF_KEY].as_bool()).unwrap_or(false)
}

fn save(on: bool) {
    let mut v: Value = std::fs::read_to_string(prefs_path()).ok().and_then(|s| serde_json::from_str(&s).ok()).filter(Value::is_object).unwrap_or_else(|| json!({}));
    v[PREF_KEY] = json!(on);
    let _ = std::fs::create_dir_all(config_dir());
    let _ = std::fs::write(prefs_path(), serde_json::to_string_pretty(&v).unwrap_or_default());
}

pub fn running() -> bool {
    SERVER.lock().map(|s| s.is_some()).unwrap_or(false)
}

/// At start: remembers the window for requests and starts the server when the setting (or CHARTIZER_MCP) is on.
pub fn init(state: &Shared, ui: &Rc<Ui>) {
    CTX.with(|c| *c.borrow_mut() = Some((state.clone(), ui.clone())));
    PAINTABLE.with(|p| *p.borrow_mut() = Some(gtk::WidgetPaintable::new(Some(&ui.window))));
    if saved() || env("CHARTIZER_MCP").is_some() {
        start();
    }
}

/// The Settings switch: saves it and starts or stops the server.
pub fn set_enabled(on: bool) {
    save(on);
    if on {
        start();
    } else {
        stop();
    }
}

/// The settings group with the switch, for the Settings window.
pub fn settings_group() -> adw::PreferencesGroup {
    let group = adw::PreferencesGroup::builder()
        .title("AI control")
        .description("Lets AI assistants on this computer use Chartizer through the chartizer-mcp bridge. Only this user account can connect; each change can be undone.")
        .build();
    let row = adw::SwitchRow::builder().title("Allow AI control (MCP)").active(running()).build();
    row.connect_active_notify(|r| set_enabled(r.is_active()));
    group.add(&row);
    group
}

fn start() {
    let Ok(mut guard) = SERVER.lock() else { return };
    if guard.is_some() {
        return;
    }
    let path = control::socket_path();
    let Some(dir) = path.parent() else { return };
    if std::fs::create_dir_all(dir).is_err() {
        eprintln!("AI control: can't create {}", dir.display());
        return;
    }
    // Our own folder is private to this user (an overridden path keeps its folder as it is).
    if env("CHARTIZER_SOCKET").is_none() {
        let _ = std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700));
    }
    let _ = std::fs::remove_file(&path);
    let listener = match UnixListener::bind(&path) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("AI control: can't listen on {}: {e}", path.display());
            return;
        }
    };
    let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600));
    let running = Arc::new(AtomicBool::new(true));
    *guard = Some(Server { path: path.clone(), running: running.clone() });
    std::thread::spawn(move || {
        for stream in listener.incoming() {
            if !running.load(Ordering::SeqCst) {
                break;
            }
            if let Ok(s) = stream {
                let running = running.clone();
                std::thread::spawn(move || serve(s, running));
            }
        }
    });
}

fn stop() {
    let Some(srv) = SERVER.lock().ok().and_then(|mut g| g.take()) else { return };
    srv.running.store(false, Ordering::SeqCst);
    // Wake the accept loop so it sees the flag, then remove the socket.
    let _ = UnixStream::connect(&srv.path);
    let _ = std::fs::remove_file(&srv.path);
    control::clear_undo();
}

/// One connection: a JSON line in, a JSON line out, until it closes.
fn serve(stream: UnixStream, running: Arc<AtomicBool>) {
    let Ok(reader) = stream.try_clone() else { return };
    let mut w = stream;
    for line in BufReader::new(reader).lines() {
        let Ok(line) = line else { break };
        if !running.load(Ordering::SeqCst) {
            break;
        }
        if line.trim().is_empty() {
            continue;
        }
        let answer = match serde_json::from_str::<Value>(&line) {
            Ok(req) if req["command"].is_string() => dispatch(req),
            _ => json!({"ok": false, "error": "Bad request"}),
        };
        let out = if answer["ok"] == true { json!({"ok": true, "result": answer["result"]}) } else { json!({"ok": false, "error": answer["error"]}) };
        if writeln!(w, "{out}").is_err() {
            break;
        }
    }
}

enum Step {
    Done(Value),
    /// A data command with the chart's defaults filled in: run here, off the main thread.
    Offload(Value),
}

fn dispatch(req: Value) -> Value {
    let (tx, rx) = std::sync::mpsc::channel::<Step>();
    glib::MainContext::default().invoke(move || {
        let step = CTX.with(|c| c.borrow().as_ref().map(|(state, ui)| handle(state, ui, &req)));
        let _ = tx.send(step.unwrap_or_else(|| Step::Done(json!({"ok": false, "error": "App not ready"}))));
    });
    match rx.recv_timeout(std::time::Duration::from_secs(60)) {
        Ok(Step::Done(v)) => v,
        Ok(Step::Offload(q)) => {
            let r = control::run(None, &q);
            // disconnect_broker: the core forgot the sign-in; the secure-store item goes here.
            if let Some(id) = r["changes"]["deleteCredential"]["account"].as_str().and_then(|a| a.strip_prefix("broker.")) {
                crate::sources::store_delete(id);
            }
            r
        }
        Err(_) => json!({"ok": false, "error": "Timed out"}),
    }
}

/// What the core needs from the shell: the files it edits and the chart's defaults.
fn state_json(state: &Shared) -> Value {
    let st = state.borrow();
    json!({
        "watchlists": st.lists.to_json(),
        "layouts": st.grid.layouts.to_json().to_string(),
        "portfolios": crate::portfolios::read(),
        "strategies": std::fs::read_to_string(config_dir().join("strategies.json")).unwrap_or_default(),
        "demo": env("CHARTIZER_DEMO").is_some(),
        "symbol": st.s.symbol,
        "interval": st.s.interval.name(),
        // Where prefs.json and the other files live (sync tools), and the window's grid (grid tools).
        "localDir": config_dir().display().to_string(),
        "grid": {"preset": st.grid.preset.to_json(), "sync": st.grid.sync.to_json(), "active": st.grid.active},
    })
}

fn handle(state: &Shared, ui: &Rc<Ui>, req: &Value) -> Step {
    let name = req["command"].as_str().unwrap_or("");
    let info = control::info(name);
    let mut q = req.clone();
    match info["kind"].as_str().unwrap_or("") {
        "data" => {
            q["state"] = state_json(state);
            Step::Offload(q)
        }
        // The core checks the arguments (the Mac's rules); the shell answers.
        "shell" => Step::Done(match control::validate(name, &req["args"]) {
            Ok(args) => shell(state, ui, name, &args),
            Err(e) => json!({"ok": false, "error": e}),
        }),
        "session" => Step::Done(run_session(state, ui, q, true)),
        _ => Step::Done(control::run(None, req)),
    }
}

/// Runs a chart command on the main thread and applies what it changed.
fn run_session(state: &Shared, ui: &Rc<Ui>, mut q: Value, toast: bool) -> Value {
    q["state"] = state_json(state);
    let r = {
        let mut st = state.borrow_mut();
        control::run(Some(&mut st.s), &q)
    };
    apply(state, ui, &r["changes"]);
    if toast && r["mutates"] == true {
        show_toast(state, ui, q["command"].as_str().unwrap_or(""));
    }
    r
}

fn show_toast(state: &Shared, ui: &Rc<Ui>, name: &str) {
    let t = adw::Toast::builder().title(format!("AI agent: {}", name.replace('_', " "))).button_label("Undo").timeout(6).build();
    let (state, ui2) = (state.clone(), ui.clone());
    t.connect_button_clicked(move |_| {
        run_session(&state, &ui2, json!({"command": "undo"}), false);
    });
    ui.toast.add_toast(t);
}

fn apply(state: &Shared, ui: &Rc<Ui>, ch: &Value) {
    if let Some(text) = ch["watchlists"].as_str() {
        if let Some(f) = WatchlistFile::parse(text) {
            state.borrow_mut().lists = f;
            crate::save_lists(&state.borrow().lists);
            crate::fill_list(state, ui);
            crate::lists::rebuild_menu(state, ui);
            crate::refresh_quotes(state, ui);
        }
    }
    if let Some(text) = ch["layouts"].as_str() {
        let f = LayoutFile::parse(text);
        let _ = std::fs::create_dir_all(config_dir());
        let _ = std::fs::write(config_dir().join("layouts.json"), serde_json::to_string_pretty(&f.to_json()).unwrap_or_default());
        state.borrow_mut().grid.layouts = f;
    }
    if let Some(text) = ch["portfolios"].as_str() {
        let _ = std::fs::create_dir_all(config_dir());
        let _ = std::fs::write(config_dir().join("portfolios.json"), text);
        chartizer_ffi::call(&json!({"fn": "setPortfolios", "file": text}));
    }
    if let Some(text) = ch["strategies"].as_str() {
        let _ = std::fs::create_dir_all(config_dir());
        let _ = std::fs::write(config_dir().join("strategies.json"), text);
    }
    if let Some(text) = ch["themes"].as_str() {
        // The core holds the custom themes already; themes.json keeps them.
        let _ = std::fs::create_dir_all(config_dir());
        let _ = std::fs::write(config_dir().join("themes.json"), text);
    }
    if ch["prefs"] == true || ch["themes"].is_string() {
        let p = state.borrow().s.prefs.to_json();
        crate::prefs::apply_all(state, &p);
        crate::prefs::save(state);
        crate::prefs::apply_appearance(state);
        let dark = adw::StyleManager::default().is_dark();
        {
            let mut st = state.borrow_mut();
            let st = &mut *st;
            st.s.set_dark(dark);
            for c in &mut st.grid.cells {
                c.set_dark(dark);
            }
        }
        // Futures names, the flash switch, timeframe stars, ETH.
        crate::prefs::refresh_dependents(state, ui);
    }
    let g = &ch["grid"];
    if let Some(p) = GridPreset::from_json(&g["preset"]) {
        crate::grid::set_preset(state, ui, p);
    }
    if let Some(i) = g["select"].as_u64() {
        crate::grid::activate(state, ui, i as usize);
        crate::grid::save_window(state);
    }
    if g["sync"].is_object() {
        state.borrow_mut().grid.sync = GridSync::from_json(&g["sync"]);
        crate::grid::follow(state, ui);
        crate::grid::save_window(state);
    }
    let sync = &ch["sync"];
    if sync["enabled"] == true {
        crate::sync::run(state, ui);
    }
    if let Some(files) = sync["reload"].as_array() {
        let names: Vec<String> = files.iter().filter_map(|f| f.as_str().map(String::from)).collect();
        crate::sync::reload(state, ui, &names);
    }
    if ch["applyLayout"].is_object() {
        crate::grid::apply_layout(state, ui, &ch["applyLayout"]);
    }
    if ch["chart"] == true {
        crate::settings::save(state);
        crate::grid::sync_ui(state, ui);
    }
    if ch["reload"] == true && !ch["applyLayout"].is_object() {
        crate::load(state, ui);
    } else if ch["extras"] == true {
        // A volume profile or net volume was added or changed (a reload fetches them after the bars anyway).
        crate::extras::load_active(state, ui);
    }
}

/// Commands the shell runs itself.
fn shell(state: &Shared, ui: &Rc<Ui>, name: &str, args: &Value) -> Value {
    match name {
        // One window here: its grid, in the Mac's shape (gridInfo).
        "list_windows" => {
            let st = state.borrow();
            let g = &st.grid;
            let charts: Vec<Value> = (0..g.preset.count())
                .map(|k| {
                    let c = if k == g.active { &st.s } else { g.cells.get(k).unwrap_or(&st.s) };
                    json!({"chart": k + 1, "symbol": c.symbol, "timeframe": c.interval.name(), "own_timeframe": false,
                           "chart_type": c.chart.style.kind.name(), "indicators": c.studies.iter().map(|r| r.study.kind.short()).collect::<Vec<_>>()})
                })
                .collect();
            json!({"ok": true, "result": [{"window": 1, "layout": g.preset.name(), "active_chart": g.active + 1, "shared_timeframe": st.s.interval.name(),
                   "charts": charts, "sync": g.sync.to_json(), "watchlist_shown": true}]})
        }
        "open_settings" => {
            if args["close"] == true {
                return json!({"ok": false, "error": "Close the Settings window from its own close button"});
            }
            let _ = WidgetExt::activate_action(&ui.window, "win.settings", None);
            json!({"ok": true, "result": {"section": args["section"].as_str().unwrap_or("general"), "sections": control::SECTIONS}})
        }
        "screenshot" => match window_png(ui) {
            Some(png) => json!({"ok": true, "result": {"image_png_base64": base64(&png)}}),
            None => json!({"ok": false, "error": "No window to capture"}),
        },
        "open_panel" => {
            let action = match args["panel"].as_str().unwrap_or("") {
                "financials" => "financials",
                "curve" => "curve",
                "options" => "options",
                "portfolio" => "portfolios",
                "settings" => "settings",
                p @ ("search" | "none") => return json!({"ok": false, "error": format!("open_panel {p} isn't available on Linux yet")}),
                p => return json!({"ok": false, "error": format!("No panel {p}")}),
            };
            let _ = WidgetExt::activate_action(&ui.window, &format!("win.{action}"), None);
            json!({"ok": true, "result": {"opened": args["panel"]}})
        }
        _ => json!({"ok": false, "error": format!("{name} isn't available on Linux")}),
    }
}

thread_local! {
    /// Made once and kept: a WidgetPaintable only has content after the window has drawn a frame while it watched.
    static PAINTABLE: std::cell::RefCell<Option<gtk::WidgetPaintable>> = const { std::cell::RefCell::new(None) };
}

fn window_png(ui: &Ui) -> Option<Vec<u8>> {
    let w = &ui.window;
    let (width, height) = (w.width() as f64, w.height() as f64);
    let paintable = PAINTABLE.with(|p| p.borrow_mut().get_or_insert_with(|| gtk::WidgetPaintable::new(Some(w))).clone());
    let snap = gtk::Snapshot::new();
    paintable.snapshot(&snap, width, height);
    let node = snap.to_node()?;
    let tex = w.renderer()?.render_texture(&node, None);
    Some(tex.save_to_png_bytes().to_vec())
}

fn base64(b: &[u8]) -> String {
    const T: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut s = String::with_capacity(b.len().div_ceil(3) * 4);
    for c in b.chunks(3) {
        let n = (c[0] as u32) << 16 | (*c.get(1).unwrap_or(&0) as u32) << 8 | *c.get(2).unwrap_or(&0) as u32;
        for k in 0..4 {
            if k <= c.len() {
                s.push(T[(n >> (18 - 6 * k) & 63) as usize] as char);
            } else {
                s.push('=');
            }
        }
    }
    s
}

#[cfg(test)]
mod tests {
    #[test]
    fn base64() {
        assert_eq!(super::base64(b"Man"), "TWFu");
        assert_eq!(super::base64(b"Ma"), "TWE=");
        assert_eq!(super::base64(b"M"), "TQ==");
    }
}
