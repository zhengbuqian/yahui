//! An agent's background server, attached as a second client
//! (03.03 §2.1): the part that names no agent. The agent's own wire is its
//! module ([`crate::codex_server`]); this module holds what the source
//! needs without naming the agent: the server's definition
//! ([`ServerDef`], reached through [`crate::agents::AgentDef::server`]), the
//! calls Yahui may make ([`Call`], a closed list), what the server says
//! ([`Incoming`], [`Event`], [`Reply`]) and the binding evidence decisions.
//! No socket here: data in, decisions out.
//!
//! # What the server is used for
//!
//! Which thread a terminal shows, switches inside the agent's terminal app,
//! the thread's activity and its name. The records stay the authority for
//! the transcript; nothing is written through the server.

use crate::screen::Screen;
use serde_json::Value;
use std::collections::{BTreeSet, HashMap};
use std::path::{Path, PathBuf};

/// Proof names of bindings made by server evidence (internal: they are kept
/// in the source's state directory with the binding, never on the wire).
/// The process was started with the thread's id (`<agent> resume <id>`).
pub const ARGV_RESUME: &str = "argv_resume";
/// Yahui's own Enter: the one thread that turned active right after it, with
/// the typed text as its newest user message.
pub const KEYSTROKE: &str = "keystroke";
/// A thread forked from the thread bound in exactly one terminal.
pub const FORK: &str = "fork";
/// A thread that started in the process's directory right after the process
/// started, with one candidate across every unbound terminal of the server.
pub const SERVER_START: &str = "server_start";
/// A switch inside the terminal app (new thread, resume) attributed to one
/// terminal.
pub const SWITCH: &str = "switch";
pub const PROOFS: [&str; 5] = [ARGV_RESUME, KEYSTROKE, FORK, SERVER_START, SWITCH];

/// A call Yahui may make on the server. Closed: the agent's serializer
/// takes nothing else (initialization aside), so no other method can be
/// sent.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Call {
    /// One page of the threads the server has loaded.
    LoadedThreads { cursor: Option<String> },
    /// One thread, without its turns.
    Thread { thread_id: String },
    /// The newest turn of a thread, for its user message.
    LastTurn { thread_id: String },
}

/// What the server says about itself when Yahui initializes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hello {
    /// The name of the first client that initialized after the server
    /// started (the start of its user agent).
    pub originator: String,
    /// The server's version (from its user agent).
    pub version: String,
    /// The agent home the server serves.
    pub home: PathBuf,
}

/// A thread's run state as the server reports it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    NotLoaded,
    Idle,
    /// The server reports an error state for the thread.
    Error,
    /// A turn runs; `waiting`: it waits for an approval or for an answer.
    Active { waiting: bool },
}

impl Status {
    /// The terminal status word it stands for (`working`, `blocked`,
    /// `idle`, `unknown`), as an agent's own status
    /// (`program_reported`); `None` for a thread not loaded (no fact about
    /// a terminal that shows it).
    pub fn word(self) -> Option<&'static str> {
        match self {
            Status::NotLoaded => None,
            Status::Idle => Some("idle"),
            Status::Error => Some("unknown"),
            Status::Active { waiting: false } => Some("working"),
            Status::Active { waiting: true } => Some("blocked"),
        }
    }
}

/// A thread as the server describes it (the fields Yahui uses).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ThreadInfo {
    pub id: String,
    pub cwd: PathBuf,
    /// A thread no record is kept for (the agent's title thread).
    pub ephemeral: bool,
    /// The parent of a sub-agent's thread.
    pub parent: Option<String>,
    /// The thread it was forked from.
    pub forked_from: Option<String>,
    pub name: Option<String>,
    pub status: Status,
}

impl ThreadInfo {
    /// A main thread: kept, not a sub-agent's.
    pub fn main(&self) -> bool {
        !self.ephemeral && self.parent.is_none()
    }

    /// When it was created (Unix ms), from its id.
    pub fn created_ms(&self) -> Option<i64> {
        uuid7_ms(&self.id)
    }
}

/// A notification the server sends to every connection.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    /// A thread started (new, forked, or a title or sub-agent thread).
    Started(ThreadInfo),
    Status { thread_id: String, status: Status },
    /// The thread's name (`None`: cleared).
    Name { thread_id: String, name: Option<String> },
    /// The mark that ends every resume of a thread (also sent when a goal
    /// is set: [`is_resume`] needs the run state before it).
    ResumeMark { thread_id: String },
    /// No connection holds the thread any more.
    Closed { thread_id: String },
    /// The server says a method Yahui calls is deprecated: the shape guard
    /// turns the path off.
    Deprecated,
    /// A notification not used here.
    Other,
}

/// A server error answering a call.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerError {
    pub code: i64,
    /// Never logged: it may hold the agent's text.
    pub message: String,
}

impl ServerError {
    /// The server does not know the method: the path turns off.
    pub fn unknown_method(&self) -> bool {
        self.code == -32601
    }
}

/// One message from the server.
#[derive(Debug, Clone, PartialEq)]
pub enum Incoming {
    /// The answer to Yahui's call `id` (read with [`ServerDef::reply`] or
    /// [`ServerDef::hello`]).
    Response { id: u64, result: Result<Value, ServerError> },
    /// A notification; `at_ms`: when the server sent it.
    Event { event: Event, at_ms: Option<i64> },
    /// A request from the server to its clients: never answered (not even
    /// with an error, which could cancel it for the agent's own terminal
    /// app).
    Request,
}

/// The answer to a [`Call`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reply {
    LoadedThreads { ids: Vec<String>, next: Option<String> },
    Thread(ThreadInfo),
    /// The text of the newest turn's user message (`None`: no turn, or no
    /// user message in it).
    LastTurn(Option<String>),
}

/// A message from the server whose used fields do not have the shape the
/// adapter knows: the path turns off for that home until the server
/// restarts. The reason is a fixed word (no server text in a log).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Shape(pub &'static str);

/// An agent's background server: where it is and how its wire is read and
/// written.
pub struct ServerDef {
    /// The client name Yahui initializes under (stated in the user
    /// documentation: the server passes it on in the user agent of the
    /// agent's model requests).
    pub client_name: &'static str,
    /// The environment variable naming the agent's home in its process.
    pub home_var: &'static str,
    /// The agent's home below the user's home when that variable is unset.
    pub default_home: &'static str,
    /// The server's control socket in an agent home.
    pub socket: fn(&Path) -> PathBuf,
    /// The file naming the server's process in an agent home.
    pub pid_file: fn(&Path) -> PathBuf,
    /// The server's pid in that file's bytes.
    pub server_pid: fn(&[u8]) -> Option<u32>,
    /// The server's private directory for a user id: a socket that is a
    /// link must point inside it.
    pub private_dir: fn(u32) -> PathBuf,
    /// The `initialize` request (`id`, Yahui's version), then the
    /// `initialized` notification.
    pub initialize: fn(u64, &str) -> String,
    pub initialized: fn() -> String,
    /// A call as one text frame.
    pub request: fn(u64, &Call) -> String,
    /// One text frame from the server.
    pub parse: fn(&str) -> Result<Incoming, Shape>,
    /// The `initialize` result.
    pub hello: fn(&Value) -> Result<Hello, Shape>,
    /// The result of a call.
    pub reply: fn(&Call, &Value) -> Result<Reply, Shape>,
    /// Whether the adapter knows this server version.
    pub known_version: fn(&str) -> bool,
    /// The thread id a process was started on, from its arguments.
    pub resumed_id: fn(&[String]) -> Option<String>,
    /// The terminal app's screen shows a new, empty conversation (after
    /// its command for a new thread).
    pub fresh: fn(&Screen) -> bool,
    /// The terminal app's screen shows the thread with this name or this
    /// newest user message.
    pub shows: fn(&Screen, Option<&str>, Option<&str>) -> bool,
}

impl ServerDef {
    /// The agent home of a process: the variable from its environment
    /// (`var`), else the default below the user's home.
    pub fn home(&self, var: Option<&str>, user_home: &Path) -> PathBuf {
        match var.filter(|v| !v.is_empty()) {
            Some(v) => PathBuf::from(v),
            None => user_home.join(self.default_home),
        }
    }

    /// Yahui initialized first after the server started: the originator
    /// of the server's later threads and requests is Yahui's name. Yahui
    /// then closes and does not attach again until the server restarts.
    pub fn first(&self, hello: &Hello) -> bool {
        hello.originator == self.client_name
    }
}

/// The creation time (Unix ms) of a UUIDv7 id: its first 48 bits.
pub fn uuid7_ms(id: &str) -> Option<i64> {
    let b = id.as_bytes();
    if id.len() != 36 || b.get(14) != Some(&b'7') || b[8] != b'-' || b[13] != b'-' {
        return None;
    }
    let hex: String = id[..8].chars().chain(id[9..13].chars()).collect();
    i64::from_str_radix(&hex, 16).ok()
}

// ---------------------------------------------------------------------
// Binding evidence (03.03 §2.1). Times are Unix ms.

/// How long after a process start its thread may appear (observed
/// 0.24–1.07 s with the server running; a terminal app that starts its
/// server waits for it, and the source counts from the server's start then:
/// 0.31 s).
pub const START_MAX_MS: i64 = 2000;
/// Two processes started this close in one directory cannot be told apart
/// by their threads' times (observed spread 0.6–1.07 s).
pub const START_APART_MS: i64 = 1000;
/// How long after Yahui's Enter the typed thread turns active (observed
/// 51–58 ms).
pub const KEYSTROKE_MS: i64 = 300;
/// How long a resume's run state may come before its mark.
pub const RESUME_MS: i64 = 1000;

/// One agent process the binder knows on a machine.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Tui {
    /// When it could first start a thread on this server (Unix ms): its
    /// start, or its server's when the server started after it.
    pub start_ms: i64,
    pub cwd: PathBuf,
    /// A client of this server (its socket's peer is the server's).
    pub client: bool,
    /// The thread its terminal is bound to.
    pub bound: Option<String>,
}

/// A thread that appeared at `at_ms` in `cwd`: a start (`at_ms` from its
/// id) or a resume (the time of its mark).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Appeared {
    pub thread_id: String,
    pub cwd: PathBuf,
    pub at_ms: i64,
}

/// `server_start`: the (process index, thread) pairs that are one to one.
/// A thread fits an unbound client process in its directory that started
/// at most [`START_MAX_MS`] before it. A pair stands when the
/// thread fits exactly one process, that process is fit by exactly one
/// thread, and no other process (of any server, bound or not) started in
/// that directory within [`START_APART_MS`] of it.
pub fn start_pairs(appeared: &[Appeared], tuis: &[Tui]) -> Vec<(usize, String)> {
    let mut out = Vec::new();
    for a in appeared {
        let procs: Vec<usize> = (0..tuis.len()).filter(|&i| fits(a, &tuis[i])).collect();
        let [i] = procs[..] else { continue };
        let t = &tuis[i];
        let threads = appeared.iter().filter(|b| fits(b, t)).map(|b| &b.thread_id).collect::<BTreeSet<_>>();
        let crowded = tuis.iter().enumerate().any(|(j, o)| j != i && o.cwd == t.cwd && (o.start_ms - t.start_ms).abs() <= START_APART_MS);
        if threads.len() == 1 && !crowded {
            out.push((i, a.thread_id.clone()));
        }
    }
    out
}

/// A thread fits an unbound client process in its directory that started
/// at most [`START_MAX_MS`] before it.
fn fits(a: &Appeared, t: &Tui) -> bool {
    t.client && t.bound.is_none() && t.cwd == a.cwd && (0..=START_MAX_MS).contains(&(a.at_ms - t.start_ms))
}

/// The processes some thread fits that [`start_pairs`] does not pair: more
/// than one candidate (`identity_ambiguous`).
pub fn start_ambiguous(appeared: &[Appeared], tuis: &[Tui]) -> Vec<usize> {
    let paired: BTreeSet<usize> = start_pairs(appeared, tuis).into_iter().map(|(i, _)| i).collect();
    (0..tuis.len()).filter(|i| !paired.contains(i) && appeared.iter().any(|a| fits(a, &tuis[*i]))).collect()
}

/// Whether a process's start can be judged at `now_ms`: its window is over
/// and so is its neighbours' ([`START_APART_MS`]), so no candidate is
/// still to come.
pub fn start_settled(t: &Tui, now_ms: i64) -> bool {
    now_ms >= t.start_ms + START_MAX_MS + START_APART_MS
}

/// A new thread that appeared within [`START_MAX_MS`] after a process
/// started in its directory (of any server, bound or not): the start of a
/// terminal app ([`start_pairs`]), not a switch inside one.
pub fn at_start(a: &Appeared, tuis: &[Tui]) -> bool {
    tuis.iter().any(|t| t.cwd == a.cwd && (0..=START_MAX_MS).contains(&(a.at_ms - t.start_ms)))
}

/// `argv_resume`: an unbound client process started on thread `id`
/// (`<agent> resume <id>`), confirmed by the server: the thread is loaded
/// (`loaded`) or one of its resumes (`marks`, Unix ms) came within
/// [`START_MAX_MS`] after the start. Not when a newer main thread exists
/// in the process's directory since it started (its arguments still name
/// the old thread after a switch to a new one).
pub fn argv_resume(t: &Tui, id: &str, loaded: bool, marks: &[i64], threads: &[ThreadInfo]) -> bool {
    let confirmed = loaded || marks.iter().any(|m| (0..=START_MAX_MS).contains(&(m - t.start_ms)));
    let newer = threads.iter().any(|x| x.main() && x.id != id && x.cwd == t.cwd && x.created_ms().is_some_and(|c| c > t.start_ms));
    t.client && t.bound.is_none() && confirmed && !newer
}

/// The resumes among a server's events, oldest first: (sequence number,
/// time, thread) of each mark that [`is_resume`] accepts, with the thread's
/// run state as the events before it last gave it.
pub fn resumes<'a>(events: impl IntoIterator<Item = &'a (u64, i64, Event)>) -> Vec<(u64, i64, String)> {
    let mut last: HashMap<&str, (Status, i64)> = HashMap::new();
    let mut out = Vec::new();
    for (seq, at, e) in events {
        match e {
            Event::Started(t) => {
                last.insert(&t.id, (t.status, *at));
            }
            Event::Status { thread_id, status } => {
                last.insert(thread_id, (*status, *at));
            }
            Event::ResumeMark { thread_id } if is_resume(last.get(thread_id.as_str()).copied(), *at) => out.push((*seq, *at, thread_id.clone())),
            _ => {}
        }
    }
    out
}

/// A thread turning active, as seen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Activation {
    pub thread_id: String,
    pub at_ms: i64,
}

/// What Yahui's Enter names.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Keyed {
    /// Exactly one thread: confirm its newest user message
    /// ([`same_text`]) before using it.
    One(String),
    /// Two or more threads: nothing is concluded.
    Ambiguous,
    /// No thread turned active in the window.
    Nothing,
}

/// `keystroke`: the main threads that turned active in the window of
/// Yahui's Enter. The Enter is pressed inside one call whose start and
/// return Yahui knows (`window`, Unix ms): the window runs from just before
/// the call to [`KEYSTROKE_MS`] after its return. Threads active before the
/// window (`active_before`) and threads that started inside it
/// (`started_inside`: a new thread is not the one an existing terminal
/// shows) are not candidates; `main` says whether a thread is a main one
/// (title and sub-agent threads are not).
pub fn keystroke(window: (i64, i64), activations: &[Activation], active_before: &BTreeSet<String>, started_inside: &BTreeSet<String>, main: impl Fn(&str) -> bool) -> Keyed {
    let (from, to) = window;
    let ids: BTreeSet<&str> = activations
        .iter()
        .filter(|a| a.at_ms > from && a.at_ms <= to + KEYSTROKE_MS)
        .map(|a| a.thread_id.as_str())
        .filter(|id| !active_before.contains(*id) && !started_inside.contains(*id) && main(id))
        .collect();
    match ids.len() {
        0 => Keyed::Nothing,
        1 => Keyed::One(ids.into_iter().next().unwrap().to_owned()),
        _ => Keyed::Ambiguous,
    }
}

/// The user message the server holds is the text Yahui typed (white space
/// around it aside).
pub fn same_text(held: &str, typed: &str) -> bool {
    !typed.trim().is_empty() && held.trim() == typed.trim()
}

/// A thread's run state with when it was seen, and a resume mark: the mark
/// ends a resume when the thread was not loaded or went idle within
/// [`RESUME_MS`] before it (a goal set on a running thread also sends the
/// mark).
pub fn is_resume(last: Option<(Status, i64)>, mark_ms: i64) -> bool {
    matches!(last, Some((Status::NotLoaded | Status::Idle, at)) if (0..=RESUME_MS).contains(&(mark_ms - at)))
}

/// A switch inside a terminal app, as the server shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Switch {
    /// A new main thread in `cwd` (`/new`, or a start by another client).
    New { thread_id: String, cwd: PathBuf },
    /// A thread forked from `from`.
    Fork { thread_id: String, from: String },
    /// A thread resumed (its mark after its run state, [`is_resume`]).
    Resume { thread_id: String },
}

impl Switch {
    /// The switch a started thread is, if any (title and sub-agent threads
    /// are none).
    pub fn of_start(t: &ThreadInfo) -> Option<Switch> {
        if !t.main() {
            return None;
        }
        Some(match &t.forked_from {
            Some(from) => Switch::Fork { thread_id: t.id.clone(), from: from.clone() },
            None => Switch::New { thread_id: t.id.clone(), cwd: t.cwd.clone() },
        })
    }

    pub fn thread_id(&self) -> &str {
        match self {
            Switch::New { thread_id, .. } | Switch::Fork { thread_id, .. } | Switch::Resume { thread_id } => thread_id,
        }
    }
}

/// The one terminal a switch is attributed to, with its proof; `None`: not
/// attributed (nothing moves).
/// - New thread in D: the one client process in D, its screen agreeing
///   (`agrees`: a fresh transcript) — proof [`SWITCH`].
/// - Fork of X: the one terminal bound to X — proof [`FORK`].
/// - Resume of a thread no terminal is bound to: the one client process
///   whose screen shows that thread (`agrees`) — proof [`SWITCH`].
pub fn attribute(s: &Switch, tuis: &[Tui], agrees: impl Fn(usize) -> bool) -> Option<(usize, &'static str)> {
    let one = |it: Vec<usize>| match it[..] {
        [i] => Some(i),
        _ => None,
    };
    match s {
        Switch::New { cwd, .. } => {
            let i = one((0..tuis.len()).filter(|&i| tuis[i].client && tuis[i].cwd == *cwd).collect())?;
            agrees(i).then_some((i, SWITCH))
        }
        Switch::Fork { from, .. } => one((0..tuis.len()).filter(|&i| tuis[i].bound.as_deref() == Some(from)).collect()).map(|i| (i, FORK)),
        Switch::Resume { thread_id } => {
            if tuis.iter().any(|t| t.bound.as_deref() == Some(thread_id)) {
                return None;
            }
            one((0..tuis.len()).filter(|&i| tuis[i].client && agrees(i)).collect()).map(|i| (i, SWITCH))
        }
    }
}
