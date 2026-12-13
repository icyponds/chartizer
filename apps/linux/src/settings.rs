//! Indicator settings and the moving-average editor: an adw preferences dialog with a page for each. Edits go through
//! the core's `Session::command` and are saved to chart.json (the Swift app's Study / MovingAverage shapes).

use crate::{config_dir, Shared, Ui};
use adw::prelude::*;
use gtk::{gdk, glib};
use serde_json::{json, Value};
use std::rc::Rc;

pub fn load(state: &Shared) {
    if let Some(v) = std::fs::read_to_string(config_dir().join("chart.json")).ok().and_then(|s| serde_json::from_str::<Value>(&s).ok()) {
        state.borrow_mut().s.apply_settings(&v);
    }
}

pub fn save(state: &Shared) {
    let d = config_dir();
    let _ = std::fs::create_dir_all(&d);
    let _ = std::fs::write(d.join("chart.json"), serde_json::to_string_pretty(&state.borrow().s.settings_json()).unwrap_or_default());
}

fn cmd(state: &Shared, ui: &Rc<Ui>, v: Value) -> Value {
    let out = state.borrow_mut().s.command(&v);
    save(state);
    ui.area.queue_draw();
    out
}

fn rgba(hex: &str) -> gdk::RGBA {
    gdk::RGBA::parse(&hex[..7.min(hex.len())]).unwrap_or(gdk::RGBA::BLACK)
}

fn hex(c: &gdk::RGBA) -> String {
    let b = |x: f32| (x.clamp(0.0, 1.0) * 255.0).round() as u8;
    format!("#{:02X}{:02X}{:02X}", b(c.red()), b(c.green()), b(c.blue()))
}

fn color_button(hex_value: &str, changed: impl Fn(String) + 'static) -> gtk::ColorDialogButton {
    let b = gtk::ColorDialogButton::builder().dialog(&gtk::ColorDialog::builder().with_alpha(false).build()).rgba(&rgba(hex_value)).valign(gtk::Align::Center).build();
    b.connect_rgba_notify(move |b| changed(hex(&b.rgba())));
    b
}

/// The dialog, opened on `page` ("studies" or "averages").
pub fn open(state: &Shared, ui: &Rc<Ui>, page: &str) {
    let dialog = adw::PreferencesDialog::builder().title("Chart settings").search_enabled(false).build();
    let studies = adw::PreferencesPage::builder().title("Indicators").icon_name("utilities-system-monitor-symbolic").name("studies").build();
    let averages = adw::PreferencesPage::builder().title("Moving averages").icon_name("format-justify-fill-symbolic").name("averages").build();
    dialog.add(&studies);
    dialog.add(&averages);
    fill_studies(state, ui, &studies);
    fill_averages(state, ui, &averages);
    dialog.set_visible_page_name(page);
    dialog.present(Some(&ui.window));
}

fn clear(page: &adw::PreferencesPage, groups: &mut Vec<adw::PreferencesGroup>) {
    for g in groups.drain(..) {
        page.remove(&g);
    }
}

fn fill_studies(state: &Shared, ui: &Rc<Ui>, page: &adw::PreferencesPage) {
    // Groups are tracked on the page so a structural change (remove, reset) can rebuild them.
    let groups: Rc<std::cell::RefCell<Vec<adw::PreferencesGroup>>> = Rc::new(Default::default());
    let rebuild: Rc<dyn Fn()> = {
        let (state, ui, page, groups) = (state.clone(), ui.clone(), page.clone(), groups.clone());
        Rc::new_cyclic(|me: &std::rc::Weak<dyn Fn()>| {
            let me = me.clone();
            move || {
                clear(&page, &mut groups.borrow_mut());
                let list = state.borrow_mut().s.command(&json!({"cmd":"studies"}));
                let items = list.as_array().cloned().unwrap_or_default();
                if items.is_empty() {
                    let g = adw::PreferencesGroup::builder().title("No indicators").description("Add indicators from the Indicators menu; their inputs, colors and sources are set here.").build();
                    page.add(&g);
                    groups.borrow_mut().push(g);
                }
                for st in items {
                    let id = st["id"].as_str().unwrap_or_default().to_string();
                    let g = adw::PreferencesGroup::builder().title(st["kind"].as_str().unwrap_or_default()).build();
                    let actions = gtk::Box::new(gtk::Orientation::Horizontal, 6);
                    let reset = gtk::Button::builder().label("Reset").css_classes(["flat"]).tooltip_text("Back to the defaults").build();
                    let remove = gtk::Button::builder().icon_name("user-trash-symbolic").css_classes(["flat"]).tooltip_text("Remove indicator").build();
                    actions.append(&reset);
                    actions.append(&remove);
                    g.set_header_suffix(Some(&actions));
                    let params = st["params"].as_array().cloned().unwrap_or_default();
                    let values: Rc<std::cell::RefCell<Vec<f64>>> = Rc::new(std::cell::RefCell::new(params.iter().map(|p| p["value"].as_f64().unwrap_or(0.0)).collect()));
                    for (i, p) in params.iter().enumerate() {
                        let v = p["value"].as_f64().unwrap_or(0.0);
                        let int = v.fract() == 0.0 && p["default"].as_f64().unwrap_or(0.0).fract() == 0.0;
                        let adj = gtk::Adjustment::new(v, if int { 1.0 } else { 0.01 }, 5000.0, if int { 1.0 } else { 0.1 }, 10.0, 0.0);
                        let row = adw::SpinRow::builder().title(p["name"].as_str().unwrap_or_default()).adjustment(&adj).digits(if int { 0 } else { 2 }).build();
                        let (state, ui, id, values) = (state.clone(), ui.clone(), id.clone(), values.clone());
                        row.connect_value_notify(move |r| {
                            values.borrow_mut()[i] = r.value();
                            cmd(&state, &ui, json!({"cmd":"updateStudy","id":id,"params":*values.borrow()}));
                        });
                        g.add(&row);
                    }
                    let color_row = adw::ActionRow::builder().title("Color").build();
                    {
                        let (state, ui, id) = (state.clone(), ui.clone(), id.clone());
                        color_row.add_suffix(&color_button(st["color"].as_str().unwrap_or("#2962FF"), move |c| {
                            cmd(&state, &ui, json!({"cmd":"updateStudy","id":id,"color":c}));
                        }));
                    }
                    g.add(&color_row);
                    if let Some(sources) = st["sources"].as_array() {
                        let names: Vec<String> = sources.iter().filter_map(|s| s.as_str().map(String::from)).collect();
                        let refs: Vec<&str> = names.iter().map(String::as_str).collect();
                        let row = adw::ComboRow::builder().title("Source").model(&gtk::StringList::new(&refs)).build();
                        row.set_selected(names.iter().position(|n| Some(n.as_str()) == st["source"].as_str()).unwrap_or(0) as u32);
                        let (state, ui, id) = (state.clone(), ui.clone(), id.clone());
                        row.connect_selected_notify(move |r| {
                            if let Some(n) = names.get(r.selected() as usize) {
                                cmd(&state, &ui, json!({"cmd":"updateStudy","id":id,"source":n}));
                            }
                        });
                        g.add(&row);
                    }
                    {
                        let (state, ui, id, me) = (state.clone(), ui.clone(), id.clone(), me.clone());
                        reset.connect_clicked(move |_| {
                            cmd(&state, &ui, json!({"cmd":"updateStudy","id":id,"reset":true}));
                            if let Some(f) = me.upgrade() {
                                glib::idle_add_local_once(move || f());
                            }
                        });
                    }
                    {
                        let (state, ui, id, me) = (state.clone(), ui.clone(), id.clone(), me.clone());
                        remove.connect_clicked(move |_| {
                            cmd(&state, &ui, json!({"cmd":"removeStudy","id":id}));
                            if let Some(f) = me.upgrade() {
                                glib::idle_add_local_once(move || f());
                            }
                        });
                    }
                    page.add(&g);
                    groups.borrow_mut().push(g);
                }
            }
        })
    };
    rebuild();
    // Keep the closure alive with the page.
    unsafe { page.set_data("rebuild", rebuild) };
}

fn fill_averages(state: &Shared, ui: &Rc<Ui>, page: &adw::PreferencesPage) {
    let groups: Rc<std::cell::RefCell<Vec<adw::PreferencesGroup>>> = Rc::new(Default::default());
    let rebuild: Rc<dyn Fn()> = {
        let (state, ui, page, groups) = (state.clone(), ui.clone(), page.clone(), groups.clone());
        Rc::new_cyclic(|me: &std::rc::Weak<dyn Fn()>| {
            let me = me.clone();
            move || {
                clear(&page, &mut groups.borrow_mut());
                let kinds: Vec<String> = state.borrow_mut().s.command(&json!({"cmd":"maKinds"})).as_array().map(|a| a.iter().filter_map(|k| k.as_str().map(String::from)).collect()).unwrap_or_default();
                let list = Rc::new(std::cell::RefCell::new(state.borrow_mut().s.command(&json!({"cmd":"averages"})).as_array().cloned().unwrap_or_default()));
                let g = adw::PreferencesGroup::builder().title("Moving averages").description("Drawn on the price chart, in this order.").build();
                let actions = gtk::Box::new(gtk::Orientation::Horizontal, 6);
                let add = gtk::Button::builder().icon_name("list-add-symbolic").css_classes(["flat"]).tooltip_text("Add moving average").build();
                let reset = gtk::Button::builder().label("Reset to defaults").css_classes(["flat"]).build();
                actions.append(&reset);
                actions.append(&add);
                g.set_header_suffix(Some(&actions));
                let push: Rc<dyn Fn(bool)> = {
                    let (state, ui, list, me) = (state.clone(), ui.clone(), list.clone(), me.clone());
                    Rc::new(move |structural| {
                        cmd(&state, &ui, json!({"cmd":"setAverages","averages":*list.borrow()}));
                        if structural {
                            if let Some(f) = me.upgrade() {
                                glib::idle_add_local_once(move || f());
                            }
                        }
                    })
                };
                let n = list.borrow().len();
                for i in 0..n {
                    let ma = list.borrow()[i].clone();
                    let row = adw::ActionRow::builder().title(format!("{} {}", ma["kind"].as_str().unwrap_or(""), ma["length"])).build();
                    let refs: Vec<&str> = kinds.iter().map(String::as_str).collect();
                    let kind = gtk::DropDown::from_strings(&refs);
                    kind.set_valign(gtk::Align::Center);
                    kind.set_selected(kinds.iter().position(|k| Some(k.as_str()) == ma["kind"].as_str()).unwrap_or(0) as u32);
                    let len = gtk::SpinButton::with_range(1.0, 2000.0, 1.0);
                    len.set_value(ma["length"].as_f64().unwrap_or(20.0));
                    len.set_valign(gtk::Align::Center);
                    let del = gtk::Button::builder().icon_name("user-trash-symbolic").css_classes(["flat"]).valign(gtk::Align::Center).tooltip_text("Remove").build();
                    {
                        let (list, push, kinds, row) = (list.clone(), push.clone(), kinds.clone(), row.clone());
                        kind.connect_selected_notify(move |d| {
                            let k = kinds[d.selected() as usize].clone();
                            list.borrow_mut()[i]["kind"] = json!(k);
                            row.set_title(&format!("{} {}", k, list.borrow()[i]["length"]));
                            push(false);
                        });
                    }
                    {
                        let (list, push, row) = (list.clone(), push.clone(), row.clone());
                        len.connect_value_changed(move |s| {
                            list.borrow_mut()[i]["length"] = json!(s.value() as u64);
                            row.set_title(&format!("{} {}", list.borrow()[i]["kind"].as_str().unwrap_or(""), s.value() as u64));
                            push(false);
                        });
                    }
                    let color = {
                        let (list, push) = (list.clone(), push.clone());
                        color_button(ma["colorHex"].as_str().unwrap_or("#2962FF"), move |c| {
                            list.borrow_mut()[i]["colorHex"] = json!(c);
                            push(false);
                        })
                    };
                    {
                        let (list, push) = (list.clone(), push.clone());
                        del.connect_clicked(move |_| {
                            list.borrow_mut().remove(i);
                            push(true);
                        });
                    }
                    row.add_prefix(&color);
                    row.add_suffix(&kind);
                    row.add_suffix(&len);
                    row.add_suffix(&del);
                    g.add(&row);
                }
                {
                    let (list, push) = (list.clone(), push.clone());
                    add.connect_clicked(move |_| {
                        list.borrow_mut().push(json!({"kind":"SMA","length":20,"colorHex":"#2962FF"}));
                        push(true);
                    });
                }
                {
                    let (state, ui, me) = (state.clone(), ui.clone(), me.clone());
                    reset.connect_clicked(move |_| {
                        cmd(&state, &ui, json!({"cmd":"resetAverages"}));
                        if let Some(f) = me.upgrade() {
                            glib::idle_add_local_once(move || f());
                        }
                    });
                }
                page.add(&g);
                groups.borrow_mut().push(g);
            }
        })
    };
    rebuild();
    unsafe { page.set_data("rebuild", rebuild) };
}
