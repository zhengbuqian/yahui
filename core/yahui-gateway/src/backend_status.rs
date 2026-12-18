//! `yahui-gateway backend-status`: are this OS user's backends there?
//!
//! A source serves one session of each backend (docs/02-gateway/02.01):
//! - Herdr's **default session**: its API socket at `<config dir>/herdr.sock`
//!   (`$XDG_CONFIG_HOME/herdr`, else `~/.config/herdr`), resolved exactly as
//!   `herdr` without `--session` resolves it (herdr-client
//!   `SessionSockets::for_session(None)`; `HERDR_SESSION` and
//!   `HERDR_SOCKET_PATH` are ignored on purpose);
//! - the **herdr-core session `hc` itself would use** (`HC_SESSION`, else
//!   `default`), its socket found as `hc` finds it (`hc_backend::paths`).
//!
//! Each is `running` (its socket answers), `not_running` (its executable is
//! found, nothing answers) or `not_installed`. The machine's `state` is the
//! best of the two: `running` when either runs, else `not_running` when
//! either is installed, else `not_installed`. Prints one JSON object; the app
//! and `machines add` (over ssh) read it. Yahui never installs or starts a
//! backend.

use serde_json::{json, Value};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// Best first: a machine's state is the smallest of its backends'.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum State {
    /// The session's server answers on its socket.
    Running,
    /// Installed (an executable was found) but nothing answers.
    NotRunning,
    /// Neither a server nor an executable.
    NotInstalled,
}

impl State {
    pub fn word(&self) -> &'static str {
        match self {
            State::Running => "running",
            State::NotRunning => "not_running",
            State::NotInstalled => "not_installed",
        }
    }
}

/// One backend's session.
#[derive(Debug, Clone)]
pub struct Status {
    /// `herdr` or `herdr-core` (the catalog's backend words).
    pub backend: &'static str,
    pub session: String,
    pub state: State,
    /// `None`: the environment names no valid socket (a bad `HC_SESSION`).
    pub socket: Option<PathBuf>,
    /// The backend's executable found, if any.
    pub executable: Option<PathBuf>,
    /// The socket file exists but nothing answers (a crashed server).
    pub stale_socket: bool,
}

impl Status {
    fn to_json(&self) -> Value {
        json!({
            "backend": self.backend,
            "state": self.state.word(),
            "session": self.session,
            "socket": self.socket,
            "executable": self.executable,
            "stale_socket": self.stale_socket,
        })
    }
}

/// Both backends of this machine.
#[derive(Debug, Clone)]
pub struct Machine {
    pub backends: Vec<Status>,
}

impl Machine {
    /// The best state of its backends.
    pub fn state(&self) -> State {
        self.backends
            .iter()
            .map(|b| b.state)
            .min()
            .unwrap_or(State::NotInstalled)
    }

    pub fn to_json(&self) -> Value {
        json!({
            "state": self.state().word(),
            "backends": self.backends.iter().map(Status::to_json).collect::<Vec<_>>(),
        })
    }
}

fn is_executable(p: &Path) -> bool {
    std::fs::metadata(p)
        .map(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
        .unwrap_or(false)
}

/// Where executable `name` may be installed: `PATH` (a GUI app's or an ssh
/// command's PATH is short), then the usual places of the installers (the
/// install scripts' `~/.local/bin`, Homebrew, cargo, mise, nix).
pub(crate) fn find_executable(name: &str, path: Option<&str>, home: Option<&Path>) -> Option<PathBuf> {
    let mut dirs: Vec<PathBuf> = path
        .unwrap_or_default()
        .split(':')
        .filter(|d| !d.is_empty())
        .map(PathBuf::from)
        .collect();
    if let Some(h) = home {
        for d in [
            ".local/bin",
            ".cargo/bin",
            "bin",
            ".nix-profile/bin",
            ".local/share/mise/shims",
        ] {
            dirs.push(h.join(d));
        }
    }
    for d in ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"] {
        dirs.push(PathBuf::from(d));
    }
    dirs.into_iter()
        .map(|d| d.join(name))
        .find(|p| is_executable(p))
}

/// The status from this process's environment.
pub fn status() -> Machine {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let path = std::env::var("PATH").ok();
    let herdr = herdr_client::SessionSockets::for_session(None)
        .expect("the default session is always a valid name");
    let env = hc_backend::paths::ProcessEnv;
    let core_session = hc_backend::paths::session_name(&env).unwrap_or_else(|_| "default".into());
    Machine {
        backends: vec![
            probe(
                "herdr",
                yahui_backend_herdr::DEFAULT_SESSION,
                Some(&herdr.api),
                find_executable("herdr", path.as_deref(), home.as_deref()),
            ),
            probe(
                "herdr-core",
                &core_session,
                hc_backend::paths::socket_path(&env).ok().as_deref(),
                // Its installer's `~/.local/bin/herdr-core`; `hc` beside it is
                // only a link, and only where no other `hc` exists.
                find_executable("herdr-core", path.as_deref(), home.as_deref()),
            ),
        ],
    }
}

pub fn probe(backend: &'static str, session: &str, socket: Option<&Path>, executable: Option<PathBuf>) -> Status {
    let exists = socket.is_some_and(|s| std::fs::symlink_metadata(s).is_ok());
    let answers = exists && socket.is_some_and(|s| connects(s, Duration::from_secs(2)));
    let state = if answers {
        State::Running
    } else if executable.is_some() {
        State::NotRunning
    } else {
        State::NotInstalled
    };
    Status {
        backend,
        session: session.to_owned(),
        state,
        socket: socket.map(Path::to_owned),
        executable,
        stale_socket: exists && !answers,
    }
}

fn connects(socket: &Path, timeout: Duration) -> bool {
    let (tx, rx) = std::sync::mpsc::channel();
    let p = socket.to_owned();
    std::thread::spawn(move || {
        let _ = tx.send(std::os::unix::net::UnixStream::connect(&p).is_ok());
    });
    rx.recv_timeout(timeout).unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn running_not_running_and_not_installed() {
        let _spawns = crate::SPAWN_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let t = tempfile::tempdir().unwrap();
        let sock = t.path().join("herdr.sock");
        let empty = t.path().join("empty-path");
        std::fs::create_dir(&empty).unwrap();
        let p = empty.to_str().unwrap().to_owned();
        let find = |path: Option<&str>| find_executable("herdr", path, Some(&empty));
        // Nothing at all (and no home to look in).
        let s = probe("herdr", "default", Some(&sock), find(Some(&p)));
        if s.executable.is_none() {
            assert_eq!(s.state, State::NotInstalled);
        }
        // An executable on PATH, no server.
        let bin = t.path().join("bin");
        std::fs::create_dir(&bin).unwrap();
        std::fs::write(bin.join("herdr"), "#!/bin/sh\n").unwrap();
        std::fs::set_permissions(bin.join("herdr"), std::fs::Permissions::from_mode(0o755))
            .unwrap();
        let s = probe("herdr", "default", Some(&sock), find(bin.to_str()));
        assert_eq!(s.state, State::NotRunning);
        assert_eq!(s.executable.as_deref(), Some(bin.join("herdr").as_path()));
        assert!(!s.stale_socket);
        // A server answers.
        let l = std::os::unix::net::UnixListener::bind(&sock).unwrap();
        let s = probe("herdr", "default", Some(&sock), find(bin.to_str()));
        assert_eq!(s.state, State::Running);
        // The server is gone, its socket left behind.
        drop(l);
        let s = probe("herdr", "default", Some(&sock), find(bin.to_str()));
        assert_eq!(s.state, State::NotRunning);
        assert!(s.stale_socket);
        assert_eq!(s.to_json()["state"], "not_running");
        // No socket named at all.
        assert_eq!(probe("herdr-core", "a/b", None, None).state, State::NotInstalled);
    }

    /// The machine passes when either backend runs: a machine with
    /// herdr-core alone is as good as one with Herdr alone.
    #[test]
    fn the_machine_is_the_best_of_its_backends() {
        let b = |backend: &'static str, state: State| Status {
            backend,
            session: "default".into(),
            state,
            socket: Some(PathBuf::from("/Users/example/x.sock")),
            executable: None,
            stale_socket: false,
        };
        let m = |h: State, c: State| Machine { backends: vec![b("herdr", h), b("herdr-core", c)] };
        use State::*;
        assert_eq!(m(NotInstalled, Running).state(), Running);
        assert_eq!(m(Running, NotInstalled).state(), Running);
        assert_eq!(m(NotRunning, Running).state(), Running);
        assert_eq!(m(NotInstalled, NotRunning).state(), NotRunning);
        assert_eq!(m(NotInstalled, NotInstalled).state(), NotInstalled);
        let v = m(NotInstalled, Running).to_json();
        assert_eq!(v["state"], "running");
        assert_eq!(v["backends"][0]["backend"], "herdr");
        assert_eq!(v["backends"][0]["state"], "not_installed");
        assert_eq!(v["backends"][1]["backend"], "herdr-core");
        assert_eq!(v["backends"][1]["state"], "running");
        assert_eq!(v["backends"][1]["session"], "default");
    }

    #[test]
    fn the_default_session_ignores_herdr_session() {
        // for_session(None) is the default session whatever HERDR_SESSION says.
        let a = herdr_client::SessionSockets::for_session_with_env(None, |k| match k {
            "HOME" => Some("/home/u".into()),
            "HERDR_SESSION" => Some("work".into()),
            _ => None,
        })
        .unwrap();
        assert_eq!(a.api, PathBuf::from("/home/u/.config/herdr/herdr.sock"));
    }
}
