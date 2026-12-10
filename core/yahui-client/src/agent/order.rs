//! The order in which a machine's agent watches ask for their snapshots
//! (03.03 §8.2), every time they ask: the first load, after the machine's
//! connection comes back, after its route moves. The focused
//! conversation's watch first, then the other visible ones', then the rest
//! in the order they were first asked for.
//!
//! A watch that has not asked yet holds back every watch after it in that
//! order on the same machine, so the requests of one class go out in order.
//! A watch that has asked holds back the lower classes until it has its
//! answer (its snapshot or a failure) or for [`HEAD_START`], whichever comes
//! first: a higher class gets a head start, never the machine to itself. A
//! watch in the pause after a failure of its own holds back nothing (the
//! watch loop decides which pauses those are).
//!
//! What is focused and visible is what the app said last
//! ([`crate::Client::set_visible_conversations`]); nothing said, every
//! watch is in the last class and the order is the request order.

use std::collections::{BTreeMap, HashSet};
use std::sync::Mutex;
use std::time::Duration;
use tokio::sync::watch;
use tokio::time::Instant;
use yahui_protocol::{ConversationId, MachineId};

/// A conversation on a machine.
pub type ConversationKey = (MachineId, ConversationId);

/// How long a watch that has asked and has no answer yet holds back the
/// lower classes.
pub(crate) const HEAD_START: Duration = Duration::from_secs(3);

/// Where a watch stands in its machine's order.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Phase {
    /// Needs a snapshot and has not asked yet (also in the pause after its
    /// connection closed under it): holds back every watch after it.
    Waiting,
    /// Asked at this instant, no answer yet: holds back the lower classes
    /// for [`HEAD_START`].
    Asked(Instant),
    /// Has its snapshot, or failed and pauses: holds back nothing.
    Settled,
}

impl Phase {
    /// Whether it holds back any watch at `now`.
    fn holds(self, now: Instant) -> bool {
        match self {
            Phase::Waiting => true,
            Phase::Asked(at) => now < at + HEAD_START,
            Phase::Settled => false,
        }
    }
}

struct Entry {
    key: ConversationKey,
    phase: Phase,
}

/// Whether a watch may ask now.
#[derive(Debug, PartialEq, Eq)]
enum Turn {
    Go,
    /// Held back: until a change in the order, and at the latest until this
    /// instant (when the head start of a higher class ends).
    Held(Option<Instant>),
    /// The order does not know it (it ended): it never asks.
    Gone,
}

#[derive(Default)]
struct State {
    next: u64,
    /// By the order they were first asked for.
    watches: BTreeMap<u64, Entry>,
    focused: Option<ConversationKey>,
    visible: HashSet<ConversationKey>,
}

impl State {
    /// 0: the focused conversation, 1: another visible one, 2: the rest.
    fn class(&self, key: &ConversationKey) -> u8 {
        if self.focused.as_ref() == Some(key) {
            0
        } else if self.visible.contains(key) {
            1
        } else {
            2
        }
    }

    /// Whether watch `id` may ask at `now`.
    fn turn(&self, id: u64, now: Instant) -> Turn {
        let Some(me) = self.watches.get(&id) else { return Turn::Gone };
        let mine = (self.class(&me.key), id);
        let mut until: Option<Instant> = None;
        for (k, o) in self.watches.iter().filter(|(k, o)| **k != id && o.key.0 == me.key.0) {
            let theirs = (self.class(&o.key), *k);
            match o.phase {
                Phase::Waiting if theirs < mine => return Turn::Held(None),
                Phase::Asked(at) if theirs.0 < mine.0 && now < at + HEAD_START => {
                    let end = at + HEAD_START;
                    until = Some(until.map_or(end, |u| u.min(end)));
                }
                _ => {}
            }
        }
        match until {
            None => Turn::Go,
            Some(t) => Turn::Held(Some(t)),
        }
    }
}

/// Every agent watch of a client, in its machine's order.
///
/// Locks: `st` is taken by the app's thread ([`WatchOrder::show`]) and by
/// the watches' tasks, with no other lock held; under it only `writing` is
/// taken (`st`, then `writing`). The client state's lock is never taken
/// under either (a watch reads its route before it takes `st`), and the
/// client never takes these while it holds its own.
pub(crate) struct WatchOrder {
    st: Mutex<State>,
    /// Held from a watch's turn until its request is written, so requests
    /// go out in the order their turns came; under it only the
    /// connection's own locks are taken.
    writing: Mutex<()>,
    /// Sent when a waiting watch may have its turn now.
    turn: watch::Sender<()>,
}

impl Default for WatchOrder {
    fn default() -> Self {
        WatchOrder { st: Mutex::new(State::default()), writing: Mutex::new(()), turn: watch::channel(()).0 }
    }
}

impl WatchOrder {
    /// A new watch of `key`, last in the order of first requests; it has to
    /// ask.
    pub(crate) fn add(&self, key: ConversationKey) -> u64 {
        let mut st = self.st.lock().unwrap();
        st.next += 1;
        let id = st.next;
        st.watches.insert(id, Entry { key, phase: Phase::Waiting });
        id
    }

    /// Watch `id` ended: it never asks again.
    pub(crate) fn remove(&self, id: u64) {
        let held = {
            let mut st = self.st.lock().unwrap();
            st.watches.remove(&id).is_some_and(|e| e.phase.holds(Instant::now()))
        };
        if held {
            self.wake();
        }
    }

    /// Watch `id` needs a snapshot and has not asked yet. Holding back more
    /// than before lets no watch go: nobody is woken.
    pub(crate) fn wait(&self, id: u64) {
        if let Some(e) = self.st.lock().unwrap().watches.get_mut(&id) {
            e.phase = Phase::Waiting;
        }
    }

    /// Watch `id` has its answer (its snapshot, or a failure): it holds back
    /// nothing now.
    pub(crate) fn settle(&self, id: u64) {
        let held = {
            let mut st = self.st.lock().unwrap();
            let now = Instant::now();
            st.watches.get_mut(&id).is_some_and(|e| std::mem::replace(&mut e.phase, Phase::Settled).holds(now))
        };
        if held {
            self.wake();
        }
    }

    /// What the user sees now: the focused conversation and the others on
    /// screen. Kept until the next call; the same values again change
    /// nothing and wake nobody.
    pub(crate) fn show(&self, focused: Option<ConversationKey>, visible: Vec<ConversationKey>) {
        let visible: HashSet<ConversationKey> = visible.into_iter().collect();
        {
            let mut st = self.st.lock().unwrap();
            if st.focused == focused && st.visible == visible {
                return;
            }
            st.focused = focused;
            st.visible = visible;
        }
        self.wake();
    }

    /// A machine that had no route has one now: the watches waiting for it
    /// look again.
    pub(crate) fn route_appeared(&self) {
        self.wake();
    }

    fn wake(&self) {
        self.turn.send_replace(());
    }

    /// Waits for watch `id`'s turn, then writes its request in it and marks
    /// it asked. `route` gives the connection to ask on (`None`: the machine
    /// has no route now, and the watch waits until one appears or the order
    /// changes); `write` writes the request on it. Requests written in their
    /// turns go out in the order. `None`: the order does not know `id` (the
    /// watch ended); nothing was written.
    pub(crate) async fn ask<C, T>(&self, id: u64, mut route: impl FnMut() -> Option<C>, write: impl FnOnce(C) -> T) -> Option<T> {
        let mut turn = self.turn.subscribe();
        loop {
            let until = match route() {
                None => None,
                Some(conn) => {
                    let mut st = self.st.lock().unwrap();
                    let now = Instant::now();
                    match st.turn(id, now) {
                        Turn::Gone => return None,
                        Turn::Held(until) => until,
                        Turn::Go => {
                            st.watches.get_mut(&id).expect("known").phase = Phase::Asked(now);
                            let writing = self.writing.lock().unwrap();
                            drop(st);
                            let t = write(conn);
                            drop(writing);
                            // The watches after it in its class may go.
                            self.wake();
                            return Some(t);
                        }
                    }
                }
            };
            // The sender lives as long as `self`.
            match until {
                Some(t) => {
                    let _ = tokio::time::timeout_at(t, turn.changed()).await;
                }
                None => {
                    let _ = turn.changed().await;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(m: &str, c: &str) -> ConversationKey {
        (MachineId::from(m), ConversationId::from(c))
    }

    impl WatchOrder {
        fn turn_now(&self, id: u64) -> Turn {
            self.st.lock().unwrap().turn(id, Instant::now())
        }

        fn may_ask(&self, id: u64) -> bool {
            self.turn_now(id) == Turn::Go
        }

        fn set(&self, id: u64, phase: Phase) {
            self.st.lock().unwrap().watches.get_mut(&id).unwrap().phase = phase;
        }
    }

    /// Who may ask, by hand: the classes, the order of first requests
    /// within a class, an answer or a failure releasing the next, the head
    /// start of a class that asked, and another machine never in the way.
    #[tokio::test(start_paused = true)]
    async fn a_watch_asks_after_the_higher_classes_answered_and_after_the_earlier_ones_of_its_class() {
        let o = WatchOrder::default();
        let b1 = o.add(key("machine-a", "b1"));
        let b2 = o.add(key("machine-a", "b2"));
        let v = o.add(key("machine-a", "v"));
        let f = o.add(key("machine-a", "f"));
        let other = o.add(key("machine-b", "x"));
        // Nothing said: the order of first requests.
        assert_eq!([b1, b2, v, f, other].map(|id| o.may_ask(id)), [true, false, false, false, true]);
        o.show(Some(key("machine-a", "f")), vec![key("machine-a", "v"), key("machine-a", "f")]);
        assert_eq!([b1, b2, v, f].map(|id| o.may_ask(id)), [false, false, false, true]);
        // Asked: the visible one waits for its answer, at most the head start.
        let asked = Instant::now();
        o.set(f, Phase::Asked(asked));
        assert_eq!(o.turn_now(v), Turn::Held(Some(asked + HEAD_START)));
        assert_eq!([b1, b2].map(|id| o.may_ask(id)), [false, false]);
        // Failed (pausing): released.
        o.settle(f);
        assert_eq!([b1, b2, v].map(|id| o.may_ask(id)), [false, false, true]);
        // Waiting again after its pause: it goes first again.
        o.wait(f);
        assert_eq!([b1, b2, v, f].map(|id| o.may_ask(id)), [false, false, false, true]);
        o.settle(f);
        o.set(v, Phase::Asked(Instant::now()));
        assert_eq!([b1, b2].map(|id| o.may_ask(id)), [false, false]);
        // The head start is over: the rest asks without waiting for it.
        tokio::time::advance(HEAD_START).await;
        assert_eq!([b1, b2].map(|id| o.may_ask(id)), [true, false]);
        o.settle(v);
        // Within the rest: b2 after b1 asked, not after its answer.
        o.set(b1, Phase::Asked(Instant::now()));
        assert!(o.may_ask(b2));
        // A watch that ended holds back nothing, and never asks.
        o.wait(b1);
        assert!(!o.may_ask(b2));
        o.remove(b1);
        assert!(o.may_ask(b2));
        assert_eq!(o.turn_now(b1), Turn::Gone);
    }

    /// A change that cannot let a watch go wakes nobody: a watch that
    /// starts waiting, a watch that settles while it held nothing, and the
    /// app saying again what it said last (in any order). A change that can
    /// wakes the waiting watches.
    #[test]
    fn a_change_that_lets_no_watch_go_wakes_nobody() {
        let o = WatchOrder::default();
        let mut woken = o.turn.subscribe();
        let a = o.add(key("machine-a", "a"));
        let b = o.add(key("machine-a", "b"));
        o.wait(a);
        o.wait(b);
        assert!(!woken.has_changed().unwrap(), "a watch that starts waiting holds back more, lets none go");
        o.show(Some(key("machine-a", "b")), vec![key("machine-a", "a"), key("machine-a", "b")]);
        assert!(woken.has_changed().unwrap(), "a new focus may let a watch go");
        woken.borrow_and_update();
        o.show(Some(key("machine-a", "b")), vec![key("machine-a", "b"), key("machine-a", "a")]);
        assert!(!woken.has_changed().unwrap(), "the same focus and screen again");
        o.settle(a);
        assert!(woken.has_changed().unwrap(), "a waiting watch that settles lets the next go");
        woken.borrow_and_update();
        o.settle(a);
        o.remove(a);
        assert!(!woken.has_changed().unwrap(), "a settled watch held nothing back");
    }
}
