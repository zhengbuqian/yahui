//! omp 19.7.1's notice at launch (observed in a test session at 119
//! columns), written here by hand in our words and numbers.
//!
//! What 19.7.1 draws, as observed. After an update the transcript area
//! shows the logo, a tip, and a "What's New" block between two rules. Once
//! a year omp then offers a "Wrapped" summary of the user's use: a box over
//! the middle of the screen, blank to its left, its top border drawn over
//! the status line (whose right end, the context meter, still shows past
//! the box's top corner) and its next row over the input row `╰─`. In the
//! box: a title row ("✦ Your omp Wrapped 2026 is ready"), a row of counts,
//! a blank row, and the key hint row "⏎ Play   ⎋ Not now". The notice takes
//! the keys: letters typed while it shows change nothing on the screen, and
//! Enter (a pasted line break too) plays a full-screen show of slides
//! ("← back · → next · p pause · m mute · ⎋ close" and a slide counter),
//! a view Yahui leaves to the terminal. Esc ("Not now") was not pressed.
//! The status line and the input row under the notice are as in 19.6.1.
//!
//! Before: the notice read as no input box (`unknown`, the startup reader
//! `unknown`): omp's boxes were looked for at column 0 only. A box drawn at
//! another column (a dialog drawn the same way) was not read either.

use std::path::Path;
use yahui_agents::launch::LaunchScreen;
use yahui_agents::screen::{pi, Dialog, DialogKind, EscMeaning, InputBox, Known, MenuKind, Screen, ScreenState, SettingCategory};

/// The transcript area above the notice after an update (rules full
/// width, 119 columns).
fn above() -> Vec<String> {
    let rule = "─".repeat(119);
    [
        "",
        "                         Tip: an example tip about the editor, centred under the logo",
        "",
        &rule,
        " What's New",
        "",
        " Updated to v19.7.1 · 3 changes in 1 release",
        " 1 added · 2 fixed · Use /changelog for details.",
        "",
        &rule,
        "",
    ]
    .iter()
    .map(|r| r.to_string())
    .collect()
}

/// The status line and the empty input row under the notice.
const STATUS: &str = " π > ◔ Example-Model · provider > 📁 /Users/example/work > ⑂ main ▶──5%──────────────────────┃───272K─";

/// The notice box `indent` columns in, with key hint row `hint`; its top
/// border over the status line, the status line's right end after it.
fn notice(indent: usize, hint: &str) -> Vec<String> {
    let w = 62;
    let pad = " ".repeat(indent);
    let row = |t: &str| format!("{pad}│ {t}{}│", " ".repeat(w - 1 - t.chars().count()));
    vec![
        format!("{pad}╭{}╮───────────────────┃───272K─", "─".repeat(w)),
        row("✦ Your omp Wrapped 2026 is ready"),
        row("2 hours · 40 prompts · 9 days"),
        row(""),
        row(hint),
        format!("{pad}╰{}╯", "─".repeat(w)),
    ]
}

const HINT: &str = "⏎ Play   ⎋ Not now";

/// The rows as a styled read (borders in one colour, the title bold, the
/// keys in another colour, as omp draws them) and as a text read.
fn both(rows: &[String]) -> [(&'static str, Screen); 2] {
    let mut ansi = String::new();
    for r in rows {
        let bold = r.contains('✦');
        for c in r.chars() {
            match c {
                '╭' | '╮' | '╰' | '╯' | '│' | '─' => ansi.push_str(&format!("\x1b[38;2;200;60;220m{c}\x1b[0m")),
                '⏎' | '⎋' => ansi.push_str(&format!("\x1b[38;2;0;180;255m{c}\x1b[0m")),
                c if bold && !c.is_whitespace() => ansi.push_str(&format!("\x1b[1m{c}\x1b[0m")),
                c => ansi.push(c),
            }
        }
        ansi.push('\n');
    }
    [("ansi", Screen::from_ansi(&ansi)), ("text", Screen::from_text(&rows.join("\n")))]
}

fn screen(parts: &[Vec<String>]) -> Vec<String> {
    parts.concat()
}

fn dialog(s: ScreenState, name: &str) -> Dialog {
    match s {
        ScreenState::Dialog { dialog } => dialog,
        other => panic!("{name}: not a dialog: {other:?}"),
    }
}

fn fixture(name: &str) -> String {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/screens/omp").join(format!("{name}.txt"));
    std::fs::read_to_string(&p).unwrap_or_else(|e| panic!("{}: {e}", p.display()))
}

/// The rows of a capture from the one starting `top` to the last moved
/// `by` columns right, and `tail` drawn after the top row (what an overlay
/// leaves showing right of its corner).
fn moved(raw: &str, top: &str, by: usize, tail: &str) -> String {
    let rows: Vec<&str> = raw.split('\n').collect();
    let t = rows.iter().position(|r| r.starts_with(top)).unwrap_or_else(|| panic!("no row {top:?}"));
    let pad = " ".repeat(by);
    rows.iter()
        .enumerate()
        .map(|(i, r)| match i {
            i if i < t || r.is_empty() => r.to_string(),
            i if i == t => format!("{pad}{r}{tail}"),
            _ => format!("{pad}{r}"),
        })
        .collect::<Vec<_>>()
        .join("\n")
}

/// The notice is an overlay over the input box, not the agent asking: a
/// message is held back as for a menu (`menu_open`, which may be sent
/// anyway: Esc first, then the empty box awaited), and the launch is ready
/// with a menu over the box that Esc takes away (a message sent anyway at
/// launch presses it first). Before: the launch reading named no key. The model line under it is covered: nothing is
/// read from it (no guess). Once the notice is gone the same screen is the
/// empty input box with its model line.
#[test]
fn the_wrapped_notice_is_an_overlay_that_esc_puts_off() {
    let shown = screen(&[above(), vec![String::new()], notice(27, HINT)]);
    for (name, s) in both(&shown) {
        assert_eq!(pi::read_omp(&s), ScreenState::Menu { menu: MenuKind::Picker, dismiss: Some("esc") }, "{name}");
        assert_eq!(pi::launch_omp(&s), LaunchScreen::Ready { input: None, dismiss: Some("esc") }, "{name}");
        assert_eq!(pi::status_line_omp(&s, &Known::default()), vec![], "{name}");
    }
    let gone = screen(&[above(), vec![String::new(), STATUS.into(), "╰─".into()]]);
    for (name, s) in both(&gone) {
        assert_eq!(pi::read_omp(&s), ScreenState::Input { input: InputBox::Empty }, "{name}");
        assert_eq!(pi::launch_omp(&s), LaunchScreen::Ready { input: Some(InputBox::Empty), dismiss: None }, "{name}");
        assert_eq!(
            pi::status_line_omp(&s, &Known::default()),
            vec![(SettingCategory::Model, "Example-Model".to_owned()), (SettingCategory::Effort, "low".to_owned())],
            "{name}"
        );
    }
}

/// A box is read by its frame wherever it is drawn: 19.6.1's "Exit plan
/// mode?" and `/model` selector moved to the middle of the screen, with a
/// status line's end showing right of the top corner, read as at column 0.
/// What Esc does decides, not where the box is: a box drawn like the notice
/// whose Esc cancels is a dialog Yahui does not know.
///
/// What the frame rule does not take: a box with something drawn left of
/// it on its rows (as the show's slides draw a small box inside a picture,
/// with their own key hint row at the bottom of the screen) is no box, and
/// the show reads as a view Yahui does not know. The notice's rows above
/// the status line and an input row are the transcript's.
#[test]
fn a_box_is_read_by_its_frame_at_any_column() {
    let raw = fixture("exit-plan-mode");
    let at_zero = dialog(pi::read_omp(&Screen::from_text(&raw)), "column 0");
    let s = Screen::from_text(&moved(&raw, "╭─ Exit plan mode?", 20, "───────┃───272K─"));
    let d = dialog(pi::read_omp(&s), "moved");
    assert_eq!((d.kind, d.title.as_str(), d.selected), (DialogKind::ModeExit, "Exit plan mode?", Some(0)));
    assert_eq!(d.options.iter().map(|o| o.label.as_str()).collect::<Vec<_>>(), ["Yes", "No"]);
    assert_eq!(d.fingerprint(), at_zero.fingerprint());
    assert!(d.answerable());
    assert!(matches!(pi::launch_omp(&s), LaunchScreen::Unknown { why: "unknown_dialog", .. }));

    let picker = Screen::from_text(&moved(&fixture("model-picker"), "╭─ Models", 20, ""));
    assert_eq!(pi::read_omp(&picker), ScreenState::Menu { menu: MenuKind::Picker, dismiss: None });

    let cancels = screen(&[above(), vec![String::new()], notice(27, "⏎ confirm · ⎋ cancel")]);
    for (name, s) in both(&cancels) {
        let d = dialog(pi::read_omp(&s), name);
        assert_eq!((d.kind, d.esc, d.answer_in_terminal), (DialogKind::Other, EscMeaning::Cancel, Some("unknown_dialog")), "{name}");
    }

    let mut beside = screen(&[above(), vec![String::new()], notice(27, HINT)]);
    let k = beside.len() - 3;
    beside[k].replace_range(..2, "##");
    for (name, s) in both(&beside) {
        assert_eq!(pi::read_omp(&s).word(), "unknown", "{name}");
    }
    let slide: Vec<String> = [
        "  ━━━━━ ━━━━━ ━━━━━ ━━━━━ ━━━━━",
        "",
        "      #.,.,.,.,.,.,.,.,.,.,.,.,.,.,.,.,.,.,.#",
        "      #.,.,.,.,.,.╭───────╮.,.,.,.,.,.,.,.,.#",
        "      #.,.,.,.,.,.│ EMPTY │.,.,.,.,.,.,.,.,.#",
        "      #.,.,.,.,.,.│ ⏎ go  │.,.,.,.,.,.,.,.,.#",
        "      #.,.,.,.,.,.╰───────╯",
        "",
        "  ← back  ·  → next  ·  p pause  ·  ⎋ close                3/9",
    ]
    .iter()
    .map(|r| r.to_string())
    .collect();
    for (name, s) in both(&slide) {
        assert_eq!(pi::read_omp(&s).word(), "unknown", "{name}");
        assert!(matches!(pi::launch_omp(&s), LaunchScreen::Unknown { .. }), "{name}");
    }
    let transcript = screen(&[above(), notice(27, HINT), vec![String::new(), STATUS.into(), "╰─".into()]]);
    for (name, s) in both(&transcript) {
        assert_eq!(pi::read_omp(&s), ScreenState::Input { input: InputBox::Empty }, "{name}");
    }
}
