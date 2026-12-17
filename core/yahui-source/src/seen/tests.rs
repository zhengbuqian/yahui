use super::*;
use crate::mutes::tests::{submitted, Machine};
use crate::records::Records;
use serde_json::json;
use yahui_protocol::command::{ManagementCommand, TerminalRef};

fn mark(r: &str, t: &str, epoch: &str) -> Mark {
    Mark { runtime_id: RuntimeId::from(r), terminal_id: TerminalId::from(t), epoch: epoch.into() }
}

#[test]
fn pruning_keeps_a_mark_only_while_its_terminal_is_done() {
    let mut s = Seen::default();
    for m in [mark("rt-1", "t-done", "e1"), mark("rt-1", "t-idle", "e1"), mark("rt-1", "t-gone", "e1"), mark("rt-1", "t-old", "e0"), mark("rt-2", "t-1", "e1"), mark("rt-gone", "t-1", "e1")] {
        assert!(s.apply(&m));
    }
    assert!(!s.apply(&mark("rt-1", "t-done", "e1")), "again: nothing changes");
    let rts = HashMap::from([
        ("rt-1", Listed { epoch: "e1", live: Some(HashMap::from([("t-done", true), ("t-idle", false), ("t-old", true)])) }),
        // Stale: keeps everything.
        ("rt-2", Listed { epoch: "e1", live: None }),
    ]);
    assert!(!s.prune(None), "nothing before the runtimes are listed");
    assert!(s.prune(Some(&rts)));
    assert_eq!(s.terminals, vec![mark("rt-1", "t-done", "e1"), mark("rt-2", "t-1", "e1")]);
}

#[test]
fn a_marked_done_is_published_idle_with_its_source_and_time() {
    let mut s = Seen::default();
    s.apply(&mark("rt-1", "t-1", "e1"));
    let term = |state: &str| {
        let mut t: Terminal = serde_json::from_value(json!({
            "id": "t-1", "runtime_id": "rt-1", "lifecycle": "live", "revision": "1",
            "parent_terminal_id": null, "cwd": null, "title": null, "agent": null, "active_conversation_id": null,
            "chat_binding": {"state": "unavailable", "revision": "0", "reason": "no_agent"},
            "write_gate": "free", "transcript_state": "unsupported", "capabilities": [],
            "status": {"state": state, "source": "program_reported", "observed_at": "2026-01-01T00:00:00Z"}
        }))
        .unwrap();
        s.decorate(&mut t, "e1");
        t
    };
    let t = term("done");
    let st = t.status.unwrap();
    assert_eq!((st.state.as_str(), st.observed_at.as_str()), ("idle", "2026-01-01T00:00:00Z"));
    assert_eq!(term("working").status.unwrap().state, "working");
    let mut other = term("done");
    other.status.as_mut().unwrap().state = "done".into();
    s.decorate(&mut other, "e2");
    assert_eq!(other.status.unwrap().state, "done", "another epoch's mark does not apply");
}

#[test]
fn the_store_keeps_marks_across_a_reopen() {
    let tmp = tempfile::tempdir().unwrap();
    let path = tmp.path().join(FILE_NAME);
    let s = SeenStore::open(Some(path.clone()));
    assert!(s.set(&mark("rt-1", "t-1", "e1")).unwrap());
    assert_eq!(SeenStore::open(Some(path)).records(), s.records());
    assert_eq!(s.records().len(), 1);
}

// ---------------------------------------------------------------------------
// A source over the fake backend

fn state_of(m: &Machine, native: &str) -> String {
    m.published().terminal(m.term(native).as_str()).unwrap().status.as_ref().map(|s| s.state.clone()).unwrap_or_default()
}

/// Sets a fake terminal's fields; the source reads the runtime again (a
/// control re-lists the runtimes only: the session's own change event is
/// not delivered in these tests).
async fn set_terminal(m: &Machine, fields: serde_json::Value) {
    m.control("fake.set_terminal", fields).await;
    m.engine.reread("main").await;
}

async fn set_status(m: &Machine, native: &str, state: &str) {
    set_terminal(m, json!({"session": "main", "terminal_id": native, "status": state})).await;
}

async fn seen(m: &mut Machine, native: &str) {
    let terminal_id = m.term(native);
    submitted(&m.submit(ManagementCommand::TerminalSeen(TerminalRef { terminal_id })).await);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn every_runtime_lists_terminal_seen() {
    let state = tempfile::tempdir().unwrap();
    let m = Machine::open(state.path()).await;
    for r in &m.engine.snapshot().runtimes {
        assert!(r.capabilities.iter().any(|c| c == SEEN_CAPABILITY), "{}: {:?}", r.session_name, r.capabilities);
    }
}

/// A terminal with an agent the source has not bound and one without any
/// agent: a seen `done` is published `idle` while the backend still says
/// `done`, and the next `done` is unseen again.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_seen_done_is_idle_until_the_terminal_works_again() {
    let state = tempfile::tempdir().unwrap();
    let mut m = Machine::open(state.path()).await;
    set_terminal(&m, json!({"session": "main", "terminal_id": "term-1", "agent": "claude"})).await;
    for t in ["term-1", "term-2"] {
        set_status(&m, t, "done").await;
        assert_eq!(state_of(&m, t), "done");
    }
    let w = m.watch().await;
    seen(&mut m, "term-1").await;
    let ev = m.wire.event(&w).await;
    let up = &ev["params"]["data"]["upserts"]["terminals"];
    assert_eq!(up.as_array().map(Vec::len), Some(1), "{ev}");
    assert_eq!(up[0]["status"]["state"], "idle", "{ev}");
    assert_eq!(state_of(&m, "term-1"), "idle");
    assert_eq!(state_of(&m, "term-2"), "done", "the other terminal is not seen");
    seen(&mut m, "term-2").await;
    assert_eq!(m.wire.event(&w).await["params"]["data"]["upserts"]["terminals"][0]["status"]["state"], "idle");
    assert_eq!(state_of(&m, "term-2"), "idle");
    // Seen again: a success and no patch.
    seen(&mut m, "term-2").await;
    m.wire.quiet(&w).await;

    // The backend still says done: still idle after a re-read.
    m.engine.reread("main").await;
    assert_eq!(state_of(&m, "term-1"), "idle");
    // It works, then finishes again: done again.
    set_status(&m, "term-1", "working").await;
    assert_eq!(state_of(&m, "term-1"), "working");
    assert!(!m.source.seen.records().has(m.runtime("main").0.as_str(), m.term("term-1").as_str(), &m.runtime("main").1));
    set_status(&m, "term-1", "done").await;
    assert_eq!(state_of(&m, "term-1"), "done");
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn seen_on_a_terminal_that_is_not_done_changes_nothing() {
    let state = tempfile::tempdir().unwrap();
    let mut m = Machine::open(state.path()).await;
    set_status(&m, "term-1", "working").await;
    let w = m.watch().await;
    seen(&mut m, "term-1").await;
    seen(&mut m, "term-3").await;
    m.wire.quiet(&w).await;
    assert!(m.source.seen.records().terminals.is_empty());
    // Done later: unseen.
    set_status(&m, "term-1", "done").await;
    assert_eq!(state_of(&m, "term-1"), "done");
    assert!(!state.path().join(FILE_NAME).exists());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn seen_marks_survive_a_source_restart() {
    let state = tempfile::tempdir().unwrap();
    let fb = {
        let mut m = Machine::open(state.path()).await;
        set_status(&m, "term-1", "done").await;
        seen(&mut m, "term-1").await;
        assert_eq!(state_of(&m, "term-1"), "idle");
        m.fb.clone()
    };
    // A new source over the backend, which still reports the terminal done:
    // idle from its first catalog on.
    let m = Machine::open_with(state.path(), fb).await;
    assert_eq!(state_of(&m, "term-1"), "idle");
    // A backend that no longer reports it done (here: a new one) drops the
    // mark at the next listing; its next done is unseen.
    let mut fresh = Machine::open(state.path()).await;
    assert_eq!(state_of(&fresh, "term-1"), "");
    set_status(&fresh, "term-1", "done").await;
    assert_eq!(state_of(&fresh, "term-1"), "done");
    seen(&mut fresh, "term-1").await;
    assert_eq!(state_of(&fresh, "term-1"), "idle");
}

/// A runtime that keeps "seen" itself (as herdr-core's label) records it
/// there; the source keeps no mark of its own.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_runtime_that_keeps_seen_itself_records_it_and_the_source_does_not() {
    let state = tempfile::tempdir().unwrap();
    let mut m = Machine::open(state.path()).await;
    m.fb.set_owns_seen("main", true);
    set_status(&m, "term-1", "done").await;
    seen(&mut m, "term-1").await;
    assert_eq!(state_of(&m, "term-1"), "idle");
    let world = m.fb.world();
    let t = world.sessions["main"].terminals.iter().find(|t| t.id == "term-1").unwrap();
    assert_eq!(t.status.as_ref().unwrap().state, "idle", "the runtime's own state");
    assert!(m.source.seen.records().terminals.is_empty(), "no mark of the source's");
}
