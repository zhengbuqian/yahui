//! Every structural command as a pure document transformation: what it
//! changes, that unknown fields survive at every level, and that herdr-app's
//! reader (compiled here from the pinned submodule) reads the result.

#![allow(dead_code, unused_imports, clippy::all)]

mod common;

#[path = "../../../third_party/upstream/herdr-app/src/layout.rs"]
mod layout;
#[path = "../../../third_party/upstream/herdr-app/src/mirror.rs"]
mod mirror;
#[path = "../../../third_party/upstream/herdr-app/src/model.rs"]
mod model;

use std::collections::HashSet;

use common::*;
use hc_backend::edit::{self, Destination, EditError, Side};
use hc_backend::tree::Axis;
use herdr_app_doc::Document;
use serde_json::{Value, json};

/// A document with an unknown field on every level: document, space, tab,
/// container node, block node, content and size.
fn rich() -> Value {
    json!({
        "x_doc": {"keep": "me"},
        "spaces": [
            {"id": "s1", "name": "one", "folder": "/a", "x_space": 1, "tabs": [
                {"id": "t1", "name": "", "x_tab": 2, "root": {"id": "t1", "type": "row", "x_node": 3, "children": [
                    {"id": "p1", "type": "block", "x_block": 4, "content": {"terminal": "t1", "x_content": 5}, "size": {"weight": 0.5, "x_size": 6}},
                    {"id": "c1", "type": "column", "size": {"weight": 0.5}, "x_col": 7, "children": [
                        {"id": "p2", "type": "block", "content": {"terminal": "t2"}},
                        {"id": "p3", "type": "block", "content": {"mod": "files", "props": {"path": "/a"}}}]}]}},
                {"id": "t2", "name": "second", "root": {"id": "t2", "type": "row", "children": [
                    {"id": "p4", "type": "block", "content": {"terminal": "t4"}}]}}]},
            {"id": "s2", "name": "two", "folder": "/b", "x_space2": 8, "tabs": [
                {"id": "t3", "name": "", "root": {"id": "t3", "type": "row", "children": [
                    {"id": "p5", "type": "block", "content": {"terminal": "t5"}}]}}]}
        ]
    })
}

fn parse(v: Value) -> Document {
    serde_json::from_value(v).unwrap()
}

fn json_of(d: &Document) -> Value {
    serde_json::to_value(d).unwrap()
}

/// Every unknown field of `rich()` that still has its object must be intact.
fn assert_unknowns(d: &Document) {
    let v = json_of(d);
    assert_eq!(v["x_doc"], json!({"keep": "me"}));
    let find = |id: &str| -> Option<Value> {
        fn walk(v: &Value, id: &str) -> Option<Value> {
            if v.get("id").and_then(Value::as_str) == Some(id) {
                return Some(v.clone());
            }
            match v {
                Value::Object(o) => o.values().find_map(|c| walk(c, id)),
                Value::Array(a) => a.iter().find_map(|c| walk(c, id)),
                _ => None,
            }
        }
        walk(&v, id)
    };
    for (id, key, value) in [
        ("s1", "x_space", json!(1)),
        ("s2", "x_space2", json!(8)),
        ("t1", "x_tab", json!(2)),
        ("p1", "x_block", json!(4)),
        ("c1", "x_col", json!(7)),
    ] {
        if let Some(o) = find(id) {
            assert_eq!(o[key], value, "{id}.{key} in {v}");
        }
    }
    if let Some(p1) = find("p1") {
        assert_eq!(p1["content"]["x_content"], 5);
    }
    // A size belongs to its slot (sizes stay with the places; a
    // split's wrapper takes the target's slot size). Only moving p1 itself
    // drops its old slot: a moved pane's size is reset.
    if find("p1").is_some() && !MOVED_P1.with(|m| m.get()) {
        assert!(v.to_string().contains(r#""x_size":6"#), "the size slot of p1 survives: {v}");
    }
    // The tab root (id t1, the first match is the tab itself).
    if let Some(t1) = v["spaces"].as_array().unwrap().iter().flat_map(|s| s["tabs"].as_array().unwrap()).find(|t| t["id"] == "t1") {
        assert_eq!(t1["root"]["x_node"], 3);
    }
    upstream_reads(d);
}

/// herdr-app's reader accepts it, and finds every terminal where we put it.
fn upstream_reads(d: &Document) {
    let up: mirror::Document = serde_json::from_value(json_of(d)).expect("herdr-app reads it");
    let mut m = model::Model::default();
    up.replace(&mut m, None);
    for s in d.spaces() {
        for t in edit::tabs(s) {
            for (pane, address) in edit::tab_terminals(t) {
                if t.root.as_ref().and_then(|r| hc_backend::tree::find(r, &pane)).is_some() {
                    assert_eq!(m.address_of(&pane).as_deref(), Some(address.as_str()), "pane {pane}");
                }
            }
        }
    }
}

thread_local! {
    static MOVED_P1: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

fn outline(d: &Document) -> Vec<String> {
    d.spaces()
        .iter()
        .flat_map(|s| {
            edit::tabs(s).iter().map(move |t| {
                let panes: Vec<String> = t.root.as_ref().map(|r| hc_backend::tree::panes(r).iter().map(|p| p.id.clone().unwrap()).collect()).unwrap_or_default();
                format!("{}/{}: {}", s.id.as_deref().unwrap(), t.id.as_deref().unwrap(), panes.join(","))
            })
        })
        .collect()
}

fn base() -> Vec<&'static str> {
    vec!["s1/t1: p1,p2,p3", "s1/t2: p4", "s2/t3: p5"]
}

#[test]
fn every_edit_keeps_unknown_fields_and_stays_readable_upstream() {
    type Edit = Box<dyn Fn(&mut Document) -> Result<(), EditError>>;
    let cases: Vec<(&str, Edit, Vec<&str>)> = vec![
        ("add space", Box::new(|d| {
            edit::add_space(d, edit::new_space("s3", "new", "/c", edit::new_tab("t9", "", edit::terminal_pane("p9", "t9"))));
            Ok(())
        }), vec!["s1/t1: p1,p2,p3", "s1/t2: p4", "s2/t3: p5", "s3/t9: p9"]),
        ("add tab", Box::new(|d| edit::add_tab(d, "s2", edit::new_tab("t9", "x", edit::terminal_pane("p9", "t9")))),
            vec!["s1/t1: p1,p2,p3", "s1/t2: p4", "s2/t3: p5", "s2/t9: p9"]),
        ("rename space", Box::new(|d| edit::rename_space(d, "s1", "renamed")), base()),
        ("rename tab", Box::new(|d| edit::rename_tab(d, "t1", "named")), base()),
        ("rename pane", Box::new(|d| edit::rename_pane(d, "p1", "title")), base()),
        ("move space to the end", Box::new(|d| edit::move_space(d, "s1", None)), vec!["s2/t3: p5", "s1/t1: p1,p2,p3", "s1/t2: p4"]),
        ("move space before", Box::new(|d| edit::move_space(d, "s2", Some("s1"))), vec!["s2/t3: p5", "s1/t1: p1,p2,p3", "s1/t2: p4"]),
        ("move tab", Box::new(|d| edit::move_tab(d, "t2", Some("t1"))), vec!["s1/t2: p4", "s1/t1: p1,p2,p3", "s2/t3: p5"]),
        ("split right", Box::new(|d| edit::split_pane(d, "p1", Axis::Row, None, edit::terminal_pane("p9", "t9"), "sx").map(|_| ())),
            vec!["s1/t1: p1,p9,p2,p3", "s1/t2: p4", "s2/t3: p5"]),
        ("split down with a ratio", Box::new(|d| edit::split_pane(d, "p1", Axis::Column, Some(0.7), edit::terminal_pane("p9", "t9"), "sx").map(|_| ())),
            vec!["s1/t1: p1,p9,p2,p3", "s1/t2: p4", "s2/t3: p5"]),
        ("close a pane", Box::new(|d| edit::remove_pane(d, "p2").map(|_| ())), vec!["s1/t1: p1,p3", "s1/t2: p4", "s2/t3: p5"]),
        ("close the last pane of a tab", Box::new(|d| edit::remove_pane(d, "p4").map(|_| ())), vec!["s1/t1: p1,p2,p3", "s2/t3: p5"]),
        ("close the last pane of a space", Box::new(|d| edit::remove_pane(d, "p5").map(|_| ())), vec!["s1/t1: p1,p2,p3", "s1/t2: p4"]),
        ("close a tab", Box::new(|d| edit::remove_tab(d, "t1").map(|_| ())), vec!["s1/t2: p4", "s2/t3: p5"]),
        ("close a space", Box::new(|d| edit::remove_space(d, "s2").map(|_| ())), vec!["s1/t1: p1,p2,p3", "s1/t2: p4"]),
        ("swap in a tab", Box::new(|d| edit::swap_panes(d, "p1", "p3").map(|_| ())), vec!["s1/t1: p3,p2,p1", "s1/t2: p4", "s2/t3: p5"]),
        ("swap across tabs", Box::new(|d| edit::swap_panes(d, "p1", "p5").map(|_| ())), vec!["s1/t1: p5,p2,p3", "s1/t2: p4", "s2/t3: p1"]),
        ("move beside a pane", Box::new(|d| edit::move_pane(d, "p4", &Destination::Tab { tab: "t1".into(), beside: Some("p2".into()), side: Side::Right }, "sx").map(|_| ())),
            vec!["s1/t1: p1,p2,p4,p3", "s2/t3: p5"]),
        ("move above a pane", Box::new(|d| edit::move_pane(d, "p4", &Destination::Tab { tab: "t1".into(), beside: Some("p2".into()), side: Side::Up }, "sx").map(|_| ())),
            vec!["s1/t1: p1,p4,p2,p3", "s2/t3: p5"]),
        ("move to a tab's end", Box::new(|d| edit::move_pane(d, "p2", &Destination::Tab { tab: "t3".into(), beside: None, side: Side::Right }, "sx").map(|_| ())),
            vec!["s1/t1: p1,p3", "s1/t2: p4", "s2/t3: p5,p2"]),
        ("move to a new tab", Box::new(|d| edit::move_pane(d, "p1", &Destination::NewTab { space: "s2".into(), tab: "t9".into() }, "sx").map(|_| ())),
            vec!["s1/t1: p2,p3", "s1/t2: p4", "s2/t3: p5", "s2/t9: p1"]),
        ("move to a new space", Box::new(|d| edit::move_pane(d, "p3", &Destination::NewSpace { space: "s9".into(), tab: "t9".into(), folder: "/z".into() }, "sx").map(|_| ())),
            vec!["s1/t1: p1,p2", "s1/t2: p4", "s2/t3: p5", "s9/t9: p3"]),
        ("set the root ratio", Box::new(|d| edit::set_ratio(d, "t1", &[], 0.8)), base()),
        ("set a nested ratio", Box::new(|d| edit::set_ratio(d, "t1", &[true], 0.25)), base()),
    ];
    for (name, f, outline_after) in cases {
        MOVED_P1.with(|m| m.set(name == "move to a new tab"));
        let mut d = parse(rich());
        f(&mut d).unwrap_or_else(|e| panic!("{name}: {e:?}"));
        assert_eq!(outline(&d), outline_after, "{name}");
        assert_unknowns(&d);
    }
}

#[test]
fn edit_details() {
    // Ratios: the root split of t1 is p1 | c1, 0.5 each.
    let mut d = parse(rich());
    edit::set_ratio(&mut d, "t1", &[], 0.8).unwrap();
    let v = json_of(&d);
    let root = &v["spaces"][0]["tabs"][0]["root"];
    assert_eq!(root["children"][0]["size"]["weight"], 0.8);
    assert!((root["children"][1]["size"]["weight"].as_f64().unwrap() - 0.2).abs() < 1e-9);
    edit::set_ratio(&mut d, "t1", &[true], 0.25).unwrap();
    let v = json_of(&d);
    let col = &v["spaces"][0]["tabs"][0]["root"]["children"][1]["children"];
    let (a, b) = (col[0]["size"]["weight"].as_f64().unwrap(), col[1]["size"]["weight"].as_f64().unwrap());
    assert!((a / (a + b) - 0.25).abs() < 1e-9 && (a + b - 2.0).abs() < 1e-9, "{a} {b}: the share changes, the total weight stays");
    assert!(matches!(edit::set_ratio(&mut d, "t1", &[false], 0.5), Err(EditError::NotFound(_))), "p1 is a pane, not a split");
    assert!(matches!(edit::set_ratio(&mut d, "t1", &[], 1.5), Err(EditError::Invalid(_))));

    // Rename to empty: named after its first terminal's folder again; a pane title clears.
    let mut d = parse(rich());
    edit::rename_space(&mut d, "s1", "").unwrap();
    edit::rename_pane(&mut d, "p1", "x").unwrap();
    edit::rename_pane(&mut d, "p1", "").unwrap();
    let v = json_of(&d);
    assert_eq!(v["spaces"][0]["name"], "");
    assert!(v["spaces"][0]["tabs"][0]["root"]["children"][0].get("title").is_none());

    // Targets that are not there: the layout changed.
    let mut d = parse(rich());
    for r in [
        edit::rename_space(&mut d, "nope", "x"),
        edit::rename_tab(&mut d, "nope", "x"),
        edit::remove_pane(&mut d, "nope").map(|_| ()),
        edit::split_pane(&mut d, "nope", Axis::Row, None, edit::terminal_pane("q", "t9"), "s").map(|_| ()),
        edit::move_space(&mut d, "s1", Some("nope")),
    ] {
        assert!(matches!(r, Err(EditError::NotFound(_))), "{r:?}");
    }
    assert!(matches!(edit::move_tab(&mut d, "t1", Some("t3")), Err(EditError::Invalid(_))), "tabs move within their workspace");
    assert!(matches!(edit::swap_panes(&mut d, "p1", "p1"), Err(EditError::Invalid(_))));
    assert_eq!(json_of(&d), rich(), "failed edits change nothing");

    // Moving the only pane of a tab into a new tab of the same space.
    let mut d = parse(rich());
    edit::move_pane(&mut d, "p4", &Destination::NewTab { space: "s1".into(), tab: "t9".into() }, "sx").unwrap();
    assert_eq!(outline(&d), ["s1/t1: p1,p2,p3", "s1/t9: p4", "s2/t3: p5"]);
    // ... but not into a tab its own departure closes.
    let mut d = parse(rich());
    assert!(edit::move_pane(&mut d, "p4", &Destination::Tab { tab: "t2".into(), beside: None, side: Side::Right }, "sx").is_err());
    assert_eq!(json_of(&d), rich());
}

#[test]
fn the_reconcile_fold_writes_what_the_view_shows() {
    let terms = terminals(vec![
        term("t1"),
        term("t2").finished("exited"),
        term("t4"),
        term("t5"),
        term("t7").space("s2").tab("t3"),
        term("t8").space("sN").cwd("/n"),
        term("t9").space("s1").tab("t1"),
    ]);
    let mut d = parse(rich());
    let r = edit::fold_reconcile(&mut d, &terms, &HashSet::from(["t9".to_owned()]), "/home/u");
    assert_eq!(r.stale.iter().map(|s| s.pane.as_str()).collect::<Vec<_>>(), ["p2"]);
    assert_eq!(r.adopted.iter().map(|a| a.terminal.as_str()).collect::<Vec<_>>(), ["t7", "t8"], "t9 is skipped");
    assert_eq!(outline(&d), ["s1/t1: p1,p3", "s1/t2: p4", "s2/t3: p5,p-t7", "sN/tb-t8: p-t8"]);
    let v = json_of(&d);
    assert_eq!(v["spaces"][2]["folder"], "/n");
    assert_eq!(v["spaces"][2]["name"], "");
    assert_unknowns(&d);
    // Folding again changes nothing.
    let again = d.clone();
    let r = edit::fold_reconcile(&mut d, &terms, &HashSet::new(), "/home/u");
    assert_eq!(r.adopted.iter().map(|a| a.terminal.as_str()).collect::<Vec<_>>(), ["t9"]);
    let mut d2 = again;
    let r2 = edit::fold_reconcile(&mut d2, &terms, &HashSet::from(["t9".to_owned()]), "/home/u");
    assert!(r2.is_empty());

    // Into an empty document: what a missing document becomes on its first write.
    let mut d = Document::default();
    edit::fold_reconcile(&mut d, &terms, &HashSet::new(), "/home/u");
    assert_eq!(outline(&d), ["s2/t3: p-t7", "sN/tb-t8: p-t8", "s1/t1: p-t9"], "adopted in address order");
    upstream_reads(&d);
}

/// herdr-app adopts a labeled terminal as soon as it sees it, possibly between
/// a command's `terminal.run` and its document write. On that write's re-read
/// the command places the terminal itself: the other client's pane for it
/// goes, and the terminal ends up in exactly one pane (the command's).
#[test]
fn a_terminal_the_command_places_is_taken_out_of_a_peers_adoption() {
    let terms = terminals(vec![term("t1"), term("t2"), term("t4"), term("t5"), term("t9").space("sN").tab("tN")]);
    // What herdr-app writes when it adopts t9: a new unnamed space under
    // the label's id, its own random pane id.
    let mut d = parse(rich());
    let mut adopted = json_of(&d);
    adopted["spaces"].as_array_mut().unwrap().push(json!({"id": "sN", "name": "", "folder": "/home/u", "tabs": [
        {"id": "tN", "name": "", "root": {"id": "tN", "type": "row", "children": [
            {"id": "pa0d1e5f1a2b3c4d5e6f708192a3b4c5d", "type": "block", "content": {"terminal": "t9"}}]}}]}));
    d = parse(adopted);
    let r = edit::fold_reconcile(&mut d, &terms, &HashSet::from(["t9".to_owned()]), "/home/u");
    assert_eq!(r.taken_out, ["pa0d1e5f1a2b3c4d5e6f708192a3b4c5d"]);
    assert_eq!((r.closed_tabs.clone(), r.closed_spaces.clone()), (vec!["tN".to_owned()], vec!["sN".to_owned()]));
    // The command's block takes the peer's pane id: it stays valid.
    let pane = r.pane_id_for("t9", "pY");
    assert_eq!(pane, "pa0d1e5f1a2b3c4d5e6f708192a3b4c5d");
    assert_eq!(r.pane_id_for("t5", "pZ"), "pZ", "a terminal nobody else placed gets the command's fresh id");
    // workspace.create's own edit: the space under the same id, once.
    edit::add_space(&mut d, edit::new_space("sN", "named", "/n", edit::new_tab("tN", "", edit::terminal_pane(&pane, "t9"))));
    assert_eq!(outline(&d), ["s1/t1: p1,p2,p3", "s1/t2: p4", "s2/t3: p5", "sN/tN: pa0d1e5f1a2b3c4d5e6f708192a3b4c5d"]);
    assert_unknowns(&d);
    upstream_reads(&d);

    // A peer that split the tab's last pane for it (a known tab): pane.split puts it
    // where the command says, and the peer's split is undone.
    let mut v = rich();
    v["spaces"][0]["tabs"][1]["root"]["children"].as_array_mut().unwrap().push(json!({"id": "pPeer", "type": "block", "content": {"terminal": "t9"}}));
    let mut d = parse(v);
    let terms = terminals(vec![term("t1"), term("t2"), term("t4"), term("t5"), term("t9").space("s1").tab("t2")]);
    let r = edit::fold_reconcile(&mut d, &terms, &HashSet::from(["t9".to_owned()]), "/home/u");
    assert_eq!(r.taken_out, ["pPeer"]);
    assert!(r.closed_tabs.is_empty());
    edit::split_pane(&mut d, "p1", Axis::Row, None, edit::terminal_pane(&r.pane_id_for("t9", "pY"), "t9"), "sY").unwrap();
    assert_eq!(edit::placed(&d).iter().filter(|a| a.as_str() == "t9").count(), 1);
    assert_eq!(outline(&d), ["s1/t1: p1,pPeer,p2,p3", "s1/t2: p4", "s2/t3: p5"]);
    assert_unknowns(&d);
    // Without the terminal in `skip` (the view, other commands) nothing is taken out.
    let mut v = rich();
    v["spaces"][0]["tabs"][1]["root"]["children"].as_array_mut().unwrap().push(json!({"id": "pPeer", "type": "block", "content": {"terminal": "t9"}}));
    let mut d = parse(v);
    assert!(edit::fold_reconcile(&mut d, &terms, &HashSet::new(), "/home/u").is_empty());
}

/// A terminal a command adds by labels while the document is understood is
/// written where the reconcile would put it, under the command's own (document
/// form) ids: the view does not move, and the result's pane id is in the
/// document.
#[test]
fn a_terminal_added_by_labels_is_placed_as_the_reconcile_would() {
    let pane = edit::fresh_id("p");
    let container = edit::fresh_id("s");
    // tab.create unnamed / terminal.create into a new tab: a new tab at the end.
    let mut d = parse(rich());
    let a = edit::place_terminal(&mut d, "t9", "s2", Some("tNew"), "/x", &pane, &container);
    assert!((a.new_tab, a.new_workspace) == (true, false));
    assert_eq!(outline(&d), ["s1/t1: p1,p2,p3", "s1/t2: p4", "s2/t3: p5", format!("s2/tNew: {pane}").as_str()]);
    assert_unknowns(&d);
    // The same as the reconcile's own adoption, but for the ids.
    let mut by_reconcile = parse(rich());
    let terms = terminals(vec![term("t1"), term("t2"), term("t4"), term("t5"), term("t9").space("s2").tab("tNew")]);
    edit::fold_reconcile(&mut by_reconcile, &terms, &HashSet::new(), "/home/u");
    assert_eq!(json_of(&by_reconcile).to_string().replace("p-t9", &pane), json_of(&d).to_string());
    // terminal.create into a known tab: split to the right of its last pane
    // (t1's last pane p3 is in a column: the split makes a row container).
    let mut d = parse(rich());
    edit::place_terminal(&mut d, "t9", "s1", Some("t1"), "/x", &pane, &container);
    assert_eq!(outline(&d), [format!("s1/t1: p1,p2,p3,{pane}").as_str(), "s1/t2: p4", "s2/t3: p5"]);
    assert!(json_of(&d).to_string().contains(&format!("\"id\":\"{container}\"")), "the split container gets the command's id");
    assert_unknowns(&d);
    // workspace.create unnamed: a new unnamed space in the folder.
    let mut d = parse(rich());
    let a = edit::place_terminal(&mut d, "t9", "sNew", Some("tNew"), "/x", &pane, &container);
    assert!(a.new_workspace);
    let v = json_of(&d);
    assert_eq!((v["spaces"][2]["name"].clone(), v["spaces"][2]["folder"].clone()), (json!(""), json!("/x")));
    upstream_reads(&d);
}

/// Documents the real herdr-app 0.1.16 wrote (herdr-app-doc's fixture, captured
/// from a headless run on Linux): understood, and with every terminal live the fold
/// changes nothing (no stale pane, nothing to adopt), so a write keeps them as is.
#[test]
fn documents_written_by_herdr_app_are_understood_and_fold_to_themselves() {
    let all: Value = serde_json::from_str(include_str!("../../herdr-app-doc/tests/fixtures/herdr-app-0.1.16.json")).unwrap();
    for original in all["documents"].as_array().unwrap() {
        let hc_backend::document::DocState::Understood(mut d) = hc_backend::document::classify(original.clone()) else {
            panic!("not understood: {original}");
        };
        let live: Vec<_> = edit::placed(&d).into_iter().map(|a| term(&a)).collect();
        assert!(edit::fold_reconcile(&mut d, &terminals(live), &HashSet::new(), "/home/dev").is_empty());
        assert_eq!(&json_of(&d), original);
        upstream_reads(&d);
    }
}

#[test]
fn kill_trees_spare_labeled_children() {
    let terms = terminals(vec![
        term("t1"),
        term("t2").parent("t1"),
        term("t3").parent("t2"),
        term("t4").parent("t1").space("s1"),
        term("t5"),
    ]);
    let mut doomed = edit::kill_tree(&terms, &["t1".to_owned()]);
    doomed.sort();
    assert_eq!(doomed, ["t1", "t2", "t3"]);
}

/// Split right, split the new pane right again, drag each divider far
/// toward either end: every sibling keeps a weight above 0, and a ratio that
/// would leave the part after the divider nothing is refused. The splits
/// give the target and the new pane each half of the target's share.
#[test]
fn splits_and_drags_never_write_a_zero_weight() {
    let weights = |d: &Document| -> Vec<f64> {
        json_of(d)["spaces"][0]["tabs"][1]["root"]["children"]
            .as_array()
            .unwrap()
            .iter()
            .map(|c| c["size"]["weight"].as_f64().unwrap())
            .collect()
    };
    let mut d = parse(rich());
    edit::split_pane(&mut d, "p4", Axis::Row, None, edit::terminal_pane("pH", "tH"), "sa").unwrap();
    assert_eq!(weights(&d), [0.5, 0.5]);
    edit::split_pane(&mut d, "pH", Axis::Row, None, edit::terminal_pane("pG", "tG"), "sb").unwrap();
    assert_eq!(weights(&d), [0.5, 0.25, 0.25]);
    for (path, ratio) in [(&[true][..], 0.95), (&[][..], 0.05), (&[true][..], 0.05), (&[][..], 0.09)] {
        edit::set_ratio(&mut d, "t2", path, ratio).unwrap();
        let w = weights(&d);
        assert!(w.iter().all(|w| *w > 0.0), "{path:?} {ratio}: {w:?}");
        assert!((w.iter().sum::<f64>() - 1.0).abs() < 1e-9, "the total stays: {w:?}");
    }
    let before = weights(&d);
    assert!(matches!(edit::set_ratio(&mut d, "t2", &[], 0.95), Err(EditError::Invalid(_))), "past the next pane");
    assert_eq!(weights(&d), before);
    upstream_reads(&d);
}

/// One tab `t1` whose root is `root`.
fn one_tab(root: Value) -> Document {
    parse(json!({"spaces": [{"id": "s1", "name": "", "folder": "/a", "tabs": [{"id": "t1", "name": "", "root": root}]}]}))
}

/// A terminal pane; `weight` written as its size when given.
fn pane(id: &str, weight: Option<f64>) -> Value {
    let mut p = json!({"id": id, "type": "block", "content": {"terminal": format!("term-{id}")}});
    if let Some(w) = weight {
        p["size"] = json!({ "weight": w });
    }
    p
}

fn line(kind: &str, id: &str, children: Vec<Value>) -> Value {
    json!({"id": id, "type": kind, "children": children})
}

/// The weights written on the children of the container at `at` (child
/// indexes from the tab's root); `None`: no size.
fn sizes(d: &Document, at: &[usize]) -> Vec<Option<f64>> {
    let mut n = json_of(d)["spaces"][0]["tabs"][0]["root"].clone();
    for i in at {
        n = n["children"][*i].clone();
    }
    n["children"].as_array().unwrap().iter().map(|c| c["size"]["weight"].as_f64()).collect()
}

/// The weights a divider drag writes in a row of
/// `weights` (unset: 1): the children
/// share the row's length by weight; the divider after child `i` is dragged
/// so child `i` takes `r` of the length from its start to the row's end (the
/// catalog's ratio at that divider); the two children beside it share their
/// old sum in proportion to their new lengths; nobody else changes.
fn dragged(weights: &[Option<f64>], i: usize, r: f64) -> Vec<Option<f64>> {
    let w = |k: usize| weights[k].unwrap_or(1.0);
    let length = 1000.0;
    let rest: f64 = (i..weights.len()).map(w).sum();
    let (la, lb) = (w(i) / rest * length, w(i + 1) / rest * length);
    let new_a = r * length;
    let sum = w(i) + w(i + 1);
    let mut out = weights.to_vec();
    out[i] = Some(sum * new_a / (la + lb));
    out[i + 1] = Some(sum * (la + lb - new_a) / (la + lb));
    out
}

fn assert_close(got: &[Option<f64>], want: &[Option<f64>], what: &str) {
    assert_eq!(got.len(), want.len(), "{what}: {got:?} {want:?}");
    for (g, w) in got.iter().zip(want) {
        match (g, w) {
            (Some(g), Some(w)) => assert!((g - w).abs() < 1e-9, "{what}: {got:?} {want:?}"),
            _ => assert_eq!(g, w, "{what}: {got:?} {want:?}"),
        }
    }
}

/// A divider in a row of three or four moves only the two parts beside it;
/// the rest keep their weights (an
/// unset one stays unset).
#[test]
fn a_divider_moves_only_its_two_neighbours() {
    let three = || one_tab(line("row", "t1", vec![pane("a", None), pane("b", None), pane("c", None)]));
    // The first divider: the catalog's root ratio is a's share of the whole row.
    let mut d = three();
    edit::set_ratio(&mut d, "t1", &[], 0.5).unwrap();
    assert_close(&sizes(&d, &[]), &dragged(&[None, None, None], 0, 0.5), "three, first divider");
    assert_close(&sizes(&d, &[]), &[Some(1.5), Some(0.5), None], "three, first divider");
    // The second divider: the ratio of the rest (b | c).
    let mut d = three();
    edit::set_ratio(&mut d, "t1", &[true], 0.25).unwrap();
    assert_close(&sizes(&d, &[]), &dragged(&[None, None, None], 1, 0.25), "three, second divider");
    upstream_reads(&d);

    let q = Some(0.25);
    let four = || one_tab(line("row", "t1", vec![pane("a", q), pane("b", q), pane("c", q), pane("d", q)]));
    for (path, i, r) in [(&[][..], 0, 0.1), (&[true][..], 1, 0.5), (&[true][..], 1, 0.6), (&[true, true][..], 2, 0.3)] {
        let mut d = four();
        edit::set_ratio(&mut d, "t1", path, r).unwrap();
        assert_close(&sizes(&d, &[]), &dragged(&[q, q, q, q], i, r), &format!("four, divider {i} to {r}"));
        upstream_reads(&d);
    }
}

/// Nested lines: a divider beside a container moves the container as one
/// part (its children keep their weights); a divider inside it moves only its
/// two children there; a row nested in a row is its own line.
#[test]
fn a_divider_beside_a_container_moves_it_whole() {
    let nested = || {
        one_tab(line("row", "t1", vec![
            pane("a", None),
            line("column", "c1", vec![pane("x", Some(0.5)), pane("y", Some(0.25)), pane("z", Some(0.25))]),
            pane("d", Some(2.0)),
        ]))
    };
    let mut d = nested();
    edit::set_ratio(&mut d, "t1", &[], 0.4).unwrap();
    assert_close(&sizes(&d, &[]), &dragged(&[None, None, Some(2.0)], 0, 0.4), "row");
    assert_close(&sizes(&d, &[]), &[Some(1.6), Some(0.4), Some(2.0)], "row");
    assert_close(&sizes(&d, &[1]), &[Some(0.5), Some(0.25), Some(0.25)], "the column's children");
    // The column's first divider: [true, false] is the column (first of the row's rest).
    let mut d = nested();
    edit::set_ratio(&mut d, "t1", &[true, false], 0.25).unwrap();
    assert_close(&sizes(&d, &[]), &[None, None, Some(2.0)], "row");
    assert_close(&sizes(&d, &[1]), &dragged(&[Some(0.5), Some(0.25), Some(0.25)], 0, 0.25), "column");
    upstream_reads(&d);

    // A row inside a row (left by closing the other half of a column): the inner row is one part.
    let mut d = one_tab(line("row", "t1", vec![pane("a", None), line("row", "r2", vec![pane("b", None), pane("c", None)])]));
    edit::set_ratio(&mut d, "t1", &[], 0.75).unwrap();
    assert_close(&sizes(&d, &[]), &[Some(1.5), Some(0.5)], "outer row");
    assert_close(&sizes(&d, &[1]), &[None, None], "inner row");

    // A fixed pixel size beside the divider: refused; one further along: kept as it is.
    let mut d = one_tab(line("row", "t1", vec![pane("a", None), json!({"id": "b", "type": "block", "content": {"terminal": "tb"}, "size": {"px": 120.0}}), pane("c", None)]));
    assert!(matches!(edit::set_ratio(&mut d, "t1", &[], 0.5), Err(EditError::Invalid(_))));
    let mut d = one_tab(line("row", "t1", vec![pane("a", None), pane("b", None), json!({"id": "c", "type": "block", "content": {"terminal": "tc"}, "size": {"px": 120.0}})]));
    edit::set_ratio(&mut d, "t1", &[], 0.5).unwrap();
    assert_close(&sizes(&d, &[])[..2], &[Some(1.5), Some(0.5)], "px after");
    assert_eq!(json_of(&d)["spaces"][0]["tabs"][0]["root"]["children"][2]["size"], json!({"px": 120.0}));
}

/// Children the catalog does not show are not parts of its splits: a stack
/// whose tabs all closed (stacks stay even empty) sits in a row of a, b, c, and the
/// catalog shows a | b | c; each divider moves the two shown parts beside it and
/// the stack keeps its size. A stack shows its active tab: a row there is the
/// catalog's root split.
#[test]
fn a_divider_skips_children_the_catalog_does_not_show() {
    let mut empty = line("stack", "s", vec![]);
    empty["size"] = json!({"weight": 2.0});
    let row = || one_tab(line("row", "t1", vec![pane("a", None), empty.clone(), pane("b", None), pane("c", None)]));
    let mut d = row();
    edit::set_ratio(&mut d, "t1", &[], 0.5).unwrap();
    let want = dragged(&[None, None, None], 0, 0.5);
    assert_close(&sizes(&d, &[]), &[want[0], Some(2.0), want[1], want[2]], "first divider");
    let mut d = row();
    edit::set_ratio(&mut d, "t1", &[true], 0.25).unwrap();
    let want = dragged(&[None, None, None], 1, 0.25);
    assert_close(&sizes(&d, &[]), &[want[0], Some(2.0), want[1], want[2]], "second divider");
    upstream_reads(&d);

    let mut stack = line("stack", "st", vec![line("row", "ta", vec![pane("x", None)]), line("row", "tb", vec![pane("b", None), pane("c", None)])]);
    stack["active"] = json!("tb");
    let mut d = one_tab(stack);
    edit::set_ratio(&mut d, "t1", &[], 0.25).unwrap();
    assert_close(&sizes(&d, &[1]), &[Some(0.5), Some(1.5)], "the active tab's row");
    assert_close(&sizes(&d, &[0]), &[None], "the other tab");
    upstream_reads(&d);
}

/// The fields of a layout tree that splits, closes and drags decide: ids,
/// weights and `hidden`, written the same way for this crate's document and
/// herdr-app's reader of it.
fn shape(v: &Value) -> Value {
    let children: Vec<Value> = v["children"].as_array().map(|c| c.iter().map(shape).collect()).unwrap_or_default();
    json!({"id": v["id"], "weight": v["size"]["weight"], "hidden": v["hidden"].as_bool().unwrap_or(false), "children": children})
}

fn root_of(d: &Document) -> Value {
    json_of(d)["spaces"][0]["tabs"][0]["root"].clone()
}

fn upstream_root(d: &Document) -> layout::Node {
    serde_json::from_value(root_of(d)).unwrap()
}

/// A hidden block (`hidden: true`) in a row of three: the catalog shows
/// a | c, the panes herdr-app's reader shows for the same document; a divider
/// moves the two shown parts beside it and the hidden one keeps its weight;
/// a split or a close beside it gives the same tree in both. Closing the last
/// shown pane leaves the tab with its hidden pane (it still counts as a
/// pane), drawn empty.
#[test]
fn hidden_blocks_keep_their_place_through_drags_splits_and_closes() {
    let mut b = pane("b", Some(2.0));
    b["hidden"] = json!(true);
    let row = || one_tab(line("row", "t1", vec![pane("a", None), b.clone(), pane("c", None)]));

    let up = upstream_root(&row());
    let drawn: Vec<&str> = up.visible_blocks().iter().map(|n| n.id.as_str()).collect();
    assert_eq!(drawn, ["a", "c"]);
    let terms = terminals(["a", "b", "c", "n"].iter().map(|p| term(&format!("term-{p}"))).collect());
    let view = hc_backend::arrange::arrange(&hc_backend::document::classify(json_of(&row())), &terms, &Default::default());
    assert_eq!(view.workspaces[0].tabs[0].layout.as_ref().unwrap().pane_ids(), drawn, "the catalog shows the panes herdr-app's reader shows");

    let mut d = row();
    edit::set_ratio(&mut d, "t1", &[], 0.25).unwrap();
    let want = dragged(&[None, None], 0, 0.25);
    assert_close(&sizes(&d, &[]), &[want[0], Some(2.0), want[1]], "the divider between a and c");
    assert_eq!(root_of(&d)["children"][1]["hidden"], json!(true));
    assert!(matches!(edit::set_ratio(&mut row(), "t1", &[true], 0.5), Err(EditError::NotFound(_))), "a | c has one divider");
    upstream_reads(&d);

    let mut d = row();
    edit::split_pane(&mut d, "a", Axis::Row, None, edit::terminal_pane("n", "term-n"), "s-n").unwrap();
    let mut up = upstream_root(&row());
    assert!(up.split("a", layout::Axis::Row, serde_json::from_value(pane("n", None)).unwrap(), "s-n".into()));
    assert_eq!(shape(&root_of(&d)), shape(&serde_json::to_value(&up).unwrap()), "split a");
    upstream_reads(&d);

    let mut d = row();
    let mut up = upstream_root(&d);
    for p in ["c", "a"] {
        let gone = edit::remove_pane(&mut d, p).unwrap();
        assert!(!gone.tab_closed, "closing {p}");
        up.remove(p);
        assert_eq!(shape(&root_of(&d)), shape(&serde_json::to_value(&up).unwrap()), "close {p}");
        upstream_reads(&d);
    }
    assert_eq!(shape(&root_of(&d))["children"], json!([{"id": "b", "weight": 4.0, "hidden": true, "children": []}]));
    let view = hc_backend::arrange::arrange(&hc_backend::document::classify(json_of(&d)), &terms, &Default::default());
    assert_eq!(view.workspaces[0].tabs[0].layout, None);
    assert_eq!(view.workspaces[0].tabs[0].panes.len(), 1);
}
