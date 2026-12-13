//! The timeframe controls (TimeframePicker.swift): the starred timeframes as chips beside a button whose popover lists
//! all of them, grouped (Minutes, Hours, Days, Weeks, Months), each with a star. A click on a row switches the chart;
//! a click on a star stars or unstars it. Stars are saved to prefs.json ("tf.favorites"); Reset to defaults restores
//! the shipped ones. Debug hook: CHARTIZER_POPUP=timeframes opens the popover.

use crate::{load, Shared, Ui};
use adw::prelude::*;
use chartizer_core::Interval;
use gtk::glib;
use serde_json::{json, Value};
use std::rc::Rc;

pub struct Widgets {
    pub chips: gtk::Box,
    pub picker: gtk::MenuButton,
    list: gtk::Box,
}

/// The widgets, before the window's state exists (`install` wires them).
pub fn widgets() -> Widgets {
    let chips = gtk::Box::builder().orientation(gtk::Orientation::Horizontal).css_classes(["linked"]).valign(gtk::Align::Center).build();
    let list = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(0).margin_top(4).margin_bottom(6).build();
    let scroll = gtk::ScrolledWindow::builder()
        .child(&list)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .propagate_natural_height(true)
        .max_content_height(560)
        .min_content_width(240)
        .build();
    let pop = gtk::Popover::builder().child(&scroll).build();
    let picker = gtk::MenuButton::builder().popover(&pop).icon_name("pan-down-symbolic").tooltip_text("All timeframes").build();
    Widgets { chips, picker, list }
}

pub fn install(state: &Shared, ui: &Rc<Ui>) {
    if let Some(pop) = ui.tf.picker.popover() {
        let (state, ui) = (state.clone(), ui.clone());
        pop.connect_show(move |_| fill_list(&state, &ui));
    }
    refresh(state, ui);
}

fn timeframes(state: &Shared) -> Value {
    state.borrow_mut().s.command(&json!({"cmd":"timeframes"}))
}

fn long_names(tf: &Value) -> Vec<(String, String)> {
    tf["groups"]
        .as_array()
        .into_iter()
        .flatten()
        .flat_map(|g| g["intervals"].as_array().cloned().unwrap_or_default())
        .map(|i| (i["name"].as_str().unwrap_or("").to_string(), i["long"].as_str().unwrap_or("").to_string()))
        .collect()
}

/// Switches the active chart to `name`.
fn pick(state: &Shared, ui: &Rc<Ui>, name: &str) {
    let Some(iv) = Interval::from_name(name) else { return };
    let changed = state.borrow().s.interval != iv;
    if changed {
        state.borrow_mut().s.interval = iv;
        load(state, ui);
    }
    // Rebuilt after the click's handler returns (the chip clicked is replaced).
    let (state, ui) = (state.clone(), ui.clone());
    glib::idle_add_local_once(move || refresh(&state, &ui));
}

/// Rebuilds the chips from the stars and marks the current timeframe.
pub fn refresh(state: &Shared, ui: &Rc<Ui>) {
    let tf = timeframes(state);
    let cur = tf["current"].as_str().unwrap_or("").to_string();
    let longs = long_names(&tf);
    let long = |n: &str| longs.iter().find(|(k, _)| k == n).map(|(_, l)| l.clone()).unwrap_or_default();
    let chips = &ui.tf.chips;
    while let Some(c) = chips.first_child() {
        chips.remove(&c);
    }
    let favs: Vec<String> = tf["favorites"].as_array().into_iter().flatten().filter_map(|f| f.as_str().map(String::from)).collect();
    for f in &favs {
        let b = gtk::ToggleButton::builder().label(f.as_str()).active(*f == cur).tooltip_text(long(f)).build();
        b.add_css_class("numeric");
        let (state, ui, name) = (state.clone(), ui.clone(), f.clone());
        b.connect_clicked(move |_| pick(&state, &ui, &name));
        chips.append(&b);
    }
    // A timeframe that isn't starred shows on the picker button itself.
    if favs.contains(&cur) || cur.is_empty() {
        ui.tf.picker.set_icon_name("pan-down-symbolic");
    } else {
        ui.tf.picker.set_label(&cur);
        ui.tf.picker.set_always_show_arrow(true);
    }
    ui.tf.picker.set_tooltip_text(Some(&format!("All timeframes · now {}", long(&cur))));
}

/// The popover's list: each group, each timeframe with its star.
fn fill_list(state: &Shared, ui: &Rc<Ui>) {
    let tf = timeframes(state);
    let cur = tf["current"].as_str().unwrap_or("").to_string();
    let list = &ui.tf.list;
    while let Some(c) = list.first_child() {
        list.remove(&c);
    }
    for g in tf["groups"].as_array().into_iter().flatten() {
        let head = gtk::Label::builder().label(g["title"].as_str().unwrap_or("")).xalign(0.0).css_classes(["caption-heading", "dim-label"]).margin_start(10).margin_top(8).margin_bottom(2).build();
        list.append(&head);
        for i in g["intervals"].as_array().into_iter().flatten() {
            let name = i["name"].as_str().unwrap_or("").to_string();
            let starred = i["starred"].as_bool().unwrap_or(false);
            let row = gtk::Box::new(gtk::Orientation::Horizontal, 2);
            let label = gtk::Label::builder().label(i["long"].as_str().unwrap_or(&name)).xalign(0.0).hexpand(true).build();
            if name == cur {
                label.add_css_class("heading");
                label.add_css_class("accent");
            }
            let go = gtk::Button::builder().child(&label).css_classes(["flat"]).hexpand(true).build();
            {
                let (state, ui, name) = (state.clone(), ui.clone(), name.clone());
                go.connect_clicked(move |_| {
                    if let Some(p) = ui.tf.picker.popover() {
                        p.popdown();
                    }
                    pick(&state, &ui, &name);
                });
            }
            let star = gtk::Button::builder()
                .icon_name(if starred { "starred-symbolic" } else { "non-starred-symbolic" })
                .css_classes(["flat", "circular"])
                .tooltip_text(if starred { "Remove from the toolbar" } else { "Show in the toolbar" })
                .valign(gtk::Align::Center)
                .build();
            {
                let (state, ui, name) = (state.clone(), ui.clone(), name.clone());
                star.connect_clicked(move |_| toggle_star(&state, &ui, &name));
            }
            row.append(&go);
            row.append(&star);
            list.append(&row);
        }
    }
}

/// Stars or unstars a timeframe, saves prefs.json and gives every chart of the grid the same stars.
pub fn toggle_star(state: &Shared, ui: &Rc<Ui>, name: &str) {
    let r = state.borrow_mut().s.command(&json!({"cmd":"toggleFavorite","interval": name}));
    if r["changed"] != true {
        return;
    }
    crate::prefs::apply_all(state, &json!({"tf.favorites": r["favorites"]}));
    crate::prefs::save(state);
    let (state, ui) = (state.clone(), ui.clone());
    glib::idle_add_local_once(move || {
        refresh(&state, &ui);
        fill_list(&state, &ui);
    });
}
