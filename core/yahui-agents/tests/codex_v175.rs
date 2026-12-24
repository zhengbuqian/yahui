//! Codex 0.175 screens observed in test sessions at 119 columns
//! (`tests/fixtures/screens/codex/v175-*`, synthetic prompts; the session
//! ids are placeholders): the asynchronous question's editor with text in
//! "Other" and its answer from the queue card, and the `/status` panel.

use std::path::Path;
use yahui_agents::screen::{codex, Dialog, InputBox, MenuKind, Move, Screen, ScreenState, Walk};
use yahui_protocol::agent::{AnswerItem, NotSentReason, OptionId, Question, QuestionId, QuestionOption};

fn raw(name: &str, ext: &str) -> String {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/screens/codex").join(format!("{name}.{ext}"));
    std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{}: {e}", p.display()))
}

fn text(name: &str) -> Screen {
    Screen::from_text(&raw(name, "txt"))
}

fn ansi(name: &str) -> Screen {
    Screen::from_ansi(&raw(name, "ansi"))
}

fn dialog(s: ScreenState) -> Dialog {
    match s {
        ScreenState::Dialog { dialog } => dialog,
        other => panic!("not a dialog: {other:?}"),
    }
}

/// The options as (label, takes_text, the text "Other" holds).
fn options(d: &Dialog) -> Vec<(String, bool, Option<String>)> {
    d.options.iter().map(|o| (o.label.clone(), o.takes_text, o.description.clone())).collect()
}

fn row(label: &str, takes_text: bool, held: Option<&str>) -> (String, bool, Option<String>) {
    (label.to_owned(), takes_text, held.map(str::to_owned))
}

// ---------------------------------------------------------------------------
// The asynchronous question's editor

#[test]
fn other_stays_the_write_in_when_text_replaces_its_label() {
    for read in [text as fn(&str) -> Screen, ansi] {
        let open = dialog(codex::read(&read("v175-async-open")));
        assert_eq!(open.question.as_deref(), Some("Which test harbor?"));
        assert_eq!(options(&open), [row("East", false, None), row("West", false, None), row("Other", true, None)]);
        assert_eq!(open.selected, Some(0));
        // On "Other", empty (faint "Other"), typed, kept after Esc and ⇧←, pasted.
        let other = dialog(codex::read(&read("v175-async-other")));
        assert_eq!((other.selected, options(&other)[2].clone()), (Some(2), row("Other", true, None)));
        for (name, held) in [("v175-async-typed", "aux"), ("v175-async-retained", "aux"), ("v175-async-pasted", "harbor café #7")] {
            let d = dialog(codex::read(&read(name)));
            assert_eq!((d.selected, options(&d)[2].clone()), (Some(2), row("Other", true, Some(held))), "{name}");
            // The same request as before the text: the row is still "Other".
            assert_eq!(d.fingerprint(), open.fingerprint(), "{name}");
            assert!(d.answerable(), "{name}");
        }
    }
    // Answered: the editor closes, the input box is back.
    assert_eq!(codex::read(&ansi("v175-async-answered")), ScreenState::Input { input: InputBox::Empty });
    // The turn ended with text in "Other": it went into the input box as a quoted draft.
    assert_eq!(codex::read(&ansi("v175-async-turn-ended")), ScreenState::Input { input: InputBox::Draft });
}

/// The record's question the panel holds ("1 question").
fn harbor(id: &str) -> Question {
    Question {
        id: QuestionId::from(id),
        text: "Which test harbor?".into(),
        header: None,
        options: ["East", "West"]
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

/// A typed answer to the question `id`.
fn typed(id: &str, text: &str) -> AnswerItem {
    AnswerItem { question_id: QuestionId::from(id), option_ids: Vec::new(), text: Some(text.into()) }
}

/// One queued question is answered the way several are ([`codex::QueueWalk`]):
/// the panel's key, then on its page (no "k of N" row) the cursor onto
/// "Other", the paste, the row read back, Enter once.
#[test]
fn one_queued_question_walk_moves_types_checks_and_sends_once() {
    let panel = dialog(codex::read(&ansi("v175-async-collapsed")));
    let mut w = codex::QueueWalk::answer(&panel, &[harbor("h")], &[typed("h", "harbor café #7")]).unwrap();
    let st = |name: &str| codex::read(&ansi(name));
    assert_eq!(w.next(&st("v175-async-collapsed")), Move::Keys(vec!["shift+left"]));
    // Not redrawn yet: read again.
    assert_eq!(w.next(&st("v175-async-collapsed")), Move::Again);
    assert_eq!(w.next(&st("v175-async-open")), Move::Keys(vec!["down", "down"]));
    assert_eq!(w.next(&st("v175-async-open")), Move::Again);
    assert_eq!(w.next(&st("v175-async-other")), Move::Type("harbor café #7".into()));
    // The paste not shown yet: read again; shown: Enter, once.
    assert_eq!(w.next(&st("v175-async-other")), Move::Again);
    assert_eq!(w.next(&st("v175-async-pasted")), Move::Submit("enter"));
    assert_eq!((w.taken(), w.stalled().0), (0, NotSentReason::AnswerInTerminal));
}

/// A refusal on the editor the walk opened presses only the key back its
/// footer shows ("⇧→ main prompt"), then reports once the panel reads again;
/// nothing else is pressed, and with no editor left nothing at all.
#[test]
fn one_queued_question_walk_presses_nothing_more_on_what_it_does_not_expect() {
    let panel = dialog(codex::read(&ansi("v175-async-collapsed")));
    let st = |name: &str| codex::read(&ansi(name));
    let opened = |text: &str| {
        let mut w = codex::QueueWalk::answer(&panel, &[harbor("h")], &[typed("h", text)]).unwrap();
        assert_eq!(w.next(&st("v175-async-collapsed")), Move::Keys(vec!["shift+left"]));
        w
    };
    let closes = |w: &mut codex::QueueWalk, page: &ScreenState| {
        assert_eq!(w.next(page), Move::Keys(vec!["shift+right"]));
        match w.next(&st("v175-async-collapsed")) {
            Move::Stop(NotSentReason::AnswerInTerminal, _) => {}
            other => panic!("{other:?}"),
        }
        assert_eq!(w.taken(), 0);
    };
    // Other text than Yahui's in the row after the paste.
    let mut w = opened("harbor café #7");
    assert_eq!(w.next(&st("v175-async-other")), Move::Type("harbor café #7".into()));
    closes(&mut w, &st("v175-async-typed"));
    // The turn ended after the paste: the text is a draft now; no Enter, no key back.
    let mut w = opened("aux");
    assert_eq!(w.next(&st("v175-async-other")), Move::Type("aux".into()));
    assert!(matches!(w.next(&st("v175-async-turn-ended")), Move::Stop(NotSentReason::RequestGone, _)));
    // "Other" already holds text typed in the terminal: a paste would add to it.
    let mut w = opened("aux");
    closes(&mut w, &st("v175-async-retained"));
    // Another question in the editor.
    let mut w = opened("aux");
    let other = raw("v175-async-other", "ansi").replace("Which test harbor?", "Which test river?");
    closes(&mut w, &codex::read(&Screen::from_ansi(&other)));
    // Refused before any key: text over two lines or with a tab; a record
    // that asks two questions where the panel counts one.
    for t in ["a\nb", "a\tb"] {
        assert_eq!(codex::QueueWalk::answer(&panel, &[harbor("h")], &[typed("h", t)]).err().map(|e| e.0), Some(NotSentReason::TextUnsupported), "{t:?}");
    }
    let two = codex::QueueWalk::answer(&panel, &[harbor("h"), harbor("i")], &[typed("h", "aux"), typed("i", "aux")]);
    assert_eq!(two.err().map(|e| e.0), Some(NotSentReason::AnswerInTerminal));
}

// ---------------------------------------------------------------------------
// `/status`

const ORIGINAL: &str = "00000000-0000-4000-8000-000000000001";
const NEW: &str = "00000000-0000-4000-8000-000000000004";

#[test]
fn the_status_panel_is_a_picker_not_a_draft() {
    for name in ["v175-status-overview", "v175-status-session", "v175-status-session-selected", "v175-status-session-highlight", "v175-status-working", "v175-status-new-session"] {
        for s in [text(name), ansi(name)] {
            assert_eq!(codex::read(&s), ScreenState::Menu { menu: MenuKind::Picker, dismiss: None }, "{name}");
        }
    }
}

#[test]
fn the_status_panel_names_the_session_on_its_session_tab() {
    for s in [text as fn(&str) -> Screen, ansi] {
        assert_eq!(codex::status_session(&s("v175-status-session")).as_deref(), Some(ORIGINAL));
        // The cursor on another row, on the Session row (a transcript above, a thread name row).
        assert_eq!(codex::status_session(&s("v175-status-session-selected")).as_deref(), Some(ORIGINAL));
        assert_eq!(codex::status_session(&s("v175-status-session-highlight")).as_deref(), Some(ORIGINAL));
        assert_eq!(codex::status_session(&s("v175-status-working")).as_deref(), Some(ORIGINAL));
        // `/new` in the same pane, then `/resume` of the first: each panel names its own.
        assert_eq!(codex::status_session(&s("v175-status-new-session")).as_deref(), Some(NEW));
        // The Overview tab names none; nor does the input box.
        assert_eq!(codex::status_session(&s("v175-status-overview")), None);
        assert_eq!(codex::status_session(&s("v175-async-answered")), None);
    }
}

#[test]
fn a_cut_or_lookalike_session_row_names_nothing() {
    let session = raw("v175-status-session", "txt");
    let read = |t: String| codex::status_session(&Screen::from_text(&t));
    // Cut by the width.
    assert_eq!(read(session.replace(ORIGINAL, "00000000-0000-4000-8000-0000000…")), None);
    // More on the row than the id.
    assert_eq!(read(session.replace(ORIGINAL, &format!("{ORIGINAL} (resumed)"))), None);
    // Two Session rows.
    assert_eq!(read(session.replace("  Collaboration mode:  Default", &format!("  Session:             {NEW}"))), None);
    // Without the panel's legend: a transcript row that looks like it.
    assert_eq!(read(session.replace("←/→ tabs · ↑/↓/j/k select · c copy all · esc close", "")), None);
    // Without the tab strip.
    assert_eq!(read(session.replace("   Overview   Configuration   Session", "   Overview")), None);
}

/// Codex's session check (`agent.verify_session`): `/status`, its panel
/// told from the input box on every tab, the id on the Session tab only.
#[test]
fn codexs_session_check_is_the_status_panel() {
    let check = yahui_agents::agents::find("codex").unwrap().session_check.expect("Codex names its session");
    assert_eq!((check.command, check.next_tab, check.tab_presses, check.close), ("/status", "right", 2, "esc"));
    for s in [text as fn(&str) -> Screen, ansi] {
        for name in ["v175-status-overview", "v175-status-session", "v175-status-session-highlight", "v175-status-working"] {
            assert!((check.panel)(&s(name)), "{name}");
        }
        assert!(!(check.panel)(&s("v175-async-answered")));
        assert_eq!((check.session)(&s("v175-status-overview")), None);
        assert_eq!((check.session)(&s("v175-status-session")).as_deref(), Some(ORIGINAL));
    }
    assert!(!(check.panel)(&Screen::from_ansi(&std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/screens/codex/idle-empty.ansi")).unwrap())));
    // Only Codex has one.
    for kind in ["claude", "agy", "pi", "omp", "opencode"] {
        assert!(yahui_agents::agents::find(kind).unwrap().session_check.is_none(), "{kind}");
    }
}

/// Hand-written shape observed in a fresh 0.177.4 TUI using the local daemon;
/// no account, machine or real session identifiers are retained.
#[test]
fn daemon_177_session_panel_exposes_the_same_full_id() {
    let panel = "  >_ Session status                          v0.177.4\n\n  Overview  Configuration  Session\n\n  Server: Local background server\n  Session: 00000000-0000-4000-8000-000000000001\n\n  ←/→ tabs · ↑/↓/j/k select · c copy all · u usage settings · esc close\n";
    let screen = Screen::from_text(panel);
    assert!(codex::status_panel(&screen));
    assert_eq!(codex::status_session(&screen).as_deref(), Some("00000000-0000-4000-8000-000000000001"));
}
