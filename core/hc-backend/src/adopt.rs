//! Adoption: a live terminal labeled `herdr.space` that no pane of the
//! document shows is placed where its labels say, kept, and the document
//! written (with compare-and-set: a peer that placed it first wins, and the
//! re-read finds it placed). The view shows such a terminal placed at once
//! ([`crate::arrange`]); the write follows once it has been shown nowhere
//! for [`crate::Config::adopt_after`], so the client that labeled it (a
//! command of its own, herdr-app's split or Keep) writes its own placement
//! first.
//!
//! Only into a document that exists and is understood; without one the
//! labels alone place it, as for the commands (02.05 "写入分两层").
//! A parked terminal has its labels cleared, so it is never adopted again;
//! a sub-agent's terminal without a `herdr.space` label of its own stays
//! with its parent.

use std::collections::{HashMap, HashSet};
use std::time::Duration;

use tokio::time::Instant;

use crate::backend::Backend;
use crate::document::DocState;
use crate::edit::{self, SPACE_LABEL};
use crate::terminals::{Terminals, is_live};

/// Terminals the document should adopt: live, labeled into a space, shown
/// by no pane of an understood document. Empty for a missing document or one
/// not understood.
pub fn orphans(document: &DocState, terminals: &Terminals) -> HashSet<String> {
    let Some(doc) = document.document() else { return HashSet::new() };
    let shown = edit::placed(doc);
    terminals
        .values()
        .filter(|t| is_live(t) && !shown.contains(&t.address))
        .filter(|t| t.labels.get(SPACE_LABEL).is_some_and(|s| !s.is_empty()))
        .map(|t| t.address.clone())
        .collect()
}

/// When each orphan was first seen orphaned, and whether one is due.
#[derive(Debug, Default)]
pub struct Watch {
    since: HashMap<String, Instant>,
}

#[derive(Debug, PartialEq, Eq)]
pub struct Due {
    /// An orphan has been shown nowhere for `after`: adopt now.
    pub now: bool,
    /// When the next orphan not yet due will be.
    pub next: Option<Instant>,
}

impl Watch {
    /// Updates the watch to the orphans of `now`.
    pub fn check(&mut self, orphans: &HashSet<String>, now: Instant, after: Duration) -> Due {
        self.since.retain(|a, _| orphans.contains(a));
        for a in orphans {
            self.since.entry(a.clone()).or_insert(now);
        }
        let due = |t: &Instant| now.saturating_duration_since(*t) >= after;
        Due {
            now: self.since.values().any(due),
            next: self.since.values().filter(|t| !due(t)).map(|t| *t + after).min(),
        }
    }
}

/// Runs until the backend shuts down (its last change): adopts every orphan
/// that is due.
pub(crate) async fn run(b: Backend) {
    let after = b.inner.config.adopt_after;
    let mut changes = b.changes();
    let mut watch = Watch::default();
    // After a pass: not again before this. A pass that wrote changes the
    // snapshot, and its orphans are gone; one that found nothing to write
    // (a peer placed them first, and the snapshot's document has not caught
    // up) or failed would otherwise cost a `doc.get` and a `terminal.list`
    // on every change until the document's event arrives.
    let mut retry_at: Option<Instant> = None;
    loop {
        if b.stopped() {
            return;
        }
        changes.borrow_and_update();
        let found = {
            let s = b.snapshot();
            if s.connected { orphans(&s.document.state, &s.terminals) } else { HashSet::new() }
        };
        let now = Instant::now();
        let due = watch.check(&found, now, after);
        let mut wake = due.next;
        if due.now {
            match retry_at {
                Some(at) if at > now => wake = Some(wake.map_or(at, |w| w.min(at))),
                _ => {
                    if let Err(e) = b.adopt().await {
                        tracing::warn!(error = ?crate::error::backend_kind(&e), code = ?e.code, "adopting labeled terminals failed; trying again later");
                    }
                    let at = Instant::now() + after;
                    retry_at = Some(at);
                    wake = Some(wake.map_or(at, |w| w.min(at)));
                }
            }
        }
        let sleep = tokio::time::sleep_until(wake.unwrap_or_else(|| now + Duration::from_secs(3600)));
        tokio::select! {
            r = changes.changed() => if r.is_err() { return },
            _ = sleep, if wake.is_some() => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn set(a: &[&str]) -> HashSet<String> {
        a.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn an_orphan_is_due_once_it_has_been_shown_nowhere_long_enough() {
        let after = Duration::from_secs(5);
        let t0 = Instant::now();
        let mut w = Watch::default();
        assert_eq!(w.check(&set(&["t1"]), t0, after), Due { now: false, next: Some(t0 + after) });
        let t1 = t0 + Duration::from_secs(2);
        assert_eq!(w.check(&set(&["t1", "t2"]), t1, after), Due { now: false, next: Some(t0 + after) });
        let t2 = t0 + Duration::from_secs(5);
        assert_eq!(w.check(&set(&["t1", "t2"]), t2, after), Due { now: true, next: Some(t1 + after) });
        // Placed in the meantime (by a peer): forgotten; seen again, it waits anew.
        let t3 = t0 + Duration::from_secs(6);
        assert_eq!(w.check(&set(&["t2"]), t3, after), Due { now: false, next: Some(t1 + after) });
        assert_eq!(w.check(&set(&[]), t3, after), Due { now: false, next: None });
        assert_eq!(w.check(&set(&["t1"]), t3, after), Due { now: false, next: Some(t3 + after) });
    }
}
