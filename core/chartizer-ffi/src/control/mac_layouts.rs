//! The layout commands for a shell that keeps its layouts in the Swift app's shape (the Mac's Store: ChartLayout
//! values, the current id, "include symbol"), sent as `state.macLayouts` = `{layouts, current, includeSymbol,
//! builtIn, capture}`: `builtIn` the built-in Default, `capture` the chart as a layout now (Store.captureLayout with
//! the symbol and compares, and the window's grid when it has more than one chart). The edits are layouts.rs's
//! (`swift_layouts_apply`, as Store.applyLayoutEdit); the result comes back as `changes.macLayouts`, a layout to open
//! as `changes.applyLayout`. Without `state.macLayouts` the commands use layouts.json in the core's shape (control.rs).

use super::*;
use chartizer_core::layouts::swift_layouts_apply;

const NAMES: [&str; 5] = ["list_layouts", "load_layout", "save_layout", "rename_layout", "delete_layout"];

pub(super) fn run(ctx: &mut Ctx, name: &str, a: &Args) -> Option<R> {
    (NAMES.contains(&name) && ctx.state["macLayouts"].is_object()).then(|| exec(ctx, name, a))
}

/// Whether a command is one of these and the shell keeps the Swift shape (they need no chart then).
pub(super) fn handles(name: &str, state: &Value) -> bool {
    NAMES.contains(&name) && state["macLayouts"].is_object()
}

struct Saved {
    layouts: Vec<Value>,
    current: String,
    include_symbol: bool,
    built_in: Value,
}

impl Saved {
    fn all(&self) -> Vec<&Value> {
        std::iter::once(&self.built_in).chain(self.layouts.iter()).collect()
    }
    /// A layout by name, any case (the built-in Default too).
    fn find(&self, n: &str) -> Result<Value, String> {
        self.all().into_iter().find(|l| l["name"].as_str().is_some_and(|x| x.to_lowercase() == n.to_lowercase())).cloned().ok_or_else(|| format!("No layout named {n}"))
    }
    fn current_name(&self) -> Value {
        self.all().into_iter().find(|l| l["id"].as_str() == Some(self.current.as_str())).unwrap_or(&self.built_in)["name"].clone()
    }
    fn edit(&mut self, op: Value) {
        swift_layouts_apply(&mut self.layouts, &mut self.current, &op);
    }
}

fn id_of(l: &Value) -> String {
    l["id"].as_str().unwrap_or("").to_ascii_uppercase()
}

fn exec(ctx: &mut Ctx, name: &str, a: &Args) -> R {
    let m = &ctx.state["macLayouts"];
    let mut s = Saved {
        layouts: m["layouts"].as_array().cloned().unwrap_or_default(),
        current: m["current"].as_str().unwrap_or(DEFAULT_LAYOUT_ID).to_ascii_uppercase(),
        include_symbol: m["includeSymbol"].as_bool().unwrap_or(false),
        built_in: m["builtIn"].clone(),
    };
    let capture = m["capture"].clone();
    let out = match name {
        "list_layouts" => {
            let v: Vec<Value> = s
                .all()
                .into_iter()
                .map(|l| {
                    let shorts: Vec<&str> = l["studies"].as_array().into_iter().flatten().filter_map(|x| x["kind"].as_str().and_then(StudyKind::from_name)).map(|k| k.short()).collect();
                    json!({"name": l["name"], "current": id_of(l) == s.current, "timeframe": l["interval"], "chart_type": l["chartStyle"]["type"],
                           "indicators": shorts, "symbol": l["symbol"]})
                })
                .collect();
            return Ok(Value::Array(v));
        }
        "load_layout" => {
            let l = s.find(&a.need("name")?)?;
            s.edit(json!({"op": "select", "id": id_of(&l)}));
            ctx.changes.insert("applyLayout".into(), l.clone());
            ctx.chart_changed();
            l["name"].clone()
        }
        "save_layout" => {
            if let Some(b) = a.bool("include_symbol") {
                s.include_symbol = b;
            }
            // The chart as a layout: with the symbol and compares only when they're kept.
            let layout = |name: &Value, symbol: bool| {
                let mut l = capture.clone();
                l["name"] = name.clone();
                if !symbol {
                    if let Some(o) = l.as_object_mut() {
                        o.remove("symbol");
                        o.remove("compares");
                    }
                }
                l
            };
            let existing = a.str("name").and_then(|n| s.layouts.iter().find(|l| l["name"].as_str().is_some_and(|x| x.to_lowercase() == n.to_lowercase())).cloned());
            match (a.str("name"), existing) {
                (Some(_), Some(old)) => {
                    s.current = id_of(&old);
                    let l = layout(&old["name"], !old["symbol"].is_null() || s.include_symbol);
                    s.edit(json!({"op": "save", "layout": l}));
                }
                (Some(n), None) => {
                    let mut l = layout(&json!(n), s.include_symbol);
                    l["id"] = json!(watchlist::new_id());
                    s.edit(json!({"op": "saveAs", "layout": l}));
                }
                (None, _) => {
                    if s.current == DEFAULT_LAYOUT_ID {
                        return Err("The built-in Default can't be overwritten; pass a name".into());
                    }
                    if let Some(old) = s.layouts.iter().find(|l| id_of(l) == s.current).cloned() {
                        let l = layout(&old["name"], !old["symbol"].is_null() || s.include_symbol);
                        s.edit(json!({"op": "save", "layout": l}));
                    }
                }
            }
            s.current_name()
        }
        "rename_layout" => {
            let l = s.find(&a.need("name")?)?;
            if id_of(&l) == DEFAULT_LAYOUT_ID {
                return Err("The built-in Default can't be renamed".into());
            }
            s.edit(json!({"op": "rename", "id": id_of(&l), "name": a.need("new_name")?}));
            json!("renamed")
        }
        "delete_layout" => {
            let l = s.find(&a.need("name")?)?;
            if id_of(&l) == DEFAULT_LAYOUT_ID {
                return Err("The built-in Default can't be deleted".into());
            }
            s.edit(json!({"op": "delete", "id": id_of(&l)}));
            json!("deleted")
        }
        _ => return Err(format!("Unknown command {name}")),
    };
    ctx.changes.insert("macLayouts".into(), json!({"layouts": s.layouts, "current": s.current, "includeSymbol": s.include_symbol}));
    Ok(out)
}
