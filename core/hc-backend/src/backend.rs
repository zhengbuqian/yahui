//! One core session: connects in framed mode (one connection for calls,
//! the event stream and attach streams), keeps the local terminals and
//! the `herdr-app` document current, and reconnects when the line drops or
//! goes quiet. A core restart keeps terminal ids; it is told apart from a
//! dropped line by the core's pid (`server.status`).

use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use hc_client::client::Client;
use hc_client::events::Notification;
use hc_client::{Error as HcError, wire};
use serde_json::{Value, json};
use tokio::sync::{Notify, watch};

use crate::arrange::{self, Arrangement, Context};
use crate::document::{self, DocSnapshot};
use crate::repo::{self, RepoInfo};
use crate::terminals::{Store, Terminals, live_cwd};

pub const DOC_NAME: &str = herdr_app_doc::DOC_NAME;

#[derive(Clone, Debug)]
pub struct Config {
    /// The core's socket; `None`: found as herdr-core finds it ([`crate::paths`]).
    pub socket: Option<PathBuf>,
    /// This user's home (unnamed workspaces in it are called `~`).
    pub home: PathBuf,
    /// Where `worktree.create` puts new worktrees; `None`: herdr-app's setting
    /// or its default `~/.herdr/worktrees` ([`repo::default_worktree_root`]).
    pub worktree_root: Option<PathBuf>,
    /// No event and no heartbeat for this long: the line is dead, reconnect.
    /// The core sends a heartbeat every 15 s when idle.
    pub quiet_timeout: Duration,
    /// How long one API call may take.
    pub call_timeout: Duration,
    /// First delay between reconnect attempts (doubles up to 5 s).
    pub reconnect_delay: Duration,
    /// How long a live terminal labeled into a workspace stays shown in no
    /// pane of the document before this backend adopts it (writes it into the
    /// document and keeps it): the client that labeled it places it itself
    /// meanwhile. See [`crate::adopt`].
    pub adopt_after: Duration,
}

impl Default for Config {
    fn default() -> Self {
        Config {
            socket: None,
            home: std::env::var_os("HOME").map(PathBuf::from).unwrap_or_else(|| "/".into()),
            worktree_root: None,
            quiet_timeout: Duration::from_secs(40),
            call_timeout: Duration::from_secs(30),
            reconnect_delay: Duration::from_millis(100),
            adopt_after: Duration::from_secs(5),
        }
    }
}

/// Which core this is: `id` survives restarts, `pid` does not.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CoreIdentity {
    pub id: String,
    pub name: String,
    pub version: String,
    pub pid: u32,
}

/// Everything this backend knows, as of `revision`.
#[derive(Clone, Debug, Default)]
pub struct Snapshot {
    pub revision: u64,
    pub connected: bool,
    pub core: Option<CoreIdentity>,
    /// Times a new core process was found after a reconnect.
    pub restarts: u64,
    /// Times the session was established (1 after the first connect).
    pub sessions: u64,
    pub terminals: Terminals,
    pub seq: u64,
    pub document: DocSnapshot,
    pub repos: HashMap<String, Option<RepoInfo>>,
    pub hello_features: Vec<String>,
}

#[derive(Debug)]
pub enum ConnectError {
    Socket(String),
    Io(std::io::Error),
    Core(HcError),
    Timeout(&'static str),
}

impl std::fmt::Display for ConnectError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            ConnectError::Socket(s) => write!(f, "socket: {s}"),
            ConnectError::Io(e) => write!(f, "cannot reach the core: {e}"),
            ConnectError::Core(e) => write!(f, "core: {e}"),
            ConnectError::Timeout(what) => write!(f, "core did not answer {what}"),
        }
    }
}

impl std::error::Error for ConnectError {}

pub(crate) struct Inner {
    pub(crate) config: Config,
    socket: PathBuf,
    client: Mutex<Option<Arc<Client>>>,
    state: Mutex<Snapshot>,
    changes: watch::Sender<u64>,
    stop: Notify,
    stopped: std::sync::atomic::AtomicBool,
    repo_asking: Mutex<HashSet<String>>,
    /// One structural write at a time (they would only conflict with each other).
    pub(crate) write_lock: tokio::sync::Mutex<()>,
    pub(crate) write_hook: Mutex<Option<WriteHook>>,
}

impl Inner {
    fn new(config: Config, socket: PathBuf) -> Arc<Inner> {
        let (changes, _) = watch::channel(0);
        Arc::new(Inner {
            config,
            socket,
            client: Mutex::new(None),
            state: Mutex::new(Snapshot::default()),
            changes,
            stop: Notify::new(),
            stopped: false.into(),
            repo_asking: Mutex::default(),
            write_lock: tokio::sync::Mutex::new(()),
            write_hook: Mutex::new(None),
        })
    }
}

/// Runs between a write's `doc.get` and its `doc.set` (attempt 0, then 1).
pub type WriteHook = Arc<dyn Fn(u32) -> std::pin::Pin<Box<dyn std::future::Future<Output = ()> + Send>> + Send + Sync>;

/// A herdr-core backend: a client of this machine's core that shares its
/// layout document with herdr-app.
#[derive(Clone)]
pub struct Backend {
    pub(crate) inner: Arc<Inner>,
}

struct Session {
    client: Arc<Client>,
    events: hc_client::Stream,
}

impl Backend {
    /// Connects (the first connection must succeed), then keeps the session
    /// alive in the background until [`Backend::shutdown`].
    pub async fn connect(config: Config) -> Result<Backend, ConnectError> {
        let socket = match &config.socket {
            Some(s) => s.clone(),
            None => crate::paths::socket_path(&crate::paths::ProcessEnv).map_err(ConnectError::Socket)?,
        };
        let inner = Inner::new(config, socket);
        let session = establish(&inner).await?;
        tokio::spawn(run(inner.clone(), session));
        let b = Backend { inner };
        tokio::spawn(crate::adopt::run(b.clone()));
        Ok(b)
    }

    pub(crate) fn stopped(&self) -> bool {
        self.inner.stopped.load(std::sync::atomic::Ordering::SeqCst)
    }

    pub fn snapshot(&self) -> Snapshot {
        self.inner.state.lock().unwrap().clone()
    }

    /// The arrangement now (see [`crate::arrange`]).
    pub fn arrangement(&self) -> Arrangement {
        let s = self.inner.state.lock().unwrap();
        let cx = Context { home: self.inner.config.home.to_string_lossy().into_owned(), repos: s.repos.clone() };
        arrange::arrange(&s.document.state, &s.terminals, &cx)
    }

    /// Changes to the revision on every change of terminals, document,
    /// repository facts or connection.
    pub fn changes(&self) -> watch::Receiver<u64> {
        self.inner.changes.subscribe()
    }

    /// Waits until `f` holds for the arrangement, or `timeout`.
    pub async fn wait_for<T>(&self, timeout: Duration, mut f: impl FnMut(&Arrangement, &Snapshot) -> Option<T>) -> Option<T> {
        let mut rx = self.changes();
        let deadline = tokio::time::Instant::now() + timeout;
        loop {
            rx.borrow_and_update();
            if let Some(v) = f(&self.arrangement(), &self.snapshot()) {
                return Some(v);
            }
            match tokio::time::timeout_at(deadline, rx.changed()).await {
                Ok(Ok(())) => {}
                _ => return f(&self.arrangement(), &self.snapshot()),
            }
        }
    }

    /// The runtime epoch: changes when the core process changes.
    pub fn epoch(&self) -> Option<String> {
        self.inner.state.lock().unwrap().core.as_ref().map(|c| format!("{}-{}", c.id, c.pid))
    }

    /// The current connection, or `runtime_offline`.
    pub fn client(&self) -> Result<Arc<Client>, yahui_protocol::ApiError> {
        self.inner.client.lock().unwrap().clone().ok_or_else(crate::error::offline)
    }

    pub(crate) async fn call(&self, method: &str, params: Value) -> Result<Value, yahui_protocol::ApiError> {
        let client = self.client()?;
        match tokio::time::timeout(self.inner.config.call_timeout, client.call_raw(method, params)).await {
            Ok(r) => r.map_err(|e| crate::error::from_core(method, e)),
            Err(_) => Err(crate::error::outcome_unknown(method)),
        }
    }

    pub(crate) fn update(&self, f: impl FnOnce(&mut Snapshot)) {
        update(&self.inner, f);
    }

    /// Stops the background session and closes the connection.
    pub async fn shutdown(&self) {
        self.inner.stopped.store(true, std::sync::atomic::Ordering::SeqCst);
        self.inner.stop.notify_waiters();
        self.inner.stop.notify_one();
        *self.inner.client.lock().unwrap() = None;
        update(&self.inner, |s| s.connected = false);
    }

    /// Test hook: called between reading and writing the document, to let
    /// another writer in.
    #[doc(hidden)]
    pub fn set_write_hook(&self, hook: Option<WriteHook>) {
        *self.inner.write_hook.lock().unwrap() = hook;
    }

    pub(crate) fn home(&self) -> String {
        self.inner.config.home.to_string_lossy().into_owned()
    }

    pub(crate) fn worktree_root(&self) -> PathBuf {
        self.inner.config.worktree_root.clone().unwrap_or_else(|| repo::default_worktree_root(&self.inner.config.home))
    }

    /// Asks git about a folder now (bypassing the cache) and caches the answer.
    pub async fn refresh_repo(&self, folder: &str) -> Option<RepoInfo> {
        let info = repo::repo_info(folder).await.ok().flatten();
        let f = folder.to_owned();
        let i = info.clone();
        self.update(move |s| {
            s.repos.insert(f, i);
        });
        info
    }
}

fn update(inner: &Inner, f: impl FnOnce(&mut Snapshot)) {
    let revision = {
        let mut s = inner.state.lock().unwrap();
        f(&mut s);
        s.revision += 1;
        s.revision
    };
    inner.changes.send_replace(revision);
}

async fn timed<T>(inner: &Inner, what: &'static str, f: impl std::future::Future<Output = Result<T, HcError>>) -> Result<T, ConnectError> {
    match tokio::time::timeout(inner.config.call_timeout, f).await {
        Ok(r) => r.map_err(ConnectError::Core),
        Err(_) => Err(ConnectError::Timeout(what)),
    }
}

/// Connect, `hello`, `events.subscribe` (unfiltered: terminals and every
/// document change), then read the document: schema/README.md "Subscribe
/// before reading".
async fn establish(inner: &Arc<Inner>) -> Result<Session, ConnectError> {
    let stream = tokio::net::UnixStream::connect(&inner.socket).await.map_err(ConnectError::Io)?;
    let (r, w) = stream.into_split();
    establish_on(inner, r, w).await
}

async fn establish_on<R, W>(inner: &Arc<Inner>, r: R, w: W) -> Result<Session, ConnectError>
where
    R: tokio::io::AsyncRead + Unpin + Send + 'static,
    W: tokio::io::AsyncWrite + Unpin + Send + 'static,
{
    let (client, hello) = timed(inner, "hello", Client::framed(r, w)).await?;
    let client = Arc::new(client);
    let status = timed(inner, "server.status", client.call_raw("server.status", json!({}))).await?;
    let core = CoreIdentity {
        id: hello.core.id.clone(),
        name: hello.core.name.clone(),
        version: hello.version.clone(),
        pid: status["pid"].as_u64().unwrap_or(0) as u32,
    };
    let (store, events) = subscribe(inner, &client).await?;
    let doc = read_document(inner, &client).await?;
    *inner.client.lock().unwrap() = Some(client.clone());
    update(inner, |s| {
        if s.core.as_ref().is_some_and(|c| c.pid != core.pid || c.id != core.id) {
            s.restarts += 1;
        }
        s.core = Some(core);
        s.sessions += 1;
        s.connected = true;
        s.seq = store.seq;
        s.terminals = store.terminals;
        s.document = doc;
        s.hello_features = hello.features.clone();
    });
    ask_repos(inner, &HashSet::new());
    Ok(Session { client, events })
}

/// `events.subscribe` (unfiltered): the snapshot as a store, and the stream
/// of what follows it.
async fn subscribe(inner: &Inner, client: &Client) -> Result<(Store, hc_client::Stream), ConnectError> {
    let mut sub = timed(inner, "events.subscribe", client.call_raw("events.subscribe", json!({}))).await?;
    let seq = sub["seq"].as_u64().unwrap_or(0);
    let channel = sub["channel"].as_u64().ok_or(ConnectError::Timeout("events.subscribe: no channel"))? as u32;
    let events = client.stream(channel);
    let records = match sub["terminals"].take() {
        Value::Array(records) => records,
        _ => Vec::new(),
    };
    Ok((Store::from_snapshot(seq, records), events))
}

/// Subscribes again on the same connection after an event that did not
/// decode: the fresh snapshot replaces the store (as a `missed` does), the
/// old channel is closed, and the document is read again. Records of the
/// snapshot that do not decode are left out one by one, so a record that
/// stays bad cannot bring this back by itself.
async fn resubscribe(inner: &Arc<Inner>, session: &mut Session) -> Result<(), ConnectError> {
    let (store, events) = subscribe(inner, &session.client).await?;
    let _ = session.events.send(wire::CLOSE, b"");
    session.events = events;
    let doc = read_document(inner, &session.client).await?;
    update(inner, |s| {
        s.seq = store.seq;
        s.terminals = store.terminals;
        s.document = doc;
    });
    ask_repos(inner, &HashSet::new());
    Ok(())
}

async fn read_document(inner: &Inner, client: &Client) -> Result<DocSnapshot, ConnectError> {
    let got = timed(inner, "doc.get", client.call_raw("doc.get", json!({"name": DOC_NAME}))).await?;
    Ok(DocSnapshot { state: document::classify(got["value"].clone()), version: got["version"].as_u64().unwrap_or(0) })
}

/// Keeps the session going; reconnects with backoff when it ends.
async fn run(inner: Arc<Inner>, mut session: Session) {
    loop {
        pump(&inner, &mut session).await;
        *inner.client.lock().unwrap() = None;
        if inner.stopped.load(std::sync::atomic::Ordering::SeqCst) {
            return;
        }
        update(&inner, |s| s.connected = false);
        let mut delay = inner.config.reconnect_delay;
        session = loop {
            tokio::select! {
                _ = tokio::time::sleep(delay) => {}
                _ = inner.stop.notified() => return,
            }
            if inner.stopped.load(std::sync::atomic::Ordering::SeqCst) {
                return;
            }
            match establish(&inner).await {
                Ok(s) => break s,
                Err(_) => delay = (delay * 2).min(Duration::from_secs(5)),
            }
        };
    }
}

/// Applies the event stream until it ends or goes quiet.
async fn pump(inner: &Arc<Inner>, session: &mut Session) {
    let mut buf: Vec<u8> = Vec::new();
    loop {
        let frame = tokio::select! {
            f = session.events.recv() => f,
            _ = tokio::time::sleep(inner.config.quiet_timeout) => return,
            _ = inner.stop.notified() => return,
        };
        let Some(frame) = frame else { return };
        if frame.kind == wire::CLOSE {
            return;
        }
        if frame.kind != wire::DATA {
            continue;
        }
        let _ = session.events.credit(frame.payload.len() as u32);
        buf.extend_from_slice(&frame.payload);
        let mut lines = Vec::new();
        while let Some(at) = buf.iter().position(|b| *b == b'\n') {
            let line: Vec<u8> = buf.drain(..=at).collect();
            lines.push(line);
        }
        let mut reread = false;
        let mut moved = HashSet::new();
        let mut changed = false;
        let mut stale = false;
        {
            let mut s = inner.state.lock().unwrap();
            let mut store = Store { seq: s.seq, terminals: std::mem::take(&mut s.terminals) };
            for line in lines {
                let note = match serde_json::from_slice::<Notification>(&line) {
                    Ok(note) => note,
                    Err(e) => {
                        // Not a notification this client reads (its own
                        // method and seq fields): nothing in the store
                        // depends on it.
                        tracing::warn!(category = ?e.classify(), line = e.line(), column = e.column(),
                            "skipped an event-stream line that does not decode");
                        continue;
                    }
                };
                let applied = store.apply(note, DOC_NAME);
                reread |= applied.document;
                changed |= applied.terminals;
                for a in applied.moved {
                    if let Some(t) = store.terminals.get(&a) {
                        moved.insert(live_cwd(t).to_owned());
                    }
                }
                if applied.resubscribe {
                    stale = true;
                    break;
                }
            }
            s.seq = store.seq;
            s.terminals = store.terminals;
        }
        if stale {
            buf.clear();
            if resubscribe(inner, session).await.is_err() {
                return;
            }
            continue;
        }
        if changed {
            update(inner, |_| {});
        }
        if reread {
            match read_document(inner, &session.client).await {
                Ok(doc) => update(inner, |s| s.document = doc),
                Err(_) => return,
            }
        }
        if changed || reread {
            ask_repos(inner, &moved);
        }
    }
}

/// Asks git about every folder the arrangement needs that is not cached
/// (and again about `stale` ones), in the background.
fn ask_repos(inner: &Arc<Inner>, stale: &HashSet<String>) {
    let wanted: Vec<String> = {
        let s = inner.state.lock().unwrap();
        let mut folders: HashSet<String> = s.terminals.values().map(|t| live_cwd(t).to_owned()).collect();
        if let Some(doc) = s.document.state.document() {
            folders.extend(doc.spaces().iter().filter_map(|sp| sp.folder.clone()));
        }
        folders
            .into_iter()
            .filter(|f| !f.is_empty() && (!s.repos.contains_key(f) || stale.contains(f)))
            .collect()
    };
    for folder in wanted {
        if !inner.repo_asking.lock().unwrap().insert(folder.clone()) {
            continue;
        }
        let inner = inner.clone();
        tokio::spawn(async move {
            let answer = repo::repo_info(&folder).await;
            inner.repo_asking.lock().unwrap().remove(&folder);
            if let Ok(info) = answer {
                let changed = inner.state.lock().unwrap().repos.get(&folder) != Some(&info);
                if changed {
                    update(&inner, |s| {
                        s.repos.insert(folder, info);
                    });
                }
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};

    fn raw(address: &str) -> Value {
        // No folder: nothing to ask git about.
        json!({"address": address, "argv": ["sh"], "cols": 80, "rows": 24, "created_ms": 1,
               "cwd": "", "labels": {}, "pid": 10, "screen": "exact", "state": "live"})
    }

    /// A core of another release: its `created` event carries a field in a
    /// shape this client does not read; its snapshot has the same terminal in
    /// the shape it does, beside a record that never decodes.
    async fn fake_core(core_side: tokio::io::DuplexStream) {
        let (sr, mut sw) = tokio::io::split(core_side);
        let mut reader = BufReader::new(sr);
        let mut line = String::new();
        reader.read_line(&mut line).await.unwrap();
        let hello: Value = serde_json::from_str(&line).unwrap();
        let reply = json!({"jsonrpc":"2.0","id":hello["id"],"result":{
            "generation":1,"version":"0.1.13","framed":true,"methods":[],"features":[],
            "core":{"id":"c1","name":"machine-a","version":"0.1.13"}}});
        sw.write_all(format!("{reply}\n").as_bytes()).await.unwrap();
        let mut subscribed = 0;
        while let Ok(Some((channel, kind, payload))) = hc_client::wire::read_frame(&mut reader).await {
            if (channel, kind) != (0, wire::DATA) {
                continue;
            }
            let request: Value = serde_json::from_slice(&payload).unwrap();
            let mut later = Vec::new();
            let result = match request["method"].as_str().unwrap() {
                "server.status" => json!({"pid": 42}),
                "doc.get" => json!({"value": null, "version": 0}),
                "events.subscribe" => {
                    subscribed += 1;
                    let mut bad = raw("t9");
                    bad["state"] = json!(["neither", "live", "nor", "finished"]);
                    if subscribed == 1 {
                        let mut created = raw("t2");
                        created["cols"] = json!({"columns": 80});
                        let event = json!({"jsonrpc":"2.0","method":"event","params":{"seq":2,"type":"created","terminal":"t2","data":created}});
                        later = wire::encode(3, wire::DATA, format!("{event}\n").as_bytes());
                        json!({"seq": 1, "channel": 3, "terminals": [raw("t1"), bad]})
                    } else {
                        json!({"seq": 5, "channel": 4, "terminals": [raw("t1"), raw("t2"), bad]})
                    }
                }
                other => panic!("{other}"),
            };
            let reply = json!({"jsonrpc":"2.0","id":request["id"],"result":result});
            let mut out = wire::encode(0, wire::DATA, &serde_json::to_vec(&reply).unwrap());
            out.extend(later);
            sw.write_all(&out).await.unwrap();
        }
    }

    #[tokio::test]
    async fn an_event_that_does_not_decode_is_repaired_by_a_fresh_snapshot() {
        let (client_side, core_side) = tokio::io::duplex(1 << 16);
        tokio::spawn(fake_core(core_side));
        let inner = Inner::new(Config::default(), PathBuf::from("/nonexistent"));
        let (cr, cw) = tokio::io::split(client_side);
        let mut session = establish_on(&inner, cr, cw).await.unwrap();
        assert_eq!(inner.state.lock().unwrap().terminals.keys().collect::<Vec<_>>(), ["t1"], "the bad record costs only itself");
        let pumping = {
            let inner = inner.clone();
            tokio::spawn(async move { pump(&inner, &mut session).await })
        };
        let mut changes = inner.changes.subscribe();
        let appeared = tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if inner.state.lock().unwrap().terminals.contains_key("t2") {
                    return;
                }
                changes.changed().await.unwrap();
            }
        })
        .await;
        assert!(appeared.is_ok(), "the terminal of the undecodable event appears from the fresh snapshot");
        assert_eq!(inner.state.lock().unwrap().seq, 5);
        inner.stop.notify_one();
        pumping.await.unwrap();
    }

    /// A core that answers `terminal.attach` only after `go` (channel 7, with
    /// a first paint), and says what it got on `seen`: "attach", then
    /// "close 7" when the client closes that channel.
    async fn slow_attach_core(core_side: tokio::io::DuplexStream, seen: tokio::sync::mpsc::UnboundedSender<String>, go: tokio::sync::oneshot::Receiver<()>) {
        let (sr, mut sw) = tokio::io::split(core_side);
        let mut reader = BufReader::new(sr);
        let mut line = String::new();
        reader.read_line(&mut line).await.unwrap();
        let hello: Value = serde_json::from_str(&line).unwrap();
        let reply = json!({"jsonrpc":"2.0","id":hello["id"],"result":{
            "generation":1,"version":"0.1.13","framed":true,"methods":[],"features":[],
            "core":{"id":"c1","name":"machine-a","version":"0.1.13"}}});
        sw.write_all(format!("{reply}\n").as_bytes()).await.unwrap();
        let mut go = Some(go);
        while let Ok(Some((channel, kind, payload))) = hc_client::wire::read_frame(&mut reader).await {
            if (channel, kind) == (7, wire::CLOSE) {
                let _ = seen.send("close 7".into());
                continue;
            }
            if (channel, kind) != (0, wire::DATA) {
                continue;
            }
            let request: Value = serde_json::from_slice(&payload).unwrap();
            let mut later = Vec::new();
            let result = match request["method"].as_str().unwrap() {
                "server.status" => json!({"pid": 42}),
                "doc.get" => json!({"value": null, "version": 0}),
                "events.subscribe" => json!({"seq": 1, "channel": 3, "terminals": [raw("t1")]}),
                "terminal.attach" => {
                    let _ = seen.send("attach".into());
                    go.take().unwrap().await.unwrap();
                    later = wire::encode(7, wire::DATA, b"paint");
                    json!({"channel": 7, "terminal": raw("t1")})
                }
                other => panic!("{other}"),
            };
            let reply = json!({"jsonrpc":"2.0","id":request["id"],"result":result});
            let mut out = wire::encode(0, wire::DATA, &serde_json::to_vec(&reply).unwrap());
            out.extend(later);
            sw.write_all(&out).await.unwrap();
        }
    }

    #[tokio::test]
    async fn an_attach_given_up_before_the_core_answered_is_closed() {
        let (client_side, core_side) = tokio::io::duplex(1 << 16);
        let (seen_tx, mut seen) = tokio::sync::mpsc::unbounded_channel();
        let (go_tx, go) = tokio::sync::oneshot::channel();
        tokio::spawn(slow_attach_core(core_side, seen_tx, go));
        let inner = Inner::new(Config::default(), PathBuf::from("/nonexistent"));
        let (cr, cw) = tokio::io::split(client_side);
        let _session = establish_on(&inner, cr, cw).await.unwrap();
        let b = Backend { inner: inner.clone() };
        // The caller (a view's member) is stopped while the core is still answering.
        let attaching = tokio::spawn(async move { b.attach("t1", crate::attach::AttachOptions::new(80, 24)).await.map(|_| ()) });
        assert_eq!(seen.recv().await.as_deref(), Some("attach"));
        attaching.abort();
        let _ = attaching.await;
        go_tx.send(()).unwrap();
        let closed = tokio::time::timeout(Duration::from_secs(5), seen.recv()).await;
        assert_eq!(closed.ok().flatten().as_deref(), Some("close 7"), "the viewer the core made is closed, not left holding the size");
    }

    /// Space `sp1` with one tab `tb1` showing `t1`.
    fn one_tab() -> Value {
        json!({"spaces": [{"id": "sp1", "name": "W", "folder": "/w", "tabs": [
            {"id": "tb1", "name": "", "root": {"id": "tb1", "type": "row", "children": [
                {"id": "p1", "type": "block", "content": {"terminal": "t1"}}]}}]}]})
    }

    /// A core with [`one_tab`] as its document and `t2` unplaced and not
    /// kept. After the first `doc.get` (the connect's) it serves `later` as
    /// the document; every `doc.set` conflicts. Each label and keep change
    /// is said on `seen`.
    async fn layout_core(core_side: tokio::io::DuplexStream, later: Value, seen: tokio::sync::mpsc::UnboundedSender<Value>) {
        let (sr, mut sw) = tokio::io::split(core_side);
        let mut reader = BufReader::new(sr);
        let mut line = String::new();
        reader.read_line(&mut line).await.unwrap();
        let hello: Value = serde_json::from_str(&line).unwrap();
        let reply = json!({"jsonrpc":"2.0","id":hello["id"],"result":{
            "generation":1,"version":"0.1.13","framed":true,"methods":[],"features":[],
            "core":{"id":"c1","name":"machine-a","version":"0.1.13"}}});
        sw.write_all(format!("{reply}\n").as_bytes()).await.unwrap();
        let mut t1 = raw("t1");
        t1["labels"] = json!({"herdr.space": "sp1", "herdr.tab": "tb1"});
        t1["keep"] = json!(true);
        let mut terminals = vec![t1, raw("t2")];
        let mut doc = one_tab();
        while let Ok(Some((channel, kind, payload))) = hc_client::wire::read_frame(&mut reader).await {
            if (channel, kind) != (0, wire::DATA) {
                continue;
            }
            let request: Value = serde_json::from_slice(&payload).unwrap();
            let params = &request["params"];
            let at = terminals.iter().position(|t| t["address"] == params["terminal"]);
            let result = match request["method"].as_str().unwrap() {
                "server.status" => Ok(json!({"pid": 42})),
                "events.subscribe" => Ok(json!({"seq": 1, "channel": 3, "terminals": terminals})),
                "doc.get" => Ok(json!({"value": std::mem::replace(&mut doc, later.clone()), "version": 1})),
                "terminal.list" => Ok(json!({"terminals": terminals})),
                "terminal.label" => {
                    let t = &mut terminals[at.unwrap()];
                    for (k, v) in params["labels"].as_object().unwrap() {
                        t["labels"][k] = v.clone();
                    }
                    seen.send(json!({"label": params["labels"]})).unwrap();
                    Ok(json!({}))
                }
                "terminal.keep" => {
                    terminals[at.unwrap()]["keep"] = params["keep"].clone();
                    seen.send(json!({"keep": params["keep"]})).unwrap();
                    Ok(json!({}))
                }
                "doc.set" => Err(json!({"code": -32000, "message": "stale version", "data": {"kind": "conflict", "hint": ""}})),
                other => panic!("{other}"),
            };
            let reply = match result {
                Ok(r) => json!({"jsonrpc":"2.0","id":request["id"],"result":r}),
                Err(e) => json!({"jsonrpc":"2.0","id":request["id"],"error":e}),
            };
            sw.write_all(&wire::encode(0, wire::DATA, &serde_json::to_vec(&reply).unwrap())).await.unwrap();
        }
    }

    /// `tab.create` for `t2` in `sp1` on a [`layout_core`]: the result and
    /// the label and keep changes it made.
    async fn tab_for_unplaced(label: Option<&str>, later: Value) -> (Result<yahui_protocol::command::ManagementResult, yahui_protocol::ApiError>, Vec<Value>) {
        let (client_side, core_side) = tokio::io::duplex(1 << 16);
        let (seen_tx, mut seen) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(layout_core(core_side, later, seen_tx));
        let inner = Inner::new(Config::default(), PathBuf::from("/nonexistent"));
        let (cr, cw) = tokio::io::split(client_side);
        let _session = establish_on(&inner, cr, cw).await.unwrap();
        let b = Backend { inner };
        let mut input = json!({"workspace_id": "sp1", "terminal_id": "t2"});
        if let Some(l) = label {
            input["label"] = json!(l);
        }
        let command = yahui_protocol::command::ManagementCommand::parse("tab.create", &input).unwrap().unwrap();
        let result = b.execute(&command).await;
        let mut changes = Vec::new();
        while let Ok(c) = seen.try_recv() {
            changes.push(c);
        }
        (result, changes)
    }

    /// Space `sp1`: tab `tb1` with panes `p1` (`t1`) and `p2` (`t2`), tab
    /// `tb2` with `p3` (`t3`); all three placed and kept. A kill finishes its
    /// terminal, a remove drops a finished one (a live one is refused), a
    /// document write lands. Every call but reads is said on `seen` as
    /// "method terminal".
    async fn close_core(core_side: tokio::io::DuplexStream, seen: tokio::sync::mpsc::UnboundedSender<String>) {
        let (sr, mut sw) = tokio::io::split(core_side);
        let mut reader = BufReader::new(sr);
        let mut line = String::new();
        reader.read_line(&mut line).await.unwrap();
        let hello: Value = serde_json::from_str(&line).unwrap();
        let reply = json!({"jsonrpc":"2.0","id":hello["id"],"result":{
            "generation":1,"version":"0.1.13","framed":true,"methods":[],"features":[],
            "core":{"id":"c1","name":"machine-a","version":"0.1.13"}}});
        sw.write_all(format!("{reply}\n").as_bytes()).await.unwrap();
        let placed = |address: &str, tab: &str| {
            let mut t = raw(address);
            t["labels"] = json!({"herdr.space": "sp1", "herdr.tab": tab});
            t["keep"] = json!(true);
            t
        };
        let mut terminals = vec![placed("t1", "tb1"), placed("t2", "tb1"), placed("t3", "tb2")];
        let block = |p: &str, t: &str| json!({"id": p, "type": "block", "content": {"terminal": t}});
        let mut doc = json!({"spaces": [{"id": "sp1", "name": "W", "folder": "/w", "tabs": [
            {"id": "tb1", "name": "", "root": {"id": "tb1", "type": "row", "children": [block("p1", "t1"), block("p2", "t2")]}},
            {"id": "tb2", "name": "", "root": {"id": "tb2", "type": "row", "children": [block("p3", "t3")]}}]}]});
        let mut version = 1;
        while let Ok(Some((channel, kind, payload))) = hc_client::wire::read_frame(&mut reader).await {
            if (channel, kind) != (0, wire::DATA) {
                continue;
            }
            let request: Value = serde_json::from_slice(&payload).unwrap();
            let (method, params) = (request["method"].as_str().unwrap(), &request["params"]);
            let at = terminals.iter().position(|t| t["address"] == params["terminal"]);
            if !matches!(method, "server.status" | "events.subscribe" | "doc.get" | "terminal.list") {
                seen.send(format!("{method} {}", params["terminal"].as_str().unwrap_or(""))).unwrap();
            }
            let result = match method {
                "server.status" => Ok(json!({"pid": 42})),
                "events.subscribe" => Ok(json!({"seq": 1, "channel": 3, "terminals": terminals})),
                "doc.get" => Ok(json!({"value": doc, "version": version})),
                "terminal.list" => Ok(json!({"terminals": terminals})),
                "terminal.label" => Ok(json!({})),
                "terminal.keep" => Ok(json!({})),
                "terminal.kill" => {
                    let t = &mut terminals[at.unwrap()];
                    t["state"] = json!("finished");
                    t["reason"] = json!("killed");
                    t["finished_ms"] = json!(2);
                    t["pid"] = Value::Null;
                    Ok(t.clone())
                }
                "terminal.rm" => match at {
                    Some(i) if terminals[i]["state"] == "live" => Err(json!({"code": -32000, "message": "still running", "data": {"kind": "live", "hint": ""}})),
                    Some(i) => Ok(json!({"removed": terminals.remove(i)["address"]})),
                    None => Err(json!({"code": -32000, "message": "no such terminal", "data": {"kind": "not_found", "hint": ""}})),
                },
                "doc.set" => {
                    doc = params["value"].clone();
                    version += 1;
                    Ok(json!({"version": version}))
                }
                other => panic!("{other}"),
            };
            let reply = match result {
                Ok(r) => json!({"jsonrpc":"2.0","id":request["id"],"result":r}),
                Err(e) => json!({"jsonrpc":"2.0","id":request["id"],"error":e}),
            };
            sw.write_all(&wire::encode(0, wire::DATA, &serde_json::to_vec(&reply).unwrap())).await.unwrap();
        }
    }

    /// The calls a close command makes on a [`close_core`], in order.
    async fn close_calls(kind: &str, input: Value) -> Vec<String> {
        let (client_side, core_side) = tokio::io::duplex(1 << 16);
        let (seen_tx, mut seen) = tokio::sync::mpsc::unbounded_channel();
        tokio::spawn(close_core(core_side, seen_tx));
        let inner = Inner::new(Config::default(), PathBuf::from("/nonexistent"));
        let (cr, cw) = tokio::io::split(client_side);
        let _session = establish_on(&inner, cr, cw).await.unwrap();
        let b = Backend { inner };
        let command = yahui_protocol::command::ManagementCommand::parse(kind, &input).unwrap().unwrap();
        b.execute(&command).await.unwrap_or_else(|e| panic!("{kind} {input}: {e:?}"));
        let mut calls = Vec::new();
        while let Ok(c) = seen.try_recv() {
            calls.push(c);
        }
        calls
    }

    /// Closing with `end` ends each terminal and removes its record before
    /// the document is written: nothing it closed stays listed as finished.
    /// `keep` parks the terminal and removes nothing.
    #[tokio::test]
    async fn a_close_that_ends_its_terminals_removes_them() {
        let calls = close_calls("pane.close", json!({"pane_id": "p1", "terminal": "end"})).await;
        assert_eq!(calls, ["terminal.kill t1", "terminal.rm t1", "doc.set "]);
        let calls = close_calls("tab.close", json!({"tab_id": "tb1", "terminals": "end"})).await;
        assert_eq!(calls, ["terminal.kill t1", "terminal.kill t2", "terminal.rm t1", "terminal.rm t2", "doc.set "]);
        let calls = close_calls("workspace.close", json!({"workspace_id": "sp1", "terminals": "end"})).await;
        assert_eq!(calls, ["terminal.kill t1", "terminal.kill t2", "terminal.kill t3", "terminal.rm t1", "terminal.rm t2", "terminal.rm t3", "doc.set "]);
        let calls = close_calls("pane.close", json!({"pane_id": "p1", "terminal": "keep"})).await;
        assert_eq!(calls, ["terminal.label t1", "terminal.keep t1", "doc.set "]);
    }

    /// A tab's name is only in the document (labels carry ids; an adopted
    /// tab is unnamed). A named tab for an unplaced terminal whose document
    /// write does not land fails, and its labels and keep are put back, so
    /// no adoption makes it an unnamed tab. Unnamed, the labels alone are
    /// the tab, and the command succeeds.
    #[tokio::test]
    async fn a_named_tab_for_an_unplaced_terminal_is_created_only_with_its_name() {
        use yahui_protocol::ApiErrorCode;
        let put_back = [json!({"label": {"herdr.space": "", "herdr.tab": ""}}), json!({"keep": false})];
        let mut not_understood = one_tab();
        let space = not_understood["spaces"][0].clone();
        not_understood["spaces"].as_array_mut().unwrap().push(space);

        for (later, code) in [(one_tab(), ApiErrorCode::LayoutConflict), (not_understood.clone(), ApiErrorCode::CommandNotSupported)] {
            let (result, changes) = tab_for_unplaced(Some("logs"), later).await;
            let e = result.expect_err("the name was not written");
            assert_eq!(e.code, code, "{e:?}");
            assert_eq!(changes.len(), 4, "{changes:?}");
            assert_eq!(changes[0]["label"]["herdr.space"], "sp1");
            assert_eq!(changes[1], json!({"keep": true}));
            assert_eq!(changes[2..], put_back, "{changes:?}");
        }

        for later in [one_tab(), not_understood] {
            let (result, changes) = tab_for_unplaced(None, later).await;
            let r = result.expect("unnamed: placed by its labels").to_value();
            assert_eq!(r["pane_id"], "p-t2", "the id its adoption gives: {r}");
            assert_eq!(changes.len(), 2, "labels and keep stay: {changes:?}");
        }
    }
}
