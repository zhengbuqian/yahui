//! Codex's app server read as a second client (03.03 §2.1): the wire of
//! the calls Yahui may make, the notifications it reads, the shape guard,
//! the version gate and the binding evidence decisions.
//! CONSTRUCTED: hand-written frames in the shape Codex 0.177 sends (its
//! generated schema and observed traffic), with made-up ids, paths and
//! text; nothing is copied from a session.

use serde_json::{json, Value};
use std::collections::BTreeSet;
use std::path::{Path, PathBuf};
use yahui_agents::codex_server::{self, OPT_OUT, SERVER};
use yahui_agents::server::*;

const MAIN: &str = "019b2a3c-4d5e-7a00-8000-000000000001";
const TITLE: &str = "019b2a3c-5000-7a00-8000-000000000002";
const FORKED: &str = "019b2a3c-6000-7a00-8000-000000000003";
const CHILD: &str = "019b2a3c-7000-7a00-8000-000000000004";

fn lines(name: &str) -> Vec<String> {
    let p = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/codex-server").join(name);
    std::fs::read_to_string(p).unwrap().lines().map(str::to_owned).collect()
}

fn event(line: &str) -> (Event, Option<i64>) {
    match (SERVER.parse)(line).unwrap() {
        Incoming::Event { event, at_ms } => (event, at_ms),
        other => panic!("not an event: {other:?}"),
    }
}

fn status(thread: &str, s: Status) -> Event {
    Event::Status { thread_id: thread.into(), status: s }
}

#[test]
fn every_frame_reads_as_its_fact() {
    let f = lines("frames.jsonl");
    // The initialize result: originator, version and home from the
    // server's own words.
    let Incoming::Response { id: 1, result: Ok(r) } = (SERVER.parse)(&f[0]).unwrap() else { panic!() };
    let hello = (SERVER.hello)(&r).unwrap();
    assert_eq!(hello, Hello { originator: "codex-tui".into(), version: "0.177.3".into(), home: PathBuf::from("/Users/example/.codex") });
    assert!(!SERVER.first(&hello));
    assert!((SERVER.known_version)(&hello.version));

    // A blank main thread (unknown fields are ignored), the title thread,
    // a fork, a sub-agent's thread.
    let (Event::Started(t), Some(at)) = event(&f[1]) else { panic!() };
    assert_eq!((t.id.as_str(), t.cwd.as_path(), t.main(), t.status, at), (MAIN, Path::new("/Users/example/project"), true, Status::Idle, 1797000000123));
    assert_eq!(Switch::of_start(&t), Some(Switch::New { thread_id: MAIN.into(), cwd: "/Users/example/project".into() }));
    let (Event::Started(t), _) = event(&f[2]) else { panic!() };
    assert!(t.ephemeral && !t.main() && Switch::of_start(&t).is_none());
    let (Event::Started(t), _) = event(&f[3]) else { panic!() };
    assert_eq!(Switch::of_start(&t), Some(Switch::Fork { thread_id: FORKED.into(), from: MAIN.into() }));
    let (Event::Started(t), _) = event(&f[4]) else { panic!() };
    assert_eq!((t.id.as_str(), t.parent.as_deref(), t.main(), Switch::of_start(&t)), (CHILD, Some(MAIN), false, None));

    // Run states and the status word each stands for.
    let want = [
        (Status::Active { waiting: false }, Some("working")),
        (Status::Active { waiting: true }, Some("blocked")),
        (Status::Active { waiting: true }, Some("blocked")),
        (Status::Idle, Some("idle")),
        (Status::NotLoaded, None),
        (Status::Error, Some("unknown")),
    ];
    for (line, (s, word)) in f[5..11].iter().zip(want) {
        assert_eq!(event(line).0, status(MAIN, s));
        assert_eq!(s.word(), word);
    }

    assert_eq!(event(&f[11]).0, Event::Name { thread_id: MAIN.into(), name: Some("Count the fruit".into()) });
    assert_eq!(event(&f[12]).0, Event::Name { thread_id: MAIN.into(), name: None });
    // The resume marks: a cleared goal, a goal update without a turn; a
    // goal update of a turn is the goal's own progress.
    assert_eq!(event(&f[13]).0, Event::ResumeMark { thread_id: MAIN.into() });
    assert_eq!(event(&f[14]).0, Event::ResumeMark { thread_id: MAIN.into() });
    assert_eq!(event(&f[15]).0, Event::Other);
    assert_eq!(event(&f[16]).0, Event::Closed { thread_id: TITLE.into() });
    // A request from the server: never answered.
    assert_eq!((SERVER.parse)(&f[17]).unwrap(), Incoming::Request);
    // Errors: an unknown method turns the path off; another is an answer.
    let Incoming::Response { id: 7, result: Err(e) } = (SERVER.parse)(&f[18]).unwrap() else { panic!() };
    assert!(e.unknown_method());
    let Incoming::Response { id: 8, result: Err(e) } = (SERVER.parse)(&f[19]).unwrap() else { panic!() };
    assert!(!e.unknown_method());
    // A deprecation of a method Yahui calls; of something else.
    assert_eq!(event(&f[20]).0, Event::Deprecated);
    assert_eq!(event(&f[21]).0, Event::Other);
    // Notifications not used in this phase.
    assert_eq!(event(&f[22]).0, Event::Other);
    assert_eq!(event(&f[23]).0, Event::Other);
}

/// Every frame whose used fields have another shape is refused (the path
/// turns off), with a fixed reason word.
#[test]
fn a_changed_shape_is_refused() {
    for line in lines("bad-frames.jsonl") {
        let r = (SERVER.parse)(&line);
        assert!(r.is_err(), "accepted: {line}");
        let Shape(word) = r.unwrap_err();
        assert!(word.bytes().all(|b| b.is_ascii_lowercase() || b == b'_'), "{word}");
    }
    // Replies: a missing list, an id that is not text, a user message
    // without its parts.
    let loaded = Call::LoadedThreads { cursor: None };
    assert!((SERVER.reply)(&loaded, &json!({"items": []})).is_err());
    assert!((SERVER.reply)(&loaded, &json!({"data": [1]})).is_err());
    let turn = Call::LastTurn { thread_id: MAIN.into() };
    assert!((SERVER.reply)(&turn, &json!({"data": [{"id": "t", "items": [{"type": "userMessage", "id": "u"}]}]})).is_err());
    assert!((SERVER.reply)(&Call::Thread { thread_id: MAIN.into() }, &json!({"thread": {"id": MAIN}})).is_err());
    // An initialize result without a version in its user agent.
    assert!((SERVER.hello)(&json!({"userAgent": "codex-tui", "codexHome": "/Users/example/.codex"})).is_err());
}

#[test]
fn replies_read_as_their_facts() {
    let loaded = (SERVER.reply)(&Call::LoadedThreads { cursor: None }, &json!({"data": [MAIN, TITLE], "nextCursor": null})).unwrap();
    assert_eq!(loaded, Reply::LoadedThreads { ids: vec![MAIN.into(), TITLE.into()], next: None });
    let read = json!({"thread": {"id": MAIN, "cwd": "/Users/example/project", "ephemeral": false, "name": "Count the fruit", "status": {"type": "active", "activeFlags": []}, "path": "/Users/example/.codex/sessions/x.jsonl", "turns": []}});
    let Reply::Thread(t) = (SERVER.reply)(&Call::Thread { thread_id: MAIN.into() }, &read).unwrap() else { panic!() };
    assert_eq!((t.name.as_deref(), t.status), (Some("Count the fruit"), Status::Active { waiting: false }));
    // The newest turn's user message: its text parts joined (an image part
    // has none).
    let turns = json!({"data": [{"id": "019b2a3c-8000-7a00-8000-0000000000a1", "status": "completed", "items": [
        {"type": "userMessage", "id": "u1", "clientId": null, "content": [{"type": "text", "text": "name two ", "text_elements": []}, {"type": "localImage", "path": "/Users/example/a.png"}, {"type": "text", "text": "fruits"}]},
        {"type": "agentMessage", "id": "msg_1", "text": "Fig and pear."}
    ]}], "nextCursor": null, "backwardsCursor": null});
    let last = (SERVER.reply)(&Call::LastTurn { thread_id: MAIN.into() }, &turns).unwrap();
    assert_eq!(last, Reply::LastTurn(Some("name two fruits".into())));
    assert!(same_text("name two fruits", "  name two fruits\n"));
    assert!(!same_text("name two fruits", "name two"));
    assert!(!same_text("", "  "));
    assert_eq!((SERVER.reply)(&Call::LastTurn { thread_id: MAIN.into() }, &json!({"data": []})).unwrap(), Reply::LastTurn(None));
}

/// The serializer takes only [`Call`]: these three methods and the
/// handshake, nothing else (no write, no setting, no account call), and
/// only the fields listed.
#[test]
fn only_the_allowed_calls_can_be_sent() {
    let all = |c: &Call| match c {
        // Adding a call fails to compile here until it is listed below.
        Call::LoadedThreads { .. } | Call::Thread { .. } | Call::LastTurn { .. } => (),
    };
    let calls = [
        Call::LoadedThreads { cursor: None },
        Call::LoadedThreads { cursor: Some("c1".into()) },
        Call::Thread { thread_id: MAIN.into() },
        Call::LastTurn { thread_id: MAIN.into() },
    ];
    let mut methods = BTreeSet::new();
    for (i, c) in calls.iter().enumerate() {
        all(c);
        let v: Value = serde_json::from_str(&(SERVER.request)(i as u64 + 2, c)).unwrap();
        assert_eq!(v["method"], codex_server::method(c));
        assert_eq!(v["id"], i as u64 + 2);
        assert!(v.get("jsonrpc").is_none());
        methods.insert(v["method"].as_str().unwrap().to_owned());
    }
    let init: Value = serde_json::from_str(&(SERVER.initialize)(1, "0.0.9")).unwrap();
    methods.insert(init["method"].as_str().unwrap().to_owned());
    let done: Value = serde_json::from_str(&(SERVER.initialized)()).unwrap();
    assert!(done.get("id").is_none());
    methods.insert(done["method"].as_str().unwrap().to_owned());
    let want: BTreeSet<String> = ["initialize", "initialized", "thread/loaded/list", "thread/read", "thread/turns/list"].map(String::from).into();
    assert_eq!(methods, want);
    // The exact requests.
    let req = |c: &Call| serde_json::from_str::<Value>(&(SERVER.request)(9, c)).unwrap();
    assert_eq!(req(&calls[0]), json!({"id": 9, "method": "thread/loaded/list", "params": {}}));
    assert_eq!(req(&calls[1]), json!({"id": 9, "method": "thread/loaded/list", "params": {"cursor": "c1"}}));
    assert_eq!(req(&calls[2]), json!({"id": 9, "method": "thread/read", "params": {"threadId": MAIN, "includeTurns": false}}));
    assert_eq!(req(&calls[3]), json!({"id": 9, "method": "thread/turns/list", "params": {"threadId": MAIN, "limit": 1, "sortDirection": "desc"}}));
    // The handshake: the client name, no experimental surface, the opt-out
    // list (the host name notification first).
    assert_eq!(init["params"]["clientInfo"], json!({"name": "yahui", "title": "Yahui", "version": "0.0.9"}));
    assert_eq!(init["params"]["capabilities"].as_object().unwrap().keys().collect::<Vec<_>>(), ["optOutNotificationMethods"]);
    assert_eq!(init["params"]["capabilities"]["optOutNotificationMethods"], json!(OPT_OUT));
    assert_eq!(OPT_OUT[0], "remoteControl/status/changed");
}

#[test]
fn never_first_and_the_version_gate() {
    let hello = |ua: &str| (SERVER.hello)(&json!({"userAgent": ua, "codexHome": "/Users/example/.codex"})).unwrap();
    // Yahui initialized first after the server started: its name is the
    // originator.
    assert!(SERVER.first(&hello("yahui/0.177.3 (Mac OS 26.0.0; arm64) unknown (yahui; 0.0.9)")));
    assert!(!SERVER.first(&hello("codex-tui/0.177.3 (Mac OS 26.0.0; arm64) unknown (yahui; 0.0.9)")));
    assert!(!SERVER.first(&hello("yahui-other/0.177.3 (x)")));
    for (v, known) in [
        ("0.177.3", true),
        ("0.177.0", true),
        ("0.177.12-alpha.1", true),
        ("0.178.0", true),
        ("0.178.2", true),
        ("0.179.0", true),
        ("0.179.3", true),
        ("0.180.0", false),
        ("0.176.9", false),
        ("0.17.7", false),
        ("1.177.0", false),
        ("garbage", false),
    ] {
        assert_eq!((SERVER.known_version)(v), known, "{v}");
    }
    // A 0.178 server's answer, as the handshake reads it.
    let h = hello("codex-tui/0.178.0 (Mac OS 26.0.0; arm64) unknown (codex-tui; 0.178.0)");
    assert_eq!((h.originator.as_str(), h.version.as_str()), ("codex-tui", "0.178.0"));
    assert!(!SERVER.first(&h) && (SERVER.known_version)(&h.version));
}

#[test]
fn where_the_server_is() {
    let home = SERVER.home(None, Path::new("/Users/example"));
    assert_eq!(home, Path::new("/Users/example/.codex"));
    assert_eq!(SERVER.home(Some("/Users/example/alt-home"), Path::new("/Users/example")), Path::new("/Users/example/alt-home"));
    assert_eq!(SERVER.home(Some(""), Path::new("/Users/example")), home);
    assert_eq!((SERVER.socket)(&home), Path::new("/Users/example/.codex/app-server-control/app-server-control.sock"));
    assert_eq!((SERVER.pid_file)(&home), Path::new("/Users/example/.codex/app-server-daemon/daemon.pid"));
    assert_eq!((SERVER.server_pid)(br#"{"pid": 4242, "startedAt": 1, "bootId": "b", "digest": "d"}"#), Some(4242));
    assert_eq!((SERVER.server_pid)(br#"{"pid": "4242"}"#), None);
    assert_eq!((SERVER.server_pid)(b"4242"), None);
    assert_eq!((SERVER.private_dir)(501), Path::new("/private/tmp/codex-daemon-501"));
    let argv = |s: &str| s.split(' ').map(String::from).collect::<Vec<_>>();
    assert_eq!((SERVER.resumed_id)(&argv(&format!("codex resume {MAIN}"))), Some(MAIN.into()));
    assert_eq!((SERVER.resumed_id)(&argv(&format!("/opt/example/bin/codex resume --yolo {MAIN}"))), Some(MAIN.into()));
    for no in ["codex", "codex resume", "codex resume --last", &format!("codex resume --last {MAIN}"), &format!("codex fork {MAIN}"), "codex resume not-an-id", &format!("codex exec resume {MAIN}")] {
        assert_eq!((SERVER.resumed_id)(&argv(no)), None, "{no}");
    }
}

#[test]
fn thread_times_come_from_their_ids() {
    assert_eq!(uuid7_ms(MAIN), Some(0x019b2a3c4d5e));
    assert_eq!(uuid7_ms("00000000-0000-4000-8000-000000000001"), None);
    assert_eq!(uuid7_ms("not an id"), None);
}

fn tui(start_ms: i64, cwd: &str, client: bool, bound: Option<&str>) -> Tui {
    Tui { start_ms, cwd: cwd.into(), client, bound: bound.map(str::to_owned) }
}

fn appeared(id: &str, cwd: &str, at_ms: i64) -> Appeared {
    Appeared { thread_id: id.into(), cwd: cwd.into(), at_ms }
}

#[test]
fn a_start_binds_only_with_one_candidate() {
    let (a, b) = ("/Users/example/a", "/Users/example/b");
    // One process, one thread 0.9 s after it: bound; so is one 0.24 s
    // after it (a terminal app on a running server can be that quick).
    let tuis = [tui(10_000, a, true, None)];
    assert_eq!(start_pairs(&[appeared(MAIN, a, 10_900)], &tuis), vec![(0, MAIN.to_owned())]);
    assert_eq!(start_pairs(&[appeared(MAIN, a, 10_240)], &tuis), vec![(0, MAIN.to_owned())]);
    // Before the process started, too late, another directory, a process of no server, a
    // bound one: nothing.
    for (t, at) in [(tui(10_000, a, true, None), 9_900), (tui(10_000, a, true, None), 12_500), (tui(10_000, b, true, None), 10_900), (tui(10_000, a, false, None), 10_900), (tui(10_000, a, true, Some(TITLE)), 10_900)] {
        assert!(start_pairs(&[appeared(MAIN, a, at)], &[t]).is_empty());
    }
    // Two processes started together in one directory: neither binds.
    let two = [tui(10_000, a, true, None), tui(10_800, a, true, None)];
    assert!(start_pairs(&[appeared(MAIN, a, 10_900), appeared(FORKED, a, 11_700)], &two).is_empty());
    // A process of no server started in that directory at that moment
    // still counts as a neighbour.
    let near = [tui(10_000, a, true, None), tui(10_500, a, false, None)];
    assert!(start_pairs(&[appeared(MAIN, a, 10_900)], &near).is_empty());
    // Two threads fit one process: neither.
    assert!(start_pairs(&[appeared(MAIN, a, 10_900), appeared(FORKED, a, 11_000)], &tuis).is_empty());
    // Two processes in different directories, each with its own thread.
    let apart = [tui(10_000, a, true, None), tui(10_100, b, true, None)];
    let mut got = start_pairs(&[appeared(MAIN, a, 10_900), appeared(FORKED, b, 11_000)], &apart);
    got.sort();
    assert_eq!(got, vec![(0, MAIN.to_owned()), (1, FORKED.to_owned())]);
    // Two processes in one directory started well apart: each binds.
    let far = [tui(10_000, a, true, None), tui(20_000, a, true, None)];
    assert_eq!(start_pairs(&[appeared(MAIN, a, 10_900), appeared(FORKED, a, 20_900)], &far).len(), 2);
}

#[test]
fn a_keystroke_names_one_thread_or_nothing() {
    let act = |id: &str, at: i64| Activation { thread_id: id.into(), at_ms: at };
    let none = BTreeSet::new();
    let main = |id: &str| id != TITLE;
    // One thread active 55 ms after the Enter.
    assert_eq!(keystroke((1000, 1000), &[act(MAIN, 1055)], &none, &none, main), Keyed::One(MAIN.into()));
    // Twice for the same thread: still one.
    assert_eq!(keystroke((1000, 1000), &[act(MAIN, 1055), act(MAIN, 1200)], &none, &none, main), Keyed::One(MAIN.into()));
    // The title thread does not count.
    assert_eq!(keystroke((1000, 1000), &[act(MAIN, 1055), act(TITLE, 1060)], &none, &none, main), Keyed::One(MAIN.into()));
    // Another client's thread active after the Enter too: ambiguous.
    assert_eq!(keystroke((1000, 1000), &[act(MAIN, 1055), act(FORKED, 1025)], &none, &none, main), Keyed::Ambiguous);
    // Active before the Enter, or before it and again within it: not a
    // candidate.
    assert_eq!(keystroke((1000, 1000), &[act(FORKED, 986), act(MAIN, 1025)], &none, &none, main), Keyed::One(MAIN.into()));
    let before: BTreeSet<String> = [FORKED.to_owned()].into();
    assert_eq!(keystroke((1000, 1000), &[act(MAIN, 1055), act(FORKED, 1100)], &before, &none, main), Keyed::One(MAIN.into()));
    // A thread that started after the Enter is not an existing terminal's.
    let started: BTreeSet<String> = [FORKED.to_owned()].into();
    assert_eq!(keystroke((1000, 1000), &[act(FORKED, 1010), act(MAIN, 1055)], &none, &started, main), Keyed::One(MAIN.into()));
    // Outside the window: nothing.
    assert_eq!(keystroke((1000, 1000), &[act(MAIN, 1400)], &none, &none, main), Keyed::Nothing);
    assert_eq!(keystroke((1000, 1000), &[], &none, &none, main), Keyed::Nothing);
    // The Enter inside a call that took 200 ms: the window runs from the
    // call's start to 300 ms after its return.
    assert_eq!(keystroke((1000, 1200), &[act(MAIN, 1450)], &none, &none, main), Keyed::One(MAIN.into()));
    assert_eq!(keystroke((1000, 1200), &[act(MAIN, 1550)], &none, &none, main), Keyed::Nothing);
    assert_eq!(keystroke((1000, 1200), &[act(MAIN, 1450), act(FORKED, 1100)], &none, &none, main), Keyed::Ambiguous);
}

#[test]
fn an_ambiguous_start_names_its_processes() {
    let a = "/Users/example/a";
    // Two processes started together: both ambiguous, neither paired.
    let two = [tui(10_000, a, true, None), tui(10_800, a, true, None)];
    let both = [appeared(MAIN, a, 10_900), appeared(FORKED, a, 11_700)];
    assert_eq!(start_ambiguous(&both, &two), vec![0, 1]);
    // One process, one thread: paired, not ambiguous.
    let one = [tui(10_000, a, true, None)];
    assert!(start_ambiguous(&[appeared(MAIN, a, 10_900)], &one).is_empty());
    // A process no thread fits is not ambiguous (nothing yet).
    assert!(start_ambiguous(&[appeared(MAIN, a, 30_000)], &one).is_empty());
    // Judged only once its window and its neighbours' are over.
    assert!(!start_settled(&one[0], 12_900));
    assert!(start_settled(&one[0], 13_000));
}

#[test]
fn a_start_is_not_a_switch() {
    let (a, b) = ("/Users/example/a", "/Users/example/b");
    let tuis = [tui(10_000, a, false, Some(MAIN))];
    // A thread right after a process started in its directory: its start.
    assert!(at_start(&appeared(FORKED, a, 10_900), &tuis));
    // Later, or elsewhere: a switch.
    assert!(!at_start(&appeared(FORKED, a, 12_500), &tuis));
    assert!(!at_start(&appeared(FORKED, b, 10_900), &tuis));
}

fn info(id: &str, cwd: &str) -> ThreadInfo {
    ThreadInfo { id: id.into(), cwd: cwd.into(), ephemeral: false, parent: None, forked_from: None, name: None, status: Status::Idle }
}

#[test]
fn a_resumed_id_binds_when_the_server_confirms_it() {
    let a = "/Users/example/a";
    // MAIN was created at 0x019b2a3c4d5e ms; the process started later.
    let start = uuid7_ms(MAIN).unwrap() + 60_000;
    let t = tui(start, a, true, None);
    // Loaded, or resumed 0.9 s after the start: bound.
    assert!(argv_resume(&t, MAIN, true, &[], &[info(MAIN, a)]));
    assert!(argv_resume(&t, MAIN, false, &[start + 900], &[]));
    // Neither: not yet.
    assert!(!argv_resume(&t, MAIN, false, &[start + 5000], &[]));
    // A newer main thread in the directory since the start (`/new`): no.
    const NEWER: &str = "019b2a3d-4000-7a00-8000-000000000009";
    assert!(uuid7_ms(NEWER).unwrap() > start);
    assert!(!argv_resume(&t, MAIN, true, &[], &[info(MAIN, a), info(NEWER, a)]));
    // A newer one elsewhere, or a title thread, does not count.
    assert!(argv_resume(&t, MAIN, true, &[], &[info(NEWER, "/Users/example/b")]));
    assert!(argv_resume(&t, MAIN, true, &[], &[ThreadInfo { ephemeral: true, ..info(NEWER, a) }]));
    // Bound already, or no client: no.
    assert!(!argv_resume(&tui(start, a, true, Some(MAIN)), MAIN, true, &[], &[]));
    assert!(!argv_resume(&tui(start, a, false, None), MAIN, true, &[], &[]));
}

#[test]
fn resumes_are_read_from_the_events() {
    let events = vec![
        (1, 5000, status(MAIN, Status::NotLoaded)),
        (2, 5010, status(MAIN, Status::Idle)),
        (3, 5100, Event::ResumeMark { thread_id: MAIN.into() }),
        // A goal set on a running thread: the same mark, no resume.
        (4, 6000, status(FORKED, Status::Active { waiting: false })),
        (5, 6100, Event::ResumeMark { thread_id: FORKED.into() }),
        // A mark without a run state seen first: no resume.
        (6, 7000, Event::ResumeMark { thread_id: TITLE.into() }),
    ];
    assert_eq!(resumes(&events), vec![(3, 5100, MAIN.to_owned())]);
}

fn screen(name: &str) -> yahui_agents::screen::Screen {
    yahui_agents::screen::Screen::from_text(&std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/codex-server/screens").join(name)).unwrap())
}

#[test]
fn a_new_conversation_on_the_screen() {
    // `/new` under an older transcript: the header, nothing after it.
    assert!((SERVER.fresh)(&screen("new-thread.txt")));
    // A message after the lowest header: not new.
    assert!(!(SERVER.fresh)(&screen("resumed.txt")));
    // No header in view (scrolled away): not new.
    assert!(!(SERVER.fresh)(&screen("no-header.txt")));
}

#[test]
fn the_screen_shows_a_thread_by_name_or_last_message() {
    let s = screen("resumed.txt");
    // The name in the status line.
    assert!((SERVER.shows)(&s, Some("Parser fix"), None));
    // The newest message, wrapped over two rows.
    assert!((SERVER.shows)(&s, None, Some("Now add a test for the empty input case and run the whole suite")));
    // An older message, another name, nothing: no.
    assert!(!(SERVER.shows)(&s, None, Some("Fix the parser")));
    assert!(!(SERVER.shows)(&s, Some("Parser"), None));
    assert!(!(SERVER.shows)(&s, None, None));
    // A new conversation shows neither.
    assert!(!(SERVER.shows)(&screen("new-thread.txt"), Some("Parser fix"), Some("Fix the parser")));
}

#[test]
fn a_resume_is_its_run_state_then_its_mark() {
    assert!(is_resume(Some((Status::Idle, 5000)), 5100));
    assert!(is_resume(Some((Status::NotLoaded, 5000)), 6000));
    // A goal set on a running thread sends the mark too.
    assert!(!is_resume(Some((Status::Active { waiting: false }, 5000)), 5100));
    assert!(!is_resume(Some((Status::Idle, 5000)), 6500));
    assert!(!is_resume(None, 5100));
}

#[test]
fn a_switch_moves_only_the_terminal_it_is_attributed_to() {
    let (a, b) = ("/Users/example/a", "/Users/example/b");
    let new = Switch::New { thread_id: FORKED.into(), cwd: a.into() };
    let yes = |_: usize| true;
    // One client process in the directory, its screen agreeing.
    let tuis = [tui(1, a, true, Some(MAIN)), tui(2, b, true, None)];
    assert_eq!(attribute(&new, &tuis, yes), Some((0, SWITCH)));
    // Its screen disagrees: nothing moves.
    assert_eq!(attribute(&new, &tuis, |_| false), None);
    // Two in that directory: nothing moves.
    let two = [tui(1, a, true, Some(MAIN)), tui(2, a, true, None)];
    assert_eq!(attribute(&new, &two, yes), None);
    // A process of another server in that directory does not count.
    let other = [tui(1, a, true, Some(MAIN)), tui(2, a, false, None)];
    assert_eq!(attribute(&new, &other, yes), Some((0, SWITCH)));
    // A fork: the one terminal bound to the thread it came from.
    let fork = Switch::Fork { thread_id: FORKED.into(), from: MAIN.into() };
    assert_eq!(attribute(&fork, &two, |_| false), Some((0, FORK)));
    assert_eq!(attribute(&fork, &[tui(1, a, true, Some(MAIN)), tui(2, b, true, Some(MAIN))], yes), None);
    assert_eq!(attribute(&fork, &[tui(1, a, true, None)], yes), None);
    // A resume: the one client process whose screen shows the thread,
    // unless a terminal is bound to it already.
    let resume = Switch::Resume { thread_id: FORKED.into() };
    assert_eq!(attribute(&resume, &two, |i| i == 1), Some((1, SWITCH)));
    assert_eq!(attribute(&resume, &two, yes), None);
    assert_eq!(attribute(&resume, &[tui(1, a, true, Some(FORKED)), tui(2, b, true, None)], |i| i == 1), None);
}

#[test]
fn a_process_environment_names_its_home() {
    // argc 3, the executable, padding, three arguments, the environment.
    let mut b = 3i32.to_ne_bytes().to_vec();
    b.extend_from_slice(b"/opt/example/bin/codex\0\0\0\0codex\0resume\0");
    b.extend_from_slice(MAIN.as_bytes());
    b.extend_from_slice(b"\0HOME=/Users/example\0CODEX_HOME=/Users/example/alt-home\0\0junk\0");
    let (argv, env) = yahui_agents::binding::procargs(&b).unwrap();
    assert_eq!(argv, ["codex", "resume", MAIN]);
    assert_eq!(env, ["HOME=/Users/example", "CODEX_HOME=/Users/example/alt-home"]);
    assert_eq!(yahui_agents::binding::env_var(&env, "CODEX_HOME"), Some("/Users/example/alt-home"));
    assert_eq!(yahui_agents::binding::env_var(&env, "CODEX"), None);
    assert_eq!((SERVER.resumed_id)(&argv), Some(MAIN.into()));
    // Fewer arguments than argc: unreadable.
    assert!(yahui_agents::binding::procargs(&[&3i32.to_ne_bytes()[..], b"/x\0a\0"].concat()).is_none());
}

/// Every agent with a server names its own; only Codex has one.
#[test]
fn only_codex_has_a_server() {
    for def in yahui_agents::agents::AGENTS {
        assert_eq!(def.server.is_some(), def.kind == "codex", "{}", def.kind);
    }
}
