//! The agents' background servers, attached as a second client
//! (docs/03-agents/03.03-message-representation.md §2.1): one connection
//! per agent home in use. Nothing here names an agent: the server's paths,
//! wire and versions are its [`ServerDef`] (`AgentDef.server`).
//!
//! # Discovery
//!
//! A terminal's agent process of an agent with a server
//! ([`Attach::discover`]): its home from its environment
//! (`ServerDef::home_var`, else the default below the user's home); the
//! home's control socket only when it is the user's own
//! ([`yahui_agents::binding::own_socket`]); the server's pid from the home's
//! pid file; and whether the process is a client of that server (one of its
//! sockets' peer is the server's: [`yahui_agents::binding::client_of`]). An
//! agent's terminal app that embeds its own server, or one attached to
//! another endpoint, is no client: no server path for it, nothing changes.
//!
//! # Never first
//!
//! Before every `initialize`, reconnects included, a process of that home
//! is a client of the server already, checked then. The server's answer
//! names the first client that initialized after it started: Yahui's own
//! name there closes the connection, and the home is not attached again
//! until the server's pid changes. So does an answer for another home, a
//! version the adapter does not know, and every shape the adapter does not
//! read (the shape guard: a parse failure, a deprecation of a method Yahui
//! calls, a method the server does not know). Only the reason word and the
//! version are logged.
//!
//! # Loss
//!
//! The end of the stream (with or without a close frame) or an error is a
//! loss: every fact of that home is dropped at once, and the home is tried
//! again after [`BACKOFF_MIN`] doubling to [`BACKOFF_MAX`]. A try that
//! finds no socket, no server pid, a pid the path is off for, or no client
//! process writes nothing to the server. A home no terminal named for
//! [`IDLE_CLOSE`] is closed.
//!
//! # Server requests
//!
//! Never answered, not even with an error (which could cancel the request
//! for the agent's own terminal app).
//!
//! # Bounds
//!
//! One task per home in use. Per connection: at most [`PENDING_MAX`] calls
//! waiting, each [`CALL_WAIT`] at most; [`EVENTS_KEPT`] events and
//! [`ACTIVATIONS_KEPT`] activations kept for the binder; a thread the
//! server says no connection holds any more (closed, not loaded) is
//! dropped at the binder's next tick unless a terminal is bound to it
//! ([`Facts::prune`]), and kept again when it is read or seen live later
//! (a resume). The server's text is never logged.

use futures_util::{SinkExt, StreamExt};
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, oneshot, Notify};
use tokio_tungstenite::tungstenite::Message;
use tracing::{debug, info};
use yahui_agents::server::{Activation, Call, Event, Incoming, Reply, ServerDef, Shape, Status, ThreadInfo};

pub(super) const BACKOFF_MIN: Duration = Duration::from_millis(200);
pub(super) const BACKOFF_MAX: Duration = Duration::from_secs(5);
pub(super) const IDLE_CLOSE: Duration = Duration::from_secs(60);
pub(super) const CALL_WAIT: Duration = Duration::from_secs(5);
const PENDING_MAX: usize = 64;
const EVENTS_KEPT: usize = 512;
const ACTIVATIONS_KEPT: usize = 256;

/// The operating system as the attachment reads it (the real one in the
/// service; tests give their own).
#[derive(Clone)]
pub(super) struct Os {
    /// A process's arguments and environment.
    pub args_env: Arc<dyn Fn(u32) -> Option<(Vec<String>, Vec<String>)> + Send + Sync>,
    /// Whether process `.0` is a client of process `.1`.
    pub client_of: Arc<dyn Fn(u32, u32) -> bool + Send + Sync>,
    /// This user's id.
    pub uid: u32,
    /// When a process started (Unix ms).
    pub start_ms: Arc<dyn Fn(u32) -> Option<i64> + Send + Sync>,
    /// A process's working directory.
    pub cwd: Arc<dyn Fn(u32) -> Option<PathBuf> + Send + Sync>,
}

impl Os {
    pub fn real() -> Os {
        Os {
            args_env: Arc::new(yahui_agents::binding::args_env_of),
            client_of: Arc::new(yahui_agents::binding::client_of),
            // SAFETY: getuid cannot fail.
            uid: unsafe { libc::getuid() },
            start_ms: Arc::new(yahui_agents::binding::start_ms_of),
            cwd: Arc::new(yahui_agents::binding::cwd_of),
        }
    }
}

/// A terminal's agent process as discovery found it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) struct Link {
    pub home: PathBuf,
    /// The server's pid when it was looked at (`None`: no server).
    pub server: Option<u32>,
    /// The process is a client of that server.
    pub client: bool,
    /// When the process could first start a thread on its server (Unix ms):
    /// its start, or the server's when it is a client of a server that
    /// started after it (a terminal app that starts its server waits for
    /// it); and its directory: the binder's start-time evidence.
    pub start_ms: Option<i64>,
    pub cwd: Option<PathBuf>,
    /// The thread its arguments name (`ServerDef::resumed_id`).
    pub resumed: Option<String>,
}

/// What a connected server said about one thread.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub(super) struct ThreadFacts {
    pub info: Option<ThreadInfo>,
    /// Its run state and when it was seen (Unix ms).
    pub status: Option<(Status, i64)>,
    pub name: Option<String>,
}

/// What a connected server said, for the binder.
#[derive(Debug, Clone, Default)]
pub(super) struct Facts {
    pub threads: HashMap<String, ThreadFacts>,
    /// Threads turning active, oldest first.
    pub activations: VecDeque<Activation>,
    /// Events with a sequence number and when they were sent (Unix ms).
    pub events: VecDeque<(u64, i64, Event)>,
    pub seq: u64,
    /// This connection's number (each connection starts its events at 1).
    pub conn: u64,
    /// Threads the server said no connection holds (closed, or not
    /// loaded), not started, read or seen live since: dropped from
    /// `threads` by [`Facts::prune`].
    pub closed: BTreeSet<String>,
}

impl Facts {
    /// Thread `id`'s run state seen: a thread that is not loaded is closed,
    /// any other state holds it again.
    fn seen(&mut self, id: &str, status: Status) {
        if status == Status::NotLoaded {
            self.closed.insert(id.to_owned());
        } else {
            self.closed.remove(id);
        }
    }

    /// The closed threads dropped, except those in `keep` (a terminal is
    /// bound to them). A later read or event of one adds it again.
    pub fn prune(&mut self, keep: &BTreeSet<String>) {
        let drop: Vec<String> = self.closed.iter().filter(|id| !keep.contains(*id)).cloned().collect();
        for id in drop {
            self.threads.remove(&id);
            self.closed.remove(&id);
        }
    }
}

/// Connections made so far.
static CONNS: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);

type CallTx = mpsc::Sender<(Call, oneshot::Sender<Option<Reply>>)>;

#[derive(Default)]
struct State {
    /// The home's processes the binder named, with when it last did.
    tuis: HashMap<u32, Instant>,
    /// The server pid the path is off for, and why.
    off: Option<(u32, &'static str)>,
    /// Connected: the facts, and the way to call.
    conn: Option<(Facts, CallTx)>,
    task: bool,
}

struct Home {
    def: &'static ServerDef,
    path: PathBuf,
    state: Mutex<State>,
}

pub(super) struct Attach {
    os: Os,
    user_home: PathBuf,
    /// Called when what decorates a terminal may have changed (a thread's
    /// state or name; a connection made or lost).
    changed: Arc<dyn Fn() + Send + Sync>,
    homes: Mutex<HashMap<PathBuf, Arc<Home>>>,
    /// Woken by tests to try a home at once.
    pub(super) kick: Notify,
}

pub(super) fn now_ms() -> i64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_millis() as i64)
}

fn same_path(a: &Path, b: &Path) -> bool {
    a == b || matches!((std::fs::canonicalize(a), std::fs::canonicalize(b)), (Ok(x), Ok(y)) if x == y)
}

/// The server's pid from the home's pid file.
fn server_pid(def: &ServerDef, home: &Path) -> Option<u32> {
    let b = std::fs::read((def.pid_file)(home)).ok()?;
    (def.server_pid)(&b)
}

impl Attach {
    pub fn new(os: Os, user_home: PathBuf, changed: Arc<dyn Fn() + Send + Sync>) -> Arc<Attach> {
        Arc::new(Attach { os, user_home, changed, homes: Mutex::new(HashMap::new()), kick: Notify::new() })
    }

    /// Where process `pid` of an agent with server `def` stands (blocking:
    /// a few process-table and file reads). `None`: its environment is not
    /// readable.
    pub fn discover(&self, def: &ServerDef, pid: u32) -> Option<Link> {
        let (args, env) = (self.os.args_env)(pid)?;
        let home = def.home(yahui_agents::binding::env_var(&env, def.home_var), &self.user_home);
        let sock_ok = yahui_agents::binding::own_socket(&(def.socket)(&home), &(def.private_dir)(self.os.uid), self.os.uid);
        let server = server_pid(def, &home).filter(|_| sock_ok);
        let client = server.is_some_and(|s| (self.os.client_of)(pid, s));
        let since = server.filter(|_| client).and_then(|s| (self.os.start_ms)(s));
        let start_ms = (self.os.start_ms)(pid).map(|p| since.map_or(p, |s| p.max(s)));
        Some(Link { home, server, client, start_ms, cwd: (self.os.cwd)(pid), resumed: (def.resumed_id)(&args) })
    }

    /// Process `pid` of `home` needs the home's server (called every binder
    /// tick for each such process): the home's connection is kept, or
    /// started.
    pub fn need(self: &Arc<Self>, def: &'static ServerDef, home: &Path, pid: u32) {
        let h = {
            let mut homes = self.homes.lock().unwrap();
            homes.entry(home.to_owned()).or_insert_with(|| Arc::new(Home { def, path: home.to_owned(), state: Mutex::new(State::default()) })).clone()
        };
        let start = {
            let mut s = h.state.lock().unwrap();
            s.tuis.insert(pid, Instant::now());
            !std::mem::replace(&mut s.task, true)
        };
        if start {
            tokio::spawn(self.clone().run(h));
        }
    }

    /// `f` of a connected home's facts (`None`: not connected).
    pub fn with_facts<T>(&self, home: &Path, f: impl FnOnce(&Facts) -> T) -> Option<T> {
        let h = self.homes.lock().unwrap().get(home).cloned()?;
        let s = h.state.lock().unwrap();
        s.conn.as_ref().map(|(facts, _)| f(facts))
    }

    /// A thread as a connected home's server described it.
    pub fn thread(&self, home: &Path, id: &str) -> Option<ThreadFacts> {
        self.with_facts(home, |f| f.threads.get(id).cloned()).flatten()
    }

    /// One call on a connected home's server (`None`: not connected, no
    /// answer within [`CALL_WAIT`], or the server refused it).
    pub async fn call(&self, home: &Path, c: Call) -> Option<Reply> {
        let h = self.homes.lock().unwrap().get(home).cloned()?;
        let tx = h.state.lock().unwrap().conn.as_ref().map(|(_, tx)| tx.clone())?;
        let (otx, orx) = oneshot::channel();
        tx.send((c, otx)).await.ok()?;
        tokio::time::timeout(CALL_WAIT, orx).await.ok()?.ok()?
    }

    /// The home's connection, tried again after each loss, until no
    /// terminal named the home for [`IDLE_CLOSE`].
    async fn run(self: Arc<Self>, h: Arc<Home>) {
        let mut backoff = BACKOFF_MIN;
        loop {
            {
                let mut s = h.state.lock().unwrap();
                s.tuis.retain(|_, at| at.elapsed() < IDLE_CLOSE);
                if s.tuis.is_empty() {
                    s.task = false;
                    return;
                }
            }
            match self.attempt(&h).await {
                Ok(()) => backoff = BACKOFF_MIN,
                Err(why) => debug!(reason = why, "agent server: not attached"),
            }
            tokio::select! {
                _ = tokio::time::sleep(backoff) => {}
                _ = self.kick.notified() => {}
            }
            backoff = (backoff * 2).min(BACKOFF_MAX);
        }
    }

    /// One try: the checks, the handshake, then the connection until it is
    /// lost or idle. `Ok`: it was attached (and is not now).
    async fn attempt(&self, h: &Arc<Home>) -> Result<(), &'static str> {
        let def = h.def;
        let (home, uid, os) = (h.path.clone(), self.os.uid, self.os.clone());
        let tuis: Vec<u32> = h.state.lock().unwrap().tuis.keys().copied().collect();
        let off = h.state.lock().unwrap().off;
        // Blocking reads: the socket, the pid, and a client among the
        // home's processes (never first).
        let checked = tokio::task::spawn_blocking(move || {
            let sock = (def.socket)(&home);
            if !yahui_agents::binding::own_socket(&sock, &(def.private_dir)(uid), uid) {
                return Err("no_socket");
            }
            let pid = server_pid(def, &home).ok_or("no_server_pid")?;
            if off.is_some_and(|(p, _)| p == pid) {
                return Err("off");
            }
            if !tuis.iter().any(|t| (os.client_of)(*t, pid)) {
                return Err("no_client");
            }
            Ok((sock, pid))
        })
        .await
        .map_err(|_| "task")??;
        let (sock, pid) = checked;
        let stream = tokio::net::UnixStream::connect(&sock).await.map_err(|_| "connect")?;
        let (mut ws, _) = tokio_tungstenite::client_async("ws://localhost/", stream).await.map_err(|_| "handshake")?;
        let off = |why: &'static str, version: Option<&str>| {
            info!(reason = why, version, "agent server: the path is off until the server restarts");
            h.state.lock().unwrap().off = Some((pid, why));
            why
        };
        ws.send(Message::text((def.initialize)(1, env!("CARGO_PKG_VERSION")))).await.map_err(|_| "lost")?;
        let hello = loop {
            let msg = tokio::time::timeout(CALL_WAIT, ws.next()).await.map_err(|_| off("no_answer", None))?;
            let Some(Ok(msg)) = msg else { return Err("lost") };
            let Message::Text(text) = msg else { continue };
            match (def.parse)(text.as_str()) {
                Ok(Incoming::Response { id: 1, result: Ok(v) }) => break (def.hello)(&v).map_err(|Shape(w)| off(w, None))?,
                Ok(Incoming::Response { id: 1, result: Err(_) }) => return Err(off("refused", None)),
                Ok(_) => continue,
                Err(Shape(w)) => return Err(off(w, None)),
            }
        };
        let version = Some(hello.version.as_str());
        if def.first(&hello) {
            let _ = ws.close(None).await;
            return Err(off("first", version));
        }
        if !same_path(&hello.home, &h.path) {
            let _ = ws.close(None).await;
            return Err(off("other_home", version));
        }
        if !(def.known_version)(&hello.version) {
            let _ = ws.close(None).await;
            return Err(off("unknown_version", version));
        }
        ws.send(Message::text((def.initialized)())).await.map_err(|_| "lost")?;
        let (tx, mut rx) = mpsc::channel(PENDING_MAX);
        let facts = Facts { conn: CONNS.fetch_add(1, std::sync::atomic::Ordering::Relaxed) + 1, ..Facts::default() };
        h.state.lock().unwrap().conn = Some((facts, tx));
        info!(version, "agent server: attached");
        (self.changed)();
        let this_home = h.path.clone();
        let loaded = self.load(&this_home);
        let end = self.serve(h, &mut ws, &mut rx, loaded).await;
        h.state.lock().unwrap().conn = None;
        (self.changed)();
        match end {
            End::Lost => info!("agent server: connection lost"),
            End::Idle => {
                let _ = ws.close(None).await;
            }
            End::Shape(w) => {
                let _ = ws.close(None).await;
                off(w, version);
            }
        }
        Ok(())
    }

    /// The threads the server has loaded, each read (after attaching).
    async fn load(&self, home: &Path) {
        let mut cursor = None;
        let mut ids = Vec::new();
        loop {
            let Some(Reply::LoadedThreads { ids: page, next }) = self.call(home, Call::LoadedThreads { cursor }).await else { return };
            ids.extend(page);
            match next {
                Some(n) if ids.len() < 4096 => cursor = Some(n),
                _ => break,
            }
        }
        for id in ids {
            self.read_thread(home, &id).await;
        }
    }

    /// One thread read and kept in a connected home's facts (its run state
    /// and name only where no event gave them yet).
    pub async fn read_thread(&self, home: &Path, id: &str) -> Option<ThreadInfo> {
        let Some(Reply::Thread(info)) = self.call(home, Call::Thread { thread_id: id.to_owned() }).await else { return None };
        let changed = self.update(home, |f| {
            let t = f.threads.entry(info.id.clone()).or_default();
            t.status.get_or_insert((info.status, now_ms()));
            if t.name.is_none() {
                t.name = info.name.clone();
            }
            t.info = Some(info.clone());
            let status = t.status.map_or(info.status, |(s, _)| s);
            f.seen(&info.id, status);
            true
        });
        if changed {
            (self.changed)();
        }
        Some(info)
    }

    /// `f` on a connected home's facts; whether it says something changed.
    fn update(&self, home: &Path, f: impl FnOnce(&mut Facts) -> bool) -> bool {
        let Some(h) = self.homes.lock().unwrap().get(home).cloned() else { return false };
        let mut s = h.state.lock().unwrap();
        s.conn.as_mut().is_some_and(|(facts, _)| f(facts))
    }

    /// The connection: frames in, calls out, until lost, idle or a shape
    /// the adapter does not read. `load` runs alongside.
    async fn serve<S>(&self, h: &Arc<Home>, ws: &mut tokio_tungstenite::WebSocketStream<S>, rx: &mut mpsc::Receiver<(Call, oneshot::Sender<Option<Reply>>)>, load: impl std::future::Future<Output = ()>) -> End
    where
        S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin,
    {
        let def = h.def;
        let mut pending: HashMap<u64, (Call, oneshot::Sender<Option<Reply>>)> = HashMap::new();
        let mut next_id = 1u64;
        let mut idle = tokio::time::interval(Duration::from_secs(5));
        tokio::pin!(load);
        let mut loading = true;
        loop {
            tokio::select! {
                _ = &mut load, if loading => loading = false,
                msg = ws.next() => {
                    let text = match msg {
                        Some(Ok(Message::Text(t))) => t,
                        Some(Ok(Message::Close(_))) | Some(Err(_)) | None => return End::Lost,
                        Some(Ok(_)) => continue,
                    };
                    match (def.parse)(text.as_str()) {
                        Ok(Incoming::Response { id, result }) => {
                            let Some((call, tx)) = pending.remove(&id) else { continue };
                            match result {
                                Ok(v) => match (def.reply)(&call, &v) {
                                    Ok(r) => { let _ = tx.send(Some(r)); }
                                    Err(Shape(w)) => return End::Shape(w),
                                },
                                Err(e) if e.unknown_method() => return End::Shape("unknown_method"),
                                Err(_) => { let _ = tx.send(None); }
                            }
                        }
                        Ok(Incoming::Event { event: Event::Deprecated, .. }) => return End::Shape("deprecated"),
                        Ok(Incoming::Event { event, at_ms }) => self.event(&h.path, event, at_ms.unwrap_or_else(now_ms)),
                        // Never answered.
                        Ok(Incoming::Request) => {}
                        Err(Shape(w)) => return End::Shape(w),
                    }
                }
                Some((call, tx)) = rx.recv() => {
                    if pending.len() >= PENDING_MAX {
                        let _ = tx.send(None);
                        continue;
                    }
                    next_id += 1;
                    let frame = (def.request)(next_id, &call);
                    pending.insert(next_id, (call, tx));
                    if ws.send(Message::text(frame)).await.is_err() {
                        return End::Lost;
                    }
                }
                _ = idle.tick() => {
                    pending.retain(|_, (_, tx)| !tx.is_closed());
                    let mut s = h.state.lock().unwrap();
                    s.tuis.retain(|_, at| at.elapsed() < IDLE_CLOSE);
                    if s.tuis.is_empty() {
                        return End::Idle;
                    }
                }
            }
        }
    }

    /// One notification into the home's facts.
    fn event(&self, home: &Path, event: Event, at: i64) {
        let changed = self.update(home, |f| {
            let changed = match &event {
                Event::Started(info) => {
                    let t = f.threads.entry(info.id.clone()).or_default();
                    t.status = Some((info.status, at));
                    t.name = info.name.clone();
                    t.info = Some(info.clone());
                    f.seen(&info.id, info.status);
                    true
                }
                Event::Status { thread_id, status } => {
                    let t = f.threads.entry(thread_id.clone()).or_default();
                    let was_active = matches!(t.status, Some((Status::Active { .. }, _)));
                    if matches!(status, Status::Active { .. }) && !was_active {
                        f.activations.push_back(Activation { thread_id: thread_id.clone(), at_ms: at });
                        if f.activations.len() > ACTIVATIONS_KEPT {
                            f.activations.pop_front();
                        }
                    }
                    let changed = t.status.map(|(s, _)| s) != Some(*status);
                    t.status = Some((*status, at));
                    f.seen(thread_id, *status);
                    changed
                }
                Event::Name { thread_id, name } => {
                    let t = f.threads.entry(thread_id.clone()).or_default();
                    std::mem::replace(&mut t.name, name.clone()) != *name
                }
                Event::Closed { thread_id } => {
                    f.closed.insert(thread_id.clone());
                    false
                }
                Event::ResumeMark { .. } => false,
                Event::Deprecated | Event::Other => return false,
            };
            f.seq += 1;
            f.events.push_back((f.seq, at, event));
            if f.events.len() > EVENTS_KEPT {
                f.events.pop_front();
            }
            changed
        });
        if changed {
            (self.changed)();
        }
    }

    /// The closed threads of a connected home's facts dropped, except
    /// those terminals are bound to (`keep`).
    pub fn prune(&self, home: &Path, keep: &BTreeSet<String>) {
        self.update(home, |f| {
            f.prune(keep);
            false
        });
    }

    /// The pid a home's path is off for, and why.
    #[cfg(test)]
    pub fn off(&self, home: &Path) -> Option<(u32, &'static str)> {
        self.homes.lock().unwrap().get(home)?.state.lock().unwrap().off
    }
}

/// How a connection ended.
enum End {
    Lost,
    Idle,
    Shape(&'static str),
}

/// With the fake server of `crate::fake::app_server`: these open sockets
/// (under `/private/tmp/yahui-test/agent-server/`), so they run on a test
/// machine only.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::fake::app_server::{AppServer, Script};
    use serde_json::json;
    use std::sync::atomic::{AtomicBool, Ordering::SeqCst};

    const T1: &str = "019b2c4e-1a00-7000-8000-000000000001";
    /// A 0.178 terminal app (the binder's tests attach to 0.177 ones).
    const TUI: &str = "codex-tui/0.178.0 (Mac OS 15.0; arm64) unknown (codex-tui; 0.178.0)";

    fn def() -> &'static ServerDef {
        &yahui_agents::codex_server::SERVER
    }

    /// Every process has `home` as its agent home; `client` says whether it
    /// is a client of the server; `uid_shift` pretends another user.
    fn os(home: &Path, client: Arc<AtomicBool>, uid_shift: u32) -> Os {
        let env = vec![format!("CODEX_HOME={}", home.display())];
        Os {
            args_env: Arc::new(move |_| Some((vec!["codex".into()], env.clone()))),
            client_of: Arc::new(move |_, _| client.load(SeqCst)),
            // SAFETY: getuid cannot fail.
            uid: unsafe { libc::getuid() } + uid_shift,
            start_ms: Arc::new(|_| Some(1_765_000_000_000)),
            cwd: Arc::new(|_| Some("/Users/example/project".into())),
        }
    }

    fn script(home: &Path, user_agent: &str) -> Script {
        Script { user_agent: user_agent.into(), home: home.into(), threads: vec![(T1.into(), "/Users/example/project".into(), Some("Fix the parser".into()), "idle".into())], ..Script::default() }
    }

    fn attach(home: &Path, client: Arc<AtomicBool>) -> Arc<Attach> {
        Attach::new(os(home, client, 0), "/Users/example".into(), Arc::new(|| {}))
    }

    async fn until(what: &str, f: impl Fn() -> bool) {
        for _ in 0..100 {
            if f() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("timed out: {what}");
    }

    async fn stays(what: &str, f: impl Fn() -> bool) {
        for _ in 0..12 {
            assert!(f(), "{what}");
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }

    /// Never first, on the first try and on a reconnect; the handshake as
    /// `yahui` with the opt-out list; the loaded threads read; status, name
    /// and activations from events; a server request left unanswered; a
    /// loss without a close frame drops every fact at once.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn attaches_only_after_a_client_and_follows_the_server() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/agent-server/attach/home/app-server-control/app-server-control.sock");
        let home = Path::new("/private/tmp/yahui-test/agent-server/attach/home");
        let srv = AppServer::start(home, &(def().socket)(home), script(home, TUI));
        let client = Arc::new(AtomicBool::new(false));
        let a = attach(home, client.clone());
        assert_eq!(a.discover(def(), 4242), Some(Link { home: home.into(), server: Some(std::process::id()), client: false, start_ms: Some(1_765_000_000_000), cwd: Some("/Users/example/project".into()), resumed: None }));
        a.need(def(), home, 4242);
        stays("no connection while no process is a client", || *srv.conns.lock().unwrap() == 0).await;
        client.store(true, SeqCst);
        a.kick.notify_one();
        until("the thread read", || a.thread(home, T1).is_some_and(|t| t.info.is_some())).await;
        let t = a.thread(home, T1).unwrap();
        assert_eq!((t.status.map(|s| s.0), t.name.as_deref()), (Some(Status::Idle), Some("Fix the parser")));
        let first = srv.got.lock().unwrap()[0].clone();
        assert_eq!(first["params"]["clientInfo"]["name"], "yahui");
        assert!(first["params"]["capabilities"]["optOutNotificationMethods"].as_array().unwrap().contains(&json!("remoteControl/status/changed")));
        assert_eq!(srv.methods(), ["initialize", "initialized", "thread/loaded/list", "thread/read"]);

        srv.send(json!({"method": "thread/status/changed", "params": {"threadId": T1, "status": {"type": "active", "activeFlags": ["waitingOnApproval"]}}, "emittedAtMs": 1_765_000_000_000i64}));
        srv.send(json!({"method": "thread/name/updated", "params": {"threadId": T1, "threadName": "Parser fixed"}}));
        until("the events", || a.thread(home, T1).is_some_and(|t| t.name.as_deref() == Some("Parser fixed"))).await;
        assert_eq!(a.thread(home, T1).unwrap().status, Some((Status::Active { waiting: true }, 1_765_000_000_000)));
        assert_eq!(a.with_facts(home, |f| f.activations.iter().map(|x| x.thread_id.clone()).collect::<Vec<_>>()), Some(vec![T1.to_owned()]));

        srv.send(json!({"id": 77, "method": "item/tool/requestUserInput", "params": {"threadId": T1}}));
        stays("a server request gets no answer", || srv.got.lock().unwrap().len() == 4).await;

        client.store(false, SeqCst);
        srv.drop_conn();
        until("the facts dropped", || a.thread(home, T1).is_none()).await;
        stays("no reconnect while no process is a client", || *srv.conns.lock().unwrap() == 1).await;
        client.store(true, SeqCst);
        a.kick.notify_one();
        until("the reconnect", || a.thread(home, T1).is_some()).await;
        assert_eq!(srv.methods().iter().filter(|m| *m == "initialize").count(), 2);
    }

    /// Yahui first, an unknown version, another home, a shape the adapter
    /// does not read: the path goes off for that server's pid and the home
    /// is not tried again.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_path_goes_off_until_the_server_restarts() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/agent-server/first/home/app-server-control/app-server-control.sock");
        let _ = std::fs::remove_file("/private/tmp/yahui-test/agent-server/version/home/app-server-control/app-server-control.sock");
        let _ = std::fs::remove_file("/private/tmp/yahui-test/agent-server/other/home/app-server-control/app-server-control.sock");
        let _ = std::fs::remove_file("/private/tmp/yahui-test/agent-server/shape/home/app-server-control/app-server-control.sock");
        let cases = [
            ("/private/tmp/yahui-test/agent-server/first/home", "yahui/0.177.3 (Mac OS 15.0; arm64) unknown (yahui; 0.1.0)", None, "first"),
            ("/private/tmp/yahui-test/agent-server/version/home", "codex-tui/0.180.0 (Mac OS 15.0; arm64) unknown (codex-tui; 0.180.0)", None, "unknown_version"),
            ("/private/tmp/yahui-test/agent-server/other/home", TUI, Some("/Users/example/.codex"), "other_home"),
        ];
        for (home, ua, other, why) in cases {
            let home = Path::new(home);
            let mut s = script(home, ua);
            if let Some(o) = other {
                s.home = o.into();
            }
            let srv = AppServer::start(home, &(def().socket)(home), s);
            let a = attach(home, Arc::new(AtomicBool::new(true)));
            a.need(def(), home, 4242);
            until(why, || a.off(home).is_some()).await;
            assert_eq!(a.off(home), Some((std::process::id(), why)));
            a.kick.notify_one();
            stays("not tried again", || *srv.conns.lock().unwrap() == 1 && srv.methods() == ["initialize"]).await;
        }
        let home = Path::new("/private/tmp/yahui-test/agent-server/shape/home");
        let srv = AppServer::start(home, &(def().socket)(home), script(home, TUI));
        let a = attach(home, Arc::new(AtomicBool::new(true)));
        a.need(def(), home, 4242);
        until("attached", || a.thread(home, T1).is_some()).await;
        srv.send(json!({"method": "thread/status/changed", "params": {"threadId": T1, "status": {"type": "sleeping"}}}));
        until("off", || a.off(home).is_some()).await;
        assert_eq!(a.off(home), Some((std::process::id(), "status_type")));
        assert!(a.thread(home, T1).is_none());
        a.kick.notify_one();
        stays("not tried again", || *srv.conns.lock().unwrap() == 1).await;
    }

    /// Discovery: the server of the process's own home, only through the
    /// user's own socket; no socket in the home; another user; a control
    /// directory that is a link; a process that is no client (embedded).
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn discovery_finds_only_the_users_own_server() {
        use std::os::unix::fs::symlink;
        let _ = std::fs::remove_file("/private/tmp/yahui-test/agent-server/found/home/app-server-control/app-server-control.sock");
        let home = Path::new("/private/tmp/yahui-test/agent-server/found/home");
        let _srv = AppServer::start(home, &(def().socket)(home), script(home, TUI));
        let yes = Arc::new(AtomicBool::new(true));
        let me = Some(std::process::id());
        let found = |home: &Path, client: &Arc<AtomicBool>, shift: u32| Attach::new(os(home, client.clone(), shift), "/Users/example".into(), Arc::new(|| {})).discover(def(), 4242).unwrap();
        assert_eq!(found(home, &yes, 0), Link { home: home.into(), server: me, client: true, start_ms: Some(1_765_000_000_000), cwd: Some("/Users/example/project".into()), resumed: None });
        // Embedded: no client of the server.
        assert_eq!(found(home, &Arc::new(AtomicBool::new(false)), 0).client, false);
        // Another user's socket.
        assert_eq!(found(home, &yes, 1).server, None);
        // A client of a server that started after it: from the server's
        // start (the terminal app waited for it); not a client: its own.
        let later = |client: bool| {
            let me = std::process::id();
            let os = Os { start_ms: Arc::new(move |pid| Some(if pid == me { 1_765_000_003_800 } else { 1_765_000_000_000 })), ..os(home, Arc::new(AtomicBool::new(client)), 0) };
            Attach::new(os, "/Users/example".into(), Arc::new(|| {})).discover(def(), 4242).unwrap().start_ms
        };
        assert_eq!(later(true), Some(1_765_000_003_800));
        assert_eq!(later(false), Some(1_765_000_000_000));
        // A home without a socket (the process's own home is another one).
        let bare = Path::new("/private/tmp/yahui-test/agent-server/found/bare");
        std::fs::create_dir_all(bare.join("app-server-daemon")).unwrap();
        std::fs::write(bare.join("app-server-daemon/daemon.pid"), json!({"pid": std::process::id()}).to_string()).unwrap();
        assert_eq!(found(bare, &yes, 0), (Link { home: bare.into(), server: None, client: false, ..found(home, &yes, 0) }));
        // The control directory is a link to the real one.
        let linked = Path::new("/private/tmp/yahui-test/agent-server/found/linked");
        std::fs::create_dir_all(linked.join("app-server-daemon")).unwrap();
        std::fs::write(linked.join("app-server-daemon/daemon.pid"), json!({"pid": std::process::id()}).to_string()).unwrap();
        let _ = symlink(home.join("app-server-control"), linked.join("app-server-control"));
        assert_eq!(found(linked, &yes, 0).server, None);
        // The binding module's own check of this pair of processes: the
        // test process is not a client of itself.
        assert!(!yahui_agents::binding::client_of(std::process::id(), std::process::id()));
    }
}
