//! Codex's app server (the background server its terminal app uses by
//! default), read as a second client: the wire of the calls and
//! notifications [`crate::server`] uses. Written against Codex 0.177
//! (`app-server generate-json-schema`, stable surface only, and observed
//! traffic). 0.178's and 0.179's schemas have the same fields for
//! everything read here (0.178's newest-turn answer adds `itemsRevision`,
//! not read), and the same handshake answer, daemon files and socket link.
//!
//! - Transport: WebSocket text frames over the control socket
//!   `<codex-home>/app-server-control/app-server-control.sock`, one JSON
//!   message per frame, JSON-RPC without the `jsonrpc` member: request
//!   `{id, method, params}`, response `{id, result}` or
//!   `{id, error: {code, message}}`, notification
//!   `{method, params, emittedAtMs}`; a server request has both `id` and
//!   `method`.
//! - Parsing is strict for the fields used (a missing or wrongly typed one,
//!   or an unknown run state, is a [`Shape`] error) and loose for the rest.

use crate::server::{Call, Event, Hello, Incoming, Reply, ServerDef, ServerError, Shape, Status, ThreadInfo};
use serde_json::{json, Map, Value};
use std::path::{Path, PathBuf};

/// The client name Yahui initializes under.
pub const CLIENT_NAME: &str = "yahui";
/// The minor series whose wire this module is written for.
pub const KNOWN_SERIES: &[&str] = &["0.177", "0.178", "0.179"];

/// Notifications Yahui asks the server not to send it: the host name
/// (`remoteControl/status/changed`) and traffic it never reads.
pub const OPT_OUT: &[&str] = &[
    "remoteControl/status/changed",
    "turn/moderationMetadata",
    "thread/realtime/started",
    "thread/realtime/itemAdded",
    "thread/realtime/item/started",
    "thread/realtime/item/transcript/delta",
    "thread/realtime/item/completed",
    "thread/realtime/transcript/delta",
    "thread/realtime/transcript/done",
    "thread/realtime/outputAudio/delta",
    "thread/realtime/sdp",
    "thread/realtime/error",
    "thread/realtime/closed",
    "item/commandExecution/outputDelta",
    "command/exec/outputDelta",
    "thread/search/partial",
    "thread/sample/textDelta",
];

/// The methods Yahui calls (a deprecation notice naming one turns the path
/// off).
pub const USED_METHODS: &[&str] = &["initialize", "thread/loaded/list", "thread/read", "thread/turns/list"];

pub static SERVER: ServerDef = ServerDef {
    client_name: CLIENT_NAME,
    home_var: "CODEX_HOME",
    default_home: ".codex",
    socket,
    pid_file,
    server_pid,
    private_dir,
    initialize,
    initialized,
    request,
    parse,
    hello,
    reply,
    known_version,
    resumed_id,
    fresh: crate::screen::codex::fresh_transcript,
    shows: crate::screen::codex::shows_thread,
};

fn socket(home: &Path) -> PathBuf {
    home.join("app-server-control").join("app-server-control.sock")
}

fn pid_file(home: &Path) -> PathBuf {
    home.join("app-server-daemon").join("daemon.pid")
}

/// `daemon.pid` is a JSON object; its `pid` is the server's.
fn server_pid(b: &[u8]) -> Option<u32> {
    let v: Value = serde_json::from_slice(b).ok()?;
    v.get("pid")?.as_u64().and_then(|p| u32::try_from(p).ok()).filter(|p| *p > 1)
}

/// The control socket is a link into this per-user directory (mode 0700).
fn private_dir(uid: u32) -> PathBuf {
    PathBuf::from(format!("/private/tmp/codex-daemon-{uid}"))
}

fn frame(v: Value) -> String {
    v.to_string()
}

fn initialize(id: u64, version: &str) -> String {
    frame(json!({
        "id": id,
        "method": "initialize",
        "params": {
            "clientInfo": {"name": CLIENT_NAME, "title": "Yahui", "version": version},
            "capabilities": {"optOutNotificationMethods": OPT_OUT},
        },
    }))
}

fn initialized() -> String {
    frame(json!({"method": "initialized"}))
}

/// The only serializer of calls: one method per [`Call`], no other field.
fn request(id: u64, c: &Call) -> String {
    let (method, params) = match c {
        Call::LoadedThreads { cursor } => {
            let mut p = Map::new();
            if let Some(cursor) = cursor {
                p.insert("cursor".into(), json!(cursor));
            }
            ("thread/loaded/list", Value::Object(p))
        }
        Call::Thread { thread_id } => ("thread/read", json!({"threadId": thread_id, "includeTurns": false})),
        Call::LastTurn { thread_id } => ("thread/turns/list", json!({"threadId": thread_id, "limit": 1, "sortDirection": "desc"})),
    };
    frame(json!({"id": id, "method": method, "params": params}))
}

/// The method name a call is sent as.
pub fn method(c: &Call) -> &'static str {
    match c {
        Call::LoadedThreads { .. } => "thread/loaded/list",
        Call::Thread { .. } => "thread/read",
        Call::LastTurn { .. } => "thread/turns/list",
    }
}

fn s<'a>(v: &'a Value, k: &str, why: &'static str) -> Result<&'a str, Shape> {
    v.get(k).and_then(Value::as_str).ok_or(Shape(why))
}

/// An optional string field: absent or null is `None`; any other type is
/// a shape error.
fn opt_s(v: &Value, k: &str, why: &'static str) -> Result<Option<String>, Shape> {
    match v.get(k) {
        None | Some(Value::Null) => Ok(None),
        Some(Value::String(x)) => Ok(Some(x.clone())),
        Some(_) => Err(Shape(why)),
    }
}

fn parse(text: &str) -> Result<Incoming, Shape> {
    let v: Value = serde_json::from_str(text).map_err(|_| Shape("not_json"))?;
    let id = v.get("id");
    let method = v.get("method").and_then(Value::as_str);
    match (id, method) {
        (Some(_), Some(_)) => Ok(Incoming::Request),
        (Some(id), None) => {
            let id = id.as_u64().ok_or(Shape("response_id"))?;
            if let Some(e) = v.get("error") {
                let code = e.get("code").and_then(Value::as_i64).ok_or(Shape("error_code"))?;
                let message = e.get("message").and_then(Value::as_str).unwrap_or_default().to_owned();
                return Ok(Incoming::Response { id, result: Err(ServerError { code, message }) });
            }
            let result = v.get("result").cloned().ok_or(Shape("response_result"))?;
            Ok(Incoming::Response { id, result: Ok(result) })
        }
        (None, Some(m)) => {
            let at_ms = v.get("emittedAtMs").and_then(Value::as_i64);
            let p = v.get("params").unwrap_or(&Value::Null);
            Ok(Incoming::Event { event: event(m, p)?, at_ms })
        }
        (None, None) => Err(Shape("no_method")),
    }
}

fn event(method: &str, p: &Value) -> Result<Event, Shape> {
    Ok(match method {
        "thread/started" => Event::Started(thread(p.get("thread").ok_or(Shape("started_thread"))?)?),
        "thread/status/changed" => Event::Status {
            thread_id: s(p, "threadId", "status_thread")?.to_owned(),
            status: status(p.get("status").ok_or(Shape("status"))?)?,
        },
        "thread/name/updated" => Event::Name { thread_id: s(p, "threadId", "name_thread")?.to_owned(), name: opt_s(p, "threadName", "name")? },
        "thread/goal/cleared" => Event::ResumeMark { thread_id: s(p, "threadId", "goal_thread")?.to_owned() },
        // A goal update without a turn: a resume of a thread with a goal
        // (or the goal set); with a turn: the goal's own progress.
        "thread/goal/updated" => match p.get("turnId") {
            None | Some(Value::Null) => Event::ResumeMark { thread_id: s(p, "threadId", "goal_thread")?.to_owned() },
            Some(Value::String(_)) => Event::Other,
            Some(_) => return Err(Shape("goal_turn")),
        },
        "thread/closed" => Event::Closed { thread_id: s(p, "threadId", "closed_thread")?.to_owned() },
        "deprecationNotice" => {
            let text = format!("{} {}", s(p, "summary", "deprecation")?, p.get("details").and_then(Value::as_str).unwrap_or_default());
            if USED_METHODS.iter().any(|m| text.contains(m)) || text.contains("excludeTurns") {
                Event::Deprecated
            } else {
                Event::Other
            }
        }
        _ => Event::Other,
    })
}

fn status(v: &Value) -> Result<Status, Shape> {
    Ok(match s(v, "type", "status_type")? {
        "notLoaded" => Status::NotLoaded,
        "idle" => Status::Idle,
        "systemError" => Status::Error,
        "active" => {
            let flags = v.get("activeFlags").and_then(Value::as_array).ok_or(Shape("active_flags"))?;
            let mut waiting = false;
            for f in flags {
                match f.as_str() {
                    Some("waitingOnApproval" | "waitingOnUserInput") => waiting = true,
                    _ => return Err(Shape("active_flag")),
                }
            }
            Status::Active { waiting }
        }
        _ => return Err(Shape("status_type")),
    })
}

fn thread(v: &Value) -> Result<ThreadInfo, Shape> {
    Ok(ThreadInfo {
        id: s(v, "id", "thread_id")?.to_owned(),
        cwd: PathBuf::from(s(v, "cwd", "thread_cwd")?),
        ephemeral: v.get("ephemeral").and_then(Value::as_bool).ok_or(Shape("thread_ephemeral"))?,
        parent: opt_s(v, "parentThreadId", "thread_parent")?,
        forked_from: opt_s(v, "forkedFromId", "thread_fork")?,
        name: opt_s(v, "name", "thread_name")?,
        status: status(v.get("status").ok_or(Shape("thread_status"))?)?,
    })
}

/// `userAgent` is `<originator>/<version> (<os>; <arch>) …`.
fn hello(v: &Value) -> Result<Hello, Shape> {
    let ua = s(v, "userAgent", "user_agent")?;
    let head = ua.split_whitespace().next().unwrap_or_default();
    let (originator, version) = head.rsplit_once('/').ok_or(Shape("user_agent"))?;
    if originator.is_empty() || version.is_empty() {
        return Err(Shape("user_agent"));
    }
    Ok(Hello { originator: originator.to_owned(), version: version.to_owned(), home: PathBuf::from(s(v, "codexHome", "codex_home")?) })
}

fn reply(c: &Call, v: &Value) -> Result<Reply, Shape> {
    Ok(match c {
        Call::LoadedThreads { .. } => {
            let ids = v.get("data").and_then(Value::as_array).ok_or(Shape("loaded_data"))?;
            let ids = ids.iter().map(|x| x.as_str().map(str::to_owned).ok_or(Shape("loaded_id"))).collect::<Result<_, _>>()?;
            Reply::LoadedThreads { ids, next: opt_s(v, "nextCursor", "loaded_cursor")? }
        }
        Call::Thread { .. } => Reply::Thread(thread(v.get("thread").ok_or(Shape("read_thread"))?)?),
        Call::LastTurn { .. } => {
            let turns = v.get("data").and_then(Value::as_array).ok_or(Shape("turns_data"))?;
            let Some(turn) = turns.first() else { return Ok(Reply::LastTurn(None)) };
            let items = turn.get("items").and_then(Value::as_array).ok_or(Shape("turn_items"))?;
            let mut text = None;
            for it in items.iter().filter(|it| it.get("type").and_then(Value::as_str) == Some("userMessage")) {
                let content = it.get("content").and_then(Value::as_array).ok_or(Shape("user_content"))?;
                let mut t = String::new();
                for part in content.iter().filter(|p| p.get("type").and_then(Value::as_str) == Some("text")) {
                    t.push_str(s(part, "text", "user_text")?);
                }
                text = Some(t);
            }
            Reply::LastTurn(text)
        }
    })
}

/// `0.177.3` is of the series `0.177`.
fn known_version(v: &str) -> bool {
    let mut parts = v.split('.');
    let (Some(major), Some(minor)) = (parts.next(), parts.next()) else { return false };
    KNOWN_SERIES.contains(&format!("{major}.{minor}").as_str())
}

/// `codex resume <id>` (the id is in the arguments only in this form;
/// `--last` and the picker name nothing).
fn resumed_id(argv: &[String]) -> Option<String> {
    let mut args = argv.iter().skip(1);
    if args.next().map(String::as_str) != Some("resume") {
        return None;
    }
    let rest: Vec<&String> = args.collect();
    if rest.iter().any(|a| a.as_str() == "--last") {
        return None;
    }
    let id = rest.iter().find(|a| !a.starts_with('-'))?;
    let uuid = id.len() == 36 && id.char_indices().all(|(i, c)| if [8, 13, 18, 23].contains(&i) { c == '-' } else { c.is_ascii_hexdigit() });
    uuid.then(|| (*id).clone())
}
