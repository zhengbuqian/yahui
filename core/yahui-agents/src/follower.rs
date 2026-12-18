//! A conversation read from one session file: the tail of the file, the
//! native format that maps its records, and the projection they build.
//! [`Follower::poll`] reads what is new and returns the changes (one patch)
//! or a reset (the file is no longer what was read; the projection starts
//! over under a new generation).
//!
//! A session whose record continues another session's history without
//! holding it ([`HistoryBase`]: a fork that refers to its parent's history)
//! is read as one stream: the parent's record up to the fork point first
//! (and, when the parent is itself such a fork, its own parent's before
//! it), then the file. Offsets are the stream's: each record keeps its
//! place after the bytes before it, so items keep their ids and positions
//! on every read, and content reads find the record in its own file.

use crate::content::{self, Render};
use crate::projection::{Changes, Projection, Rec};
use crate::opencode::DbLog;
use crate::tail::{Tail, TailEvent};
use serde_json::Value;
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use yahui_protocol::ConversationId;
use yahui_protocol::agent::{Gap, GapReason, ItemBody, ItemId, TaskId, CHUNK_MAX_BYTES};

/// What became of one record. Every record has exactly one outcome, so
/// nothing is dropped silently: it is mapped into items or state, merged into
/// an existing item, hidden for a named reason, or an `unsupported` item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// Created items or set session state.
    Mapped,
    /// Revised an existing item (a tool result, a further message block).
    Merged,
    /// Deliberately not shown; the reason names why (model-only context,
    /// bookkeeping, a duplicate of another record).
    Hidden(&'static str),
    /// Became an `unsupported` item with this label.
    Unsupported(String),
}

/// A sub-agent transcript a reader found: its own conversation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Child {
    /// Native key, unique within the parent (agent id, thread id).
    pub key: String,
    pub path: PathBuf,
    /// The launching tool call in the parent.
    pub launched_by: Option<ItemId>,
    pub task_id: Option<TaskId>,
    /// When the parent's record last said this sub-agent's own turn ended
    /// while background work it started still runs (its latest interim
    /// report; Unix ms). While its task is `waiting_background`, a record
    /// of its own written after this time means it runs again.
    pub interim_at: Option<i64>,
    /// When its agent's run before its latest resume ended (Unix ms; none
    /// while it was never resumed after an end). While it runs again, work
    /// of its own its records never end that began before this time ended
    /// with that run; while it is final, all such work has ended (its own
    /// end is its task's).
    pub ended_at: Option<i64>,
}

/// The history a session continues without holding it: the first `end`
/// bytes of another session's record (a fork that refers to its parent's
/// history instead of copying it).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryBase {
    /// That record; `None` when it is not found.
    pub path: Option<PathBuf>,
    /// The fork point: how many of that record's bytes are this session's
    /// history.
    pub end: u64,
    /// How many records the history holds, when the session says.
    pub records: Option<u32>,
}

/// One agent's session-file format.
pub trait Format: Send {
    /// The history the session continues without holding it, as its first
    /// record `first` names it: read before the session's own records.
    fn history_base(&self, _first: &Value) -> Option<HistoryBase> {
        None
    }
    /// Maps one parsed record.
    fn record(&mut self, p: &mut Projection, rec: &Rec) -> Outcome;
    /// After a batch of records: settle derived state (tasks, children).
    fn settle(&mut self, _p: &mut Projection) {}
    /// Sub-agent transcripts found so far.
    fn children(&self) -> Vec<Child> {
        Vec::new()
    }
    /// The projection can no longer be kept (e.g. the current branch moved
    /// to another one): re-read the file under a new generation.
    fn wants_reset(&mut self) -> Option<&'static str> {
        None
    }
    /// A short label of a record, for the histogram ("assistant",
    /// "system:compact_boundary").
    fn label(&self, v: &Value) -> String;
}

pub type FormatFactory = fn(&Path) -> Box<dyn Format>;

/// Counts over the records read (the real-data test and diagnostics).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Stats {
    pub records: u64,
    pub mapped: u64,
    pub merged: u64,
    pub malformed: u64,
    pub hidden: BTreeMap<String, u64>,
    pub unsupported: BTreeMap<String, u64>,
    /// Records per label.
    pub labels: BTreeMap<String, u64>,
}

impl Stats {
    /// Every record has one outcome.
    pub fn balanced(&self) -> bool {
        self.records
            == self.mapped
                + self.merged
                + self.malformed
                + self.hidden.values().sum::<u64>()
                + self.unsupported.values().sum::<u64>()
    }

    pub fn add(&mut self, o: &Stats) {
        self.records += o.records;
        self.mapped += o.mapped;
        self.merged += o.merged;
        self.malformed += o.malformed;
        for (k, v) in &o.hidden {
            *self.hidden.entry(k.clone()).or_default() += v;
        }
        for (k, v) in &o.unsupported {
            *self.unsupported.entry(k.clone()).or_default() += v;
        }
        for (k, v) in &o.labels {
            *self.labels.entry(k.clone()).or_default() += v;
        }
    }
}

/// What one poll produced.
#[derive(Debug)]
pub enum Update {
    Nothing,
    Changes(Changes),
    /// Start over: the generation changed.
    Reset(&'static str),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ContentError {
    /// Not a content of this conversation.
    NotFound,
    /// The version is not the current one.
    Stale,
    /// The record could not be read again.
    Unreadable(String),
}

/// Where a conversation's records come from: a growing file, or a
/// session in opencode's database (each row a record, see
/// [`crate::opencode::DbLog`]).
enum Source {
    File(Tail),
    Db(DbLog),
}

impl Source {
    fn poll(&mut self) -> std::io::Result<TailEvent> {
        match self {
            Source::File(t) => t.poll(),
            Source::Db(d) => d.poll(),
        }
    }

    fn read_bytes(&self) -> u64 {
        match self {
            Source::File(t) => t.read_bytes(),
            Source::Db(d) => d.read_bytes(),
        }
    }

    fn read_at(&self, path: &Path, offset: u64, len: u32) -> std::io::Result<Vec<u8>> {
        match self {
            Source::File(_) => Tail::read_line_at(path, offset, len),
            Source::Db(d) => d.read_at(offset, len),
        }
    }

    fn fresh(&self, path: &Path) -> Source {
        match self {
            Source::File(_) => Source::File(Tail::new(path)),
            Source::Db(d) => Source::Db(d.restart()),
        }
    }
}

/// What [`Follower::reread`] found.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reread {
    /// The gap reads now; the follower is a new generation.
    Recovered,
    /// The gap is still there; nothing changed.
    StillUnreadable,
    /// No such gap in this generation.
    GapGone,
}

pub struct Follower {
    path: PathBuf,
    factory: FormatFactory,
    tail: Source,
    format: Box<dyn Format>,
    proj: Projection,
    stats: Stats,
    resets: u32,
    gap: Option<ItemId>,
    exists: bool,
    cache: Option<(String, Arc<Vec<u8>>)>,
    /// Generation prefix; the generation is `<base>.<resets>`.
    base: String,
    /// The latest `timestamp` of a record read (Unix ms).
    last_at: Option<i64>,
    /// The history read before the file's own records ([`HistoryBase`]):
    /// each record and the stream offset its first byte has, oldest first.
    inherited: Vec<(PathBuf, u64)>,
    /// The stream offset of the file's first byte (the inherited bytes).
    own_base: u64,
    /// The file's first record was looked at for a [`HistoryBase`].
    based: bool,
}

/// How many sessions back an inherited history is followed (a fork of a
/// fork of …).
const MAX_BASES: usize = 32;
/// The longest first record read to find a parent's own history base.
const FIRST_LINE_MAX: u64 = 16 * 1024 * 1024;

/// A record's first line, when complete.
fn first_line(path: &Path) -> Option<Vec<u8>> {
    use std::io::{BufRead, Read};
    let f = std::fs::File::open(path).ok()?;
    let mut r = std::io::BufReader::new(f).take(FIRST_LINE_MAX);
    let mut buf = Vec::new();
    r.read_until(b'\n', &mut buf).ok()?;
    (buf.last() == Some(&b'\n')).then_some(buf)
}

/// A short stable hash (generation prefixes).
pub fn short_hash(b: &[u8]) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for x in b {
        h ^= *x as u64;
        h = h.wrapping_mul(0x1000_0000_01b3);
    }
    format!("g{:08x}", h & 0xffff_ffff)
}

fn generation_of(base: &str, resets: u32) -> String {
    format!("{base}.{resets}")
}

impl Follower {
    pub fn new(path: impl Into<PathBuf>, factory: FormatFactory) -> Self {
        let path = path.into();
        let base = short_hash(path.as_os_str().as_encoded_bytes());
        Self::with_base(path, factory, base)
    }

    /// A follower whose generation starts from `base` (the caller keeps one
    /// generation for a conversation whose file appears later).
    pub fn with_base(path: impl Into<PathBuf>, factory: FormatFactory, base: String) -> Self {
        let path = path.into();
        Follower {
            tail: Source::File(Tail::new(&path)),
            format: factory(&path),
            proj: Projection::new(generation_of(&base, 0)),
            base,
            factory,
            path,
            stats: Stats::default(),
            resets: 0,
            gap: None,
            exists: false,
            cache: None,
            last_at: None,
            inherited: Vec::new(),
            own_base: 0,
            based: false,
        }
    }

    /// A follower of one session of opencode's database `db`.
    pub fn opencode(db: impl Into<PathBuf>, session: &str, factory: FormatFactory, base: String) -> Self {
        let mut f = Self::with_base(db, factory, base);
        f.tail = Source::Db(DbLog::new(&f.path, session));
        f
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    pub fn generation(&self) -> &str {
        self.proj.generation()
    }

    pub fn projection(&self) -> &Projection {
        &self.proj
    }

    pub fn stats(&self) -> &Stats {
        &self.stats
    }

    pub fn children(&self) -> Vec<Child> {
        self.format.children()
    }

    /// The file has been seen.
    pub fn exists(&self) -> bool {
        self.exists
    }

    /// Bytes read so far.
    pub fn read_bytes(&self) -> u64 {
        self.tail.read_bytes()
    }

    /// When the latest record read was written, by its own `timestamp`
    /// (Unix ms; none while no record read has one): a sub-agent's record
    /// written after its interim report ([`Child::interim_at`]).
    pub fn last_at(&self) -> Option<i64> {
        self.last_at
    }

    fn restart(&mut self) {
        self.resets += 1;
        self.tail = self.tail.fresh(&self.path);
        self.format = (self.factory)(&self.path);
        self.proj = Projection::new(generation_of(&self.base, self.resets));
        self.stats = Stats::default();
        self.gap = None;
        self.cache = None;
        self.last_at = None;
        self.inherited.clear();
        self.own_base = 0;
        self.based = false;
    }

    /// Reads the history the file's first record `first` names
    /// ([`Format::history_base`]) before the file's own records: each
    /// session's record up to its fork point, the oldest first (a fork of a
    /// fork names its parent, whose first record names its own parent).
    fn inherit(&mut self, first: &[u8]) {
        self.based = true;
        let Ok(v) = serde_json::from_slice::<Value>(first) else { return };
        let mut chain: Vec<HistoryBase> = Vec::new();
        let mut next = self.format.history_base(&v);
        while let Some(b) = next.take() {
            let seen = |p: &PathBuf| *p == self.path || chain.iter().any(|c| c.path.as_ref() == Some(p));
            if chain.len() == MAX_BASES || b.path.as_ref().is_some_and(seen) {
                break;
            }
            next = b
                .path
                .as_deref()
                .and_then(first_line)
                .and_then(|l| serde_json::from_slice::<Value>(&l).ok())
                .and_then(|v| self.format.history_base(&v));
            chain.push(b);
        }
        let mut at = 0;
        for b in chain.into_iter().rev() {
            self.read_base(&b, at);
            self.gap = None;
            at += b.end;
        }
        self.own_base = at;
    }

    /// One session's record up to its fork point, its first byte at stream
    /// offset `at`. What cannot be read is a gap: a record not found, or
    /// shorter than the fork point, `missing` (reading again will not bring
    /// it back); one that fails to read, `unreadable`.
    fn read_base(&mut self, b: &HistoryBase, at: u64) {
        let Some(path) = &b.path else {
            self.base_gap(at, GapReason::Missing, None, b.records);
            return;
        };
        let mut tail = Tail::bounded(path, b.end);
        loop {
            match tail.poll() {
                Ok(TailEvent::Lines(lines)) if !lines.is_empty() => {
                    for l in lines {
                        self.line(at + l.offset, &l.bytes);
                    }
                }
                Ok(TailEvent::Lines(_)) => break,
                // Gone between finding it and reading it.
                Ok(TailEvent::Missing) => {
                    self.base_gap(at, GapReason::Missing, None, b.records);
                    return;
                }
                // Replaced or removed while it was read, or an I/O error.
                Ok(TailEvent::Reset(_)) | Err(_) => {
                    let read = tail.consumed();
                    self.inherited.push((path.clone(), at));
                    self.base_gap(at + read, GapReason::Unreadable, Some(b.end - read), None);
                    return;
                }
            }
        }
        self.inherited.push((path.clone(), at));
        let read = tail.consumed();
        if read < b.end {
            self.base_gap(at + read, GapReason::Missing, Some(b.end - read), None);
        }
    }

    fn base_gap(&mut self, at: u64, reason: GapReason, bytes: Option<u64>, records: Option<u32>) {
        let retryable = reason == GapReason::Unreadable;
        self.proj.upsert(
            ItemId::from(format!("base{at}")),
            at * 256,
            None,
            ItemBody::Gap(Gap { reason, bytes, records, retryable: Some(retryable) }),
        );
    }

    fn line(&mut self, offset: u64, bytes: &[u8]) {
        self.stats.records += 1;
        let v: Value = match serde_json::from_slice::<Value>(bytes) {
            Ok(v) if v.is_object() => v,
            _ => {
                self.stats.malformed += 1;
                *self.stats.labels.entry("<malformed>".into()).or_default() += 1;
                let len = bytes.len() as u64 + 1;
                match self.gap.clone() {
                    Some(id) => {
                        self.proj.update(&id, |b| {
                            if let ItemBody::Gap(g) = b {
                                g.bytes = Some(g.bytes.unwrap_or(0) + len);
                                g.records = Some(g.records.unwrap_or(0) + 1);
                            }
                        });
                    }
                    None => {
                        let id = ItemId::from(format!("gap{offset}"));
                        self.proj.upsert(
                            id.clone(),
                            offset * 256,
                            None,
                            ItemBody::Gap(Gap {
                                reason: GapReason::Unreadable,
                                bytes: Some(len),
                                records: Some(1),
                                // Reading the record again (`reread`) can
                                // help: a line completed or corrected in
                                // place past the head is not seen otherwise.
                                retryable: Some(true),
                            }),
                        );
                        self.gap = Some(id);
                    }
                }
                return;
            }
        };
        self.gap = None;
        if let Some(at) = v.get("timestamp").and_then(Value::as_str).and_then(crate::agents::unix_ms_from_rfc3339) {
            self.last_at = self.last_at.max(Some(at));
        }
        *self.stats.labels.entry(self.format.label(&v)).or_default() += 1;
        let rec = Rec::new(offset, bytes.len() as u32, &v);
        match self.format.record(&mut self.proj, &rec) {
            Outcome::Mapped => self.stats.mapped += 1,
            Outcome::Merged => self.stats.merged += 1,
            Outcome::Hidden(r) => *self.stats.hidden.entry(r.to_owned()).or_default() += 1,
            Outcome::Unsupported(l) => *self.stats.unsupported.entry(l).or_default() += 1,
        }
    }

    /// Sets session facts the records do not hold (an agent server's
    /// thread name); the next [`Self::poll`] reports them if they changed.
    pub fn set_info(&mut self, f: impl FnOnce(&mut yahui_protocol::agent::SessionInfo)) {
        self.proj.set_info(f);
    }

    /// Reads what is new (everything, in bounded reads) and returns one
    /// update.
    pub fn poll(&mut self) -> std::io::Result<Update> {
        loop {
            match self.tail.poll()? {
                TailEvent::Missing => break,
                TailEvent::Reset(r) => {
                    self.restart();
                    return Ok(Update::Reset(r));
                }
                TailEvent::Lines(lines) => {
                    self.exists = true;
                    if lines.is_empty() {
                        break;
                    }
                    if !self.based {
                        self.inherit(&lines[0].bytes);
                    }
                    for l in lines {
                        self.line(self.own_base + l.offset, &l.bytes);
                    }
                    self.format.settle(&mut self.proj);
                    if let Some(r) = self.format.wants_reset() {
                        self.restart();
                        return Ok(Update::Reset(r));
                    }
                }
            }
        }
        // Derived state that waits on other files (a sub-agent's transcript
        // that appears later) is looked for even when nothing new was read.
        if self.exists {
            self.format.settle(&mut self.proj);
        }
        Ok(match self.proj.drain() {
            Some(c) => Update::Changes(c),
            None => Update::Nothing,
        })
    }

    /// Reads the record again from the start for the gap item `gap` (Retry
    /// on a gap). A second follower reads it whole, as a new generation;
    /// when `gap` is still a gap there, it is dropped and this follower is
    /// unchanged (`StillUnreadable`); otherwise it takes this follower's
    /// place (`Recovered`: the caller sends a reset). `GapGone` when `gap`
    /// is not a gap of this generation.
    pub fn reread(&mut self, gap: &ItemId) -> std::io::Result<Reread> {
        let is_gap = |p: &Projection| p.item(gap).is_some_and(|i| matches!(i.body, ItemBody::Gap(_)));
        if !is_gap(&self.proj) {
            return Ok(Reread::GapGone);
        }
        let mut fresh = Follower {
            tail: self.tail.fresh(&self.path),
            format: (self.factory)(&self.path),
            proj: Projection::new(generation_of(&self.base, self.resets + 1)),
            base: self.base.clone(),
            factory: self.factory,
            path: self.path.clone(),
            stats: Stats::default(),
            resets: self.resets + 1,
            gap: None,
            exists: false,
            cache: None,
            last_at: None,
            inherited: Vec::new(),
            own_base: 0,
            based: false,
        };
        // Everything there is now (a format's own reset starts it over).
        for _ in 0..8 {
            match fresh.poll()? {
                Update::Nothing => break,
                Update::Reset(_) | Update::Changes(_) => {}
            }
        }
        if !fresh.exists || is_gap(&fresh.proj) {
            return Ok(Reread::StillUnreadable);
        }
        *self = fresh;
        Ok(Reread::Recovered)
    }

    /// A chunk of a referenced body.
    pub fn read_content(
        &mut self,
        id: &str,
        version: &str,
        offset: u64,
        max_bytes: u64,
    ) -> Result<(Vec<u8>, u64), ContentError> {
        if version != self.proj.generation() {
            return Err(ContentError::Stale);
        }
        let bytes = match &self.cache {
            Some((cid, b)) if cid == id => b.clone(),
            _ => {
                let loc = self.proj.locator(id).ok_or(ContentError::NotFound)?.clone();
                // The record's own file: the session's, or the inherited
                // record whose bytes hold that stream offset.
                let read = if loc.offset >= self.own_base {
                    self.tail.read_at(&self.path, loc.offset - self.own_base, loc.len)
                } else {
                    let (path, start) = self.inherited.iter().rev().find(|(_, start)| *start <= loc.offset).ok_or(ContentError::NotFound)?;
                    Tail::read_line_at(path, loc.offset - start, loc.len)
                };
                let line = read.map_err(|e| match e.kind() {
                    std::io::ErrorKind::InvalidData => ContentError::Stale,
                    _ => ContentError::Unreadable(e.to_string()),
                })?;
                let v: Value = serde_json::from_slice(&line)
                    .map_err(|_| ContentError::Stale)?;
                let b = Arc::new(content::render(content::at(&v, &loc.pointer), loc.render));
                if loc.render == Render::Text && b.is_empty() {
                    return Err(ContentError::Stale);
                }
                self.cache = Some((id.to_owned(), b.clone()));
                b
            }
        };
        let size = bytes.len() as u64;
        let start = offset.min(size) as usize;
        let end = (offset.saturating_add(max_bytes.min(CHUNK_MAX_BYTES))).min(size) as usize;
        Ok((bytes[start..end].to_vec(), size))
    }
}

/// Reads a whole file once (tests, the real-data check, dumps).
pub fn read_all(path: &Path, factory: FormatFactory) -> std::io::Result<Follower> {
    let mut f = Follower::new(path, factory);
    loop {
        match f.poll()? {
            Update::Reset(_) => continue,
            _ => {
                // Drained; another poll returns nothing new.
                if let Update::Nothing = f.poll()? {
                    return Ok(f);
                }
            }
        }
    }
}

/// The conversation a reader names for a child, derived by the caller.
pub type ChildConversation = (ConversationId, Child);
