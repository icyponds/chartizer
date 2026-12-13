//! Chartizer for Linux: GTK 4 and libadwaita on the shared Rust core. The chart is the core's draw list painted with
//! Cairo; everything around it (header bar, sidebar, menus) is native libadwaita.
//!
//! Debug hooks: CHARTIZER_SYMBOL, CHARTIZER_INTERVAL, CHARTIZER_STUDIES (short names, comma-separated),
//! CHARTIZER_DEMO=1 (generated bars, no network), CHARTIZER_SCREENSHOT=<file.png> (saves the window once the chart
//! has loaded, then quits), CHARTIZER_HOVER=x,y (a crosshair for screenshots), CHARTIZER_DARK=1.

mod paint;

use adw::prelude::*;
use chartizer_core::chart::{moving_average, Chart, Pane, SeriesLine, AXIS_WIDTH};
use chartizer_core::format::{fmt, fmt_change};
use chartizer_core::indicators::{MaKind, PriceSource, Study, StudyKind};
use chartizer_core::symbols::display;
use chartizer_core::theme::{self, ChartType};
use chartizer_core::watchlist::{self, WatchlistFile};
use chartizer_core::{Bar, Interval};
use chartizer_data::Quote;
use gtk::{gdk, gio, glib};
use std::cell::RefCell;
use std::collections::HashMap;
use std::path::PathBuf;
use std::rc::Rc;

const APP_ID: &str = "io.github.chartizer.Chartizer";

/// Shipped moving averages (Defaults.swift): EMA 20/50/100/200, SMA 20/50/100/200.
const AVERAGES: [(MaKind, usize, &str); 8] = [
    (MaKind::Ema, 20, "#7FE85A"),
    (MaKind::Ema, 50, "#EE8E3C"),
    (MaKind::Ema, 100, "#80EFF2"),
    (MaKind::Ema, 200, "#8E8E8E"),
    (MaKind::Sma, 20, "#3A8A26"),
    (MaKind::Sma, 50, "#DD3333"),
    (MaKind::Sma, 100, "#14147F"),
    (MaKind::Sma, 200, "#111111"),
];

/// Timeframes in the picker.
const INTERVALS: [Interval; 12] = [
    Interval::M1,
    Interval::M5,
    Interval::M15,
    Interval::M30,
    Interval::H1,
    Interval::H4,
    Interval::D1,
    Interval::W1,
    Interval::Mo1,
    Interval::Mo3,
    Interval::Mo6,
    Interval::Mo12,
];

struct State {
    chart: Chart,
    symbol: String,
    interval: Interval,
    studies: Vec<Study>,
    lists: WatchlistFile,
    quotes: HashMap<String, Quote>,
    size: (f64, f64),
    loading: u64,
    drag_last: f64,
}

type Shared = Rc<RefCell<State>>;

fn env(k: &str) -> Option<String> {
    std::env::var(k).ok().filter(|v| !v.is_empty())
}

fn config_dir() -> PathBuf {
    glib::user_config_dir().join("chartizer")
}

fn random_bytes() -> [u8; 16] {
    use std::hash::{BuildHasher, Hasher};
    let mut out = [0u8; 16];
    for (k, chunk) in out.chunks_mut(8).enumerate() {
        let mut h = std::collections::hash_map::RandomState::new().build_hasher();
        h.write_u64(k as u64 ^ std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos() as u64).unwrap_or(0));
        chunk.copy_from_slice(&h.finish().to_le_bytes());
    }
    out
}

fn load_lists() -> WatchlistFile {
    let p = config_dir().join("watchlists.json");
    std::fs::read_to_string(&p).ok().and_then(|s| WatchlistFile::parse(&s)).unwrap_or_else(|| {
        let id = watchlist::uuid_from(random_bytes());
        WatchlistFile { version: 1, watchlists: watchlist::defaults(id.clone()), selected_list_id: Some(id) }
    })
}

fn save_lists(f: &WatchlistFile) {
    let d = config_dir();
    let _ = std::fs::create_dir_all(&d);
    let _ = std::fs::write(d.join("watchlists.json"), f.to_json());
}

fn demo_bars(n: usize, seed: u64, interval: Interval) -> Vec<Bar> {
    let mut s = seed;
    let mut r = move || {
        s = s.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (s >> 11) as f64 / (1u64 << 53) as f64
    };
    let step = interval.minutes().map(|m| m as f64 * 60.0).unwrap_or(86_400.0);
    let t0 = 1_760_000_000.0 - n as f64 * step;
    let mut c = 100.0;
    (0..n)
        .map(|i| {
            let o = c * (1.0 + (r() - 0.5) * 0.004);
            c = f64::max(1.0, o * (1.0 + (r() - 0.48) * 0.03));
            let h = o.max(c) * (1.0 + r() * 0.01);
            let l = o.min(c) * (1.0 - r() * 0.01);
            Bar { time: t0 + i as f64 * step, open: o, high: h, low: l, close: c, volume: (1e6 * (0.5 + r())).round() }
        })
        .collect()
}

/// Moving averages and indicators on the current bars.
fn recompute(st: &mut State) {
    let bars = st.chart.bars.clone();
    let intraday = st.interval.is_intraday();
    st.chart.averages = AVERAGES
        .iter()
        .map(|(k, n, c)| SeriesLine {
            name: format!("{} {n}", k.name()),
            values: moving_average(&bars, *k, *n, PriceSource::Close, 0),
            color: c.to_string(),
            width: 1.2,
            dashed: false,
        })
        .collect();
    st.chart.overlays.clear();
    let old: Vec<f64> = st.chart.panes.iter().map(|p| p.height).collect();
    st.chart.panes.clear();
    for s in &st.studies {
        let out = s.compute(&bars, intraday);
        if s.kind.overlay() {
            st.chart.overlays.push(out);
        } else {
            let k = st.chart.panes.len();
            let h = old.get(k).copied().unwrap_or_else(|| Chart::default_pane_height(st.size.1.max(400.0), st.studies.len()));
            st.chart.panes.push(Pane { out, color: s.color.clone(), height: h, scale: 1.0, precision: None, level_fill: None });
        }
    }
}

fn legend_text(st: &State) -> String {
    let b = &st.chart.bars;
    if b.is_empty() {
        return format!("{}  ·  {}", display(&st.symbol), st.interval.name());
    }
    let i = st.chart.bar_at(st.chart.hover.map(|h| h.0), st.size.0, st.size.1).unwrap_or(b.len() - 1);
    let x = b[i];
    let prev = if i > 0 { b[i - 1].close } else { x.open };
    let ch = x.close - prev;
    let pc = if prev != 0.0 { ch / prev * 100.0 } else { 0.0 };
    format!(
        "{}  ·  {}    O {}  H {}  L {}  C {}   {} ({:+.2}%)",
        display(&st.symbol),
        st.interval.name(),
        fmt(x.open),
        fmt(x.high),
        fmt(x.low),
        fmt(x.close),
        fmt_change(ch, x.close),
        pc
    )
}

fn apply_theme(st: &mut State) {
    let dark = adw::StyleManager::default().is_dark();
    st.chart.theme = theme::named(if dark { "paper-dark" } else { "paper" }).clone();
}

struct Ui {
    area: gtk::DrawingArea,
    legend: gtk::Label,
    list: gtk::ListBox,
    toast: adw::ToastOverlay,
    window: adw::ApplicationWindow,
}

fn load(state: &Shared, ui: &Rc<Ui>) {
    let (symbol, interval, token) = {
        let mut st = state.borrow_mut();
        st.loading += 1;
        (st.symbol.clone(), st.interval, st.loading)
    };
    ui.legend.set_text(&format!("{}  ·  {}   loading…", display(&symbol), interval.name()));
    let (state, ui) = (state.clone(), ui.clone());
    glib::spawn_future_local(async move {
        let demo = env("CHARTIZER_DEMO").is_some();
        let s2 = symbol.clone();
        let res = gio::spawn_blocking(move || if demo { Ok(demo_bars(600, 42, interval)) } else { chartizer_data::bars(&s2, interval, true) }).await;
        let mut st = state.borrow_mut();
        if st.loading != token {
            return; // another symbol or timeframe was picked meanwhile
        }
        match res {
            Ok(Ok(bars)) if !bars.is_empty() => {
                st.chart.bars = bars;
                st.chart.interval = interval;
                let close_only = chartizer_core::theme::is_close_only(&st.chart.bars, chartizer_core::symbols::crypto_product(&symbol).is_some());
                st.chart.close_only = close_only;
                st.chart.right_offset = -6.0;
                st.chart.manual_range = None;
                recompute(&mut st);
            }
            Ok(Ok(_)) => ui.toast.add_toast(adw::Toast::new(&format!("No data for {}", display(&symbol)))),
            Ok(Err(e)) => {
                ui.toast.add_toast(adw::Toast::new(&format!("{}: {e}", display(&symbol))));
                // Offline or blocked: show generated bars so the chart is never blank in a screenshot.
                if env("CHARTIZER_SCREENSHOT").is_some() {
                    st.chart.bars = demo_bars(600, 42, interval);
                    recompute(&mut st);
                }
            }
            Err(_) => {}
        }
        ui.legend.set_text(&legend_text(&st));
        drop(st);
        ui.area.queue_draw();
        if let Some(path) = env("CHARTIZER_SCREENSHOT") {
            let ui2 = ui.clone();
            glib::timeout_add_local_once(std::time::Duration::from_millis(2500), move || screenshot(&ui2, &path));
        }
    });
}

fn screenshot(ui: &Ui, path: &str) {
    let w = &ui.window;
    let (width, height) = (w.width() as f64, w.height() as f64);
    let paintable = gtk::WidgetPaintable::new(Some(w));
    let snap = gtk::Snapshot::new();
    paintable.snapshot(&snap, width, height);
    if let (Some(node), Some(renderer)) = (snap.to_node(), w.renderer()) {
        let tex = renderer.render_texture(&node, None);
        match tex.save_to_png(path) {
            Ok(_) => println!("saved {path}"),
            Err(e) => eprintln!("screenshot failed: {e}"),
        }
    }
    if let Some(app) = w.application() {
        app.quit();
    }
}

fn refresh_quotes(state: &Shared, ui: &Rc<Ui>) {
    let syms: Vec<String> = {
        let st = state.borrow();
        current_list(&st).symbols.iter().filter(|s| watchlist::section(s).is_none()).cloned().collect()
    };
    if env("CHARTIZER_DEMO").is_some() {
        return;
    }
    let (state, ui) = (state.clone(), ui.clone());
    glib::spawn_future_local(async move {
        if let Ok(q) = gio::spawn_blocking(move || chartizer_data::quotes(&syms)).await {
            state.borrow_mut().quotes.extend(q);
            fill_list(&state, &ui);
        }
    });
}

fn current_list(st: &State) -> &watchlist::Watchlist {
    let id = st.lists.selected_list_id.clone();
    st.lists.watchlists.iter().find(|w| Some(&w.id) == id.as_ref()).unwrap_or(&st.lists.watchlists[0])
}

fn fill_list(state: &Shared, ui: &Rc<Ui>) {
    while let Some(row) = ui.list.first_child() {
        ui.list.remove(&row);
    }
    let st = state.borrow();
    let dark = st.chart.theme.dark;
    for s in &current_list(&st).symbols {
        if let Some(sec) = watchlist::section(s) {
            let l = gtk::Label::builder().label(sec).xalign(0.0).css_classes(["caption-heading", "dim-label"]).margin_top(10).margin_start(12).build();
            let row = gtk::ListBoxRow::builder().child(&l).activatable(false).selectable(false).build();
            ui.list.append(&row);
            continue;
        }
        let hb = gtk::Box::builder().orientation(gtk::Orientation::Horizontal).spacing(8).margin_start(12).margin_end(12).margin_top(6).margin_bottom(6).build();
        let name = gtk::Label::builder().label(display(s)).xalign(0.0).hexpand(true).ellipsize(gtk::pango::EllipsizeMode::End).build();
        name.add_css_class("heading");
        hb.append(&name);
        if let Some(q) = st.quotes.get(s) {
            let price = gtk::Label::builder().label(fmt(q.price)).xalign(1.0).css_classes(["numeric"]).build();
            let pc = q.change_percent();
            let chg = gtk::Label::builder().label(format!("{:+.2}%", pc)).xalign(1.0).width_chars(8).css_classes(["numeric"]).build();
            let c = if pc >= 0.0 { if dark { "#4CC2A8" } else { "#089981" } } else if dark { "#F7707B" } else { "#F23645" };
            chg.set_markup(&format!("<span foreground=\"{c}\">{:+.2}%</span>", pc));
            hb.append(&price);
            hb.append(&chg);
        }
        let row = gtk::ListBoxRow::builder().child(&hb).build();
        row.set_widget_name(s);
        ui.list.append(&row);
    }
}

fn build(app: &adw::Application) {
    let mut chart = Chart::new(theme::named("paper").clone());
    chart.visible_count = 150.0;
    let interval = env("CHARTIZER_INTERVAL").and_then(|s| Interval::from_name(&s)).unwrap_or(Interval::W1);
    let studies: Vec<Study> = env("CHARTIZER_STUDIES")
        .map(|s| s.split(',').filter_map(|k| StudyKind::ALL.iter().find(|x| x.short().eq_ignore_ascii_case(k.trim()))).map(|k| Study::new(*k)).collect())
        .unwrap_or_default();
    let state: Shared = Rc::new(RefCell::new(State {
        chart,
        symbol: env("CHARTIZER_SYMBOL").unwrap_or_else(|| "SPY".into()),
        interval,
        studies,
        lists: load_lists(),
        quotes: HashMap::new(),
        size: (1000.0, 700.0),
        loading: 0,
        drag_last: 0.0,
    }));
    if env("CHARTIZER_DARK").is_some() {
        adw::StyleManager::default().set_color_scheme(adw::ColorScheme::ForceDark);
    }
    apply_theme(&mut state.borrow_mut());

    // Chart.
    let area = gtk::DrawingArea::builder().hexpand(true).vexpand(true).focusable(true).build();
    {
        let state = state.clone();
        area.set_draw_func(move |_, cr, w, h| {
            let mut st = state.borrow_mut();
            st.size = (w as f64, h as f64);
            let ops = st.chart.render(w as f64, h as f64);
            paint::paint(cr, &ops);
        });
    }
    let legend = gtk::Label::builder().xalign(0.0).halign(gtk::Align::Start).valign(gtk::Align::Start).margin_start(10).margin_top(6).build();
    legend.add_css_class("numeric");
    legend.set_can_target(false);
    let overlay = gtk::Overlay::builder().child(&area).build();
    overlay.add_overlay(&legend);

    // Sidebar: the watchlist.
    let list = gtk::ListBox::builder().css_classes(["navigation-sidebar"]).build();
    let scroller = gtk::ScrolledWindow::builder().child(&list).vexpand(true).hscrollbar_policy(gtk::PolicyType::Never).build();
    let side_header = adw::HeaderBar::builder().title_widget(&adw::WindowTitle::new("Watchlist", "")).show_end_title_buttons(false).build();
    let side = adw::ToolbarView::new();
    side.add_top_bar(&side_header);
    side.set_content(Some(&scroller));

    // Header bar: symbol, timeframe, chart type, indicators.
    let search = gtk::SearchEntry::builder().placeholder_text("Symbol").width_chars(14).build();
    let iv_names: Vec<&str> = INTERVALS.iter().map(|i| i.name()).collect();
    let iv_drop = gtk::DropDown::from_strings(&iv_names);
    iv_drop.set_selected(INTERVALS.iter().position(|i| *i == interval).unwrap_or(7) as u32);
    iv_drop.set_tooltip_text(Some("Timeframe"));
    let type_names: Vec<&str> = ChartType::ALL.iter().map(|t| t.name()).collect();
    let type_drop = gtk::DropDown::from_strings(&type_names);
    type_drop.set_selected(1);
    type_drop.set_tooltip_text(Some("Chart type"));
    let ind_box = gtk::Box::new(gtk::Orientation::Vertical, 2);
    ind_box.set_margin_top(6);
    ind_box.set_margin_bottom(6);
    let ind_scroll = gtk::ScrolledWindow::builder().child(&ind_box).min_content_height(420).min_content_width(260).build();
    let ind_pop = gtk::Popover::builder().child(&ind_scroll).build();
    let ind_btn = gtk::MenuButton::builder().label("Indicators").popover(&ind_pop).tooltip_text("Indicators").build();
    let log_btn = gtk::ToggleButton::builder().label("log").tooltip_text("Log scale").build();
    let pct_btn = gtk::ToggleButton::builder().label("%").tooltip_text("Percent scale").build();

    let header = adw::HeaderBar::new();
    header.pack_start(&search);
    header.pack_start(&iv_drop);
    header.pack_start(&type_drop);
    header.pack_start(&ind_btn);
    header.pack_end(&pct_btn);
    header.pack_end(&log_btn);
    let content = adw::ToolbarView::new();
    content.add_top_bar(&header);
    content.set_content(Some(&overlay));
    let toast = adw::ToastOverlay::new();
    toast.set_child(Some(&content));

    let split = adw::OverlaySplitView::builder().sidebar(&side).content(&toast).min_sidebar_width(240.0).max_sidebar_width(320.0).build();
    let window = adw::ApplicationWindow::builder().application(app).title("Chartizer").default_width(1360).default_height(860).width_request(360).height_request(400).content(&split).build();
    let bp = adw::Breakpoint::new(adw::BreakpointCondition::parse("max-width: 760sp").unwrap());
    bp.add_setter(&split, "collapsed", Some(&true.to_value()));
    window.add_breakpoint(bp);

    let ui = Rc::new(Ui { area: area.clone(), legend: legend.clone(), list: list.clone(), toast, window: window.clone() });

    // Indicators popover: one switch per indicator.
    for kind in StudyKind::ALL.iter().copied().filter(|k| !matches!(k, StudyKind::VpVisible | StudyKind::VpFixed | StudyKind::NetVolume)) {
        let on = state.borrow().studies.iter().any(|s| s.kind == kind);
        let cb = gtk::CheckButton::builder().label(kind.name()).active(on).margin_start(10).margin_end(10).build();
        let (state, ui) = (state.clone(), ui.clone());
        cb.connect_toggled(move |b| {
            {
                let mut st = state.borrow_mut();
                if b.is_active() {
                    st.studies.push(Study::new(kind));
                } else {
                    st.studies.retain(|s| s.kind != kind);
                }
                recompute(&mut st);
            }
            ui.area.queue_draw();
        });
        ind_box.append(&cb);
    }

    // Interactions: drag pans, scroll zooms (sideways scroll pans), the pointer shows the crosshair.
    let drag = gtk::GestureDrag::new();
    {
        let state = state.clone();
        drag.connect_drag_begin(move |_, _, _| state.borrow_mut().drag_last = 0.0);
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        drag.connect_drag_update(move |_, dx, _| {
            let mut st = state.borrow_mut();
            let step = dx - st.drag_last;
            st.drag_last = dx;
            let pw = st.size.0 - AXIS_WIDTH;
            st.chart.pan(step, pw);
            drop(st);
            ui.area.queue_draw();
        });
    }
    area.add_controller(drag);
    let scroll = gtk::EventControllerScroll::new(gtk::EventControllerScrollFlags::BOTH_AXES);
    {
        let (state, ui) = (state.clone(), ui.clone());
        scroll.connect_scroll(move |c, dx, dy| {
            let mut st = state.borrow_mut();
            let pw = st.size.0 - AXIS_WIDTH;
            let precise = c.unit() == gdk::ScrollUnit::Surface;
            if dx.abs() > dy.abs() {
                let per_bar = (pw / st.chart.visible_count).max(0.5);
                st.chart.pan(-dx * if precise { 1.0 } else { 40.0 } / per_bar * per_bar, pw);
            } else {
                st.chart.zoom(1.0 + dy * if precise { 0.01 } else { 0.1 }, pw);
            }
            drop(st);
            ui.area.queue_draw();
            glib::Propagation::Stop
        });
    }
    area.add_controller(scroll);
    let motion = gtk::EventControllerMotion::new();
    {
        let (state, ui) = (state.clone(), ui.clone());
        motion.connect_motion(move |_, x, y| {
            let mut st = state.borrow_mut();
            st.chart.hover = Some((x, y));
            ui.legend.set_text(&legend_text(&st));
            drop(st);
            ui.area.queue_draw();
        });
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        motion.connect_leave(move |_| {
            let mut st = state.borrow_mut();
            st.chart.hover = None;
            ui.legend.set_text(&legend_text(&st));
            drop(st);
            ui.area.queue_draw();
        });
    }
    area.add_controller(motion);
    let click = gtk::GestureClick::new();
    {
        let (state, ui) = (state.clone(), ui.clone());
        click.connect_pressed(move |_, n, _, _| {
            if n == 2 {
                let mut st = state.borrow_mut();
                st.chart.visible_count = 150.0;
                st.chart.right_offset = -6.0;
                st.chart.manual_range = None;
                drop(st);
                ui.area.queue_draw();
            }
        });
    }
    area.add_controller(click);

    // Header controls.
    {
        let (state, ui) = (state.clone(), ui.clone());
        search.connect_activate(move |e| {
            let s = e.text().trim().to_uppercase();
            if s.is_empty() {
                return;
            }
            state.borrow_mut().symbol = s;
            e.set_text("");
            load(&state, &ui);
        });
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        iv_drop.connect_selected_notify(move |d| {
            state.borrow_mut().interval = INTERVALS[d.selected() as usize];
            load(&state, &ui);
        });
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        type_drop.connect_selected_notify(move |d| {
            state.borrow_mut().chart.style.kind = ChartType::ALL[d.selected() as usize];
            ui.area.queue_draw();
        });
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        log_btn.connect_toggled(move |b| {
            state.borrow_mut().chart.options.log = b.is_active();
            ui.area.queue_draw();
        });
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        pct_btn.connect_toggled(move |b| {
            state.borrow_mut().chart.options.percent = b.is_active();
            ui.area.queue_draw();
        });
    }
    {
        let (state, ui) = (state.clone(), ui.clone());
        list.connect_row_activated(move |_, row| {
            let s = row.widget_name().to_string();
            if s.is_empty() {
                return;
            }
            state.borrow_mut().symbol = s;
            load(&state, &ui);
        });
    }
    // Light / dark follows the system.
    {
        let (state, ui) = (state.clone(), ui.clone());
        adw::StyleManager::default().connect_dark_notify(move |_| {
            apply_theme(&mut state.borrow_mut());
            fill_list(&state, &ui);
            ui.area.queue_draw();
        });
    }

    if let Some(h) = env("CHARTIZER_HOVER") {
        let v: Vec<f64> = h.split(',').filter_map(|x| x.trim().parse().ok()).collect();
        if v.len() == 2 {
            state.borrow_mut().chart.hover = Some((v[0], v[1]));
        }
    }
    save_lists(&state.borrow().lists);
    fill_list(&state, &ui);
    window.present();
    load(&state, &ui);
    refresh_quotes(&state, &ui);
    {
        let (state, ui) = (state.clone(), ui.clone());
        glib::timeout_add_seconds_local(30, move || {
            refresh_quotes(&state, &ui);
            glib::ControlFlow::Continue
        });
    }
}

fn main() -> glib::ExitCode {
    let app = adw::Application::builder().application_id(APP_ID).flags(gio::ApplicationFlags::NON_UNIQUE).build();
    app.connect_activate(build);
    app.run_with_args::<&str>(&[])
}
