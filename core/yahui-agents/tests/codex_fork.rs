//! Codex forks (`/fork`, observed on 0.177.3 in test sessions, with and
//! without the background server; the same record shape both ways). The
//! fork's rollout holds no copy of its parent's history, before or after
//! its first message: its `session_meta` names it (`forked_from_id`,
//! `forked_from_ordinal_exclusive`, and `history_base`: the parent thread,
//! `end_ordinal_exclusive` and `end_byte_offset`, the parent rollout's
//! length at the fork). The fork's own lines are numbered on from the
//! parent's; the parent, continued later, numbers its new lines from the
//! same point, and they are not the fork's history. A fork of a fork names
//! its parent fork and that fork's length. `codex archive` moves a rollout
//! unchanged into `archived_sessions/`. Keys and nesting as recorded; ids,
//! text, paths and numbers are invented.

use serde_json::{json, Value};
use std::path::PathBuf;
use yahui_agents::follower::{Reread, Update};
use yahui_agents::{codex, read_all, Follower};
use yahui_protocol::agent::*;

const PARENT: &str = "0199d0d0-0000-7000-8000-0000000000a1";
const FORK: &str = "0199d0d0-0000-7000-8000-0000000000a2";
const FORK2: &str = "0199d0d0-0000-7000-8000-0000000000a3";
const GONE: &str = "0199d0d0-0000-7000-8000-0000000000a9";

fn rec(o: u64, t: &str, payload: Value) -> Value {
    json!({"timestamp": format!("2026-01-02T03:{:02}:{:02}.000Z", o / 60, o % 60), "ordinal": o, "type": t, "payload": payload})
}

/// `session_meta`; a fork's names the history it continues: (thread, its
/// records, its rollout's length).
fn meta(o: u64, thread: &str, base: Option<(&str, u64, u64)>) -> Value {
    let mut p = json!({"account_scoped": true, "session_id": thread, "id": thread, "timestamp": format!("2026-01-02T03:{:02}:{:02}.000Z", o / 60, o % 60),
        "cwd": "/Users/example/proj", "runtime_workspace_roots": ["/Users/example/proj"], "originator": "codex-tui", "cli_version": "0.177.3",
        "source": "cli", "thread_source": "user", "model_provider": "provider", "base_instructions": "You are a coding agent.",
        "history_mode": "paginated", "context_window": {"window_id": format!("w-{thread}")}});
    if let Some((from, records, bytes)) = base {
        p["forked_from_id"] = json!(from);
        p["forked_from_ordinal_exclusive"] = json!(records);
        p["history_base"] = json!({"thread_id": from, "end_ordinal_exclusive": records, "end_byte_offset": bytes});
        p["multi_agent_version"] = json!("v2");
    }
    rec(o, "session_meta", p)
}

/// The fork's own first record after its `session_meta`.
fn settings(o: u64, thread: &str) -> Value {
    rec(o, "event_msg", json!({"type": "thread_settings_applied", "thread_id": thread,
        "thread_settings": {"model": "model-a", "model_provider_id": "provider", "approval_policy": "on-request", "reasoning_effort": "low",
            "cwd": "/Users/example/proj"}}))
}

/// One prompt and its answer, from line `o`: seven records.
fn turn(o: u64, thread: &str, n: u32, q: &str, a: &str) -> Vec<Value> {
    let t = format!("0199d0d0-1111-7000-8000-{n:012}");
    let item = |o: u64, it: Value| rec(o, "event_msg", json!({"type": "item_completed", "thread_id": thread, "turn_id": t, "item": it,
        "started_at_ms": 1_767_323_000_000u64, "completed_at_ms": 1_767_323_000_040u64}));
    vec![
        rec(o, "event_msg", json!({"type": "task_started", "turn_id": t, "root_turn_id": t,
            "turn_attribution": {"turn_id": t, "turn_trigger": null, "parent_turn_id": null, "initiating_agent_path": null, "root_turn_id": t},
            "started_at": 1_767_323_000, "model_context_window": 258_400, "collaboration_mode_kind": "default"})),
        rec(o + 1, "turn_context", json!({"turn_id": t, "cwd": "/Users/example/proj", "model": "model-a", "effort": "low", "approval_policy": "on-request",
            "sandbox_policy": {"type": "read-only"}})),
        rec(o + 2, "response_item", json!({"type": "message", "id": format!("msg_u{n}"), "role": "user", "content": [{"type": "input_text", "text": q}]})),
        item(o + 3, json!({"type": "UserMessage", "id": format!("u-{n}"), "client_id": format!("c-{n}"), "content": [{"type": "text", "text": q, "text_elements": []}]})),
        item(o + 4, json!({"type": "AgentMessage", "id": format!("a-{n}"), "content": [{"type": "Text", "text": a}], "phase": "final_answer"})),
        rec(o + 5, "response_item", json!({"type": "message", "id": format!("msg_a{n}"), "role": "assistant", "content": [{"type": "output_text", "text": a}], "phase": "final_answer"})),
        rec(o + 6, "event_msg", json!({"type": "task_complete", "turn_id": t, "root_turn_id": t, "last_agent_message": a,
            "started_at": 1_767_323_000, "completed_at": 1_767_323_001, "duration_ms": 900})),
    ]
}

/// A `CODEX_HOME` with rollouts in their date folder.
struct Home(tempfile::TempDir);

impl Home {
    fn new() -> Self {
        Home(tempfile::tempdir().unwrap())
    }
    fn path(&self, thread: &str) -> PathBuf {
        self.0.path().join(format!("sessions/2026/01/02/rollout-2026-01-02T03-00-00-{thread}.jsonl"))
    }
    /// Appends records to a thread's rollout; its length after them.
    fn add(&self, thread: &str, recs: &[Value]) -> u64 {
        use std::io::Write;
        let p = self.path(thread);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        let mut f = std::fs::OpenOptions::new().create(true).append(true).open(&p).unwrap();
        f.write_all(recs.iter().map(|v| format!("{v}\n")).collect::<String>().as_bytes()).unwrap();
        std::fs::metadata(&p).unwrap().len()
    }
    fn read(&self, thread: &str) -> Follower {
        let f = read_all(&self.path(thread), codex::factory).unwrap();
        assert!(f.stats().unsupported.is_empty() && f.stats().malformed == 0 && f.stats().balanced(), "{:?}", f.stats());
        f
    }
}

/// The parent: two turns, lines 0..15.
fn parent(h: &Home) -> u64 {
    let mut r = vec![meta(0, PARENT, None)];
    r.extend(turn(1, PARENT, 1, "first question", "first answer"));
    r.extend(turn(8, PARENT, 2, "second question", "second answer"));
    h.add(PARENT, &r)
}

/// Each item in order: its kind and, for messages, the text; a boundary's
/// reason; a gap's facts.
fn shown(f: &Follower) -> Vec<String> {
    f.projection()
        .items_in_order()
        .into_iter()
        .map(|it| match &it.body {
            ItemBody::UserMessage(_) | ItemBody::AssistantMessage(_) => {
                let v = serde_json::to_value(&it.body).unwrap();
                format!("{}:{}", it.kind(), v.pointer("/blocks/0/body/text").and_then(Value::as_str).unwrap_or("?"))
            }
            ItemBody::Boundary(b) => format!("boundary:{}", b.reason.as_str()),
            ItemBody::Gap(g) => format!("gap:{}:{:?}:{:?}:{:?}", g.reason.as_str(), g.records, g.bytes, g.retryable),
            _ => it.kind().to_owned(),
        })
        .collect()
}

fn s(v: &[&str]) -> Vec<String> {
    v.iter().map(|x| x.to_string()).collect()
}

const PARENT_TURNS: [&str; 4] = ["user_message:first question", "assistant_message:first answer", "user_message:second question", "assistant_message:second answer"];

/// Right after `/fork`: the fork's rollout has its `session_meta` and its
/// settings only. Its conversation shows the parent's two turns, then the
/// fork point; it started at the fork.
#[test]
fn a_fork_before_its_first_message_shows_its_parents_turns() {
    let h = Home::new();
    let len = parent(&h);
    h.add(FORK, &[meta(15, FORK, Some((PARENT, 15, len))), settings(16, FORK)]);
    let f = h.read(FORK);
    assert_eq!(shown(&f), s(&[&PARENT_TURNS[..], &["boundary:forked"]].concat()));
    let p = f.projection();
    let turns: Vec<_> = p.turns_in_order().into_iter().map(|t| (t.id.as_str().to_owned(), t.state.clone())).collect();
    assert_eq!(turns.len(), 2, "{turns:?}");
    assert!(turns.iter().all(|(_, s)| *s == TurnState::Ended), "{turns:?}");
    assert_eq!(p.info().started_at.as_deref(), Some("2026-01-02T03:00:15.000Z"));
    // The fork point belongs to no turn of the parent's.
    let b = p.items_in_order().into_iter().find(|i| i.kind() == "boundary").unwrap();
    assert_eq!((b.turn_id.clone(), b.created_at.as_deref()), (None, Some("2026-01-02T03:00:15.000Z")));
}

/// After the fork's first message: the parent's turns, the fork point,
/// then the fork's own turn. The inherited items are the parent's own: the
/// same ids and positions as in the parent's conversation; the fork's
/// own come after every one of them.
#[test]
fn a_fork_after_its_first_message_shows_the_parents_turns_then_its_own() {
    let h = Home::new();
    let len = parent(&h);
    let mut r = vec![meta(15, FORK, Some((PARENT, 15, len))), settings(16, FORK)];
    r.extend(turn(17, FORK, 3, "fork question", "fork answer"));
    h.add(FORK, &r);
    let f = h.read(FORK);
    assert_eq!(shown(&f), s(&[&PARENT_TURNS[..], &["boundary:forked", "user_message:fork question", "assistant_message:fork answer"]].concat()));
    let p = f.projection();
    assert_eq!(p.turns_in_order().len(), 3);
    let own = p.items_in_order().into_iter().find(|i| shown_one(i) == "user_message:fork question").unwrap();
    assert_eq!(own.turn_id.as_ref().map(|t| t.as_str()), Some("turn:0199d0d0-1111-7000-8000-000000000003"));

    let alone = h.read(PARENT);
    let mine: Vec<_> = alone.projection().items_in_order().into_iter().map(|i| (i.id.clone(), i.position.clone())).collect();
    let inherited: Vec<_> = p.items_in_order().into_iter().take(mine.len()).map(|i| (i.id.clone(), i.position.clone())).collect();
    assert_eq!(inherited, mine);
}

fn shown_one(it: &Item) -> String {
    let v = serde_json::to_value(&it.body).unwrap();
    format!("{}:{}", it.kind(), v.pointer("/blocks/0/body/text").and_then(Value::as_str).unwrap_or("?"))
}

/// The parent goes on after the fork (its lines numbered from the fork
/// point again): its later turn is in its own conversation, never in the
/// fork's, read whole or followed while both grow.
#[test]
fn the_parents_later_turns_do_not_appear_in_the_fork() {
    let h = Home::new();
    let len = parent(&h);
    h.add(FORK, &[meta(15, FORK, Some((PARENT, 15, len))), settings(16, FORK)]);
    let mut live = Follower::new(h.path(FORK), codex::factory);
    assert!(matches!(live.poll().unwrap(), Update::Changes(_)));
    let mut later = vec![settings(15, PARENT)];
    later.extend(turn(16, PARENT, 4, "parent goes on", "parent answer"));
    h.add(PARENT, &later);
    assert!(matches!(live.poll().unwrap(), Update::Nothing));
    h.add(FORK, &turn(17, FORK, 3, "fork question", "fork answer"));
    let Update::Changes(c) = live.poll().unwrap() else { panic!("the fork's own turn") };
    assert!(c.items.iter().all(|i| i.turn_id.as_ref().map(|t| t.as_str()) == Some("turn:0199d0d0-1111-7000-8000-000000000003")), "{:?}", c.items);
    let whole = h.read(FORK);
    assert_eq!(shown(&whole), s(&[&PARENT_TURNS[..], &["boundary:forked", "user_message:fork question", "assistant_message:fork answer"]].concat()));
    assert_eq!(shown(&live), shown(&whole));
    assert_eq!(
        shown(&h.read(PARENT)),
        s(&[&PARENT_TURNS[..], &["user_message:parent goes on", "assistant_message:parent answer"]].concat())
    );
}

/// A fork of a fork names its parent fork and that fork's length; the
/// parent fork names the first parent. Both histories, in order, each fork
/// point marked.
#[test]
fn a_fork_of_a_fork_shows_both_histories_in_order() {
    let h = Home::new();
    let len = parent(&h);
    let mut r = vec![meta(15, FORK, Some((PARENT, 15, len))), settings(16, FORK)];
    r.extend(turn(17, FORK, 3, "fork question", "fork answer"));
    let len1 = h.add(FORK, &r);
    let mut r2 = vec![meta(24, FORK2, Some((FORK, 24, len1))), settings(25, FORK2)];
    r2.extend(turn(26, FORK2, 5, "second fork question", "second fork answer"));
    h.add(FORK2, &r2);
    let f = h.read(FORK2);
    assert_eq!(
        shown(&f),
        s(&[
            &PARENT_TURNS[..],
            &["boundary:forked", "user_message:fork question", "assistant_message:fork answer"],
            &["boundary:forked", "user_message:second fork question", "assistant_message:second fork answer"],
        ]
        .concat())
    );
    assert_eq!(f.projection().info().started_at.as_deref(), Some("2026-01-02T03:00:24.000Z"));
}

/// A parent whose rollout is not found (deleted): its history is a gap of
/// the records the fork names, which reading again will not bring back,
/// then the fork point and the fork's own turn. Nothing is made up.
#[test]
fn a_missing_parent_is_a_gap_not_history() {
    let h = Home::new();
    let mut r = vec![meta(15, FORK, Some((GONE, 15, 40_000))), settings(16, FORK)];
    r.extend(turn(17, FORK, 3, "fork question", "fork answer"));
    h.add(FORK, &r);
    let f = h.read(FORK);
    assert_eq!(shown(&f), s(&["gap:missing:Some(15):None:Some(false)", "boundary:forked", "user_message:fork question", "assistant_message:fork answer"]));
    assert_eq!(f.projection().turns_in_order().len(), 1);
}

/// A parent shorter than the fork point (its rollout rewritten since):
/// what is there up to the last whole line, then a gap of the rest.
#[test]
fn a_parent_shorter_than_the_fork_point_ends_in_a_gap() {
    let h = Home::new();
    let len = parent(&h);
    h.add(FORK, &[meta(15, FORK, Some((PARENT, 15, len + 500))), settings(16, FORK)]);
    let f = h.read(FORK);
    assert_eq!(shown(&f), s(&[&PARENT_TURNS[..], &["gap:missing:None:Some(500):Some(false)", "boundary:forked"]].concat()));
}

/// An archived parent (`archived_sessions/`, no date folders) is read; so
/// is an archived fork's parent.
#[test]
fn an_archived_parent_is_read() {
    let h = Home::new();
    let len = parent(&h);
    let archived = h.0.path().join("archived_sessions");
    std::fs::create_dir_all(&archived).unwrap();
    std::fs::rename(h.path(PARENT), archived.join(format!("rollout-2026-01-02T03-00-00-{PARENT}.jsonl"))).unwrap();
    h.add(FORK, &[meta(15, FORK, Some((PARENT, 15, len))), settings(16, FORK)]);
    let want = s(&[&PARENT_TURNS[..], &["boundary:forked"]].concat());
    assert_eq!(shown(&h.read(FORK)), want);
    let moved = archived.join(format!("rollout-2026-01-02T03-00-00-{FORK}.jsonl"));
    std::fs::rename(h.path(FORK), &moved).unwrap();
    assert_eq!(shown(&read_all(&moved, codex::factory).unwrap()), want);
}

/// A large body in the parent's history and one of the fork's own are
/// read from their own rollouts.
#[test]
fn bodies_by_reference_are_read_from_their_own_rollout() {
    let h = Home::new();
    let big = |c: char| c.to_string().repeat(40 * 1024);
    let mut r = vec![meta(0, PARENT, None)];
    r.extend(turn(1, PARENT, 1, &big('p'), "first answer"));
    let len = h.add(PARENT, &r);
    let mut r = vec![meta(8, FORK, Some((PARENT, 8, len))), settings(9, FORK)];
    r.extend(turn(10, FORK, 3, &big('f'), "fork answer"));
    h.add(FORK, &r);
    let mut f = h.read(FORK);
    let refs: Vec<ContentRef> = f
        .projection()
        .items_in_order()
        .into_iter()
        .filter(|i| i.kind() == "user_message")
        .map(|i| serde_json::from_value(serde_json::to_value(&i.body).unwrap().pointer("/blocks/0/body/content").cloned().unwrap()).unwrap())
        .collect();
    assert_eq!(refs.len(), 2);
    for (r, c) in refs.iter().zip(['p', 'f']) {
        let (bytes, size) = f.read_content(r.id.as_str(), &r.version, 0, 16).unwrap();
        assert_eq!((bytes, size), (c.to_string().repeat(16).into_bytes(), 40 * 1024));
    }
}

/// A parent that cannot be read is a gap that reading again can help;
/// once it reads, Retry recovers the history.
#[test]
fn an_unreadable_parent_is_a_gap_retry_can_recover() {
    use std::os::unix::fs::PermissionsExt;
    let h = Home::new();
    let len = parent(&h);
    h.add(FORK, &[meta(15, FORK, Some((PARENT, 15, len))), settings(16, FORK)]);
    std::fs::set_permissions(h.path(PARENT), std::fs::Permissions::from_mode(0o000)).unwrap();
    if std::fs::File::open(h.path(PARENT)).is_ok() {
        return; // running as a user that reads it anyway
    }
    let mut f = h.read(FORK);
    let gap = format!("gap:unreadable:None:Some({len}):Some(true)");
    assert_eq!(shown(&f), s(&[&gap, "boundary:forked"]));
    let id = f.projection().items_in_order()[0].id.clone();
    assert_eq!(f.reread(&id).unwrap(), Reread::StillUnreadable);
    std::fs::set_permissions(h.path(PARENT), std::fs::Permissions::from_mode(0o644)).unwrap();
    assert_eq!(f.reread(&id).unwrap(), Reread::Recovered);
    assert_eq!(shown(&f), s(&[&PARENT_TURNS[..], &["boundary:forked"]].concat()));
}

/// A sub-agent's rollout begins with its parent's context, which is never
/// shown (`subagent_history_start_ordinal`): a history base there is not
/// read and marks no fork point.
#[test]
fn a_sub_agents_history_base_is_not_read() {
    let h = Home::new();
    let len = parent(&h);
    let mut m = meta(15, FORK, Some((PARENT, 15, len)));
    m["payload"]["subagent_history_start_ordinal"] = json!(15);
    m["payload"]["thread_source"] = json!("subagent");
    let mut r = vec![m, settings(16, FORK)];
    r.extend(turn(17, FORK, 3, "task", "done"));
    h.add(FORK, &r);
    assert_eq!(shown(&h.read(FORK)), s(&["user_message:task", "assistant_message:done"]));
}
