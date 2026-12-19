//! Codex's collaboration modes (`/plan`, then the plan accepted) in the
//! record shapes observed on a Codex 0.177.3 test session: keys, nesting and
//! values as recorded; ids, text and model names invented. A thread that has
//! not left the default mode writes no `collaboration_mode` in its
//! `turn_context`; every `thread_settings_applied` names the mode
//! (`thread_settings.collaboration_mode.mode`) beside the effort that goes
//! with it. `/plan` writes one at once; the next prompt writes it again just
//! before its `task_started`, and that turn's `turn_context` repeats the
//! mode. Accepting the plan writes two, then the turn in the default mode.

use serde_json::{json, Value};
use yahui_agents::{codex, read_all, Follower};
use yahui_protocol::agent::*;

const THREAD: &str = "0199e0e0-0000-7000-8000-0000000000e1";

fn rec(o: u64, t: &str, payload: Value) -> Value {
    json!({"timestamp": format!("2026-01-04T05:00:{:02}.000Z", o % 60), "type": t, "payload": payload})
}

fn turn_id(n: u32) -> String {
    format!("0199e0e0-1111-7000-8000-{n:012}")
}

fn meta() -> Value {
    rec(0, "session_meta", json!({"session_id": THREAD, "id": THREAD, "timestamp": "2026-01-04T05:00:00.000Z", "cwd": "/Users/example/proj",
        "runtime_workspace_roots": ["/Users/example/proj"], "originator": "codex-tui", "cli_version": "0.177.3", "source": "cli",
        "thread_source": "user", "model_provider": "provider", "history_mode": "paginated"}))
}

/// `thread_settings_applied`: the thread's settings now, its mode included.
fn applied(o: u64, mode: &str, effort: &str) -> Value {
    rec(o, "event_msg", json!({"type": "thread_settings_applied", "thread_id": THREAD,
        "thread_settings": {"model": "model-a", "model_provider_id": "provider", "approval_policy": "on-request", "cwd": "/Users/example/proj",
            "reasoning_effort": effort, "reasoning_summary": "auto",
            "collaboration_mode": {"mode": mode, "settings": {"model": "model-a", "reasoning_effort": effort, "developer_instructions": "Work in this mode."}}}}))
}

fn started(o: u64, n: u32, mode: &str) -> Value {
    let t = turn_id(n);
    rec(o, "event_msg", json!({"type": "task_started", "turn_id": t, "root_turn_id": t,
        "turn_attribution": {"turn_id": t, "turn_trigger": "user", "parent_turn_id": null, "initiating_agent_path": null, "root_turn_id": t},
        "started_at": 1_767_502_800, "model_context_window": 258_400, "collaboration_mode_kind": mode}))
}

/// The turn's `turn_context`; `mode`: its `collaboration_mode`, none while
/// the thread has not left the default mode.
fn context(o: u64, n: u32, mode: Option<&str>, effort: &str) -> Value {
    let mut p = json!({"turn_id": turn_id(n), "cwd": "/Users/example/proj", "model": "model-a", "effort": effort, "approval_policy": "on-request",
        "sandbox_policy": {"type": "read-only"}, "summary": "auto"});
    if let Some(m) = mode {
        p["collaboration_mode"] = json!({"mode": m, "settings": {"model": "model-a", "reasoning_effort": effort, "developer_instructions": "Work in this mode."}});
    }
    rec(o, "turn_context", p)
}

/// The mode's instructions to the model, at the first turn in a new mode.
fn developer(o: u64) -> Value {
    rec(o, "response_item", json!({"type": "message", "role": "developer", "content": [{"type": "input_text", "text": "The mode changed."}]}))
}

/// After the prompt of the first turn in a new mode: the mode's effort.
fn configuration_update(o: u64, effort: &str) -> Value {
    rec(o, "response_item", json!({"type": "configuration_update", "reasoning": {"effort": effort}}))
}

fn item(o: u64, n: u32, it: Value) -> Value {
    rec(o, "event_msg", json!({"type": "item_completed", "thread_id": THREAD, "turn_id": turn_id(n), "item": it,
        "started_at_ms": 1_767_502_800_000u64, "completed_at_ms": 1_767_502_800_040u64}))
}

fn prompt(o: u64, n: u32, q: &str) -> Vec<Value> {
    vec![
        rec(o, "response_item", json!({"type": "message", "id": format!("msg_u{n}"), "role": "user", "content": [{"type": "input_text", "text": q}]})),
        item(o + 1, n, json!({"type": "UserMessage", "id": format!("u-{n}"), "client_id": format!("c-{n}"), "content": [{"type": "text", "text": q, "text_elements": []}]})),
    ]
}

fn answer(o: u64, n: u32, a: &str) -> Vec<Value> {
    vec![
        item(o, n, json!({"type": "AgentMessage", "id": format!("a-{n}"), "content": [{"type": "Text", "text": a}], "phase": "final_answer"})),
        rec(o + 1, "response_item", json!({"type": "message", "id": format!("msg_a{n}"), "role": "assistant", "content": [{"type": "output_text", "text": a}], "phase": "final_answer"})),
        rec(o + 2, "event_msg", json!({"type": "task_complete", "turn_id": turn_id(n), "root_turn_id": turn_id(n), "last_agent_message": a,
            "started_at": 1_767_502_800, "completed_at": 1_767_502_801, "duration_ms": 900})),
    ]
}

/// A prompt in the default mode; `/plan` typed at the idle prompt; a prompt
/// in Plan mode; the plan accepted and its turn in the default mode. With
/// the index of the record `/plan` wrote.
fn conversation() -> (Vec<Value>, usize) {
    let mut r = vec![meta(), started(1, 1, "default"), context(2, 1, None, "low"), applied(3, "default", "low")];
    r.extend(prompt(4, 1, "first question"));
    r.extend(answer(6, 1, "first answer"));
    let plan = r.len();
    r.push(applied(10, "plan", "medium"));
    r.extend([applied(20, "plan", "medium"), started(21, 2, "plan"), developer(22), context(23, 2, Some("plan"), "medium")]);
    r.extend(prompt(24, 2, "second question"));
    r.push(configuration_update(26, "medium"));
    r.extend(answer(27, 2, "the plan"));
    r.extend([applied(40, "default", "low"), applied(41, "default", "low"), started(42, 3, "default"), developer(43), context(44, 3, Some("default"), "low")]);
    r.extend(prompt(45, 3, "Implement the plan."));
    r.push(configuration_update(47, "low"));
    r.extend(answer(48, 3, "done"));
    (r, plan)
}

fn read(recs: &[Value]) -> Follower {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join(format!("rollout-2026-01-04T05-00-00-{THREAD}.jsonl"));
    std::fs::write(&path, recs.iter().map(|v| format!("{v}\n")).collect::<String>()).unwrap();
    let f = read_all(&path, codex::factory).unwrap();
    assert!(f.stats().unsupported.is_empty() && f.stats().malformed == 0 && f.stats().balanced(), "{:?}", f.stats());
    f
}

/// Each item in order: messages with their text, setting changes as
/// `category:previous→value`.
fn shown(f: &Follower) -> Vec<String> {
    f.projection()
        .items_in_order()
        .into_iter()
        .map(|it| match &it.body {
            ItemBody::UserMessage(_) | ItemBody::AssistantMessage(_) => {
                let v = serde_json::to_value(&it.body).unwrap();
                format!("{}:{}", it.kind(), v.pointer("/blocks/0/body/text").and_then(Value::as_str).unwrap_or("?"))
            }
            ItemBody::ConfigChange(c) => format!("{}:{}→{}", c.category.as_str(), c.previous.as_deref().unwrap_or("-"), c.value),
            _ => it.kind().to_owned(),
        })
        .collect()
}

fn mode(f: &Follower) -> Option<String> {
    f.projection().info().setting(&SettingCategory::Mode).map(|s| s.value.clone())
}

/// `/plan` is a mode line as soon as Codex records it, with the effort the
/// mode brings, before the next prompt is sent.
#[test]
fn entering_plan_mode_is_a_mode_line_at_once() {
    let (recs, plan) = conversation();
    let f = read(&recs[..=plan]);
    assert_eq!(
        shown(&f),
        ["user_message:first question", "assistant_message:first answer", "effort:low→medium", "mode:default→plan"]
    );
    assert_eq!(mode(&f).as_deref(), Some("plan"));
}

/// Into Plan mode and out of it: one line each way, where Codex recorded the
/// switch; the turns' own records of the same mode add none.
#[test]
fn plan_mode_in_and_out_are_one_line_each() {
    let (recs, _) = conversation();
    let f = read(&recs);
    assert_eq!(
        shown(&f),
        [
            "user_message:first question",
            "assistant_message:first answer",
            "effort:low→medium",
            "mode:default→plan",
            "user_message:second question",
            "assistant_message:the plan",
            "effort:medium→low",
            "mode:plan→default",
            "user_message:Implement the plan.",
            "assistant_message:done",
        ]
    );
    assert_eq!(mode(&f).as_deref(), Some("default"));
}
