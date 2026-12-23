//! Several queued questions of Codex 0.177.3 (`request_user_input_async`)
//! answered from one card ([`codex::QueueWalk`]), page by page in the order
//! 1 → 2 → 3 → 4. Screens: `v177-async4-*`, a test session with invented
//! questions (observed in the order 1, 3, 4, 2). The screens of that order
//! that were not seen are CONSTRUCTED from observed ones by an edit, each
//! marked where it is made: "1 of 2" on the question without options (from
//! "3 of 4" and its typed form "2 of 3"), the last question alone (from
//! "Shape" alone), and the cursor moved onto another option.

use std::path::Path;
use yahui_agents::screen::{codex, Dialog, Move, Screen, ScreenState, Walk};
use yahui_protocol::agent::*;

fn raw(name: &str) -> String {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/screens/codex").join(format!("{name}.txt"));
    std::fs::read_to_string(p).unwrap()
}

fn read(text: &str) -> ScreenState {
    codex::read(&Screen::from_text(text))
}

fn st(name: &str) -> ScreenState {
    read(&raw(name))
}

fn dialog(s: ScreenState) -> Dialog {
    match s {
        ScreenState::Dialog { dialog } => dialog,
        other => panic!("not a dialog: {other:?}"),
    }
}

fn q(id: &str, text: &str, options: &[&str]) -> Question {
    Question {
        id: QuestionId::from(id),
        text: text.into(),
        header: None,
        options: options
            .iter()
            .enumerate()
            .map(|(j, l)| QuestionOption { id: OptionId::from(format!("{id}.o{}", j + 1)), label: (*l).into(), description: None, preview: None })
            .collect(),
        multi_select: Some(false),
        allows_text: Some(true),
        secret: None,
        value_type: None,
        secret_unknown: None,
        required: None,
    }
}

/// The record's four questions, in order.
fn questions() -> Vec<Question> {
    vec![
        q("colour", "Colour — Which colour should the test card use?", &["Red", "Blue"]),
        q("shape", "Shape — Which shape should it have?", &["Circle", "Square"]),
        q("name", "Name — What short name should the test card have?", &[]),
        q("size", "Size — Which size should it be?", &["Small", "Large"]),
    ]
}

fn a(id: &str, option: Option<&str>, text: Option<&str>) -> AnswerItem {
    AnswerItem { question_id: QuestionId::from(id), option_ids: option.map(OptionId::from).into_iter().collect(), text: text.map(Into::into) }
}

fn answers() -> Vec<AnswerItem> {
    vec![a("colour", Some("colour.o1"), None), a("shape", Some("shape.o2"), None), a("name", None, Some("violet test")), a("size", Some("size.o2"), None)]
}

/// The cursor moved from option `from` to option `to` (CONSTRUCTED).
fn moved(text: &str, from: &str, to: &str) -> String {
    text.replace(&format!("  › {from}"), &format!("    {from}")).replace(&format!("    {to}"), &format!("  › {to}"))
}

#[test]
fn codex_queue_walk_answers_four_questions_in_order() {
    let panel = dialog(st("v177-async4-queued"));
    let mut w = codex::QueueWalk::answer(&panel, &questions(), &answers()).unwrap();
    // The panel's key opens the editor; not redrawn yet: read again.
    assert_eq!(w.next(&st("v177-async4-queued")), Move::Keys(vec!["shift+left"]));
    assert_eq!(w.next(&st("v177-async4-queued")), Move::Again);
    // 1 of 4: the cursor is on Red already; Enter sends this answer alone.
    assert_eq!(w.next(&st("v177-async4-1of4")), Move::Sends("enter"));
    assert_eq!(w.next(&st("v177-async4-1of4")), Move::Again);
    // 1 of 3 (Shape): the arrow onto Square, then Enter.
    assert_eq!(w.next(&st("v177-async4-after-first")), Move::Keys(vec!["down"]));
    assert_eq!(w.next(&st("v177-async4-after-first")), Move::Again);
    let square = moved(&raw("v177-async4-after-first"), "1. Circle", "2. Square");
    assert_eq!(w.next(&read(&square)), Move::Sends("enter"));
    // 1 of 2 (Name, no options; CONSTRUCTED): the paste, the field read back, Enter.
    let name = raw("v177-async4-3of4-text").replace("  3 of 4", "  1 of 2");
    assert_eq!(w.next(&read(&name)), Move::Type("violet test".into()));
    assert_eq!(w.next(&read(&name)), Move::Again);
    let typed = raw("v177-async4-text-typed").replace("  2 of 3", "  1 of 2");
    assert_eq!(w.next(&read(&typed)), Move::Sends("enter"));
    assert_eq!(w.taken(), 3);
    // Size alone (CONSTRUCTED from Shape alone): no "k of N" row; its Enter is the last.
    let size = raw("v177-async4-last-left")
        .replace("Shape — Which shape should it have?", "Size — Which size should it be?")
        .replace("Circle", "Small")
        .replace("Square", "Large");
    assert_eq!(w.next(&read(&size)), Move::Keys(vec!["down"]));
    assert_eq!(w.next(&read(&moved(&size, "1. Small", "2. Large"))), Move::Submit("enter"));
}

#[test]
fn codex_queue_walk_stops_partly_answered() {
    let panel = dialog(st("v177-async4-queued"));
    let mut w = codex::QueueWalk::answer(&panel, &questions(), &answers()).unwrap();
    assert_eq!(w.next(&st("v177-async4-queued")), Move::Keys(vec!["shift+left"]));
    assert_eq!(w.next(&st("v177-async4-1of4")), Move::Sends("enter"));
    assert_eq!(w.next(&st("v177-async4-after-first")), Move::Keys(vec!["down"]));
    let square = moved(&raw("v177-async4-after-first"), "1. Circle", "2. Square");
    assert_eq!(w.next(&read(&square)), Move::Sends("enter"));
    // The next page is not the record's next question (Size at 4 of 4): two answers went.
    assert!(matches!(w.next(&st("v177-async4-4of4")), Move::Stop(NotSentReason::PartlyAnswered, _)));
    assert_eq!((w.taken(), questions().len()), (2, 4));
    assert_eq!(w.stalled().0, NotSentReason::PartlyAnswered);
}

#[test]
fn codex_queue_walk_sends_nothing_before_a_page_that_differs() {
    let panel = dialog(st("v177-async4-queued"));
    // The record's order is not the panel's: the first page differs; nothing was sent.
    let mut qs = questions();
    qs.swap(0, 3);
    let mut w = codex::QueueWalk::answer(&panel, &qs, &answers()).unwrap();
    assert_eq!(w.next(&st("v177-async4-queued")), Move::Keys(vec!["shift+left"]));
    assert!(matches!(w.next(&st("v177-async4-1of4")), Move::Stop(NotSentReason::AnswerInTerminal, _)));
    assert_eq!(w.taken(), 0);
    // The panel counts other questions than the record asks: refused before any key.
    assert!(codex::QueueWalk::answer(&panel, &questions()[..3], &answers()[..3]).is_err());
    // Text on a question that takes none, a line break: refused before any key.
    let mut bad = answers();
    bad[2].text = Some("a\nb".into());
    assert_eq!(codex::QueueWalk::answer(&panel, &questions(), &bad).err().map(|e| e.0), Some(NotSentReason::TextUnsupported));
}
