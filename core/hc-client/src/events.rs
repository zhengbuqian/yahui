//! `events.subscribe` notifications.
//!
//! Hand-written: hc.openrpc.json describes requests and results only. The
//! notification shapes come from herdr-core `schema/README.md` ("Events")
//! and are checked against it by `tests/events.rs`. Unknown event types and
//! extra fields are kept, not rejected, since the API only grows.
//!
//! Nothing here is dropped silently: a known event whose data does not decode
//! becomes [`EventData::Undecodable`], and the records of a snapshot stay
//! raw ([`Notification::Missed`]) so that one record that does not decode
//! costs only itself ([`decode_records`]).

use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use crate::types::{Foreground, Status, Terminal};

/// A JSON-RPC notification from the core (a message without `id`).
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "method", content = "params", rename_all = "snake_case")]
pub enum Notification {
    Event(Event),
    Heartbeat { seq: u64 },
    /// A fresh snapshot after falling behind: drop events whose `seq` is not
    /// above it. The records are raw: decode them with [`decode_records`].
    Missed {
        seq: u64,
        #[serde(default)]
        terminals: Vec<Value>,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(from = "RawEvent")]
pub struct Event {
    pub seq: u64,
    /// Absent on `doc` events.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub terminal: Option<String>,
    /// Set for changes on an added machine (this core's name for it).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub machine: Option<String>,
    #[serde(flatten)]
    pub data: EventData,
}

/// `{"type": ..., "data": ...}` of one event.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(tag = "type", content = "data", rename_all = "snake_case")]
pub enum EventData {
    Created(Box<Terminal>),
    Restarted(Box<Terminal>),
    Lost(Ended),
    Finished(Ended),
    Keep { keep: bool },
    Removed {},
    Status {
        status: Option<Status>,
        #[serde(default)]
        records: std::collections::HashMap<String, Status>,
        #[serde(default)]
        reported: bool,
    },
    /// `state` is the status word the turn ended in; null when the terminal
    /// has no status.
    Turn {
        turn: u64,
        #[serde(default)]
        state: Option<String>,
    },
    Title { title: String },
    Labels {
        labels: std::collections::HashMap<String, String>,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        record: Option<Box<Terminal>>,
    },
    Size { cols: u16, rows: u16 },
    Foreground(Option<Foreground>),
    Doc { name: String, version: u64 },
    /// An event type this client does not know yet.
    #[serde(skip)]
    Other { kind: String, data: Value },
    /// An event type this client knows whose data it could not decode (a core
    /// of another release): what it said about the terminal is lost, so a
    /// reader of the stream must not go on as if nothing happened.
    #[serde(skip)]
    Undecodable { kind: String, error: String },
}

/// The `type` of every [`EventData`] variant that serde decodes. A type
/// listed here whose data fails becomes `Undecodable`; any other, `Other`.
pub const KNOWN_TYPES: &[&str] = &[
    "created", "restarted", "lost", "finished", "keep", "removed", "status", "turn", "title", "labels", "size",
    "foreground", "doc",
];

#[derive(Deserialize)]
struct RawEvent {
    seq: u64,
    #[serde(default)]
    terminal: Option<String>,
    #[serde(default)]
    machine: Option<String>,
    #[serde(rename = "type")]
    kind: String,
    #[serde(default)]
    data: Value,
}

impl From<RawEvent> for Event {
    fn from(raw: RawEvent) -> Self {
        let mut tagged = json!({"type": raw.kind, "data": raw.data});
        let data = match EventData::deserialize(&tagged) {
            Ok(data) => data,
            Err(e) => {
                let kind = tagged["type"].as_str().unwrap_or_default().to_owned();
                if KNOWN_TYPES.contains(&kind.as_str()) {
                    EventData::Undecodable { kind, error: describe(&e) }
                } else {
                    EventData::Other { kind, data: tagged["data"].take() }
                }
            }
        };
        Event { seq: raw.seq, terminal: raw.terminal, machine: raw.machine, data }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Ended {
    pub reason: String,
    pub exit_code: Option<i32>,
    pub signal: Option<i32>,
    pub finished_ms: Option<u64>,
}

/// A snapshot record that did not decode.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Skipped {
    /// Its `address`, when that much is readable.
    pub address: Option<String>,
    /// The decoder's message (names the field, never quotes the record).
    pub error: String,
}

/// Decodes snapshot records one at a time: the ones that decode, and what
/// was skipped.
pub fn decode_records(values: Vec<Value>) -> (Vec<Terminal>, Vec<Skipped>) {
    let mut records = Vec::with_capacity(values.len());
    let mut skipped = Vec::new();
    for value in values {
        let address = value.get("address").and_then(Value::as_str).map(str::to_owned);
        match serde_json::from_value::<Terminal>(value) {
            Ok(t) => records.push(t),
            Err(e) => skipped.push(Skipped { address, error: describe(&e) }),
        }
    }
    (records, skipped)
}

/// The decoder's message with every quoted string left out: it names the
/// field and the expected type, but a string value it quotes may be a
/// terminal's title, folder or label.
fn describe(e: &serde_json::Error) -> String {
    let text = e.to_string();
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        out.push(c);
        if c == '"' {
            out.push_str("...\"");
            let mut escaped = false;
            for c in chars.by_ref() {
                match c {
                    '\\' if !escaped => escaped = true,
                    '"' if !escaped => break,
                    _ => escaped = false,
                }
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    fn record(address: &str) -> Value {
        json!({"address": address, "argv": ["sh"], "cols": 80, "rows": 24, "created_ms": 1,
               "cwd": "/w", "labels": {}, "screen": "exact", "state": "live"})
    }

    fn event(kind: &str, data: Value) -> Event {
        serde_json::from_value(json!({"seq": 3, "type": kind, "terminal": "t1", "data": data})).unwrap()
    }

    #[test]
    fn a_known_event_that_does_not_decode_says_so() {
        let mut bad = record("t1");
        bad["cols"] = json!("wide");
        let e = event("created", bad);
        assert_eq!((e.seq, e.terminal.as_deref()), (3, Some("t1")));
        assert!(matches!(&e.data, EventData::Undecodable { kind, error } if kind == "created" && error.contains("string")));
        let mut secret = record("t1");
        secret["cols"] = json!("a \\\"quoted\\\" title");
        let EventData::Undecodable { error, .. } = event("created", secret).data else { panic!() };
        assert!(!error.contains("quoted") && !error.contains("title"), "{error}");
        for kind in KNOWN_TYPES {
            let e = event(kind, json!(["not", "this"]));
            assert!(matches!(&e.data, EventData::Undecodable { kind: k, .. } if k == kind), "{kind}");
        }
        let e = event("something_new", json!({"x": 1}));
        assert!(matches!(&e.data, EventData::Other { kind, data } if kind == "something_new" && data["x"] == 1));
    }

    #[test]
    fn a_turn_without_a_status_decodes() {
        let e = event("turn", json!({"turn": 4, "state": null}));
        assert!(matches!(e.data, EventData::Turn { turn: 4, state: None }));
    }

    #[test]
    fn one_bad_record_costs_only_itself() {
        let mut bad = record("t2");
        bad.as_object_mut().unwrap().remove("state");
        let (good, skipped) = decode_records(vec![record("t1"), bad, json!(7)]);
        assert_eq!(good.iter().map(|t| t.address.as_str()).collect::<Vec<_>>(), ["t1"]);
        assert_eq!(skipped.iter().map(|s| s.address.as_deref()).collect::<Vec<_>>(), [Some("t2"), None]);
        assert!(skipped[0].error.contains("state"));
    }
}
