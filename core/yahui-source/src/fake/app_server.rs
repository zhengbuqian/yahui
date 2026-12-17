//! A fake agent background server for tests: WebSocket over a Unix socket
//! at a fixed path, answering `initialize`, `thread/loaded/list`,
//! `thread/read` and `thread/turns/list` from a script the test may change
//! while it runs, sending the frames the test asks for, and keeping every
//! frame it was sent. One connection at a time; [`AppServer::drop_conn`]
//! ends it without a close frame, as a stopped server does.

use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use tokio::sync::mpsc;
use tokio_tungstenite::tungstenite::Message;

/// One thread as the fake describes it.
#[derive(Clone, Debug, Default)]
pub struct Thread {
    pub id: String,
    pub cwd: String,
    pub name: Option<String>,
    /// Its status type (`idle`, `notLoaded`, `active`, …).
    pub status: String,
    pub forked_from: Option<String>,
    /// In `thread/loaded/list`'s answer (else it is only read).
    pub loaded: bool,
}

/// What the fake answers.
#[derive(Clone, Default)]
pub struct Script {
    pub user_agent: String,
    pub home: PathBuf,
    /// Loaded threads: id, cwd, name, status type.
    pub threads: Vec<(String, String, Option<String>, String)>,
    /// More threads (loaded or only read).
    pub more: Vec<Thread>,
    /// Per thread, the user message of its newest turn at each
    /// `thread/turns/list` (`None`: a turn without one); the last answer
    /// stays. A thread without an entry has no turn.
    pub turns: HashMap<String, Vec<Option<String>>>,
}

impl Script {
    fn all(&self) -> Vec<Thread> {
        let listed = self.threads.iter().map(|t| Thread { id: t.0.clone(), cwd: t.1.clone(), name: t.2.clone(), status: t.3.clone(), forked_from: None, loaded: true });
        listed.chain(self.more.iter().cloned()).collect()
    }
}

pub struct AppServer {
    /// Every text frame clients sent, in order.
    pub got: Arc<Mutex<Vec<Value>>>,
    /// Connections accepted so far.
    pub conns: Arc<Mutex<u32>>,
    /// What it answers (changed by tests while it runs).
    pub script: Arc<Mutex<Script>>,
    out: mpsc::UnboundedSender<Out>,
}

enum Out {
    Frame(String),
    Drop,
}

impl AppServer {
    /// Listens on `sock` (which must not exist) with `script`; the home's
    /// pid file names this process.
    pub fn start(home: &Path, sock: &Path, script: Script) -> AppServer {
        std::fs::create_dir_all(sock.parent().unwrap()).unwrap();
        std::fs::create_dir_all(home.join("app-server-daemon")).unwrap();
        std::fs::write(home.join("app-server-daemon/daemon.pid"), json!({"pid": std::process::id()}).to_string()).unwrap();
        let listener = tokio::net::UnixListener::bind(sock).unwrap();
        let (got, conns) = (Arc::new(Mutex::new(Vec::new())), Arc::new(Mutex::new(0)));
        let script = Arc::new(Mutex::new(script));
        let (out, mut rx) = mpsc::unbounded_channel::<Out>();
        let (g, c, s) = (got.clone(), conns.clone(), script.clone());
        tokio::spawn(async move {
            while let Ok((stream, _)) = listener.accept().await {
                let Ok(mut ws) = tokio_tungstenite::accept_async(stream).await else { continue };
                *c.lock().unwrap() += 1;
                loop {
                    tokio::select! {
                        m = ws.next() => {
                            let Some(Ok(Message::Text(t))) = m else { break };
                            let v: Value = serde_json::from_str(t.as_str()).unwrap();
                            g.lock().unwrap().push(v.clone());
                            let reply = answer(&mut s.lock().unwrap(), &v);
                            if let Some(reply) = reply {
                                if ws.send(Message::text(reply.to_string())).await.is_err() { break }
                            }
                        }
                        o = rx.recv() => match o {
                            Some(Out::Frame(f)) => { let _ = ws.send(Message::text(f)).await; }
                            // Gone without a close frame.
                            Some(Out::Drop) | None => break,
                        }
                    }
                }
            }
        });
        AppServer { got, conns, script, out }
    }

    /// Sends one frame to the connected client.
    pub fn send(&self, frame: Value) {
        let _ = self.out.send(Out::Frame(frame.to_string()));
    }

    /// Sends notification `method` with `params`, sent now.
    pub fn notify(&self, method: &str, params: Value) {
        let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as i64;
        self.send(json!({"method": method, "params": params, "emittedAtMs": now}));
    }

    pub fn drop_conn(&self) {
        let _ = self.out.send(Out::Drop);
    }

    /// The methods clients sent, in order.
    pub fn methods(&self) -> Vec<String> {
        self.got.lock().unwrap().iter().filter_map(|v| v.get("method")?.as_str().map(str::to_owned)).collect()
    }

    /// The threads whose newest turn clients asked for, in order.
    pub fn turns_asked(&self) -> Vec<String> {
        self.got
            .lock()
            .unwrap()
            .iter()
            .filter(|v| v["method"] == "thread/turns/list")
            .filter_map(|v| v["params"]["threadId"].as_str().map(str::to_owned))
            .collect()
    }
}

/// A thread as `thread/read` and `thread/started` carry it.
pub fn thread_json(t: &Thread) -> Value {
    json!({"id": t.id, "cwd": t.cwd, "ephemeral": false, "parentThreadId": null, "forkedFromId": t.forked_from, "name": t.name, "status": status_json(&t.status)})
}

/// A status as the wire carries it: `active` without flags, `waiting`
/// (active, waiting on an approval), or the type itself.
pub fn status_json(ty: &str) -> Value {
    match ty {
        "active" => json!({"type": "active", "activeFlags": []}),
        "waiting" => json!({"type": "active", "activeFlags": ["waitingOnApproval"]}),
        t => json!({"type": t}),
    }
}

fn answer(s: &mut Script, v: &Value) -> Option<Value> {
    let id = v.get("id")?.clone();
    let p = v.get("params").cloned().unwrap_or(Value::Null);
    let wanted = p.get("threadId").and_then(Value::as_str).map(str::to_owned);
    let result = match v.get("method")?.as_str()? {
        "initialize" => json!({"userAgent": s.user_agent, "codexHome": s.home}),
        "thread/loaded/list" => json!({"data": s.all().iter().filter(|t| t.loaded).map(|t| t.id.clone()).collect::<Vec<_>>(), "nextCursor": null}),
        "thread/read" => match s.all().into_iter().find(|t| Some(&t.id) == wanted.as_ref()) {
            Some(t) => json!({"thread": thread_json(&t)}),
            None => return Some(json!({"id": id, "error": {"code": -32600, "message": "no such thread"}})),
        },
        "thread/turns/list" => {
            let data = match s.turns.get_mut(wanted.as_deref().unwrap_or_default()) {
                Some(list) => {
                    let text = if list.len() > 1 { list.remove(0) } else { list.first().cloned().flatten() };
                    let items: Vec<Value> = text.into_iter().map(|t| json!({"type": "userMessage", "id": "item-1", "content": [{"type": "text", "text": t}]})).collect();
                    vec![json!({"id": "turn-1", "items": items})]
                }
                None => Vec::new(),
            };
            json!({"data": data, "nextCursor": null})
        }
        _ => return Some(json!({"id": id, "error": {"code": -32600, "message": "not scripted"}})),
    };
    Some(json!({"id": id, "result": result}))
}
