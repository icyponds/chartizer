//! Watchlist editing in the sidebar: the list menu (switch, new, rename, delete, add section), the add-symbol popover,
//! row menus (right-click or long-press) and drag-to-reorder. Every edit goes through the core's
//! `WatchlistFile::apply`, the same operations the Windows and Android apps send.

use crate::{fill_list, refresh_quotes, save_lists, Shared, Ui};
use adw::prelude::*;
use chartizer_core::watchlist;
use gtk::{gio, glib};
use serde_json::{json, Value};
use std::rc::Rc;

pub fn edit(state: &Shared, ui: &Rc<Ui>, op: Value) {
    let changed = state.borrow_mut().lists.apply(&op);
    if changed {
        save_lists(&state.borrow().lists);
        fill_list(state, ui);
        rebuild_menu(state, ui);
        if matches!(op["op"].as_str(), Some("add" | "select" | "newList")) {
            refresh_quotes(state, ui);
        }
    }
}

/// The sidebar title: the current list's name, opening the list menu.
pub fn rebuild_menu(state: &Shared, ui: &Rc<Ui>) {
    let st = state.borrow();
    let cur = st.lists.current();
    ui.list_button.set_label(&cur.name);
    let menu = gio::Menu::new();
    let lists = gio::Menu::new();
    for w in &st.lists.watchlists {
        let item = gio::MenuItem::new(Some(&w.name), None);
        item.set_action_and_target_value(Some("win.select-list"), Some(&w.id.to_variant()));
        lists.append_item(&item);
    }
    menu.append_section(Some("Watchlists"), &lists);
    let actions = gio::Menu::new();
    actions.append(Some("New list…"), Some("win.new-list"));
    actions.append(Some("Rename list…"), Some("win.rename-list"));
    actions.append(Some("Move list up"), Some("win.list-up"));
    actions.append(Some("Move list down"), Some("win.list-down"));
    actions.append(Some("Delete list"), Some("win.delete-list"));
    menu.append_section(None, &actions);
    let sec = gio::Menu::new();
    sec.append(Some("Add section…"), Some("win.add-section"));
    menu.append_section(None, &sec);
    ui.list_button.set_menu_model(Some(&menu));
}

/// Asks for a name (new list, renames, sections) with a libadwaita dialog.
pub fn ask_name(ui: &Rc<Ui>, title: &str, initial: &str, done: impl Fn(String) + 'static) {
    let entry = gtk::Entry::builder().text(initial).activates_default(true).build();
    let d = adw::AlertDialog::builder().heading(title).extra_child(&entry).build();
    d.add_responses(&[("cancel", "Cancel"), ("save", "Save")]);
    d.set_response_appearance("save", adw::ResponseAppearance::Suggested);
    d.set_default_response(Some("save"));
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        let t = entry.text().trim().to_string();
        if r == "save" && !t.is_empty() {
            done(t);
        }
    });
    d.present(Some(&ui.window));
}

fn new_id() -> String {
    watchlist::uuid_from(crate::random_bytes())
}

/// Window actions behind the list menu and the row menus.
pub fn install_actions(state: &Shared, ui: &Rc<Ui>) {
    let win = &ui.window;
    let add = |name: &str, ty: Option<&glib::VariantTy>, f: Box<dyn Fn(Option<&glib::Variant>)>| {
        let a = gio::SimpleAction::new(name, ty);
        a.connect_activate(move |_, v| f(v));
        win.add_action(&a);
    };
    let s = |v: Option<&glib::Variant>| v.and_then(|v| v.get::<String>()).unwrap_or_default();
    macro_rules! with {
        ($body:expr) => {{
            let (state, ui) = (state.clone(), ui.clone());
            Box::new(move |v: Option<&glib::Variant>| $body(&state, &ui, v))
        }};
    }
    let str_ty = Some(glib::VariantTy::STRING);
    add("select-list", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| edit(st, ui, json!({"op":"select","id":s(v)}))));
    add("new-list", None, with!(|st: &Shared, ui: &Rc<Ui>, _v| {
        let (st, ui2) = (st.clone(), ui.clone());
        ask_name(ui, "New watchlist", "", move |n| edit(&st, &ui2, json!({"op":"newList","name":n,"id":new_id()})));
    }));
    add("rename-list", None, with!(|st: &Shared, ui: &Rc<Ui>, _v| {
        let (id, name) = { let b = st.borrow(); (b.lists.current().id.clone(), b.lists.current().name.clone()) };
        let (st, ui2) = (st.clone(), ui.clone());
        ask_name(ui, "Rename watchlist", &name, move |n| edit(&st, &ui2, json!({"op":"renameList","id":id,"name":n})));
    }));
    add("delete-list", None, with!(|st: &Shared, ui: &Rc<Ui>, _v| {
        let (id, name) = { let b = st.borrow(); (b.lists.current().id.clone(), b.lists.current().name.clone()) };
        let d = adw::AlertDialog::builder().heading(format!("Delete “{name}”?")).body("Its symbols are removed with it.").build();
        d.add_responses(&[("cancel", "Cancel"), ("delete", "Delete")]);
        d.set_response_appearance("delete", adw::ResponseAppearance::Destructive);
        d.set_close_response("cancel");
        let (st, ui2) = (st.clone(), ui.clone());
        d.connect_response(None, move |_, r| if r == "delete" { edit(&st, &ui2, json!({"op":"deleteList","id":id})) });
        d.present(Some(&ui.window));
    }));
    add("list-up", None, with!(|st: &Shared, ui: &Rc<Ui>, _v| {
        let id = st.borrow().lists.current().id.clone();
        edit(st, ui, json!({"op":"moveList","id":id,"by":-1}))
    }));
    add("list-down", None, with!(|st: &Shared, ui: &Rc<Ui>, _v| {
        let id = st.borrow().lists.current().id.clone();
        edit(st, ui, json!({"op":"moveList","id":id,"by":1}))
    }));
    add("add-section", None, with!(|st: &Shared, ui: &Rc<Ui>, _v| {
        let (st, ui2) = (st.clone(), ui.clone());
        ask_name(ui, "New section", "", move |n| edit(&st, &ui2, json!({"op":"addSection","name":n})));
    }));
    add("remove-symbol", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| edit(st, ui, json!({"op":"remove","symbol":s(v)}))));
    // "from:to" (row indices, `to` counted before removal).
    add("move-row", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| {
        let p: Vec<u64> = s(v).split(':').filter_map(|x| x.parse().ok()).collect();
        if p.len() == 2 { edit(st, ui, json!({"op":"move","from":p[0],"to":p[1]})) }
    }));
    // "SYMBOL\nSECTION" (empty section: end of the list).
    add("to-section", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| {
        let raw = s(v);
        let (sym, sec) = raw.split_once('\n').unwrap_or((&raw, ""));
        let sec = if sec.is_empty() { Value::Null } else { json!(sec) };
        edit(st, ui, json!({"op":"moveToSection","symbol":sym,"section":sec}))
    }));
    add("section-above", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| {
        let before = s(v);
        let (st, ui2) = (st.clone(), ui.clone());
        ask_name(ui, "New section", "", move |n| edit(&st, &ui2, json!({"op":"addSection","name":n,"before":before})));
    }));
    add("rename-section", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| {
        let old = s(v);
        let (st, ui2) = (st.clone(), ui.clone());
        let o2 = old.clone();
        ask_name(ui, "Rename section", &old, move |n| edit(&st, &ui2, json!({"op":"renameSection","old":o2,"name":n})));
    }));
    add("remove-section", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| edit(st, ui, json!({"op":"removeSection","name":s(v)}))));
    add("delete-section", str_ty, with!(|st: &Shared, ui: &Rc<Ui>, v| edit(st, ui, json!({"op":"deleteSection","name":s(v)}))));
}

/// The row's menu: for a ticker, move up / down, move to a section, add a section above, remove; for a section
/// header, rename, remove the header, delete with its tickers.
fn row_menu(state: &Shared, index: usize) -> gio::Menu {
    let st = state.borrow();
    let w = st.lists.current();
    let sym = &w.symbols[index];
    let menu = gio::Menu::new();
    let item = |label: &str, action: &str, target: String| {
        let i = gio::MenuItem::new(Some(label), None);
        i.set_action_and_target_value(Some(action), Some(&target.to_variant()));
        i
    };
    if let Some(sec) = watchlist::section(sym) {
        menu.append_item(&item("Rename section…", "win.rename-section", sec.into()));
        menu.append_item(&item("Remove header (keep tickers)", "win.remove-section", sec.into()));
        menu.append_item(&item("Delete section and its tickers", "win.delete-section", sec.into()));
        return menu;
    }
    let moves = gio::Menu::new();
    if index > 0 {
        moves.append_item(&item("Move up", "win.move-row", format!("{index}:{}", index - 1)));
    }
    if index + 1 < w.symbols.len() {
        moves.append_item(&item("Move down", "win.move-row", format!("{index}:{}", index + 2)));
    }
    menu.append_section(None, &moves);
    let secs = w.sections();
    if !secs.is_empty() {
        let to = gio::Menu::new();
        let here = w.section_of(sym);
        for s in &secs {
            if Some(s) != here.as_ref() {
                to.append_item(&item(&titlecase(s), "win.to-section", format!("{sym}\n{s}")));
            }
        }
        to.append_item(&item("End of list", "win.to-section", format!("{sym}\n")));
        menu.append_submenu(Some("Move to section"), &to);
    }
    let rest = gio::Menu::new();
    rest.append_item(&item("New section above…", "win.section-above", sym.clone()));
    rest.append_item(&item("Remove from watchlist", "win.remove-symbol", sym.clone()));
    menu.append_section(None, &rest);
    menu
}

pub fn titlecase(s: &str) -> String {
    s.split(' ')
        .map(|w| {
            let mut c = w.chars();
            c.next().map(|f| f.to_uppercase().collect::<String>() + &c.as_str().to_lowercase()).unwrap_or_default()
        })
        .collect::<Vec<_>>()
        .join(" ")
}

pub fn open_row_menu(state: &Shared, row: &gtk::ListBoxRow, index: usize, x: f64, y: f64) {
    let pop = gtk::PopoverMenu::from_model(Some(&row_menu(state, index)));
    pop.set_parent(row);
    pop.set_pointing_to(Some(&gtk::gdk::Rectangle::new(x as i32, y as i32, 1, 1)));
    pop.set_has_arrow(false);
    pop.connect_closed(|p| {
        let p = p.clone();
        glib::idle_add_local_once(move || p.unparent());
    });
    pop.popup();
}

/// Right-click / long-press menu and drag-to-reorder for one row.
pub fn decorate_row(state: &Shared, ui: &Rc<Ui>, row: &gtk::ListBoxRow, index: usize) {
    let editable = !state.borrow().lists.current().is_portfolios();
    if !editable {
        return;
    }
    let open = {
        let (state, row2) = (state.clone(), row.clone());
        move |x: f64, y: f64| open_row_menu(&state, &row2, index, x, y)
    };
    let right = gtk::GestureClick::builder().button(3).build();
    {
        let open = open.clone();
        right.connect_pressed(move |_, _, x, y| open(x, y));
    }
    row.add_controller(right);
    let long = gtk::GestureLongPress::new();
    long.connect_pressed(move |_, x, y| open(x, y));
    row.add_controller(long);

    let drag = gtk::DragSource::builder().actions(gtk::gdk::DragAction::MOVE).build();
    drag.connect_prepare(move |_, _, _| Some(gtk::gdk::ContentProvider::for_value(&(index as u32).to_value())));
    row.add_controller(drag);
    let drop = gtk::DropTarget::new(u32::static_type(), gtk::gdk::DragAction::MOVE);
    {
        let (state, ui, row2) = (state.clone(), ui.clone(), row.clone());
        drop.connect_drop(move |_, v, _, y| {
            let Ok(from) = v.get::<u32>() else { return false };
            let below = y > row2.height() as f64 / 2.0;
            let to = index + below as usize;
            if from as usize != index {
                edit(&state, &ui, json!({"op":"move","from":from,"to":to}));
            }
            true
        });
    }
    row.add_controller(drop);
}

/// The + button's popover: a symbol field and, when the list has sections, where to put it.
pub fn add_popover(state: &Shared, ui: &Rc<Ui>) -> gtk::Popover {
    let pop = gtk::Popover::new();
    let vb = gtk::Box::new(gtk::Orientation::Vertical, 8);
    vb.set_margin_top(10);
    vb.set_margin_bottom(10);
    vb.set_margin_start(10);
    vb.set_margin_end(10);
    let entry = gtk::Entry::builder().placeholder_text("Symbol or formula").width_chars(20).build();
    let sections = gtk::DropDown::from_strings(&[]);
    let add = gtk::Button::builder().label("Add").css_classes(["suggested-action"]).build();
    vb.append(&gtk::Label::builder().label("Add to watchlist").xalign(0.0).css_classes(["heading"]).build());
    vb.append(&entry);
    vb.append(&sections);
    vb.append(&add);
    pop.set_child(Some(&vb));
    {
        let (state, sections) = (state.clone(), sections.clone());
        pop.connect_show(move |_| {
            let secs = state.borrow().lists.current().sections();
            let mut items: Vec<String> = secs.iter().map(|s| format!("In {}", titlecase(s))).collect();
            items.push("At the end".into());
            let refs: Vec<&str> = items.iter().map(String::as_str).collect();
            sections.set_model(Some(&gtk::StringList::new(&refs)));
            sections.set_selected(0);
            sections.set_visible(!secs.is_empty());
        });
    }
    let go = {
        let (state, ui, entry, sections, pop) = (state.clone(), ui.clone(), entry.clone(), sections.clone(), pop.clone());
        move || {
            let sym = entry.text().to_string();
            if sym.trim().is_empty() {
                return;
            }
            let secs = state.borrow().lists.current().sections();
            let sec = secs.get(sections.selected() as usize).cloned();
            edit(&state, &ui, json!({"op":"add","symbol":sym,"section":sec}));
            entry.set_text("");
            pop.popdown();
        }
    };
    {
        let go = go.clone();
        entry.connect_activate(move |_| go());
    }
    add.connect_clicked(move |_| go());
    pop
}

