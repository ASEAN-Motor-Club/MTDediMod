//! Live in-game chat feed for the admin panel's Chat window.
//!
//! The backend publishes in-game chat lines on the bot-events channel and
//! re-emits each one with its translation over a one-way SSE route:
//!
//!   GET https://server.aseanmotorclub.com/api/v1/chat/stream/?target=en
//!
//! A background thread holds that connection open (reconnecting with backoff
//! when it drops) and appends every chat event to a bounded buffer. The UI
//! only reads a snapshot — the render frame never touches the socket.
//!
//! Same host as the teleport list and the report modal: absolute PROD, so an
//! admin attached to a staging game server still reads prod chat.

use std::io::{BufRead, BufReader};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use serde::Deserialize;

use crate::log;

const FEED: &str = "https://server.aseanmotorclub.com/api/v1/chat/stream/?target=en";
/// Lines kept for the panel; older ones fall off the top.
const MAX_LINES: usize = 200;

#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Line {
    /// `chat` for a message; the server's keep-alive sends `heartbeat`.
    #[serde(rename = "type")]
    pub kind: String,
    pub timestamp: String,
    pub player_name: String,
    pub message: String,
    /// Only set when the backend found the line worth translating.
    pub translated_text: Option<String>,
    pub detected_language: Option<String>,
}

static LINES: Mutex<Vec<Line>> = Mutex::new(Vec::new());
static CONNECTED: AtomicBool = AtomicBool::new(false);
static STARTED: AtomicBool = AtomicBool::new(false);

/// Start the feed thread once. Called from the Chat panel's draw path.
pub fn ensure_started() {
    if STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(forever);
}

pub fn connected() -> bool {
    CONNECTED.load(Ordering::Relaxed)
}

/// A snapshot for the frame: clone out of the lock rather than holding it
/// while egui lays the rows out.
pub fn lines() -> Vec<Line> {
    LINES.lock().map(|l| l.clone()).unwrap_or_default()
}

fn forever() {
    let mut backoff_s: u64 = 3;
    loop {
        match run_once() {
            Ok(()) => {
                backoff_s = 3;
                log::warn("chatfeed: stream ended; reconnecting");
            }
            Err(e) => log::warn(&format!("chatfeed: stream failed: {e}")),
        }
        CONNECTED.store(false, Ordering::Relaxed);
        std::thread::sleep(Duration::from_secs(backoff_s));
        backoff_s = (backoff_s * 2).min(60);
    }
}

/// Hold the SSE connection until it ends (Ok) or fails (Err). Every `data:`
/// line is one JSON event; anything that does not parse is skipped so a
/// backend format change never kills the feed.
fn run_once() -> Result<(), String> {
    let resp = ureq::get(FEED)
        .set("Accept", "text/event-stream")
        // No compression on a long-lived stream: gzip can sit in its buffer
        // while a one-line event waits to be flushed.
        .set("Accept-Encoding", "identity")
        .call()
        .map_err(|e| e.to_string())?;
    log::info(&format!("chatfeed: connected (HTTP {})", resp.status()));
    CONNECTED.store(true, Ordering::Relaxed);
    let reader = BufReader::new(resp.into_reader());
    for line in reader.lines() {
        let line = line.map_err(|e| e.to_string())?;
        let Some(data) = line.strip_prefix("data:") else {
            continue;
        };
        let Ok(event) = serde_json::from_str::<Line>(data.trim()) else {
            continue;
        };
        if event.kind != "chat" || event.message.trim().is_empty() {
            continue;
        }
        if let Ok(mut lines) = LINES.lock() {
            lines.push(event);
            if lines.len() > MAX_LINES {
                lines.remove(0);
            }
        }
    }
    Ok(())
}
