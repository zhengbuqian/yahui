//! One runtime: one herdr-core session (core socket).
//!
//! A supervisor task per session:
//!
//! 1. waits for the core: once a second while its socket file is absent it
//!    looks for the file (one `stat`), and while the file is there it
//!    connects an [`hc_backend::Backend`] (retrying with a short backoff);
//! 2. then follows hc-backend's change channel. Every change is an
//!    invalidation hint for the engine; a change of epoch, capabilities,
//!    liveness, the core's version or whether the runtime is listed at all
//!    is also a runtime change. hc-backend itself reconnects when the line
//!    drops and tells a restarted core by its pid (new epoch).
//!
//! The runtime is listed only once the source has reached this core
//! ([`listed`]): a machine without herdr-core, or whose core does not run,
//! shows nothing for it. A core that stops removes its socket file, and its
//! runtime goes away once the file has been gone for [`STOP_WAIT`]: a core
//! that restarts removes the file and makes it again a moment later, and its
//! runtime stays, stale, until the line is back. A core that went away
//! leaving its socket file behind (a crash) keeps its runtime, stale, until
//! it is back.
//!
//! Reading never writes to the core: the snapshot is a pure function of
//! what hc-backend observed ([`crate::mapping`]).

use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use hc_backend::document::DocKind;
use tokio::sync::watch;
use tracing::{debug, info};
use yahui_protocol::command::{ManagementCommand, ManagementResult, WorktreeEntry};
use yahui_protocol::ApiError;
use yahui_source::backend::{
    BackendError, EventSink, LaunchLine, Liveness, NativeSnapshot, RuntimeInfo, AGENT_DRAFT_GUARD_CAPABILITY, AGENT_INPUT_CAPABILITY, LAUNCH_CAPABILITIES,
    TERMINAL_VIEW_CAPABILITY,
};

use crate::mapping::{self, Statuses};

/// Epoch reported before any core was reached.
pub const NO_EPOCH: &str = "none";

const BACKOFF_MIN: Duration = Duration::from_millis(100);
const BACKOFF_MAX: Duration = Duration::from_millis(1000);

/// How long a core whose line dropped and whose socket file is gone still
/// counts as there. A restarting core removes its socket file and makes it
/// again (about 0.1 s apart), then the line comes back; a stopped core's
/// file stays gone.
const STOP_WAIT: Duration = Duration::from_secs(2);

/// Whether the runtime is listed: the source has reached the core in this
/// process (`seen`), and the core is connected, or its socket file is still
/// there (herdr-core removes it when it stops; a crash leaves it), or the
/// file has been gone for less than [`STOP_WAIT`] (`gone_for`: a restart).
pub(crate) fn listed(seen: bool, connected: bool, socket_present: bool, gone_for: Duration) -> bool {
    seen && (connected || socket_present || gone_for < STOP_WAIT)
}

/// The runtime of session `name` from what hc-backend observed (the epoch
/// and the snapshot). The backend version is the one the core said in its
/// `hello`; hc-backend keeps it while the line is down.
fn runtime_info(name: &str, epoch: Option<String>, s: hc_backend::Snapshot) -> RuntimeInfo {
    let epoch = epoch.unwrap_or_else(|| NO_EPOCH.to_owned());
    let doc: DocKind = s.document.state.kind();
    let liveness = if s.connected { Liveness::Online } else { Liveness::Stale };
    let backend_version = s.core.map(|c| c.version).filter(|v| !v.is_empty());
    RuntimeInfo {
        backend: yahui_protocol::catalog::Backend::HerdrCore,
        session_name: name.to_owned(),
        epoch,
        capabilities: {
            let mut c = hc_backend::capabilities(&doc);
            c.push(TERMINAL_VIEW_CAPABILITY.to_owned());
            c.push(AGENT_INPUT_CAPABILITY.to_owned());
            // `terminal.send` holds a message while a person types
            // and until a draft is cleared (its input gate).
            c.push(AGENT_DRAFT_GUARD_CAPABILITY.to_owned());
            c.extend(LAUNCH_CAPABILITIES.iter().map(|k| (*k).to_owned()));
            c
        },
        // The document keeps any ratio in (0, 1).
        ratio_range: None,
        liveness,
        backend_version,
    }
}

#[derive(Debug, Clone)]
pub struct SessionConfig {
    /// Runtime session name (the herdr-core session, `HC_SESSION`).
    pub name: String,
    pub backend: hc_backend::Config,
}

pub struct Session {
    cfg: SessionConfig,
    /// The core's socket file (`None`: the environment names none).
    socket: Option<PathBuf>,
    backend: Mutex<Option<hc_backend::Backend>>,
    sink: OnceLock<EventSink>,
    /// The runtime as last reported to the engine (`None`: not listed).
    last: Mutex<Option<RuntimeInfo>>,
    statuses: Mutex<Statuses>,
    /// Since when the line is down with the socket file gone, as
    /// [`Session::changed`] saw it (`None`: the core is there).
    gone: Mutex<Option<Instant>>,
    /// The first look for the core has finished (either way).
    tried: watch::Sender<bool>,
}

impl Session {
    pub fn new(cfg: SessionConfig) -> Arc<Session> {
        Arc::new(Session {
            socket: cfg
                .backend
                .socket
                .clone()
                .or_else(|| hc_backend::paths::socket_path(&hc_backend::paths::ProcessEnv).ok()),
            cfg,
            backend: Mutex::new(None),
            sink: OnceLock::new(),
            last: Mutex::new(None),
            statuses: Mutex::new(Statuses::new()),
            gone: Mutex::new(None),
            tried: watch::channel(false).0,
        })
    }

    pub fn name(&self) -> &str {
        &self.cfg.name
    }

    pub fn start(self: &Arc<Self>, sink: EventSink) {
        let _ = self.sink.set(sink);
        tokio::spawn(self.clone().supervise());
    }

    fn home(&self) -> String {
        self.cfg.backend.home.to_string_lossy().into_owned()
    }

    fn current(&self) -> Option<hc_backend::Backend> {
        self.backend.lock().unwrap().clone()
    }

    /// The hc-backend session, once the first connection succeeded (it
    /// reconnects by itself afterwards).
    pub fn backend(&self) -> Option<hc_backend::Backend> {
        self.current()
    }

    /// The catalog (native IDs) of an hc-backend snapshot, as published
    /// (statuses aside).
    pub fn native_of(&self, snap: &hc_backend::Snapshot) -> NativeSnapshot {
        let a = mapping::view(snap, &self.home());
        mapping::map_arrangement(&a, &a.document, &Statuses::new())
    }

    fn socket_present(&self) -> bool {
        self.socket.as_deref().is_some_and(|p| std::fs::symlink_metadata(p).is_ok())
    }

    /// The runtime, when it is listed ([`listed`]).
    fn compute(&self) -> Option<RuntimeInfo> {
        let b = self.current()?;
        let s = b.snapshot();
        let gone_for = self.gone.lock().unwrap().map_or(Duration::ZERO, |t| t.elapsed());
        listed(true, s.connected, self.socket_present(), gone_for).then(|| runtime_info(&self.cfg.name, b.epoch(), s))
    }

    /// Notes whether the core is there (connected, or its socket file
    /// present). Returns true when it has just gone: the caller looks again
    /// after [`STOP_WAIT`], when a core that only restarted is back.
    fn note_gone(&self) -> bool {
        let there = self.current().is_none_or(|b| b.snapshot().connected) || self.socket_present();
        let mut gone = self.gone.lock().unwrap();
        match (there, *gone) {
            (true, _) => {
                *gone = None;
                false
            }
            (false, Some(_)) => false,
            (false, None) => {
                *gone = Some(Instant::now());
                true
            }
        }
    }

    /// Something changed: hint the engine, and report the runtime itself
    /// when it was listed or delisted, or its epoch, capabilities, liveness
    /// or the core's version moved.
    fn changed(self: &Arc<Self>) {
        if self.note_gone() {
            let me = self.clone();
            tokio::spawn(async move {
                tokio::time::sleep(STOP_WAIT).await;
                me.changed();
            });
        }
        let info = self.compute();
        let moved = {
            let mut last = self.last.lock().unwrap();
            let moved = *last != info;
            if moved {
                match &info {
                    Some(i) => info!(session = %self.cfg.name, epoch = %i.epoch, liveness = ?i.liveness,
                        capabilities = i.capabilities.len(), "herdr-core runtime"),
                    None => info!(session = %self.cfg.name, "herdr-core stopped; runtime not listed"),
                }
                *last = info;
            }
            moved
        };
        if let Some(s) = self.sink.get() {
            if moved {
                s.runtimes_changed();
            }
            s.invalidate(&self.cfg.name);
        }
    }

    async fn supervise(self: Arc<Self>) {
        let mut delay = BACKOFF_MIN;
        let b = loop {
            // No socket file, no core: nothing to connect to (one stat).
            if self.socket_present() {
                match hc_backend::Backend::connect(self.cfg.backend.clone()).await {
                    Ok(b) => break b,
                    Err(e) => debug!(session = %self.cfg.name, error = %e, "herdr-core not reachable"),
                }
            }
            let _ = self.tried.send(true);
            tokio::time::sleep(delay).await;
            delay = (delay * 2).min(BACKOFF_MAX);
        };
        let mut rx = b.changes();
        *self.backend.lock().unwrap() = Some(b);
        self.changed();
        let _ = self.tried.send(true);
        while rx.changed().await.is_ok() {
            rx.borrow_and_update();
            self.changed();
        }
    }

    /// The runtime as the engine sees it, when it is listed. Waits (bounded)
    /// for the first look for the core so a starting daemon lists a running
    /// core at once.
    pub async fn info(&self) -> Option<RuntimeInfo> {
        let mut rx = self.tried.subscribe();
        let _ = tokio::time::timeout(Duration::from_secs(3), rx.wait_for(|t| *t)).await;
        self.compute()
    }

    pub async fn snapshot(&self) -> Result<NativeSnapshot, BackendError> {
        let b = self
            .current()
            .ok_or_else(|| BackendError("herdr-core not connected yet".into()))?;
        let snap = b.snapshot();
        let a = mapping::view(&snap, &self.home());
        let mut st = self.statuses.lock().unwrap();
        mapping::observe_statuses(&mut st, &a, &yahui_source::time::now_rfc3339());
        Ok(mapping::map_arrangement(&a, &a.document, &st))
    }

    fn connected(&self, epoch: &str) -> Result<hc_backend::Backend, ApiError> {
        let b = self
            .current()
            .ok_or_else(|| mapping::offline("herdr-core is not connected"))?;
        if b.epoch().as_deref() != Some(epoch) {
            return Err(mapping::target_stale(
                "the herdr-core runtime epoch changed",
            ));
        }
        Ok(b)
    }

    pub async fn execute(
        &self,
        epoch: &str,
        command: ManagementCommand,
    ) -> Result<ManagementResult, ApiError> {
        let b = self.connected(epoch)?;
        b.execute(&command).await.map_err(mapping::map_error)
    }

    /// Starts an agent in the shell of the terminal `address` at `epoch`
    /// (`agent.launch`, see [`crate::input::launch`]).
    pub async fn launch_agent(
        &self,
        epoch: &str,
        address: &str,
        line: &LaunchLine,
        deadline: std::time::Instant,
    ) -> Result<(), ApiError> {
        let b = self.connected(epoch)?;
        crate::input::launch(&b, address, line, deadline).await
    }

    pub async fn worktree_list(&self, workspace: &str) -> Result<Vec<WorktreeEntry>, ApiError> {
        let b = self
            .current()
            .ok_or_else(|| mapping::offline("herdr-core is not connected"))?;
        b.worktree_list(workspace)
            .await
            .map(|r| r.worktrees)
            .map_err(mapping::map_error)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The runtime names the version herdr-core said in its `hello`: none
    /// before the first connection, the core's while connected, the last
    /// one while the line is down (hc-backend keeps `Snapshot.core`), and
    /// none for an empty one.
    #[test]
    fn the_runtime_reports_the_cores_version() {
        let snap = |connected: bool, version: &str| {
            let core = hc_backend::CoreIdentity {
                id: "core-1".into(),
                name: "default".into(),
                version: version.into(),
                pid: 7,
            };
            hc_backend::Snapshot { connected, core: Some(core), ..Default::default() }
        };
        let epoch = || Some("core-1-7".to_owned());
        let rt = runtime_info("default", None, hc_backend::Snapshot::default());
        assert_eq!((rt.liveness, rt.backend_version, rt.epoch.as_str()), (Liveness::Stale, None, NO_EPOCH));
        let rt = runtime_info("default", epoch(), snap(true, "0.1.21"));
        assert_eq!((rt.liveness, rt.backend_version.as_deref()), (Liveness::Online, Some("0.1.21")));
        assert_eq!(rt.epoch, "core-1-7");
        let rt = runtime_info("default", epoch(), snap(false, "0.1.21"));
        assert_eq!((rt.liveness, rt.backend_version.as_deref()), (Liveness::Stale, Some("0.1.21")));
        assert_eq!(runtime_info("default", epoch(), snap(true, "")).backend_version, None);
        // No ratio limits beyond (0, 1).
        assert_eq!(rt.ratio_range, None);
    }

    /// Listed once reached; a stop (socket file removed and still gone
    /// after the wait) delists it, a restart (the file gone for a moment)
    /// and a crash (socket file left) keep it stale.
    #[test]
    fn the_runtime_is_listed_once_reached_until_the_core_stops() {
        let (now, moment, long) = (Duration::ZERO, Duration::from_millis(100), STOP_WAIT);
        // (seen, connected, socket file, the file gone for) → listed
        for (seen, connected, present, gone_for, want) in [
            (false, false, false, long, false),  // not installed / never started
            (false, false, true, now, false),    // a socket file nobody answers on
            (true, true, true, now, true),       // running
            (true, false, true, now, true),      // gone, socket file left: stale
            (true, false, false, now, true),     // the line just dropped, the file removed
            (true, false, false, moment, true),  // restarting: the file not made again yet
            (true, false, false, long, false),   // stopped: the file stayed gone
            (true, true, false, long, true),     // connected while the file was unlinked
        ] {
            assert_eq!(listed(seen, connected, present, gone_for), want, "{seen} {connected} {present} {gone_for:?}");
        }
    }

    /// A session whose core never ran is not listed, and the source never
    /// tries to connect to it (no socket file).
    #[tokio::test]
    async fn a_core_that_does_not_run_lists_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let s = Session::new(SessionConfig {
            name: "default".into(),
            backend: hc_backend::Config {
                socket: Some(dir.path().join("absent/default.sock")),
                home: dir.path().to_owned(),
                ..hc_backend::Config::default()
            },
        });
        let sink = EventSink::new();
        s.start(sink.clone());
        assert_eq!(s.info().await, None);
        tokio::time::sleep(Duration::from_millis(350)).await;
        assert_eq!(s.info().await, None);
        assert!(s.backend().is_none());
        assert!(!sink.take().runtimes, "no runtime change for a core that is not there");
    }
}
