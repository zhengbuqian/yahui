//! Codex on its shared background server: the session a launched terminal
//! app started, found by the launch's first message, or by any first
//! message after a turn Yahui did not send (`started_with`).
//!
//! The shape is as observed in test sessions (0.177.3, the terminal app on
//! the background server, default configuration): the thread is created
//! when the terminal app starts (`session_meta.timestamp`, and the time in
//! the file name), the rollout file is written only when the first turn
//! starts, under the date folder of that day. Its first record is the
//! `session_meta` (`source` `vscode`, `originator` `codex-tui`, the
//! terminal app's `cwd`); then `task_started`, the model's input as user
//! `response_item` messages (instructions, the environment context, the
//! typed text), and the user message as Codex shows it: `event_msg`
//! `item_completed` with a `UserMessage` item whose text part is the typed
//! text, nothing added. Older rollouts write `event_msg` `user_message`.
//! A thread whose terminal app ended before any turn can be written with
//! its `session_meta` alone. Ids, paths and text are invented.

use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime};
use yahui_agents::agents::find;
use yahui_agents::binding::Env;

const DIR: &str = "/Users/example/proj";
const A: &str = "01a27f4e-0000-7000-8000-0000000000a1";
const B: &str = "01a27f4e-0000-7000-8000-0000000000b2";

/// The launch line was typed at this time (2026-01-02T03:00:00Z).
fn launched() -> SystemTime {
    SystemTime::UNIX_EPOCH + Duration::from_secs(1_767_322_800)
}

fn at(secs_after_launch: i64) -> String {
    yahui_agents::agents::rfc3339_from_unix_ms((1_767_322_800 + secs_after_launch) * 1000 + 300)
}

fn meta(id: &str, created: i64, cwd: &str) -> Value {
    json!({"timestamp": at(created + 2), "type": "session_meta", "ordinal": 0, "payload": {
        "id": id, "session_id": id, "timestamp": at(created), "cwd": cwd, "originator": "codex-tui", "cli_version": "0.177.3",
        "source": "vscode", "thread_source": "user", "model_provider": "provider", "history_mode": "paginated",
        "base_instructions": {"text": "You are a coding agent."}}})
}

fn model_input(text: &str) -> Value {
    json!({"timestamp": at(3), "type": "response_item", "payload": {"type": "message", "role": "user",
        "content": [{"type": "input_text", "text": text}]}})
}

/// The first turn of a 0.177.3 rollout whose first message is `text`.
fn rollout(id: &str, created: i64, cwd: &str, text: &str) -> Vec<Value> {
    vec![
        meta(id, created, cwd),
        json!({"timestamp": at(3), "type": "event_msg", "payload": {"type": "task_started", "turn_id": "t1"}}),
        model_input(&format!("<environment_context>\n  <cwd>{cwd}</cwd>\n</environment_context>")),
        model_input(text),
        json!({"timestamp": at(3), "type": "event_msg", "payload": {"type": "item_completed", "thread_id": id, "turn_id": "t1",
            "item": {"type": "UserMessage", "id": "um-1", "client_id": "c-1", "content": [{"type": "text", "text": text, "text_elements": []}]}}}),
        json!({"timestamp": at(5), "type": "event_msg", "payload": {"type": "item_completed", "thread_id": id, "turn_id": "t1",
            "item": {"type": "AgentMessage", "id": "am-1", "phase": "final_answer", "content": [{"type": "Text", "text": "ok"}]}}}),
    ]
}

/// `rollout` in the date folder `day` of a Codex home under `home`.
fn write(home: &Path, day: &str, id: &str, recs: &[Value]) -> PathBuf {
    let dir = home.join(".codex/sessions").join(day);
    std::fs::create_dir_all(&dir).unwrap();
    let path = dir.join(format!("rollout-{}T03-00-00-{id}.jsonl", day.replace('/', "-")));
    std::fs::write(&path, recs.iter().map(|v| format!("{v}\n")).collect::<String>()).unwrap();
    path
}

/// The ids `started_with` finds for a launch at [`launched`] in [`DIR`].
fn found(home: &Path, text: &str) -> Vec<String> {
    found_any(home, Some(text))
}

/// As [`found`]; `None`: any first user message.
fn found_any(home: &Path, text: Option<&str>) -> Vec<String> {
    let started = find("codex").unwrap().started_with.expect("codex looks up its launch's first message");
    started(&Env::from_home(home), launched(), Path::new(DIR), text).into_iter().map(|s| s.session_id).collect()
}

/// Exactly the thread created after the launch, in its directory, whose
/// first user message is the text the launch typed; its record's path
/// comes with it. Other agents have no such lookup.
#[test]
fn the_launch_prompt_finds_its_thread() {
    let home = tempfile::tempdir().unwrap();
    let path = write(home.path(), "2026/01/02", A, &rollout(A, 1, DIR, "reply with ok"));
    let started = find("codex").unwrap().started_with.unwrap();
    let got = started(&Env::from_home(home.path()), launched(), Path::new(DIR), Some("reply with ok"));
    assert_eq!(got.iter().map(|s| (s.session_id.as_str(), s.path.as_deref())).collect::<Vec<_>>(), [(A, Some(path.as_path()))]);
    // The white space around the typed text aside.
    assert_eq!(found(home.path(), "  reply with ok "), [A]);
    assert!(find("claude").unwrap().started_with.is_none() && find("pi").unwrap().started_with.is_none());
}

/// Older rollouts write the user message as `event_msg user_message`.
#[test]
fn an_older_rollout_s_user_message_counts_too() {
    let home = tempfile::tempdir().unwrap();
    let mut recs = rollout(A, 1, DIR, "unused");
    recs[4] = json!({"type": "event_msg", "payload": {"type": "user_message", "message": "reply with ok", "images": [], "local_images": []}});
    write(home.path(), "2026/01/02", A, &recs);
    assert_eq!(found(home.path(), "reply with ok"), [A]);
}

/// Another directory, a thread created before the launch (a session the
/// server already had), another first message, a later message that is
/// the text: none is the launch's.
#[test]
fn another_directory_an_older_thread_or_other_text_is_not_found() {
    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, 1, "/Users/example/other", "reply with ok"));
    assert!(found(home.path(), "reply with ok").is_empty(), "another directory");

    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, -5, DIR, "reply with ok"));
    assert!(found(home.path(), "reply with ok").is_empty(), "created before the launch");

    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, 1, DIR, "reply with no"));
    assert!(found(home.path(), "reply with ok").is_empty(), "another first message");

    let home = tempfile::tempdir().unwrap();
    let mut recs = rollout(A, 1, DIR, "first");
    recs.push(json!({"type": "event_msg", "payload": {"type": "item_completed", "item": {"type": "UserMessage", "content": [{"type": "text", "text": "reply with ok"}]}}}));
    write(home.path(), "2026/01/02", A, &recs);
    assert!(found(home.path(), "reply with ok").is_empty(), "the text as a later message");
}

/// A thread whose record holds no user message yet (its meta alone, or
/// written up to the model's input), and a sub-agent's thread: not found.
#[test]
fn a_thread_without_its_user_message_or_a_sub_agent_is_not_found() {
    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, 1, DIR, "reply with ok")[..4]);
    let mut sub = rollout(B, 1, DIR, "reply with ok");
    sub[0]["payload"]["source"] = json!({"subagent": {"thread_spawn": {"parent_thread_id": A}}});
    sub[0]["payload"]["thread_source"] = json!("subagent");
    write(home.path(), "2026/01/02", B, &sub);
    assert!(found(home.path(), "reply with ok").is_empty());
}

/// Two threads that both match (another client started one in the same
/// directory with the same first message in the same seconds): both are
/// returned, the caller binds neither. The day turning over between the
/// launch and the first turn: the newest two date folders are read.
#[test]
fn two_matching_threads_are_both_returned() {
    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, 1, DIR, "reply with ok"));
    write(home.path(), "2026/01/03", B, &rollout(B, 2, DIR, "reply with ok"));
    assert_eq!(found(home.path(), "reply with ok"), [A, B]);
}

/// Without the text (a turn Yahui did not send): every main thread created
/// after the launch in its directory whose record holds a first user
/// message, whatever it says. A thread created before the launch, in another
/// directory, without its user message yet, or a sub-agent's: not found.
#[test]
fn without_the_text_any_first_message_counts() {
    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, 1, DIR, "say ok"));
    assert_eq!(found_any(home.path(), None), [A]);
    assert!(found(home.path(), "reply with ok").is_empty(), "with the text, only that text");
    write(home.path(), "2026/01/02", B, &rollout(B, 2, DIR, "something else"));
    assert_eq!(found_any(home.path(), None), [A, B]);

    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, -5, DIR, "say ok"));
    write(home.path(), "2026/01/02", B, &rollout(B, 1, "/Users/example/other", "say ok"));
    assert!(found_any(home.path(), None).is_empty(), "before the launch, another directory");

    let home = tempfile::tempdir().unwrap();
    write(home.path(), "2026/01/02", A, &rollout(A, 1, DIR, "say ok")[..4]);
    let mut sub = rollout(B, 1, DIR, "say ok");
    sub[0]["payload"]["source"] = json!({"subagent": {"thread_spawn": {"parent_thread_id": A}}});
    sub[0]["payload"]["thread_source"] = json!("subagent");
    write(home.path(), "2026/01/02", B, &sub);
    assert!(found_any(home.path(), None).is_empty(), "no user message yet, a sub-agent");
}
