//! Question dialogs that count down and end by themselves: the countdown is
//! read as the dialog's `ends`, never as part of what it is. Screens
//! (shapes of real runs, made-up text): omp 19.8.12 with `ask.timeout`
//! (`omp/ask-timeout-*`), Claude Code 2.1.332 with `askUserQuestionTimeout`
//! (`claude/question-timeout*`), Codex 0.177.3's blocking question in
//! Default mode (`codex/v177-blocking*`).

use std::path::Path;
use yahui_agents::screen::{claude, codex, pi, Dialog, Ends, Screen, ScreenState};

fn fixture(agent: &str, name: &str) -> Screen {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/screens").join(agent).join(format!("{name}.txt"));
    Screen::from_text(&std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{}: {e}", p.display())))
}

fn dialog(s: ScreenState) -> Dialog {
    match s {
        ScreenState::Dialog { dialog } => dialog,
        other => panic!("not a dialog: {other:?}"),
    }
}

/// The dialog without its countdown.
fn still(mut d: Dialog) -> Dialog {
    d.ends = None;
    d
}

/// omp: `Ask (14s)` is the ask form, the same as `Ask`, with the seconds
/// left and the chosen (recommended) option as what is taken at the end.
/// Before: no dialog at all for the whole countdown.
#[test]
fn omp_ask_with_a_countdown_in_its_title_is_the_ask_form() {
    let plain = dialog(pi::read_omp(&fixture("omp", "ask-timeout-none")));
    let at14 = dialog(pi::read_omp(&fixture("omp", "ask-timeout-14s")));
    let at11 = dialog(pi::read_omp(&fixture("omp", "ask-timeout-11s")));
    assert_eq!(plain.ends, None);
    assert_eq!((plain.title.as_str(), plain.answer_in_terminal, plain.answerable()), ("Ask", None, true));
    let square = plain.options.iter().position(|o| o.label == "Square (recommended)").unwrap();
    assert_eq!(at14.ends, Some(Ends { in_secs: 14, with: Some(square) }));
    assert_eq!(at11.ends, Some(Ends { in_secs: 11, with: Some(square) }));
    assert_eq!(still(at14.clone()), plain);
    assert_eq!(still(at11.clone()), plain);
    assert_eq!(at14.fingerprint(), plain.fingerprint());
    assert_eq!(at11.fingerprint(), plain.fingerprint());
}

/// Claude Code: "auto-continue in 5s · any key to stay" under the form's
/// hint row is the form's countdown; nothing is chosen at its end.
#[test]
fn claude_question_form_reads_its_auto_continue_countdown() {
    let before = dialog(claude::read(&fixture("claude", "question-timeout-before")));
    let counting = dialog(claude::read(&fixture("claude", "question-timeout")));
    assert_eq!(before.ends, None);
    assert_eq!(counting.ends, Some(Ends { in_secs: 5, with: None }));
    assert_eq!(still(counting.clone()), before);
    assert_eq!(counting.fingerprint(), before.fingerprint());
}

/// Codex: " · auto-resolves in 1m 00s" on the question's header row is the
/// countdown; the form is the same before it starts and while it runs.
/// Before: the `·` stayed in the progress, so the id changed once when the
/// countdown started.
#[test]
fn codex_blocking_question_keeps_its_identity_when_the_countdown_starts() {
    let before = dialog(codex::read(&fixture("codex", "v177-blocking")));
    let at60 = dialog(codex::read(&fixture("codex", "v177-blocking-60s")));
    let at59 = dialog(codex::read(&fixture("codex", "v177-blocking-59s")));
    assert_eq!(before.ends, None);
    assert_eq!(before.progress.as_deref(), Some("Question 1/1 (1 unanswered)"));
    assert_eq!(at60.ends, Some(Ends { in_secs: 60, with: None }));
    assert_eq!(at59.ends, Some(Ends { in_secs: 59, with: None }));
    assert_eq!(still(at60.clone()), before);
    assert_eq!(still(at59.clone()), before);
    assert_eq!(at60.fingerprint(), before.fingerprint());
    assert_eq!(at59.fingerprint(), before.fingerprint());
}

#[test]
fn countdowns_are_read_in_seconds() {
    use yahui_agents::screen::countdown_secs;
    assert_eq!(countdown_secs("59s"), Some(59));
    assert_eq!(countdown_secs("1m 00s"), Some(60));
    assert_eq!(countdown_secs("2h 3m"), Some(7380));
    assert_eq!(countdown_secs("soon"), None);
    assert_eq!(countdown_secs(""), None);
}
