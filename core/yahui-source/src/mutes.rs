//! The machine's mutes (`tab.mute`, `terminal.mute`; docs/02-gateway/02.05
//! "Tab 与 Terminal 的静音").
//!
//! The store lives in the state store (`<state-dir>/mutes.json`, 0600,
//! written atomically), never in the cache: clearing the cache keeps it,
//! losing the state store loses it. The file holds public IDs:
//!
//! ```jsonc
//! {"tabs":[{"runtime_id":"rt-1","tab_id":"tab-2"}],
//!  "terminals":[{"runtime_id":"rt-1","terminal_id":"term-3","epoch":"run-4"}]}
//! ```
//!
//! A pane's mute is its terminal's, recorded with the runtime's epoch at the
//! time it was set. The engine reads the records when it publishes
//! (`Tab.muted`, `Terminal.muted`) and prunes them there, in memory and
//! under its lock ([`MuteStore::prune`]); the file is then written by the
//! store's own task, off that lock. A command's change is written to the
//! file before it takes effect ([`crate::records`]).
//!
//! Pruning ([`Mutes::prune`]) only ever turns alerts back on:
//! - a record of a runtime the backend no longer lists is dropped (once the
//!   backend has listed its runtimes in this process);
//! - of a runtime that is online with a valid snapshot, a tab record whose
//!   tab that snapshot does not have is dropped, and a terminal record whose
//!   terminal it does not have, or whose epoch is not the runtime's, is
//!   dropped;
//! - nothing of a stale runtime is dropped.

use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use yahui_protocol::command::ManagementCommand;
use yahui_protocol::{RuntimeId, TabId, TerminalId};

/// The store's file name in the state directory.
pub const FILE_NAME: &str = "mutes.json";

/// The commands the source runs itself on every runtime (no backend is
/// involved), so every runtime lists them.
pub const MUTE_CAPABILITIES: [&str; 2] = ["tab.mute", "terminal.mute"];

/// A muted tab.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TabRecord {
    pub runtime_id: RuntimeId,
    pub tab_id: TabId,
}

/// A muted terminal, at the runtime epoch it was muted in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TerminalRecord {
    pub runtime_id: RuntimeId,
    pub terminal_id: TerminalId,
    pub epoch: String,
}

/// Every mute of the machine (the file's content).
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Mutes {
    #[serde(default)]
    pub tabs: Vec<TabRecord>,
    #[serde(default)]
    pub terminals: Vec<TerminalRecord>,
}

/// One command's change.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Change {
    Tab {
        runtime_id: RuntimeId,
        tab_id: TabId,
        muted: bool,
    },
    Terminal {
        runtime_id: RuntimeId,
        terminal_id: TerminalId,
        epoch: String,
        muted: bool,
    },
}

impl Change {
    /// The change a mute command (public IDs) asks of the runtime
    /// `runtime_id` at `epoch`; `None` for any other command.
    pub fn of(cmd: &ManagementCommand, runtime_id: &RuntimeId, epoch: &str) -> Option<Change> {
        match cmd {
            ManagementCommand::TabMute(c) => Some(Change::Tab {
                runtime_id: runtime_id.clone(),
                tab_id: c.tab_id.clone(),
                muted: c.muted,
            }),
            ManagementCommand::TerminalMute(c) => Some(Change::Terminal {
                runtime_id: runtime_id.clone(),
                terminal_id: c.terminal_id.clone(),
                epoch: epoch.to_owned(),
                muted: c.muted,
            }),
            _ => None,
        }
    }
}

/// What pruning knows of one runtime the backend lists.
#[derive(Debug, Clone)]
pub struct Listed<'a> {
    /// The runtime's current epoch.
    pub epoch: &'a str,
    /// Its tab and terminal IDs when it is online and its latest snapshot
    /// is valid; `None` while it is stale.
    pub live: Option<(HashSet<&'a str>, HashSet<&'a str>)>,
}

impl Mutes {
    /// The tab is muted.
    pub fn tab(&self, runtime_id: &str, tab_id: &str) -> bool {
        self.tabs
            .iter()
            .any(|r| r.runtime_id.as_str() == runtime_id && r.tab_id.as_str() == tab_id)
    }

    /// The terminal is muted at the runtime's current `epoch`.
    pub fn terminal(&self, runtime_id: &str, terminal_id: &str, epoch: &str) -> bool {
        self.terminals.iter().any(|r| {
            r.runtime_id.as_str() == runtime_id
                && r.terminal_id.as_str() == terminal_id
                && r.epoch == epoch
        })
    }

    pub fn is_empty(&self) -> bool {
        self.tabs.is_empty() && self.terminals.is_empty()
    }

    /// Applies `change`; whether anything changed. Muting a terminal again
    /// at another epoch replaces its record.
    pub fn apply(&mut self, change: &Change) -> bool {
        match change {
            Change::Tab {
                runtime_id,
                tab_id,
                muted,
            } => {
                let here = self.tab(runtime_id.as_str(), tab_id.as_str());
                match (*muted, here) {
                    (true, false) => self.tabs.push(TabRecord {
                        runtime_id: runtime_id.clone(),
                        tab_id: tab_id.clone(),
                    }),
                    (false, true) => self
                        .tabs
                        .retain(|r| !(&r.runtime_id == runtime_id && &r.tab_id == tab_id)),
                    _ => return false,
                }
                true
            }
            Change::Terminal {
                runtime_id,
                terminal_id,
                epoch,
                muted,
            } => {
                if *muted && self.terminal(runtime_id.as_str(), terminal_id.as_str(), epoch) {
                    return false;
                }
                let before = self.terminals.len();
                self.terminals
                    .retain(|r| !(&r.runtime_id == runtime_id && &r.terminal_id == terminal_id));
                if *muted {
                    self.terminals.push(TerminalRecord {
                        runtime_id: runtime_id.clone(),
                        terminal_id: terminal_id.clone(),
                        epoch: epoch.clone(),
                    });
                    true
                } else {
                    self.terminals.len() != before
                }
            }
        }
    }

    /// Drops the records that can no longer be right (see the module
    /// docs); whether anything was dropped. `runtimes`: every runtime the
    /// backend listed last, by ID; `None` before it has listed them once
    /// (nothing is dropped then).
    pub fn prune(&mut self, runtimes: Option<&HashMap<&str, Listed<'_>>>) -> bool {
        let Some(rts) = runtimes else {
            return false;
        };
        let before = (self.tabs.len(), self.terminals.len());
        self.tabs.retain(|r| match rts.get(r.runtime_id.as_str()) {
            None => false,
            Some(l) => l
                .live
                .as_ref()
                .is_none_or(|(tabs, _)| tabs.contains(r.tab_id.as_str())),
        });
        self.terminals.retain(|r| match rts.get(r.runtime_id.as_str()) {
            None => false,
            Some(l) => l.live.as_ref().is_none_or(|(_, terminals)| {
                r.epoch == l.epoch && terminals.contains(r.terminal_id.as_str())
            }),
        });
        before != (self.tabs.len(), self.terminals.len())
    }
}

impl crate::records::Records for Mutes {
    type Change = Change;
    const WHAT: &'static str = "mutes";
    fn apply(&mut self, change: &Change) -> bool {
        Mutes::apply(self, change)
    }
    fn is_empty(&self) -> bool {
        Mutes::is_empty(self)
    }
    fn len(&self) -> usize {
        self.tabs.len() + self.terminals.len()
    }
}

/// The store ([`crate::records`]). `path: None` keeps it in memory only
/// (tests).
pub type MuteStore = crate::records::RecordStore<Mutes>;

impl MuteStore {
    /// The records now.
    pub fn mutes(&self) -> Mutes {
        self.records()
    }

    /// Prunes the records in memory (the engine calls this under its lock
    /// when it publishes; no file I/O) and answers them. `listing` gives
    /// what [`Mutes::prune`] needs; it is not called while there is nothing
    /// to prune.
    pub fn prune<'a>(
        &self,
        listing: impl FnOnce() -> Option<HashMap<&'a str, Listed<'a>>>,
    ) -> Mutes {
        self.prune_with(|m| m.prune(listing().as_ref()))
    }
}

/// `capabilities` with the mute commands added (every runtime lists them).
pub fn with_mute_capabilities(capabilities: &[String]) -> Vec<String> {
    let mut c = capabilities.to_vec();
    for k in MUTE_CAPABILITIES {
        if !c.iter().any(|x| x == k) {
            c.push(k.to_owned());
        }
    }
    c
}

#[cfg(test)]
pub(crate) mod tests;
