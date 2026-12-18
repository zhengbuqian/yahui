//! A Claude Code sub-agent hands its report to its caller (2.1.352).
//!
//! Every record here is CONSTRUCTED with invented text and ids, in the
//! shapes measured on a test session (structure only, no content). In the
//! sub-agent's own file (`<session>/subagents/agent-<id>.jsonl`) the last
//! assistant record calls `SubagentHandback` with `{message}`, the whole
//! report; its result is `{"success":true,"message":"Report delivered to
//! your caller."}` with `toolEndsTurn`. The parent's `Agent` result is
//! only `async_launched`. The parent gets the report as a meta `user`
//! record with `origin {kind: "peer", from: <agent id>, body: <Claude Code's
//! frame around the report>, handback: true, handbackReportText: <the
//! report>, …}`; a later task notification says the report is not repeated.

use serde_json::{json, Value};
use yahui_agents::{claude, read_all, Follower};
use yahui_protocol::agent::*;

const AT: &str = "2026-01-01T00:00:00.000Z";
const REPORT: &str = "Invented report: the parser handles every case.\nTwo tests added.";

fn lines(vals: &[Value]) -> String {
    vals.iter().map(|v| format!("{v}\n")).collect()
}

fn cc(uuid: &str, parent: Option<&str>, extra: Value) -> Value {
    let mut v = json!({"uuid": uuid, "parentUuid": parent, "isSidechain": false, "sessionId": "s1",
        "timestamp": AT, "cwd": "/Users/example/w", "version": "2.1.0", "userType": "external"});
    for (k, x) in extra.as_object().unwrap() {
        v[k] = x.clone();
    }
    v
}

fn read(name: &str, recs: &[Value]) -> (tempfile::TempDir, Follower) {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join(name);
    std::fs::write(&path, lines(recs)).unwrap();
    let f = read_all(&path, claude::factory).unwrap();
    (dir, f)
}

fn peers(f: &Follower) -> Vec<PeerMessage> {
    f.projection()
        .items_in_order()
        .iter()
        .filter_map(|i| match &i.body {
            ItemBody::PeerMessage(m) => Some(m.clone()),
            _ => None,
        })
        .collect()
}

fn tool_names(f: &Follower) -> Vec<String> {
    f.projection()
        .items_in_order()
        .iter()
        .filter_map(|i| match &i.body {
            ItemBody::ToolCall(t) => Some(t.name.clone()),
            _ => None,
        })
        .collect()
}

fn text(m: &PeerMessage) -> Option<&str> {
    m.body.as_ref().and_then(|b| b.text.as_deref())
}

/// The sub-agent's own file: its prompt, then the handback call and its
/// result (`result`: the `tool_result` block and `toolUseResult`).
fn child(result: Value, tur: Value) -> Vec<Value> {
    let side = |mut v: Value| {
        v["isSidechain"] = json!(true);
        v["agentId"] = json!("ag-1");
        v
    };
    vec![
        side(cc("c1", None, json!({"type": "user", "message": {"role": "user", "content": "Survey the parser."}}))),
        side(cc("c2", Some("c1"), json!({"type": "assistant", "message": {"id": "m1", "model": "x", "role": "assistant", "stop_reason": "tool_use",
            "content": [{"type": "tool_use", "id": "toolu_hb", "name": "SubagentHandback", "input": {"message": REPORT}}]}}))),
        side(cc("c3", Some("c2"), json!({"type": "user", "toolEndsTurn": true, "message": {"role": "user", "content": [result]}, "toolUseResult": tur}))),
    ]
}

fn delivered() -> (Value, Value) {
    (
        json!({"type": "tool_result", "tool_use_id": "toolu_hb", "content": [{"type": "text", "text": "{\"success\":true,\"message\":\"Report delivered to your caller.\"}"}]}),
        json!({"success": true, "message": "Report delivered to your caller."}),
    )
}

#[test]
fn a_subagents_handback_is_its_message_to_its_caller_not_a_tool_row() {
    let (result, tur) = delivered();
    let (_dir, f) = read("agent-ag-1.jsonl", &child(result, tur));
    assert!(f.stats().balanced(), "{:?}", f.stats());
    assert!(f.stats().unsupported.is_empty(), "{:?}", f.stats().unsupported);
    assert!(tool_names(&f).is_empty(), "{:?}", tool_names(&f));
    let m = peers(&f);
    assert_eq!(m.len(), 1, "{m:?}");
    assert_eq!(text(&m[0]), Some(REPORT));
    assert_eq!((m[0].state.clone(), m[0].message_type.as_deref()), (PeerState::Delivered, Some("handback")));
}

/// Inferred (no failed handback was observed): a result that says the
/// report was not delivered keeps the call, with the report in its input.
#[test]
fn a_handback_that_failed_stays_a_tool_row() {
    let result = json!({"type": "tool_result", "tool_use_id": "toolu_hb", "is_error": true, "content": "Invented error: no caller."});
    let (_dir, f) = read("agent-ag-1.jsonl", &child(result, json!("Invented error: no caller.")));
    assert!(peers(&f).is_empty());
    assert_eq!(tool_names(&f), vec!["SubagentHandback".to_owned()]);
}

/// The parent: a background `Agent` launch, then the report's queue entry,
/// the task notification's queue entry, the report delivered, and the
/// notification that says the report is not repeated.
fn parent() -> Vec<Value> {
    let frame = format!(
        "<agent-message from=\"ag-1\">\n[Subagent hand-back] The text below is the final report. The report follows:\n{}\n</agent-message>",
        REPORT.lines().map(|l| format!("  {l}")).collect::<Vec<_>>().join("\n")
    );
    let notification = "<task-notification><task-id>ag-1</task-id><tool-use-id>toolu_agent</tool-use-id><output-file>/tmp/example/ag-1.output</output-file><status>completed</status><summary>Agent \"Survey the parser\" finished</summary><note>Invented note.</note><result>This agent's report was delivered to you as a message from \"ag-1\" (its SubagentHandback call). Read it there; it is not repeated here.</result><usage>total_tokens: 900</usage></task-notification>";
    let queue = |content: &str| json!({"type": "queue-operation", "operation": "enqueue", "timestamp": AT, "sessionId": "s1", "content": content});
    vec![
        cc("u1", None, json!({"type": "user", "origin": {"kind": "human"}, "message": {"role": "user", "content": "survey the parser"}})),
        cc("a1", Some("u1"), json!({"type": "assistant", "message": {"id": "m1", "model": "x", "role": "assistant", "stop_reason": "tool_use",
            "content": [{"type": "tool_use", "id": "toolu_agent", "name": "Agent", "input": {"description": "Survey the parser", "subagent_type": "general-purpose", "prompt": "look"}}]}})),
        cc("r1", Some("a1"), json!({"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_agent", "content": [{"type": "text", "text": "Async agent launched successfully. agentId: ag-1"}]}]},
            "toolUseResult": {"isAsync": true, "status": "async_launched", "agentId": "ag-1", "description": "Survey the parser", "resolvedModel": "x", "prompt": "look", "outputFile": "/tmp/example/ag-1.output", "canReadOutputFile": true, "canContinueAgent": true}})),
        cc("a2", Some("r1"), json!({"type": "assistant", "message": {"id": "m2", "model": "x", "role": "assistant", "stop_reason": "end_turn", "content": [{"type": "text", "text": "It runs."}]}})),
        cc("d1", Some("a2"), json!({"type": "system", "subtype": "turn_duration", "durationMs": 3000})),
        queue(&frame),
        queue(notification),
        cc("p1", Some("d1"), json!({"type": "user", "isMeta": true, "message": {"role": "user", "content": format!("Another Claude session sent a message:\n{frame}\n\nInvented explanation.")},
            "origin": {"kind": "peer", "from": "ag-1", "senderTaskId": "ag-1", "body": frame, "handback": true, "handbackReportText": REPORT, "name": "general-purpose", "handbackToolUseId": "toolu_hb"}})),
        cc("n1", Some("p1"), json!({"type": "user", "isMeta": true, "queueTranscriptOnly": true, "message": {"role": "user", "content": notification},
            "origin": {"kind": "task-notification", "producer": "session-task", "runId": "run-1"}})),
    ]
}

#[test]
fn the_parent_shows_the_report_itself_once_from_its_subagent() {
    let (_dir, f) = read("s1.jsonl", &parent());
    assert!(f.stats().balanced(), "{:?}", f.stats());
    let m = peers(&f);
    assert_eq!(m.len(), 1, "{m:?}");
    assert_eq!(text(&m[0]), Some(REPORT));
    assert_eq!(m[0].from.as_deref(), Some("general-purpose"));
    assert_eq!(m[0].message_type.as_deref(), Some("handback"));
    assert_eq!(m[0].task_id.as_ref().map(|t| t.as_str()), Some("toolu_agent"));
    // The report is in no other item, nor in the task; nothing is held.
    let first = REPORT.lines().next().unwrap();
    let with_report = f.projection().items_in_order().iter().filter(|i| serde_json::to_string(&i.body).unwrap().contains(first)).count();
    assert_eq!(with_report, 1);
    assert!(!serde_json::to_string(&f.projection().facts().tasks).unwrap().contains(first));
    assert!(f.projection().facts().queue.is_empty());
    let task = f.projection().facts().tasks.get("toolu_agent").unwrap();
    assert_eq!(task.state, TaskState::Completed);
}

/// A peer message with no `handback` (older versions, or another
/// session's message) keeps `origin.body`.
#[test]
fn a_peer_message_without_handback_keeps_its_body() {
    let mut recs = parent();
    recs[7]["origin"] = json!({"kind": "peer", "from": "worker", "name": "worker", "body": "Invented note."});
    let (_dir, f) = read("s1.jsonl", &recs);
    let m = peers(&f);
    assert_eq!((text(&m[0]), m[0].message_type.as_deref(), m[0].task_id.as_ref()), (Some("Invented note."), None, None));
}
