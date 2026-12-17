//! The machine's seen marks (`terminal.seen`; docs/02-gateway/02.05
//! "终端状态"), for runtimes that keep no "seen" of their own.
//!
//! `done` means an agent finished and nobody has looked yet. A client sends
//! `terminal.seen` when the terminal's pane is on screen; the source first
//! asks the backend ([`crate::backend::Backend::terminal_seen`]): a runtime
//! that keeps "seen" itself (herdr-core's `herdr.seen` label) records it
//! there, shared with its other clients. Otherwise the source records a mark
//! here, shared by every Yahui client of the machine.
//!
//! The store lives in the state store (`<state-dir>/seen.json`, see
//! [`crate::records`]) so a restart of the source keeps the marks:
//!
//! ```jsonc
//! {"terminals":[{"runtime_id":"rt-1","terminal_id":"term-3","epoch":"run-4"}]}
//! ```
//!
//! While a terminal has a mark and its status is still `done`, the catalog
//! publishes the status as `idle` (same source and `observed_at`). Pruning
//! ([`Seen::prune`], when the engine publishes) drops a mark:
//! - of a runtime the backend no longer lists (once it has listed them);
//! - of a runtime that is online with a valid snapshot, whose terminal that
//!   snapshot does not have, whose epoch is not the runtime's, or whose
//!   terminal's status is anything but `done` (the next `done` is unseen);
//! - nothing of a stale runtime is dropped.

use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use yahui_protocol::catalog::Terminal;
use yahui_protocol::{RuntimeId, TerminalId};

/// The store's file name in the state directory.
pub const FILE_NAME: &str = "seen.json";

/// The command the source runs itself on every runtime.
pub const SEEN_CAPABILITY: &str = "terminal.seen";

/// The status word a mark hides, and what is published instead.
const DONE: &str = "done";
const IDLE: &str = "idle";

/// A terminal whose `done` a person has seen, at the runtime epoch then.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Mark {
    pub runtime_id: RuntimeId,
    pub terminal_id: TerminalId,
    pub epoch: String,
}

/// Every mark of the machine (the file's content).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Seen {
    #[serde(default)]
    pub terminals: Vec<Mark>,
}

/// What pruning knows of one runtime the backend lists.
#[derive(Debug, Clone)]
pub struct Listed<'a> {
    /// The runtime's current epoch.
    pub epoch: &'a str,
    /// Its terminals and whether each one's status is `done`, when it is
    /// online and its latest snapshot is valid; `None` while it is stale.
    pub live: Option<HashMap<&'a str, bool>>,
}

impl Seen {
    /// The terminal has a mark at the runtime's current `epoch`.
    pub fn has(&self, runtime_id: &str, terminal_id: &str, epoch: &str) -> bool {
        self.terminals.iter().any(|m| {
            m.runtime_id.as_str() == runtime_id && m.terminal_id.as_str() == terminal_id && m.epoch == epoch
        })
    }

    /// Records `mark`; whether anything changed. A mark of another epoch is
    /// replaced.
    pub fn apply(&mut self, mark: &Mark) -> bool {
        if self.has(mark.runtime_id.as_str(), mark.terminal_id.as_str(), &mark.epoch) {
            return false;
        }
        self.terminals
            .retain(|m| !(m.runtime_id == mark.runtime_id && m.terminal_id == mark.terminal_id));
        self.terminals.push(mark.clone());
        true
    }

    /// Drops the marks that no longer hold (see the module docs); whether
    /// anything was dropped. `runtimes`: every runtime the backend listed
    /// last; `None` before it has listed them once (nothing is dropped).
    pub fn prune(&mut self, runtimes: Option<&HashMap<&str, Listed<'_>>>) -> bool {
        let Some(rts) = runtimes else {
            return false;
        };
        let before = self.terminals.len();
        self.terminals.retain(|m| match rts.get(m.runtime_id.as_str()) {
            None => false,
            Some(l) => l.live.as_ref().is_none_or(|terminals| {
                m.epoch == l.epoch && terminals.get(m.terminal_id.as_str()).copied().unwrap_or(false)
            }),
        });
        before != self.terminals.len()
    }

    /// Publishes a marked terminal's `done` as `idle` (the runtime's
    /// current `epoch`).
    pub fn decorate(&self, t: &mut Terminal, epoch: &str) {
        if let Some(s) = t.status.as_mut().filter(|s| s.state == DONE) {
            if self.has(t.runtime_id.as_str(), t.id.as_str(), epoch) {
                s.state = IDLE.to_owned();
            }
        }
    }
}

/// Whether a terminal's status, as the source publishes it before the
/// marks, is `done`.
pub fn is_done(t: &Terminal) -> bool {
    t.status.as_ref().is_some_and(|s| s.state == DONE)
}

impl crate::records::Records for Seen {
    type Change = Mark;
    const WHAT: &'static str = "seen marks";
    fn apply(&mut self, change: &Mark) -> bool {
        Seen::apply(self, change)
    }
    fn is_empty(&self) -> bool {
        self.terminals.is_empty()
    }
    fn len(&self) -> usize {
        self.terminals.len()
    }
}

/// The store ([`crate::records`]). `path: None` keeps it in memory only
/// (tests).
pub type SeenStore = crate::records::RecordStore<Seen>;

/// `capabilities` with `terminal.seen` added (every runtime lists it).
pub fn with_seen_capability(mut capabilities: Vec<String>) -> Vec<String> {
    if !capabilities.iter().any(|c| c == SEEN_CAPABILITY) {
        capabilities.push(SEEN_CAPABILITY.to_owned());
    }
    capabilities
}

#[cfg(test)]
mod tests;
