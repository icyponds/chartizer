//! Several windows (File ▸ New Window on the Mac: Ctrl+N and the main menu here, and the AI's new_window). Each
//! window has its own chart (or grid of charts), starting as a copy of the one it was opened from; the watchlists,
//! prefs.json and the quote stream are shared: an edit in one window shows in the others. The first window keeps the
//! saved grid; AI control, the undo shortcuts and the Feed line follow the window in front.

use crate::{Shared, Ui};
use adw::prelude::*;
use gtk::glib;
use std::cell::RefCell;
use std::rc::Rc;

thread_local! {
    static WINDOWS: RefCell<Vec<(Shared, Rc<Ui>)>> = const { RefCell::new(Vec::new()) };
}

/// A window's key (its state's address), for per-window tables.
pub fn key(state: &Shared) -> usize {
    Rc::as_ptr(state) as usize
}

/// Every open window, in the order they were opened (window numbers for AI control are 1-based in this order).
pub fn all() -> Vec<(Shared, Rc<Ui>)> {
    WINDOWS.with(|w| w.borrow().clone())
}

/// The windows other than this one.
pub fn others(state: &Shared) -> Vec<(Shared, Rc<Ui>)> {
    all().into_iter().filter(|(s, _)| !Rc::ptr_eq(s, state)).collect()
}

/// Window number (1-based) of a state.
pub fn number(state: &Shared) -> usize {
    all().iter().position(|(s, _)| Rc::ptr_eq(s, state)).map(|i| i + 1).unwrap_or(1)
}

/// A window by number.
pub fn get(n: usize) -> Option<(Shared, Rc<Ui>)> {
    all().get(n.checked_sub(1)?).cloned()
}

/// A window AI control brought to the front (before the window manager says so).
pub fn focus_now(state: &Shared, ui: &Rc<Ui>) {
    focus(state, ui);
}

/// The window in front follows AI control and the undo shortcuts.
fn focus(state: &Shared, ui: &Rc<Ui>) {
    crate::control::set_ctx(state, ui);
    crate::undo::set_app(state, ui);
}

/// A new window is registered: it is in front; when it closes, the next one takes over.
pub fn add(state: &Shared, ui: &Rc<Ui>) {
    WINDOWS.with(|w| w.borrow_mut().push((state.clone(), ui.clone())));
    focus(state, ui);
    {
        let (state, ui2) = (state.clone(), Rc::downgrade(ui));
        ui.window.connect_is_active_notify(move |w| {
            if let (true, Some(ui)) = (w.is_active(), ui2.upgrade()) {
                focus(&state, &ui);
            }
        });
    }
    let state = state.clone();
    ui.window.connect_close_request(move |_| {
        WINDOWS.with(|w| w.borrow_mut().retain(|(s, _)| !Rc::ptr_eq(s, &state)));
        if let Some((s, u)) = all().first() {
            focus(s, u);
        }
        glib::Propagation::Proceed
    });
}

/// A window opened from this one: the same chart, its own from now on.
pub fn open(state: &Shared) -> (Shared, Rc<Ui>) {
    let app = all().first().and_then(|(_, u)| u.window.application()).and_downcast::<adw::Application>().expect("app");
    crate::build_window(&app, Some(state))
}

/// The watchlists changed in one window: the others show them too.
pub fn lists_changed(from: &Shared) {
    for (s, u) in others(from) {
        let f = from.borrow().lists.clone();
        glib::idle_add_local_once(move || {
            s.borrow_mut().lists = f;
            crate::fill_list(&s, &u);
            crate::lists::rebuild_menu(&s, &u);
            crate::lists::rebuild_tabs(&s, &u);
        });
    }
}
