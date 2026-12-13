//! The Financials window (FinancialsView): an overview (valuation, next report, revenue and EPS by quarter) and the
//! earnings cards (EPS adjusted or GAAP, revenue; reported vs estimate by quarter or year, with surprises). The core
//! fetches and merges the data (chartizer_data::financials) and draws the bar charts (fin_view).

use crate::{env, paint, Shared, Ui};
use adw::prelude::*;
use chartizer_core::fin_view;
use chartizer_core::financials::Financials;
use chartizer_core::symbols::display;
use gtk::{gio, glib};
use serde_json::Value;
use std::cell::{Cell, RefCell};
use std::rc::Rc;

pub fn open(state: &Shared, ui: &Rc<Ui>) {
    let (symbol, contact) = {
        let st = state.borrow();
        (st.s.symbol.clone(), st.s.prefs.sec_contact.clone())
    };
    let win = adw::Window::builder().title(format!("{} · Financials", display(&symbol))).default_width(920).default_height(780).transient_for(&ui.window).build();
    let tb = adw::ToolbarView::new();
    let header = adw::HeaderBar::new();
    let stack = adw::ViewStack::new();
    let switcher = adw::ViewSwitcher::builder().stack(&stack).policy(adw::ViewSwitcherPolicy::Wide).build();
    header.set_title_widget(Some(&switcher));
    tb.add_top_bar(&header);
    let spinner = gtk::Spinner::builder().spinning(true).width_request(32).height_request(32).halign(gtk::Align::Center).valign(gtk::Align::Center).build();
    tb.set_content(Some(&spinner));
    win.set_content(Some(&tb));
    win.present();
    let demo = env("CHARTIZER_DEMO").is_some();
    let dark = adw::StyleManager::default().is_dark();
    glib::spawn_future_local(async move {
        let s2 = symbol.clone();
        let res = gio::spawn_blocking(move || {
            if demo {
                Ok(fin_view::demo(std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0)))
            } else {
                chartizer_data::financials(&s2, &contact).map_err(|e| e.to_string())
            }
        })
        .await;
        match res {
            Ok(Ok(f)) => {
                if let Some(n) = &f.name {
                    win.set_title(Some(&format!("{n} · Financials")));
                }
                let f = Rc::new(f);
                stack.add_titled_with_icon(&scrolled(&overview(&f, dark)), Some("overview"), "Overview", "view-grid-symbolic");
                stack.add_titled_with_icon(&scrolled(&earnings(&f, dark)), Some("earnings"), "Earnings", "view-paged-symbolic");
                if env("CHARTIZER_FIN_TAB").as_deref() == Some("overview") {
                    stack.set_visible_child_name("overview");
                } else {
                    stack.set_visible_child_name("earnings");
                }
                tb.set_content(Some(&stack));
            }
            Ok(Err(e)) => {
                let page = adw::StatusPage::builder().icon_name("x-office-spreadsheet-symbolic").title(format!("No financials available for {}", display(&symbol))).description(glib::markup_escape_text(&e).to_string()).build();
                tb.set_content(Some(&page));
            }
            Err(_) => {}
        }
    });
}

fn scrolled(child: &impl IsA<gtk::Widget>) -> gtk::ScrolledWindow {
    let clamp = adw::Clamp::builder().maximum_size(1000).child(child).margin_top(12).margin_bottom(18).margin_start(16).margin_end(16).build();
    gtk::ScrolledWindow::builder().child(&clamp).hscrollbar_policy(gtk::PolicyType::Never).vexpand(true).build()
}

fn card(title: &str) -> (gtk::Box, gtk::Box) {
    let b = gtk::Box::new(gtk::Orientation::Vertical, 8);
    b.add_css_class("card");
    let inner = gtk::Box::new(gtk::Orientation::Vertical, 8);
    inner.set_margin_top(12);
    inner.set_margin_bottom(12);
    inner.set_margin_start(12);
    inner.set_margin_end(12);
    let t = gtk::Label::builder().label(title).halign(gtk::Align::Start).css_classes(["heading"]).build();
    inner.append(&t);
    b.append(&inner);
    (b, inner)
}

fn caption(text: &str) -> gtk::Label {
    gtk::Label::builder().label(text).wrap(true).xalign(0.0).css_classes(["caption", "dim-label"]).build()
}

/// A drawing area that asks the core for its draw list at its current width.
fn chart_area(height: i32, ops: impl Fn(f64) -> Vec<chartizer_core::chart::Op> + 'static) -> gtk::DrawingArea {
    let a = gtk::DrawingArea::builder().content_height(height).hexpand(true).build();
    a.set_draw_func(move |_, cr, w, _| paint::paint(cr, &ops(w as f64)));
    a
}

fn overview(f: &Rc<Financials>, dark: bool) -> gtk::Box {
    let root = gtk::Box::new(gtk::Orientation::Vertical, 18);
    let v = fin_view::overview(f, 400.0, dark, false);
    let stats = gtk::FlowBox::builder().selection_mode(gtk::SelectionMode::None).min_children_per_line(2).max_children_per_line(4).column_spacing(12).row_spacing(12).homogeneous(true).build();
    for s in v["stats"].as_array().into_iter().flatten() {
        let b = gtk::Box::new(gtk::Orientation::Vertical, 2);
        b.append(&caption(s[0].as_str().unwrap_or("")));
        b.append(&gtk::Label::builder().label(s[1].as_str().unwrap_or("—")).xalign(0.0).css_classes(["title-4", "numeric"]).build());
        stats.insert(&b, -1);
    }
    root.append(&stats);
    let row = gtk::Box::new(gtk::Orientation::Horizontal, 16);
    row.set_homogeneous(true);
    for (title, which) in [("Revenue (quarterly)", 0), ("EPS, adjusted (quarterly)", 1)] {
        let (c, inner) = card(title);
        let all = if which == 0 {
            fin_view::groups(&f.quarterly, false, false, |p| (p.revenue, p.rev_est.as_ref().and_then(|e| e.avg)))
        } else {
            fin_view::groups(&f.quarterly, false, false, |p| (p.eps_actual, p.eps_est.as_ref().and_then(|e| e.avg)))
        };
        let g: Vec<fin_view::BarGroup> = all[all.len().saturating_sub(8)..].to_vec();
        if g.is_empty() {
            inner.append(&caption(if which == 0 { "No revenue data" } else { "No EPS data" }));
        } else {
            let fm = if which == 0 { fin_view::Format::Compact } else { fin_view::Format::Eps };
            inner.append(&chart_area(170, move |w| fin_view::bar_chart(&g, fm, w, 170.0, dark, None, true)));
        }
        row.append(&c);
    }
    root.append(&row);
    if let Some(n) = v["next"].as_object() {
        let (c, inner) = card(n["title"].as_str().unwrap_or("Next report"));
        for l in n["lines"].as_array().into_iter().flatten() {
            inner.append(&gtk::Label::builder().label(l.as_str().unwrap_or("")).xalign(0.0).css_classes(["numeric"]).build());
        }
        root.append(&c);
    }
    root.append(&caption(fin_view::source_note(f)));
    root
}

fn earnings(f: &Rc<Financials>, dark: bool) -> gtk::Box {
    let root = gtk::Box::new(gtk::Orientation::Vertical, 18);
    root.append(&metric_card(f, "eps", dark));
    root.append(&metric_card(f, "revenue", dark));
    root.append(&caption(fin_view::source_note(f)));
    root
}

/// A metric card (MetricCard): title, basis, earlier / later, quarterly / annual; the chart; Reported / Estimate /
/// Surprise rows under their bars; a note.
fn metric_card(f: &Rc<Financials>, which: &'static str, dark: bool) -> gtk::Box {
    let annual = Rc::new(Cell::new(env("CHARTIZER_FIN_ANNUAL").is_some()));
    let basis = Rc::new(Cell::new(0usize));
    let shift = Rc::new(Cell::new(0usize));
    let hover = Rc::new(Cell::new(None::<usize>));
    let view = Rc::new(RefCell::new(Value::Null));
    let (c, inner) = card(if which == "eps" { "EPS" } else { "Revenue" });
    let head = inner.first_child().unwrap();
    inner.remove(&head);
    let bar = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    bar.append(&head);
    let basis_box = gtk::Box::builder().css_classes(["linked"]).build();
    bar.append(&basis_box);
    let spacer = gtk::Box::builder().hexpand(true).build();
    bar.append(&spacer);
    let earlier = gtk::Button::builder().icon_name("go-previous-symbolic").tooltip_text("Earlier periods").css_classes(["flat"]).build();
    let later = gtk::Button::builder().icon_name("go-next-symbolic").tooltip_text("Later periods").css_classes(["flat"]).build();
    bar.append(&earlier);
    bar.append(&later);
    let period = gtk::Box::builder().css_classes(["linked"]).build();
    let q = gtk::ToggleButton::with_label("Quarterly");
    let y = gtk::ToggleButton::with_label("Annual");
    y.set_group(Some(&q));
    if annual.get() { y.set_active(true) } else { q.set_active(true) }
    period.append(&q);
    period.append(&y);
    bar.append(&period);
    inner.append(&bar);
    let legend = gtk::Label::builder().use_markup(true).xalign(0.0).css_classes(["caption"]).label("<span foreground='#2962FF'>■</span> Reported    <span foreground='#B2B5BE'>■</span> Estimate").build();
    inner.append(&legend);
    let window = 10usize;
    let parts: Rc<dyn Fn(f64) -> (Value, Vec<chartizer_core::chart::Op>)> = {
        let (f, annual, basis, shift, hover) = (f.clone(), annual.clone(), basis.clone(), shift.clone(), hover.clone());
        Rc::new(move |w| fin_view::metric_parts(&f, which, annual.get(), basis.get(), shift.get(), window, w, dark, hover.get(), false))
    };
    let compute: Rc<dyn Fn(f64) -> Value> = {
        let parts = parts.clone();
        Rc::new(move |w| parts(w).0)
    };
    let area = gtk::DrawingArea::builder().content_height(210).hexpand(true).build();
    {
        let (parts, view) = (parts.clone(), view.clone());
        area.set_draw_func(move |_, cr, w, _| {
            let (v, ops) = parts(w as f64);
            paint::paint(cr, &ops);
            *view.borrow_mut() = v;
        });
    }
    let table = gtk::Grid::builder().column_homogeneous(true).row_spacing(4).margin_end(fin_view::AXIS_W as i32).build();
    inner.append(&area);
    inner.append(&table);
    let note = caption("");
    inner.append(&note);
    let refresh: Rc<dyn Fn()> = {
        let (compute, table, note, area, earlier, later, basis_box, legend, basis) = (compute.clone(), table.clone(), note.clone(), area.clone(), earlier.clone(), later.clone(), basis_box.clone(), legend.clone(), basis.clone());
        let me: Rc<RefCell<Option<Rc<dyn Fn()>>>> = Rc::new(RefCell::new(None));
        let me2 = me.clone();
        let f: Rc<dyn Fn()> = Rc::new(move || {
            let v = compute(area.width().max(600) as f64);
            while let Some(ch) = table.first_child() {
                table.remove(&ch);
            }
            let gs = v["groups"].as_array().cloned().unwrap_or_default();
            let mut rows = vec![("Reported", "reportedText")];
            if v["showEstimate"].as_bool() == Some(true) {
                rows.push(("Estimate", "estimateText"));
            }
            if v["showSurprise"].as_bool() == Some(true) {
                rows.push(("Surprise", "surpriseText"));
            }
            for (r, (title, key)) in rows.iter().enumerate() {
                for (i, g) in gs.iter().enumerate() {
                    let text = g[*key].as_str().unwrap_or("—");
                    let l = gtk::Label::builder().label(text).css_classes(["caption", "numeric"]).build();
                    if *key == "surpriseText" {
                        if let Some(s) = g["surprise"].as_f64() {
                            l.set_markup(&format!("<span foreground='{}'>{text}</span>", if s >= 0.0 { fin_view::GREEN } else { fin_view::RED }));
                        }
                    } else if *key == "estimateText" || g[*key].is_null() {
                        l.add_css_class("dim-label");
                    }
                    table.attach(&l, i as i32, r as i32, 1, 1);
                }
                let t = gtk::Label::builder().label(*title).css_classes(["caption", "dim-label"]).xalign(0.0).margin_start(6).build();
                table.attach(&t, gs.len() as i32, r as i32, 1, 1);
            }
            note.set_text(v["note"].as_str().unwrap_or(""));
            note.set_visible(!v["note"].is_null());
            legend.set_visible(v["showEstimate"].as_bool() == Some(true));
            earlier.set_sensitive(v["shift"].as_u64() < v["maxShift"].as_u64());
            later.set_sensitive(v["shift"].as_u64().unwrap_or(0) > 0);
            basis.set(v["basis"].as_u64().unwrap_or(0) as usize);
            // The basis toggle (Adjusted / GAAP), rebuilt when the choices change.
            let bases: Vec<String> = v["bases"].as_array().into_iter().flatten().filter_map(|b| b.as_str().map(String::from)).collect();
            while let Some(ch) = basis_box.first_child() {
                basis_box.remove(&ch);
            }
            if bases.len() > 1 {
                let mut first: Option<gtk::ToggleButton> = None;
                for (k, name) in bases.iter().enumerate() {
                    let t = gtk::ToggleButton::with_label(name);
                    if let Some(g) = &first {
                        t.set_group(Some(g));
                    } else {
                        first = Some(t.clone());
                    }
                    t.set_active(k == basis.get());
                    let (basis, me) = (basis.clone(), me2.clone());
                    t.connect_toggled(move |t| {
                        if t.is_active() && basis.get() != k {
                            basis.set(k);
                            if let Some(r) = me.borrow().as_ref() {
                                r();
                            }
                        }
                    });
                    basis_box.append(&t);
                }
            }
            area.queue_draw();
        });
        *me.borrow_mut() = Some(f.clone());
        f
    };
    refresh();
    {
        let (shift, refresh) = (shift.clone(), refresh.clone());
        earlier.connect_clicked(move |_| {
            shift.set(shift.get() + window / 2);
            refresh();
        });
    }
    {
        let (shift, refresh) = (shift.clone(), refresh.clone());
        later.connect_clicked(move |_| {
            shift.set(shift.get().saturating_sub(window / 2));
            refresh();
        });
    }
    {
        let (annual, shift, refresh) = (annual.clone(), shift.clone(), refresh.clone());
        y.connect_toggled(move |b| {
            annual.set(b.is_active());
            shift.set(0);
            refresh();
        });
    }
    // Hover shades the group under the pointer and shows its numbers in a tooltip.
    let motion = gtk::EventControllerMotion::new();
    {
        let (hover, area2, view) = (hover.clone(), area.clone(), view.clone());
        motion.connect_motion(move |_, x, _| {
            let n = view.borrow()["groups"].as_array().map(|a| a.len()).unwrap_or(0);
            let w = area2.width() as f64 - fin_view::AXIS_W;
            let i = if x < w && n > 0 { Some((x / (w / n as f64)) as usize) } else { None };
            if i != hover.get() {
                hover.set(i);
                let tip = i.and_then(|i| view.borrow()["groups"].get(i).cloned()).map(|g| {
                    let mut s = g["label"].as_str().unwrap_or("").to_string();
                    if g["forecast"].as_bool() == Some(true) {
                        s += " (forecast)";
                    }
                    for (k, t) in [("reportedText", "Reported"), ("estimateText", "Estimate"), ("surpriseText", "Surprise")] {
                        if let Some(v) = g[k].as_str() {
                            s += &format!("\n{t}  {v}");
                        }
                    }
                    s
                });
                area2.set_tooltip_text(tip.as_deref());
                area2.queue_draw();
            }
        });
    }
    {
        let (hover, area2) = (hover.clone(), area.clone());
        motion.connect_leave(move |_| {
            hover.set(None);
            area2.queue_draw();
        });
    }
    area.add_controller(motion);
    c
}
