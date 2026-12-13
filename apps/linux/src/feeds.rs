//! The crypto Feed menu (CryptoFeedMenu.swift): where a crypto chart's prices come from. Default (the symbol's own
//! exchange, with older daily history from the exchange that goes back furthest) or one exchange's spot market or
//! perpetual. Saved in prefs.json ("crypto.feeds"), as on the Mac. The button shows only for crypto symbols.

use crate::{config_dir, load, Shared, Ui};
use adw::prelude::*;
use chartizer_core::symbols::crypto_product;
use gtk::{gio, glib};
use serde_json::Value;
use std::cell::RefCell;
use std::rc::Rc;

thread_local! {
    static BUTTON: RefCell<Option<gtk::MenuButton>> = const { RefCell::new(None) };
}

fn prefs_path() -> std::path::PathBuf {
    config_dir().join("prefs.json")
}

/// The source's label from the market lists already known (no network), for the button.
fn source_label(symbol: &str) -> String {
    let d = chartizer_data::crypto::directory_cached();
    let raw = chartizer_data::crypto::feed(symbol).unwrap_or_else(|| symbol.to_string());
    d.and_then(|d| d.resolve(&raw)).map(|p| p.label()).unwrap_or_else(|| "Feed".into())
}

/// Shows the button for a crypto chart, with where its prices come from.
pub fn sync(state: &Shared) {
    let sym = state.borrow().s.symbol.clone();
    BUTTON.with(|b| {
        if let Some(b) = b.borrow().as_ref() {
            let crypto = crypto_product(&sym).is_some();
            b.set_visible(crypto);
            if crypto {
                b.set_label(&source_label(&sym));
            }
        }
    });
}

fn choose(state: &Shared, ui: &Rc<Ui>, symbol: &str, feed: Option<&str>) {
    let old = std::fs::read_to_string(prefs_path()).unwrap_or_default();
    let next = chartizer_core::crypto::set_feed_in_prefs(&old, symbol, feed);
    let _ = std::fs::create_dir_all(config_dir());
    let _ = std::fs::write(prefs_path(), &next);
    chartizer_data::crypto::load_feeds(&next);
    sync(state);
    load(state, ui);
}

/// The header button; reads the saved choices.
pub fn button(state: &Shared, ui: &Rc<Ui>) -> gtk::MenuButton {
    chartizer_data::crypto::load_feeds(&std::fs::read_to_string(prefs_path()).unwrap_or_default());
    let body = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(2).margin_top(8).margin_bottom(8).margin_start(8).margin_end(8).build();
    let scroll = gtk::ScrolledWindow::builder().child(&body).propagate_natural_height(true).max_content_height(520).hscrollbar_policy(gtk::PolicyType::Never).build();
    let pop = gtk::Popover::builder().child(&scroll).build();
    let b = gtk::MenuButton::builder().label("Feed").tooltip_text("Where the prices come from. Pick an exchange, spot or perpetual; Default joins older daily history from the exchange that goes back furthest.").popover(&pop).visible(false).build();
    let (state2, ui2) = (state.clone(), ui.clone());
    pop.connect_show(move |pop| {
        while let Some(c) = body.first_child() {
            body.remove(&c);
        }
        body.append(&gtk::Label::builder().label("Loading the exchanges' markets…").css_classes(["dim-label"]).build());
        let sym = state2.borrow().s.symbol.clone();
        let (body, pop, state, ui) = (body.clone(), pop.clone(), state2.clone(), ui2.clone());
        glib::spawn_future_local(async move {
            let s2 = sym.clone();
            let m: Value = gio::spawn_blocking(move || chartizer_data::crypto::feed_menu(&s2)).await.unwrap_or(Value::Null);
            while let Some(c) = body.first_child() {
                body.remove(&c);
            }
            let current = m["current"].as_str().map(str::to_string);
            let def = m["default"].as_str().unwrap_or("first exchange that lists it");
            let first = gtk::CheckButton::builder().label(format!("Default: {def}, longest history")).active(current.is_none()).build();
            {
                let (state, ui, pop, sym) = (state.clone(), ui.clone(), pop.clone(), sym.clone());
                first.connect_toggled(move |c| {
                    if c.is_active() {
                        pop.popdown();
                        choose(&state, &ui, &sym, None);
                    }
                });
            }
            body.append(&first);
            for (key, title) in [("spot", "Spot"), ("perp", "Perpetual futures")] {
                let items = m[key].as_array().cloned().unwrap_or_default();
                if items.is_empty() {
                    continue;
                }
                body.append(&gtk::Label::builder().label(title).xalign(0.0).css_classes(["heading"]).margin_top(6).build());
                for it in items {
                    let feed = it["symbol"].as_str().unwrap_or("").to_string();
                    let c = gtk::CheckButton::builder().label(it["label"].as_str().unwrap_or("")).group(&first).active(current.as_deref() == Some(feed.as_str())).build();
                    let (state, ui, pop, sym) = (state.clone(), ui.clone(), pop.clone(), sym.clone());
                    c.connect_toggled(move |c| {
                        if c.is_active() {
                            pop.popdown();
                            choose(&state, &ui, &sym, Some(&feed));
                        }
                    });
                    body.append(&c);
                }
            }
        });
    });
    BUTTON.with(|x| *x.borrow_mut() = Some(b.clone()));
    sync(state);
    b
}
