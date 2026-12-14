//! The chart style popover beside the chart type (ChartTypes.swift's style settings): the extended-hours shading's
//! color (or the theme's warm gray) and opacity, with "Reset to defaults". Values are prefs (prefs.json,
//! "chart.extHoursColor" / "chart.extHoursOpacity"), the same keys AI control's `set_preferences` sets.
//! Debug hook: CHARTIZER_POPUP=style opens it.

use crate::settings::color_button;
use crate::{Shared, Ui};
use adw::prelude::*;
use chartizer_core::prefs::defaults::{EXT_HOURS_COLOR, EXT_HOURS_OPACITY};
use serde_json::json;
use std::rc::Rc;

/// The header's style button; the popover is filled from the current settings each time it opens.
pub fn button(state: &Shared, ui: &Rc<Ui>) -> gtk::MenuButton {
    let body = gtk::Box::builder().orientation(gtk::Orientation::Vertical).spacing(10).margin_top(10).margin_bottom(10).margin_start(12).margin_end(12).width_request(300).build();
    let pop = gtk::Popover::builder().child(&body).build();
    let btn = gtk::MenuButton::builder().icon_name("applications-graphics-symbolic").tooltip_text("Chart style").popover(&pop).build();
    let (state, ui) = (state.clone(), ui.clone());
    pop.connect_show(move |_| fill(&body, &state, &ui));
    btn
}

fn row(title: &str) -> gtk::Box {
    let b = gtk::Box::builder().orientation(gtk::Orientation::Horizontal).spacing(8).build();
    b.append(&gtk::Label::builder().label(title).xalign(0.0).hexpand(true).build());
    b
}

fn fill(body: &gtk::Box, state: &Shared, ui: &Rc<Ui>) {
    while let Some(c) = body.first_child() {
        body.remove(&c);
    }
    let (color, opacity, tint) = {
        let st = state.borrow();
        (st.s.prefs.ext_hours_color.clone(), st.s.prefs.ext_hours_opacity, st.s.chart.theme.session_tint().to_string())
    };
    // Extended hours: the shading's color (the theme's when none is set) and its opacity.
    let eth = row("Extended hours");
    let theme_btn = gtk::Button::builder().label("Theme color").css_classes(["flat", "caption"]).visible(!color.is_empty()).valign(gtk::Align::Center).build();
    let picker = {
        let (state, ui, theme_btn) = (state.clone(), ui.clone(), theme_btn.clone());
        color_button(if color.is_empty() { &tint } else { &color }, move |hex| {
            if state.borrow().s.prefs.ext_hours_color != hex {
                crate::prefs::set(&state, &ui, json!({"chart.extHoursColor": hex}));
                theme_btn.set_visible(true);
            }
        })
    };
    picker.set_tooltip_text(Some("Pre/post-market and overnight shading"));
    {
        let (state, ui, body) = (state.clone(), ui.clone(), body.clone());
        theme_btn.connect_clicked(move |_| {
            crate::prefs::set(&state, &ui, json!({"chart.extHoursColor": ""}));
            fill(&body, &state, &ui);
        });
    }
    eth.append(&theme_btn);
    eth.append(&picker);
    body.append(&eth);
    let op = row("Opacity");
    let scale = gtk::Scale::with_range(gtk::Orientation::Horizontal, 0.0, 40.0, 1.0);
    scale.set_value(opacity.min(40.0));
    scale.set_width_request(150);
    let pct = gtk::Label::builder().label(format!("{}%", opacity.round() as i64)).width_chars(4).xalign(1.0).css_classes(["numeric"]).build();
    {
        let (state, ui, pct) = (state.clone(), ui.clone(), pct.clone());
        scale.connect_value_changed(move |s| {
            let v = s.value().round();
            pct.set_label(&format!("{}%", v as i64));
            crate::prefs::set(&state, &ui, json!({"chart.extHoursOpacity": v}));
        });
    }
    op.append(&scale);
    op.append(&pct);
    body.append(&op);
    body.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
    let reset = gtk::Button::builder().label("Reset to defaults").halign(gtk::Align::End).build();
    {
        let (state, ui, body) = (state.clone(), ui.clone(), body.clone());
        reset.connect_clicked(move |_| {
            crate::prefs::set(&state, &ui, json!({"chart.extHoursColor": EXT_HOURS_COLOR, "chart.extHoursOpacity": EXT_HOURS_OPACITY}));
            fill(&body, &state, &ui);
        });
    }
    body.append(&reset);
}
