//! What volume profiles and net dollar volume need beside the bars (finer bars for the profiles, venue sums for net
//! volume): fetched off the main thread after the bars load and after such a study is added or changed, then handed
//! to the chart (`Session::set_extras`), which ignores them if it moved on to another symbol or timeframe.

use crate::{env, Shared, Ui};
use adw::prelude::*;
use gtk::{gio, glib};
use std::rc::Rc;

/// Loads what chart `i` of the grid is missing (nothing when it has it all).
pub fn load(state: &Shared, ui: &Rc<Ui>, i: usize) {
    let req = {
        let st = state.borrow();
        let s = if i == st.grid.active { Some(&st.s) } else { st.grid.cells.get(i) };
        s.and_then(|s| s.extras_request())
    };
    let Some(req) = req else { return };
    let demo = env("CHARTIZER_DEMO").is_some();
    let (state, ui) = (state.clone(), ui.clone());
    glib::spawn_future_local(async move {
        let Ok(e) = gio::spawn_blocking(move || chartizer_data::extras::fetch(&req, demo)).await else { return };
        {
            let mut st = state.borrow_mut();
            let st = &mut *st;
            let a = st.grid.active;
            let s = if i == a { Some(&mut st.s) } else { st.grid.cells.get_mut(i) };
            match s {
                Some(s) => s.set_extras(e),
                None => return,
            }
        }
        ui.area.queue_draw();
    });
}

/// The active chart's.
pub fn load_active(state: &Shared, ui: &Rc<Ui>) {
    let a = state.borrow().grid.active;
    load(state, ui, a);
}
