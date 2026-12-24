//! Which thread a terminal shows, from its agent's background server
//! (docs/03-agents/03.03-message-representation.md §2.1): the binder's
//! server proofs. Nothing here names an agent: the decisions are
//! [`yahui_agents::server`]'s, the screen predicates the agent's
//! [`ServerDef`]. A binding made here is a binding of a session the process
//! does not hold (`agent_verify.rs`, kept over a restart with its proof).
//!
//! # Proofs
//!
//! - `keystroke`, at every keyed send from Yahui and every `launch.send`
//!   into a terminal whose agent process is a client of a connected server
//!   ([`AgentService::key_watch`]): exactly one main thread turned active
//!   in the window of the call that pressed the Enter, and its newest turn
//!   holds the typed text as its user message. The terminal is bound to
//!   that thread, also when it was bound to another one (the conversation
//!   moves). Two candidates, none, or other text: the binding stays.
//! - `argv_resume`, `server_start` and the switches, each binder tick
//!   ([`AgentService::server_tick`]): a process started on a thread's id
//!   and confirmed by the server; a thread started (or resumed) in the
//!   process's directory right after the process started, with one
//!   candidate across every unbound terminal of the server (more than one:
//!   `identity_ambiguous`, with the session check offered); a new thread,
//!   a fork or a resume attributed to exactly one terminal (one client
//!   process in the thread's directory whose screen shows a new
//!   conversation; the one terminal bound to the thread forked from; the
//!   one terminal whose screen shows the resumed thread). A switch not
//!   attributed moves nothing: the next keyed send corrects the binding.
//!
//! # Bounds
//!
//! Per keyed send: one wait of [`yahui_agents::server::KEYSTROKE_MS`] and
//! [`ARRIVAL`] after the call, and at most [`TURN_TRIES`] calls for the
//! newest turn. Per binder tick and connected home: at most [`READS_MAX`]
//! thread reads, one screen read per candidate terminal of each switch, one
//! call for the newest turn per resume.

use super::*;
use attach::{Link, ThreadFacts};
use std::collections::BTreeSet;
use std::path::Path;
use yahui_agents::server::{self, Activation, Appeared, Call, Event, Keyed, Reply, Status, Switch, ThreadInfo, Tui};

/// How long after the window an activation may still be on its way.
const ARRIVAL: Duration = Duration::from_millis(100);
/// The newest turn asked for again while it holds no user message yet.
const TURN_RETRY: Duration = Duration::from_millis(150);
const TURN_TRIES: usize = 4;
/// Threads read per home and tick for the directory of a resume.
const READS_MAX: usize = 16;

/// A keyed send into a terminal whose agent process is a client of a
/// connected server: what the keystroke match needs from before the call.
pub(super) struct KeyWatch {
    terminal: TerminalId,
    def: &'static AgentDef,
    process: ProcessKey,
    home: PathBuf,
    from_ms: i64,
    active_before: BTreeSet<String>,
    typed: String,
}

/// A terminal of an agent with a server, as the binder sees it.
struct Known {
    terminal: TerminalId,
    def: &'static AgentDef,
    process: ProcessKey,
    link: Link,
    tui: Tui,
}

/// What one home's server said, as one tick reads it.
struct Snap {
    infos: Vec<ThreadInfo>,
    threads: HashMap<String, ThreadFacts>,
    resumes: Vec<(u64, i64, String)>,
    /// Events after the last tick's (sequence number, event).
    new: Vec<(u64, Event)>,
    conn: u64,
    seq: u64,
}

impl AgentService {
    /// Before a keyed send of `typed` into `t`: the window's start and the
    /// threads active then, when the terminal's process is a client of a
    /// connected server (`None`: no check).
    pub(super) fn key_watch(&self, t: &TerminalId, typed: &str) -> Option<KeyWatch> {
        let (def, process, home) = {
            let inner = self.inner.lock().unwrap();
            let b = inner.bindings.get(t)?;
            let (p, link, _) = inner.links.get(t)?;
            let link = link.as_ref().filter(|l| l.client && b.process.as_ref() == Some(p))?;
            (b.agent, p.clone(), link.home.clone())
        };
        let active_before = self.attach.with_facts(&home, |f| {
            f.threads.iter().filter(|(_, x)| matches!(x.status, Some((Status::Active { .. }, _)))).map(|(id, _)| id.clone()).collect()
        })?;
        Some(KeyWatch { terminal: t.clone(), def, process, home, from_ms: attach::now_ms(), active_before, typed: typed.to_owned() })
    }

    /// After the call that pressed the Enter returned: the keystroke match,
    /// in the background.
    pub(super) fn keyed(self: &Arc<Self>, w: Option<KeyWatch>) {
        if let Some(w) = w {
            let to_ms = attach::now_ms();
            tokio::spawn(self.clone().keystroke(w, to_ms));
        }
    }

    async fn keystroke(self: Arc<Self>, w: KeyWatch, to_ms: i64) {
        let wait = (to_ms + server::KEYSTROKE_MS - attach::now_ms()).max(0) as u64;
        tokio::time::sleep(Duration::from_millis(wait) + ARRIVAL).await;
        let Some(keyed) = self.attach.with_facts(&w.home, |f| {
            let started: BTreeSet<String> = f
                .events
                .iter()
                .filter_map(|(_, at, e)| match e {
                    Event::Started(x) if *at >= w.from_ms => Some(x.id.clone()),
                    _ => None,
                })
                .collect();
            let acts: Vec<Activation> = f.activations.iter().cloned().collect();
            // A thread not read is one resumed since the connection: a main one.
            server::keystroke((w.from_ms, to_ms), &acts, &w.active_before, &started, |id| f.threads.get(id).and_then(|x| x.info.as_ref()).is_none_or(ThreadInfo::main))
        }) else {
            return;
        };
        let Keyed::One(id) = keyed else {
            debug!(terminal = %w.terminal, ?keyed, "keystroke match: not one thread; the binding stays");
            return;
        };
        let mut held = None;
        for _ in 0..TURN_TRIES {
            match self.attach.call(&w.home, Call::LastTurn { thread_id: id.clone() }).await {
                Some(Reply::LastTurn(Some(text))) => {
                    held = Some(text);
                    break;
                }
                Some(Reply::LastTurn(None)) => tokio::time::sleep(TURN_RETRY).await,
                _ => return,
            }
        }
        if !held.is_some_and(|h| server::same_text(&h, &w.typed)) {
            debug!(terminal = %w.terminal, "keystroke match: the thread's newest message is not the typed text; the binding stays");
            return;
        }
        self.bind_server(&w.terminal, w.def, &w.process, &id, server::KEYSTROKE).await;
    }

    /// Whether `t`'s agent process `process` is a client of a connected
    /// server that reports thread `id` as a main thread (a read of it): the
    /// session check binds such a thread, record or not.
    pub(super) async fn server_holds(&self, t: &TerminalId, process: &ProcessKey, id: &str) -> bool {
        let Some(home) = self.attached_home(t, process) else { return false };
        self.attach.read_thread(&home, id).await.is_some_and(|i| i.id == id && i.main())
    }

    /// The home of the connected server whose client `t`'s agent process
    /// `process` is (`None`: no server path for it).
    pub(super) fn attached_home(&self, t: &TerminalId, process: &ProcessKey) -> Option<PathBuf> {
        let home = {
            let inner = self.inner.lock().unwrap();
            match inner.links.get(t) {
                Some((p, Some(link), _)) if p == process && link.client => link.home.clone(),
                _ => return None,
            }
        };
        self.attach.with_facts(&home, |_| ()).map(|()| home)
    }

    /// `t` (its process `process`) bound to thread `id` by `proof`, unless
    /// it is bound to it already. Whether it changed.
    async fn bind_server(&self, t: &TerminalId, def: &'static AgentDef, process: &ProcessKey, id: &str, proof: &'static str) -> bool {
        let same = {
            let inner = self.inner.lock().unwrap();
            inner.bindings.get(t).is_some_and(|b| b.token.is_some() && b.conversation.as_ref().and_then(|c| inner.convs.get(c)).is_some_and(|c| c.session_id == id))
        };
        if same {
            return false;
        }
        let (env, want) = (self.cfg.env.clone(), id.to_owned());
        let path = tokio::task::spawn_blocking(move || env.and_then(|e| (def.locate)(&want, &e))).await.ok().flatten();
        let done = self.bind_checked(t, def, process, id, path, BTreeSet::new(), Some(proof)).is_some();
        if done {
            info!(terminal = %t, agent = def.kind, proof, "the terminal is bound to the thread its agent's server shows");
        }
        done
    }

    /// The server proofs of every connected home: `argv_resume`,
    /// `server_start` (and its ambiguity), then the switches since the last
    /// tick. Whether a binding changed.
    pub(super) async fn server_tick(self: &Arc<Self>) -> bool {
        let mut known = self.known_tuis();
        let homes: BTreeSet<PathBuf> = known.iter().filter(|k| k.link.client).map(|k| k.link.home.clone()).collect();
        let mut changed = false;
        for home in homes {
            changed |= self.server_home(&home, &mut known).await;
        }
        changed
    }

    /// Every terminal whose agent process discovery looked at, with its
    /// start, directory and bound thread.
    fn known_tuis(&self) -> Vec<Known> {
        let inner = self.inner.lock().unwrap();
        inner
            .links
            .iter()
            .filter_map(|(t, (p, l, _))| {
                let b = inner.bindings.get(t).filter(|b| b.process.as_ref() == Some(p))?;
                let link = l.clone()?;
                let bound = b.token.as_ref().and(b.conversation.as_ref()).and_then(|c| inner.convs.get(c)).map(|c| c.session_id.clone());
                let tui = Tui { start_ms: link.start_ms?, cwd: link.cwd.clone()?, client: link.client, bound };
                Some(Known { terminal: t.clone(), def: b.agent, process: p.clone(), link, tui })
            })
            .collect()
    }

    /// One home's facts for this tick (`None`: not connected). Threads a
    /// resume names whose directory is not known yet are read first.
    async fn snap(&self, home: &Path) -> Option<Snap> {
        let unread: BTreeSet<String> = self.attach.with_facts(home, |f| server::resumes(&f.events).into_iter().map(|r| r.2).filter(|id| f.threads.get(id).is_none_or(|x| x.info.is_none())).collect())?;
        for id in unread.iter().take(READS_MAX) {
            self.attach.read_thread(home, id).await;
        }
        let (conn, after) = self.inner.lock().unwrap().server_seen.get(home).copied().unwrap_or_default();
        self.attach.with_facts(home, |f| {
            let after = if f.conn == conn { after } else { 0 };
            Snap {
                infos: f.threads.values().filter_map(|x| x.info.clone()).collect(),
                threads: f.threads.clone(),
                resumes: server::resumes(&f.events),
                new: f.events.iter().filter(|(seq, _, _)| *seq > after).map(|(seq, _, e)| (*seq, e.clone())).collect(),
                conn: f.conn,
                seq: f.seq,
            }
        })
    }

    async fn server_home(&self, home: &Path, known: &mut [Known]) -> bool {
        let Some(snap) = self.snap(home).await else { return false };
        // The process list as this server sees it: its own clients, and
        // every other agent process as a neighbour.
        let mut tuis: Vec<Tui> = known.iter().map(|k| Tui { client: k.tui.client && k.link.home == home, ..k.tui.clone() }).collect();
        let now = attach::now_ms();
        let mut changed = false;
        // `argv_resume`.
        for i in 0..known.len() {
            let Some(id) = known[i].link.resumed.clone() else { continue };
            let loaded = snap.threads.get(&id).is_some_and(|x| matches!(x.status, Some((s, _)) if s != Status::NotLoaded));
            let marks: Vec<i64> = snap.resumes.iter().filter(|r| r.2 == id).map(|r| r.1).collect();
            if server::argv_resume(&tuis[i], &id, loaded, &marks, &snap.infos) && self.bind_server(&known[i].terminal, known[i].def, &known[i].process, &id, server::ARGV_RESUME).await {
                tuis[i].bound = Some(id);
                changed = true;
            }
        }
        // `server_start`: threads started, and threads resumed, in a
        // process's window; none bound already.
        let bound: BTreeSet<String> = tuis.iter().filter_map(|t| t.bound.clone()).collect();
        let cwd_of = |id: &str| snap.threads.get(id).and_then(|x| x.info.as_ref()).map(|i| i.cwd.clone());
        let appeared: Vec<Appeared> = snap
            .infos
            .iter()
            .filter(|x| x.main())
            .filter_map(|x| Some(Appeared { thread_id: x.id.clone(), cwd: x.cwd.clone(), at_ms: x.created_ms()? }))
            .chain(snap.resumes.iter().filter_map(|(_, at, id)| Some(Appeared { thread_id: id.clone(), cwd: cwd_of(id)?, at_ms: *at })))
            .filter(|a| !bound.contains(&a.thread_id))
            .collect();
        for (i, id) in server::start_pairs(&appeared, &tuis) {
            if server::start_settled(&tuis[i], now) && self.bind_server(&known[i].terminal, known[i].def, &known[i].process, &id, server::SERVER_START).await {
                tuis[i].bound = Some(id);
                changed = true;
            }
        }
        for i in server::start_ambiguous(&appeared, &tuis) {
            if server::start_settled(&tuis[i], now) {
                changed |= self.set_ambiguous(&known[i].terminal, &known[i].process);
            }
        }
        // The switches since the last tick, in order.
        let resumed: HashMap<u64, String> = snap.resumes.iter().map(|(seq, _, id)| (*seq, id.clone())).collect();
        for (seq, e) in &snap.new {
            let sw = match e {
                Event::Started(x) => match Switch::of_start(x) {
                    // A process's own first thread is `server_start`'s.
                    Some(Switch::New { .. }) if x.created_ms().is_some_and(|at| server::at_start(&Appeared { thread_id: x.id.clone(), cwd: x.cwd.clone(), at_ms: at }, &tuis)) => None,
                    s => s,
                },
                Event::ResumeMark { .. } => resumed.get(seq).map(|id| Switch::Resume { thread_id: id.clone() }),
                _ => None,
            };
            let Some(sw) = sw else { continue };
            let agrees = self.screens_agree(home, &sw, known, &tuis, &snap).await;
            let Some((i, proof)) = server::attribute(&sw, &tuis, |i| agrees.contains(&i)) else {
                debug!(thread = sw.thread_id(), "a switch on the agent's server not attributed to one terminal; nothing moves");
                continue;
            };
            if self.bind_server(&known[i].terminal, known[i].def, &known[i].process, sw.thread_id(), proof).await {
                tuis[i].bound = Some(sw.thread_id().to_owned());
                changed = true;
            }
        }
        let keep: BTreeSet<String> = tuis.iter().filter_map(|t| t.bound.clone()).collect();
        self.attach.prune(home, &keep);
        for (k, t) in known.iter_mut().zip(tuis) {
            k.tui.bound = t.bound;
        }
        self.inner.lock().unwrap().server_seen.insert(home.to_owned(), (snap.conn, snap.seq));
        changed
    }

    /// The terminals whose screen agrees with switch `sw`, among those it
    /// could be attributed to: a new conversation shown by a client process
    /// in the thread's directory; the resumed thread shown (its
    /// name, or its newest user message) by a client process. A fork needs
    /// no screen.
    async fn screens_agree(&self, home: &Path, sw: &Switch, known: &[Known], tuis: &[Tui], snap: &Snap) -> BTreeSet<usize> {
        let mut out = BTreeSet::new();
        match sw {
            Switch::New { cwd, .. } => {
                // Every candidate's screen; how many there may be is
                // `server::attribute`'s rule alone.
                for i in (0..tuis.len()).filter(|&i| tuis[i].client && tuis[i].cwd == *cwd) {
                    let Some(def) = known[i].def.server else { continue };
                    if self.screen_now(&known[i]).await.is_some_and(|s| (def.fresh)(&s)) {
                        out.insert(i);
                    }
                }
            }
            Switch::Resume { thread_id } => {
                let name = snap.threads.get(thread_id).and_then(|x| x.name.clone());
                let last = match self.attach.call(home, Call::LastTurn { thread_id: thread_id.clone() }).await {
                    Some(Reply::LastTurn(t)) => t,
                    _ => None,
                };
                if name.is_none() && last.is_none() {
                    return out;
                }
                for i in (0..tuis.len()).filter(|&i| tuis[i].client) {
                    let Some(def) = known[i].def.server else { continue };
                    if self.screen_now(&known[i]).await.is_some_and(|s| (def.shows)(&s, name.as_deref(), last.as_deref())) {
                        out.insert(i);
                    }
                }
            }
            Switch::Fork { .. } => {}
        }
        out
    }

    /// One read of a terminal's screen now.
    async fn screen_now(&self, k: &Known) -> Option<Arc<yahui_agents::screen::Screen>> {
        let reader = k.def.screen?;
        let (rt, native) = self.engine.locate(IdKind::Terminal, k.terminal.as_str())?;
        self.read_screen(&k.terminal, &rt.session, &native, reader).await.ok()?;
        self.inner.lock().unwrap().shown.get(&native).cloned()
    }

    /// An unbound terminal of process `process` has more than one
    /// candidate thread: `identity_ambiguous`. Whether that is new.
    fn set_ambiguous(&self, t: &TerminalId, process: &ProcessKey) -> bool {
        let mut inner = self.inner.lock().unwrap();
        let Some(b) = inner.bindings.get_mut(t).filter(|b| b.token.is_none() && b.process.as_ref() == Some(process) && b.reason != "identity_ambiguous") else { return false };
        info!(terminal = %t, agent = b.agent.kind, "more than one thread on the agent's server fits the terminal's start; the session check decides");
        b.reason = "identity_ambiguous";
        b.revision += 1;
        true
    }
}

/// The server proofs through the service: the fake backend's terminals,
/// each bound to an agent process the way the binder binds a process that
/// holds no session, a fake operating system for those processes, and the
/// fake app server (`crate::fake::app_server`). These open sockets (under
/// `/private/tmp/yahui-test/server-bind/`), so they run on a test machine
/// only.
#[cfg(test)]
mod tests {
    use super::*;
    use crate::engine::EngineConfig;
    use crate::fake::app_server::{status_json, thread_json, AppServer, Script, Thread};
    use crate::fake::FakeBackend;
    use crate::ids::IdDeriver;
    use serde_json::json;

    const DIR: &str = "/Users/example/project";
    const OTHER: &str = "/Users/example/other";
    const UA: &str = "codex-tui/0.177.3 (Mac OS 15.0; arm64) unknown (codex-tui; 0.177.3)";

    /// A thread id (UUIDv7) created at `ms` (Unix ms), told apart by `n`.
    fn tid(ms: i64, n: u64) -> String {
        format!("{:08x}-{:04x}-7000-8000-{:012x}", ms >> 16, ms & 0xffff, n)
    }

    fn fixture(path: &str) -> String {
        std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("../yahui-agents/tests/fixtures").join(path)).unwrap()
    }

    /// A loaded thread of the server's script, idle.
    fn loaded(id: &str, cwd: &str, name: Option<&str>) -> Thread {
        Thread { id: id.into(), cwd: cwd.into(), name: name.map(str::to_owned), status: "idle".into(), forked_from: None, loaded: true }
    }

    /// One agent process as the fake operating system shows it.
    #[derive(Clone)]
    struct Proc {
        start_ms: i64,
        cwd: &'static str,
        client: bool,
        argv: Vec<String>,
    }

    /// A client of the server started at `start_ms` in `cwd`.
    fn tui(start_ms: i64, cwd: &'static str) -> Proc {
        Proc { start_ms, cwd, client: true, argv: vec!["codex".into()] }
    }

    type Procs = Arc<Mutex<HashMap<u32, Proc>>>;

    /// Every process has `home` as its agent home; the rest from `procs`.
    fn os(home: &Path, procs: Procs) -> attach::Os {
        let env = vec![format!("CODEX_HOME={}", home.display())];
        let (a, b, c, d) = (procs.clone(), procs.clone(), procs.clone(), procs);
        attach::Os {
            args_env: Arc::new(move |pid| Some((a.lock().unwrap().get(&pid)?.argv.clone(), env.clone()))),
            client_of: Arc::new(move |pid, _| b.lock().unwrap().get(&pid).is_some_and(|p| p.client)),
            // SAFETY: getuid cannot fail.
            uid: unsafe { libc::getuid() },
            start_ms: Arc::new(move |pid| Some(c.lock().unwrap().get(&pid)?.start_ms)),
            cwd: Arc::new(move |pid| Some(PathBuf::from(d.lock().unwrap().get(&pid)?.cwd))),
        }
    }

    struct World {
        dir: tempfile::TempDir,
        fb: Arc<FakeBackend>,
        engine: Arc<Engine>,
        svc: Arc<AgentService>,
        srv: AppServer,
        home: PathBuf,
        procs: Procs,
        cfg: AgentConfig,
        /// term-1, term-2 … as published, with their agent process.
        terms: Vec<(TerminalId, ProcessKey)>,
    }

    /// The fake's terminals term-1 … (one per process of `procs`), named
    /// Codex by the backend (idle, its empty input box on the screen), each
    /// bound as the binder binds an agent process that holds no session
    /// (`awaiting_first_prompt`): pid 4201, 4202 …, or for term-1 with
    /// `own` this test's process (which a restarted service finds
    /// running). The app server of agent home `home` serves `threads` (and
    /// `turns`); the binder probes nothing (the processes are the fake's).
    async fn world(home: &str, threads: Vec<Thread>, turns: &[(&str, &str)], procs: Vec<Proc>, own: bool) -> World {
        let dir = tempfile::tempdir().unwrap();
        let home = PathBuf::from(home);
        let turns = turns.iter().map(|(id, text)| (id.to_string(), vec![Some(text.to_string())])).collect();
        let script = Script { user_agent: UA.into(), home: home.clone(), more: threads, turns, ..Script::default() };
        let srv = AppServer::start(&home, &(yahui_agents::codex_server::SERVER.socket)(&home), script);
        let fb = Arc::new(FakeBackend::open(None).unwrap());
        let backend: Arc<dyn Backend> = fb.clone();
        let engine = Engine::new(
            Arc::new(IdDeriver::new(&[3; 32], MachineId::from("m_t"))),
            backend,
            "c_test".into(),
            EngineConfig { min_refresh_interval: Duration::ZERO, watch_queue_bytes: 1 << 20, home: Some(dir.path().to_string_lossy().into_owned()) },
        );
        for i in 0..procs.len() {
            let p = json!({"session": "main", "terminal_id": format!("term-{}", i + 1), "agent": "codex", "status": "idle"});
            fb.control("fake.set_terminal", &p).unwrap().unwrap();
        }
        engine.refresh_all().await;
        let table: Procs = Arc::new(Mutex::new(HashMap::new()));
        // A reader nobody watches closes at the next poll.
        let cfg = AgentConfig { env: Some(Env::from_home(dir.path())), unheld_file: Some(dir.path().join(UNHELD_FILE)), probes_per_tick: 0, idle_reader: Duration::ZERO, ..AgentConfig::default() };
        let svc = AgentService::new_with(engine.clone(), cfg.clone(), os(&home, table.clone()));
        let codex = agents::find("codex").unwrap();
        let mut terms = Vec::new();
        for (i, p) in procs.into_iter().enumerate() {
            let native = format!("term-{}", i + 1);
            let id = engine.live_terminals().into_iter().find(|t| engine.locate(IdKind::Terminal, t.id.as_str()).is_some_and(|(_, n)| n == native)).unwrap().id;
            let key = if own && i == 0 {
                let pid = std::process::id();
                ProcessKey { pid, start: yahui_agents::binding::inspect(pid).unwrap().start }
            } else {
                ProcessKey { pid: 4201 + i as u32, start: format!("started as {}", 4201 + i) }
            };
            table.lock().unwrap().insert(key.pid, p);
            let b = Bind {
                agent: codex,
                process: Some(key.clone()),
                conversation: None,
                token: None,
                reason: "awaiting_first_prompt",
                revision: 1,
                observed_at: String::new(),
                moved: None,
                detected: false,
                status: None,
                times: ProcessTimes::default(),
                shell_seen: None,
                screen_holds: false,
            };
            svc.inner.lock().unwrap().bindings.insert(id.clone(), b);
            terms.push((id, key));
        }
        engine.republish();
        let w = World { dir, fb, engine, svc, srv, home, procs: table, cfg, terms };
        for i in 0..w.terms.len() {
            w.screen(i, &fixture("screens/codex/idle-empty.ansi"));
        }
        w
    }

    impl World {
        fn t(&self, i: usize) -> &TerminalId {
            &self.terms[i].0
        }

        /// Rounds of the binder until `f` holds (5 s at most).
        async fn until(&self, what: &str, f: impl Fn(&World) -> bool) {
            for _ in 0..100 {
                self.svc.bind_tick().await;
                if f(self) {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            panic!("timed out: {what}: {:?}", (0..self.terms.len()).map(|i| self.binding(i)).collect::<Vec<_>>());
        }

        /// Rounds of the binder for half a second, `f` holding all along.
        async fn stays(&self, what: &str, f: impl Fn(&World) -> bool) {
            for _ in 0..10 {
                self.svc.bind_tick().await;
                assert!(f(self), "{what}: {:?}", (0..self.terms.len()).map(|i| self.binding(i)).collect::<Vec<_>>());
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
        }

        /// Waits (no binder round) until `f` holds, 3 s at most.
        async fn soon(&self, what: &str, f: impl Fn(&World) -> bool) {
            for _ in 0..60 {
                if f(self) {
                    return;
                }
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            panic!("timed out: {what}: {:?}", (0..self.terms.len()).map(|i| self.binding(i)).collect::<Vec<_>>());
        }

        /// The thread terminal `i` is bound to, and the proof.
        fn bound(&self, i: usize) -> Option<(String, &'static str)> {
            let inner = self.svc.inner.lock().unwrap();
            let b = inner.bindings.get(self.t(i))?;
            b.token.as_ref()?;
            Some((inner.convs.get(b.conversation.as_ref()?)?.session_id.clone(), b.reason))
        }

        fn is(&self, i: usize, id: &str, proof: &str) -> bool {
            self.bound(i).is_some_and(|(s, p)| s == id && p == proof)
        }

        /// Terminal `i`'s conversation, token and reason.
        fn binding(&self, i: usize) -> (Option<ConversationId>, Option<BindingToken>, &'static str) {
            let inner = self.svc.inner.lock().unwrap();
            let b = inner.bindings.get(self.t(i)).unwrap();
            (b.conversation.clone(), b.token.clone(), b.reason)
        }

        fn published(&self, i: usize) -> Terminal {
            self.engine.terminal(self.t(i).as_str()).unwrap()
        }

        fn connected(&self) -> bool {
            self.svc.attach.with_facts(&self.home, |_| ()).is_some()
        }

        fn status_is(&self, id: &str, s: Status) -> bool {
            self.svc.attach.thread(&self.home, id).and_then(|t| t.status).is_some_and(|x| x.0 == s)
        }

        fn screen(&self, i: usize, text: &str) {
            let p = json!({"session": "main", "terminal_id": format!("term-{}", i + 1), "text": text});
            self.fb.control("fake.set_screen", &p).unwrap().unwrap();
        }

        fn status(&self, id: &str, ty: &str) {
            self.srv.notify("thread/status/changed", json!({"threadId": id, "status": status_json(ty)}));
        }

        fn started(&self, t: &Thread) {
            self.srv.notify("thread/started", json!({"thread": thread_json(t)}));
        }

        /// What the next `thread/turns/list` of `id` answers, in turn.
        fn turns(&self, id: &str, answers: Vec<Option<&str>>) {
            self.srv.script.lock().unwrap().turns.insert(id.into(), answers.into_iter().map(|a| a.map(str::to_owned)).collect());
        }

        /// The record of thread `id` in the user's agent files.
        fn record(&self, id: &str) {
            let sessions = self.dir.path().join(".codex/sessions/2026/01/01");
            std::fs::create_dir_all(&sessions).unwrap();
            let meta = json!({"type": "session_meta", "payload": {"id": id, "cwd": DIR, "source": "vscode", "originator": "codex-tui"}});
            std::fs::write(sessions.join(format!("rollout-2026-01-01T00-00-00-{id}.jsonl")), format!("{meta}\n")).unwrap();
        }

        /// `text` sent into terminal `i` as an admitted message is
        /// delivered, under its gate.
        async fn deliver(&self, i: usize, text: &str) {
            let (rt, native) = self.engine.locate(IdKind::Terminal, self.t(i).as_str()).unwrap();
            let codex = agents::find("codex").unwrap();
            let adm = {
                let inner = self.svc.inner.lock().unwrap();
                let b = &inner.bindings[self.t(i)];
                Admitted {
                    runtime_epoch: rt.epoch,
                    process: b.process.clone(),
                    terminal: self.t(i).clone(),
                    session: rt.session,
                    native,
                    input: AgentInput::Prompt { text: text.into(), submit_key: codex.input.unwrap().submit_key },
                    images: Vec::new(),
                    answer: None,
                    reader: codex.screen,
                    token: b.token.clone().unwrap_or_else(|| BindingToken::from("")),
                    setting: None,
                    conversation: b.conversation.clone().unwrap_or_else(|| ConversationId::from("")),
                    def: AgentRef(codex),
                    message: true,
                    steer: false,
                    edit: None,
                    force: false,
                    verify: false,
                }
            };
            let cmd = CommandId::from(format!("send-{text}"));
            self.svc.inner.lock().unwrap().gates.insert(self.t(i).clone(), Gate::Command(cmd.clone()));
            self.svc.deliver_prompt(&adm).await.unwrap();
            self.svc.finish(self.t(i), &cmd, Delivered::Settled);
        }

        /// [`Self::deliver`], the server's threads `active` turning active
        /// 50 ms after the call (as the agent does after the Enter), then
        /// the keystroke match's wait.
        async fn send(&self, i: usize, text: &str, active: &[&str]) {
            self.deliver(i, text).await;
            tokio::time::sleep(Duration::from_millis(50)).await;
            for id in active {
                self.status(id, "active");
            }
            tokio::time::sleep(Duration::from_millis(server::KEYSTROKE_MS as u64 + 300)).await;
        }

        /// The threads `ids` idle again, as the connection sees them.
        async fn idle(&self, ids: &[&str]) {
            for id in ids {
                self.status(id, "idle");
            }
            self.soon("idle", |w| ids.iter().all(|id| w.status_is(id, Status::Idle))).await;
        }

        /// A new watch of `conversation` (kept open while its queue is).
        async fn watch(&self, conversation: &ConversationId) -> (AgentWatchResult, Arc<WatchQueue>) {
            let p: AgentWatchParams = serde_json::from_value(json!({"machine_id": "m_t", "conversation_id": conversation})).unwrap();
            self.svc.watch(p, Arc::new(tokio::sync::Notify::new()), false).await.unwrap()
        }
    }

    fn ambiguous_with_check(t: &Terminal) -> bool {
        matches!(&t.chat_binding, ChatBinding::Unavailable { reason, remedies, .. } if reason == "identity_ambiguous" && remedies.iter().any(|r| r.kind == "verify_session"))
    }

    /// `server_start`: a terminal app alone in its directory binds the one
    /// thread that appeared in its start window, a thread with nothing in
    /// it yet (no record: nothing to read). Two processes started less
    /// than a second apart in one directory stay unbound although each
    /// thread fits only one of them by its time; a thread that fits two
    /// processes binds neither. Both are `identity_ambiguous` with the
    /// session check offered.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_process_start_binds_its_one_thread_only() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/start/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        const CROWDED: &str = "/Users/example/crowded";
        const SHARED: &str = "/Users/example/shared";
        let (one, x, y, z) = (tid(s + 800, 1), tid(s + 400, 2), tid(s + 2_400, 3), tid(s + 1_800, 4));
        let threads = vec![loaded(&one, DIR, None), loaded(&x, CROWDED, None), loaded(&y, CROWDED, None), loaded(&z, SHARED, None)];
        let procs = vec![tui(s, DIR), tui(s, CROWDED), tui(s + 600, CROWDED), tui(s, SHARED), tui(s + 1_500, SHARED)];
        let w = world("/private/tmp/yahui-test/server-bind/start/home", threads, &[], procs, false).await;
        w.until("the lone process bound", |w| w.bound(0).is_some()).await;
        assert_eq!(w.bound(0), Some((one.clone(), server::SERVER_START)));
        let t = w.published(0);
        assert!(matches!(&t.chat_binding, ChatBinding::Bound { session_id: Some(id), .. } if *id == one), "{:?}", t.chat_binding);
        assert_eq!(t.transcript_state, TranscriptState::Locating);
        let conv = w.binding(0).0.unwrap();
        assert!(w.watch(&conv).await.0.snapshot.items.is_empty());
        w.until("the others ambiguous", |w| (1..5).all(|i| ambiguous_with_check(&w.published(i)))).await;
        w.stays("the others unbound", |w| (1..5).all(|i| w.bound(i).is_none())).await;
    }

    /// `argv_resume`: a process started on a thread's id binds it once the
    /// server has it loaded; not when a newer thread appeared in its
    /// directory since it started (its arguments still name the old one
    /// after a switch to a new thread).
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_process_started_on_a_thread_binds_it_unless_a_newer_one_appeared() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/argv/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let (old, old2, newer) = (tid(s - 3_600_000, 1), tid(s - 3_600_000, 2), tid(s + 5_000, 3));
        let threads = vec![loaded(&old, DIR, None), loaded(&old2, OTHER, None), loaded(&newer, OTHER, None)];
        let resumed = |id: &str, cwd| Proc { argv: vec!["codex".into(), "resume".into(), id.into()], ..tui(s, cwd) };
        let w = world("/private/tmp/yahui-test/server-bind/argv/home", threads, &[], vec![resumed(&old, DIR), resumed(&old2, OTHER)], false).await;
        w.until("bound by its arguments", |w| w.bound(0).is_some()).await;
        assert_eq!(w.bound(0), Some((old, server::ARGV_RESUME)));
        w.stays("a newer thread in its directory", |w| w.bound(1).is_none()).await;
    }

    /// `keystroke`: Yahui's send names the thread that turns active right
    /// after it, when that thread's newest user message is the typed text.
    /// The bound thread is confirmed; a wrongly bound terminal moves to the
    /// thread that took the message (a new conversation and token). Two
    /// threads turning active in the window, none, a thread started inside
    /// it, or another text leave the binding as it is. The user message
    /// may reach the server only on a later try.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_thread_a_keyed_send_turns_active_is_the_terminals() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/keystroke/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let (t1, t2, t3) = (tid(s + 800, 1), tid(s - 60_000, 2), tid(s - 60_000, 3));
        let threads = vec![loaded(&t1, DIR, None), loaded(&t2, DIR, None), loaded(&t3, DIR, None)];
        let w = world("/private/tmp/yahui-test/server-bind/keystroke/home", threads, &[(&t1, "first"), (&t2, "second")], vec![tui(s, DIR)], false).await;
        w.until("bound at the start", |w| w.is(0, &t1, server::SERVER_START)).await;
        let start = w.binding(0);

        // The bound thread took the message: confirmed, nothing changes.
        w.send(0, "first", &[&t1]).await;
        w.soon("the newest turn asked for", |w| w.srv.turns_asked().contains(&t1)).await;
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert_eq!(w.binding(0), start);
        w.idle(&[&t1]).await;

        // Another thread took it: the terminal moves there.
        w.send(0, "second", &[&t2]).await;
        w.soon("rebound", |w| w.is(0, &t2, server::KEYSTROKE)).await;
        let moved = w.binding(0);
        assert_ne!(moved.0, start.0);
        assert_ne!(moved.1, start.1);
        w.idle(&[&t2]).await;

        // Two threads turned active in the window (both hold the text): nothing.
        let asked = w.srv.turns_asked().len();
        w.turns(&t1, vec![Some("third")]);
        w.turns(&t3, vec![Some("third")]);
        w.send(0, "third", &[&t1, &t3]).await;
        tokio::time::sleep(Duration::from_millis(300)).await;
        assert_eq!(w.binding(0), moved);
        assert_eq!(w.srv.turns_asked().len(), asked, "nothing asked for two candidates");
        w.idle(&[&t1, &t3]).await;

        // None turned active.
        w.send(0, "fourth", &[]).await;
        assert_eq!(w.binding(0), moved);

        // A thread started inside the window (another client's new thread).
        let t4 = tid(attach::now_ms(), 4);
        w.turns(&t4, vec![Some("fifth")]);
        w.deliver(0, "fifth").await;
        tokio::time::sleep(Duration::from_millis(50)).await;
        w.started(&loaded(&t4, OTHER, None));
        w.status(&t4, "active");
        tokio::time::sleep(Duration::from_millis(server::KEYSTROKE_MS as u64 + 600)).await;
        assert_eq!(w.binding(0), moved);
        assert!(!w.srv.turns_asked().contains(&t4));
        w.idle(&[&t4]).await;

        // Its newest message is another text.
        w.turns(&t3, vec![Some("something else")]);
        let asked = w.srv.turns_asked().len();
        w.send(0, "sixth", &[&t3]).await;
        w.soon("the newest turn asked for", |w| w.srv.turns_asked().len() > asked).await;
        tokio::time::sleep(Duration::from_millis(200)).await;
        assert_eq!(w.binding(0), moved);
        w.idle(&[&t3]).await;

        // The user message is there on the third try.
        w.turns(&t3, vec![None, None, Some("seventh")]);
        let asked = w.srv.turns_asked().len();
        w.send(0, "seventh", &[&t3]).await;
        w.soon("rebound on a later try", |w| w.is(0, &t3, server::KEYSTROKE)).await;
        assert_eq!(w.srv.turns_asked().len(), asked + 3);
    }

    /// Switches inside the terminal app, each attributed to the one
    /// terminal it can be: a new thread in the directory of the one client
    /// process there, whose screen shows a new conversation (`/new`); a
    /// fork of the thread bound in one terminal; a resume of a thread the
    /// one client's screen shows (its name). Each moves the terminal: a new
    /// conversation and token.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn switches_move_the_terminal_they_are_attributed_to() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/switch/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let t1 = tid(s + 800, 1);
        let w = world("/private/tmp/yahui-test/server-bind/switch/home", vec![loaded(&t1, DIR, None)], &[], vec![tui(s, DIR)], false).await;
        w.until("bound at the start", |w| w.is(0, &t1, server::SERVER_START)).await;
        let mut seen = vec![w.binding(0)];

        w.screen(0, &fixture("codex-server/screens/new-thread.txt"));
        let t2 = tid(attach::now_ms(), 2);
        w.started(&loaded(&t2, DIR, None));
        w.until("/new", |w| w.is(0, &t2, server::SWITCH)).await;
        seen.push(w.binding(0));

        let t3 = tid(attach::now_ms(), 3);
        w.started(&Thread { forked_from: Some(t2.clone()), ..loaded(&t3, DIR, None) });
        w.until("/fork", |w| w.is(0, &t3, server::FORK)).await;
        seen.push(w.binding(0));

        let t4 = tid(s - 3_600_000, 4);
        w.srv.script.lock().unwrap().more.push(Thread { status: "notLoaded".into(), loaded: false, ..loaded(&t4, DIR, Some("Parser fix")) });
        w.turns(&t4, vec![Some("Now add a test for the empty input case and run the whole suite")]);
        w.screen(0, &fixture("codex-server/screens/resumed.txt"));
        w.status(&t4, "idle");
        w.srv.notify("thread/goal/cleared", json!({"threadId": t4}));
        w.until("/resume", |w| w.is(0, &t4, server::SWITCH)).await;
        seen.push(w.binding(0));

        for (i, a) in seen.iter().enumerate() {
            for b in &seen[i + 1..] {
                assert!(a.0 != b.0 && a.1 != b.1, "{seen:?}");
            }
        }
    }

    /// A menu or picker read in the terminal of a server binding (the slash
    /// menu `/new` and `/resume` are typed into, the resume picker) leaves
    /// it bound and sendable: the server follows the switch a picker makes,
    /// and the next keyed send corrects one it does not.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_menu_leaves_a_server_binding_sendable() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/menu/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let t1 = tid(s + 800, 1);
        let w = world("/private/tmp/yahui-test/server-bind/menu/home", vec![loaded(&t1, DIR, None)], &[], vec![tui(s, DIR)], false).await;
        w.until("bound at the start", |w| w.is(0, &t1, server::SERVER_START)).await;
        let before = w.binding(0);
        w.screen(0, &fixture("screens/codex/v175-status-overview.ansi"));
        w.svc.screen(serde_json::from_value(json!({"machine_id": "m_t", "terminal_id": w.t(0).as_str()})).unwrap()).await.unwrap();
        let inner = w.svc.inner.lock().unwrap();
        let b = inner.bindings.get(w.t(0)).unwrap();
        assert_eq!((b.conversation.clone(), b.token.clone(), b.reason), before);
        assert!(b.moved.is_none(), "{:?}", b.moved);
    }

    /// Switches not attributed to exactly one terminal move nothing: a new
    /// thread in a directory with two client processes; a resume no screen
    /// shows, and one two screens show; a goal set on a running thread
    /// (the same mark as a resume, after no idle state).
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn switches_not_attributed_to_one_terminal_move_nothing() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/unattributed/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let (t1, t2) = (tid(s + 800, 1), tid(s + 5_800, 2));
        let w = world("/private/tmp/yahui-test/server-bind/unattributed/home", vec![loaded(&t1, DIR, None), loaded(&t2, DIR, None)], &[], vec![tui(s, DIR), tui(s + 5_000, DIR)], false).await;
        w.until("both bound at their start", |w| w.is(0, &t1, server::SERVER_START) && w.is(1, &t2, server::SERVER_START)).await;
        let before = (w.binding(0), w.binding(1));
        let unchanged = |w: &World| (w.binding(0), w.binding(1)) == before;

        let (fresh, resumed) = (fixture("codex-server/screens/new-thread.txt"), fixture("codex-server/screens/resumed.txt"));
        w.screen(0, &fresh);
        w.screen(1, &fresh);
        w.started(&loaded(&tid(attach::now_ms(), 3), DIR, None));
        w.stays("/new with two clients in the directory", unchanged).await;

        let t4 = tid(s - 3_600_000, 4);
        w.srv.script.lock().unwrap().more.push(Thread { status: "notLoaded".into(), loaded: false, ..loaded(&t4, DIR, Some("Parser fix")) });
        w.turns(&t4, vec![Some("Now add a test for the empty input case and run the whole suite")]);
        w.status(&t4, "idle");
        w.srv.notify("thread/goal/cleared", json!({"threadId": t4}));
        w.stays("a resume no screen shows", unchanged).await;

        w.screen(0, &resumed);
        w.screen(1, &resumed);
        w.status(&t4, "notLoaded");
        w.srv.notify("thread/goal/updated", json!({"threadId": t4, "turnId": null}));
        w.stays("a resume two screens show", unchanged).await;

        let t5 = tid(s - 3_600_000, 5);
        w.srv.script.lock().unwrap().more.push(Thread { status: "active".into(), loaded: false, ..loaded(&t5, DIR, Some("Parser fix")) });
        w.turns(&t5, vec![Some("Now add a test for the empty input case and run the whole suite")]);
        w.screen(1, &fresh);
        w.status(&t5, "active");
        w.srv.notify("thread/goal/updated", json!({"threadId": t5, "turnId": null}));
        w.stays("a goal set on a running thread", unchanged).await;
    }

    /// A new thread right after a process started in its directory is that
    /// process's start (`server_start`, once its window is over), not a
    /// switch of the one client there, although its screen shows a new
    /// conversation.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_thread_started_right_after_a_process_is_its_start_not_a_switch() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/at-start/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 500;
        let w = world("/private/tmp/yahui-test/server-bind/at-start/home", Vec::new(), &[], vec![tui(s, DIR)], false).await;
        w.screen(0, &fixture("codex-server/screens/new-thread.txt"));
        w.until("attached", World::connected).await;
        let t6 = tid(s + 700, 6);
        w.started(&loaded(&t6, DIR, None));
        w.until("bound", |w| w.bound(0).is_some()).await;
        assert_eq!(w.bound(0), Some((t6, server::SERVER_START)));
    }

    /// Step D through the service, then the path going off mid-way (a shape
    /// the adapter does not read; the connection lost): the server's run
    /// state over the backend's status, as the agent's own
    /// (`program_reported`, the server's time), waiting flags as
    /// `blocked`; the thread's name as the conversation's title. Off: the
    /// binding stays, the status falls back to the backend's at once, the
    /// title stays, and a later send is not checked.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_server_path_going_off_keeps_bindings_and_titles_and_drops_status() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/off-shape/home/app-server-control/app-server-control.sock");
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/off-lost/home/app-server-control/app-server-control.sock");
        for (home, lost) in [("/private/tmp/yahui-test/server-bind/off-shape/home", false), ("/private/tmp/yahui-test/server-bind/off-lost/home", true)] {
            let s = attach::now_ms() - 10_000;
            let t1 = tid(s + 800, 1);
            let w = world(home, vec![loaded(&t1, DIR, Some("Fix the parser"))], &[], vec![tui(s, DIR)], false).await;
            w.record(&t1);
            let backend = w.published(0).status.unwrap();
            assert_eq!(backend.state, "idle");
            w.until("bound at the start", |w| w.is(0, &t1, server::SERVER_START)).await;

            let at = s + 9_000;
            w.srv.send(json!({"method": "thread/status/changed", "params": {"threadId": t1, "status": status_json("active")}, "emittedAtMs": at}));
            w.soon("working", |w| w.published(0).status.is_some_and(|s| s.state == "working")).await;
            let st = w.published(0).status.unwrap();
            assert_eq!(st.source, StatusSource::ProgramReported);
            assert_eq!(st.observed_at, crate::time::format_rfc3339(std::time::UNIX_EPOCH + Duration::from_millis(at as u64)));
            w.status(&t1, "waiting");
            w.soon("blocked", |w| w.published(0).status.is_some_and(|s| s.state == "blocked" && s.source == StatusSource::ProgramReported)).await;

            let conv = w.binding(0).0.unwrap();
            let (first, q1) = w.watch(&conv).await;
            assert_eq!(first.snapshot.info.title.as_deref(), Some("Fix the parser"));
            w.srv.notify("thread/name/updated", json!({"threadId": t1, "threadName": "Parser fixed"}));
            w.soon("renamed", |w| w.svc.attach.thread(&w.home, &t1).is_some_and(|t| t.name.as_deref() == Some("Parser fixed"))).await;
            w.svc.poll_tick().await;
            let (renamed, q2) = w.watch(&conv).await;
            assert_eq!(renamed.snapshot.info.title.as_deref(), Some("Parser fixed"));

            let bound = w.binding(0);
            if lost {
                w.procs.lock().unwrap().get_mut(&w.terms[0].1.pid).unwrap().client = false;
                w.srv.drop_conn();
            } else {
                w.status(&t1, "sleeping");
            }
            w.soon("off", |w| !w.connected()).await;
            w.soon("the backend's status at once", |w| w.published(0).status.as_ref() == Some(&backend)).await;
            if !lost {
                w.soon("off for the shape", |w| w.svc.attach.off(&w.home).is_some()).await;
                assert_eq!(w.svc.attach.off(&w.home).map(|o| o.1), Some("status_type"));
            }
            w.stays("the binding stays", |w| w.binding(0) == bound).await;
            assert_eq!(w.published(0).status.as_ref(), Some(&backend));
            // The title stays, also for a reader started anew (its records
            // read again from the start).
            w.svc.poll_tick().await;
            let (kept, q3) = w.watch(&conv).await;
            assert_eq!(kept.snapshot.info.title.as_deref(), Some("Parser fixed"), "the title stays");
            for q in [q1, q2, q3] {
                q.close_with_reason("test");
            }
            w.svc.poll_tick().await;
            assert!(w.svc.inner.lock().unwrap().convs[&conv].reader.is_none(), "the reader closed");
            assert_eq!(w.watch(&conv).await.0.snapshot.info.title.as_deref(), Some("Parser fixed"), "the title stays in a new reader");
            assert!(w.svc.key_watch(w.t(0), "later").is_none(), "a later send is not checked");
        }
    }

    /// The facts' threads stay bounded: a thread the server closes is
    /// dropped at the next binder tick, unless a terminal is bound to it;
    /// one seen live again (a resume) is kept again. Before: every thread
    /// ever seen stayed.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn closed_threads_leave_the_facts_unless_bound() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/closed/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let (t1, t2) = (tid(s + 800, 1), tid(s - 3_600_000, 2));
        let w = world("/private/tmp/yahui-test/server-bind/closed/home", vec![loaded(&t1, DIR, None), loaded(&t2, OTHER, None)], &[], vec![tui(s, DIR)], false).await;
        w.until("bound at the start", |w| w.is(0, &t1, server::SERVER_START)).await;
        w.soon("both read", |w| w.svc.attach.thread(&w.home, &t2).is_some()).await;
        for id in [&t1, &t2] {
            w.srv.notify("thread/closed", json!({"threadId": id}));
        }
        w.until("the unbound closed thread dropped", |w| w.svc.attach.thread(&w.home, &t2).is_none()).await;
        w.stays("the bound one kept", |w| w.svc.attach.thread(&w.home, &t1).is_some()).await;
        w.status(&t2, "idle");
        w.soon("seen again", |w| w.status_is(&t2, Status::Idle)).await;
        w.stays("kept again", |w| w.svc.attach.thread(&w.home, &t2).is_some()).await;
    }

    /// A real process for a terminal (the session check proves its
    /// process), its whole group killed at the end.
    struct Running(std::process::Child);
    impl Drop for Running {
        fn drop(&mut self) {
            // SAFETY: this test owns the process group it created.
            unsafe { libc::kill(-(self.0.id() as i32), libc::SIGKILL) };
            let _ = self.0.wait();
        }
    }

    /// The session check on a server path. Two processes started together
    /// in one directory are both `identity_ambiguous`; the panel of the
    /// first names a thread before its first message, which has no record.
    /// The process's connected server reports it as a main thread: the
    /// check binds it (`session_panel`). An id the server does not report
    /// is not bound (`no_match`). Before: no record, so `no_match` for both.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn the_session_check_binds_a_thread_its_server_reports_without_a_record() {
        use std::os::unix::process::CommandExt;
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/check/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let (x, y, unknown) = (tid(s + 400, 1), tid(s + 800, 2), tid(s + 900, 3));
        let mut w = world("/private/tmp/yahui-test/server-bind/check/home", vec![loaded(&x, DIR, None), loaded(&y, DIR, None)], &[], vec![tui(s, DIR), tui(s, DIR)], false).await;
        // Terminal 1: a real shell whose child the check proves as the
        // agent process.
        let child = Running(std::process::Command::new("sh").args(["-c", "sleep 120 & wait"]).process_group(0).spawn().unwrap());
        let mut pid = 0;
        for _ in 0..50 {
            let out = std::process::Command::new("pgrep").args(["-P", &child.0.id().to_string()]).output().unwrap();
            if let Ok(p) = String::from_utf8_lossy(&out.stdout).trim().parse::<u32>() {
                pid = p;
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        let key = ProcessKey { pid, start: yahui_agents::binding::inspect(pid).unwrap().start };
        w.fb.control("fake.set_terminal", &json!({"session": "main", "terminal_id": "term-1", "pid": child.0.id()})).unwrap().unwrap();
        w.engine.refresh_all().await;
        {
            let mut procs = w.procs.lock().unwrap();
            let p = procs.remove(&w.terms[0].1.pid).unwrap();
            procs.insert(pid, p);
        }
        w.svc.inner.lock().unwrap().bindings.get_mut(w.t(0)).unwrap().process = Some(key.clone());
        w.terms[0].1 = key;
        w.until("both ambiguous", |w| (0..2).all(|i| ambiguous_with_check(&w.published(i)))).await;

        let check = |id: String, command: &'static str| {
            let w = &w;
            async move {
                let codex = |name: &str| fixture(&format!("screens/codex/{name}"));
                let screen = |p: serde_json::Value| {
                    let mut p = p;
                    p["session"] = json!("main");
                    p["terminal_id"] = json!("term-1");
                    w.fb.control("fake.set_screen", &p).unwrap().unwrap();
                };
                screen(json!({"text": codex("idle-empty.ansi")}));
                screen(json!({"after": codex("v175-status-overview.ansi"), "on_key": [
                    {"key": "right", "text": codex("v175-status-session.ansi").replace("00000000-0000-4000-8000-000000000001", &id)},
                    {"key": "esc", "text": codex("idle-empty.ansi")}
                ]}));
                let (rt, _) = w.engine.locate(IdKind::Terminal, w.t(0).as_str()).unwrap();
                let p: CommandSubmitParams = serde_json::from_value(json!({"machine_id": "m_t", "command_id": command, "kind": "agent.verify_session",
                    "target": {"runtime_id": rt.runtime_id, "terminal_id": w.t(0)}, "preconditions": {"runtime_epoch": rt.epoch}, "input": {}})).unwrap();
                let a = w.svc.admit(&p.command_id, &p, &AgentIntent::VerifySession(Default::default()), None).await.unwrap();
                let r = w.svc.verify_session(&a).await.unwrap();
                w.svc.finish(w.t(0), &p.command_id, Delivered::Settled);
                r
            }
        };
        let r = check(unknown.clone(), "check_unknown").await;
        assert_eq!((r.outcome, r.reason, r.session_id.as_deref()), (VerifyOutcome::NotVerified, Some(NotVerifiedReason::NoMatch), Some(unknown.as_str())));
        assert!(w.bound(0).is_none());
        let r = check(y.clone(), "check_y").await;
        assert_eq!((&r.outcome, r.session_id.as_deref()), (&VerifyOutcome::Verified, Some(y.as_str())), "{r:?}");
        assert!(w.is(0, &y, "session_panel"), "{:?}", w.bound(0));
        assert!(w.bound(1).is_none());
    }

    /// A binding by a server proof is kept over a restart of the source and
    /// bound again, with its proof, when the probe finds the same process
    /// and the thread's record exists.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_server_binding_is_bound_again_after_a_restart_of_the_source() {
        let _ = std::fs::remove_file("/private/tmp/yahui-test/server-bind/restore/home/app-server-control/app-server-control.sock");
        let s = attach::now_ms() - 10_000;
        let t1 = tid(s + 800, 1);
        let w = world("/private/tmp/yahui-test/server-bind/restore/home", vec![loaded(&t1, DIR, None)], &[], vec![tui(s, DIR)], true).await;
        w.record(&t1);
        w.until("bound at the start", |w| w.is(0, &t1, server::SERVER_START)).await;
        let before = w.binding(0);
        let again = AgentService::new_with(w.engine.clone(), w.cfg.clone(), os(&w.home, w.procs.clone()));
        let codex = agents::find("codex").unwrap();
        assert!(again.apply(w.t(0), codex, Resolution::NotStarted { process: w.terms[0].1.clone() }));
        let inner = again.inner.lock().unwrap();
        let b = &inner.bindings[w.t(0)];
        assert_eq!((b.conversation.clone(), b.token.clone(), b.reason), before);
        assert_eq!(inner.convs[b.conversation.as_ref().unwrap()].session_id, t1);
    }
}
