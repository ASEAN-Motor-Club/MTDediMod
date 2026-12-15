//! Report fetch for the admin panel's modal — over HTTP, not chat.
//!
//! The panel cannot render a chat reply, so anything whose answer must be
//! READ (`/check_parts`, `/check_mods`) gets its data from a sidecar call:
//!
//!   GET {mod_api}/players                            -> the player picker
//!   GET {backend}/api/v1/characters/guid/{g}/parts/  -> the report document
//!
//! The backend renders the lines with the same functions the in-game popup
//! uses, so the modal and chat can never disagree; this module only fetches
//! and displays. Both calls run on their own thread: the bridge poll must
//! answer within a frame.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use serde::Deserialize;

use crate::log;

/// Same host the teleport list comes from.
const BACKEND: &str = "https://server.aseanmotorclub.com/api/v1/characters/guid";
/// Live player table (name + character GUID), proxied by the backend.
const PLAYERS_BACKEND: &str = "https://server.aseanmotorclub.com/api/v1/players/";

#[derive(Clone, Debug, Default)]
pub struct Player {
    pub guid: String,
    pub name: String,
}

#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Section {
    pub heading: String,
    pub lines: Vec<String>,
}

/// One sample of the torque/power sweep (rpm, Nm, hp).
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct CurvePoint {
    pub rpm: f64,
    pub torque_nm: f64,
    pub power_hp: f64,
}

/// The backend's powercalc sweep for the vehicle's installed setup — the same
/// calculation the Discord `/power setup show_curve` chart plots
/// (`powercalc.vehicle_setup.compute_curve`). `available` is false, with a
/// readable `reason`, for an EV, an unknown engine, or no engine slot; a
/// backend that predates the field sends no `curve` at all (`None`).
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Curve {
    pub available: bool,
    pub is_ev: bool,
    pub reason: String,
    pub engine_part: String,
    pub engine_asset: String,
    pub intake_part: Option<String>,
    pub turbo_part: Option<String>,
    pub max_rpm: f64,
    pub peak_power_hp: f64,
    pub peak_power_rpm: f64,
    pub peak_torque_nm: f64,
    pub peak_torque_rpm: f64,
    pub points: Vec<CurvePoint>,
    pub note: String,
}

/// One report as the backend chose to render it. Presentation belongs there:
/// a `sections` array means a new check needs no overlay release.
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Doc {
    pub title: String,
    pub subtitle: String,
    pub sections: Vec<Section>,
    pub footer: String,
    pub curve: Option<Curve>,
}

pub enum Players {
    Idle,
    Loading,
    Loaded(Vec<Player>),
    Failed(String),
}

pub enum Report {
    Idle,
    Loading(String),
    Loaded(String, Doc),
    Failed(String, String),
}

static PLAYERS: Mutex<Players> = Mutex::new(Players::Idle);
static REPORT: Mutex<Report> = Mutex::new(Report::Idle);
static PLAYERS_BUSY: AtomicBool = AtomicBool::new(false);
static REPORT_BUSY: AtomicBool = AtomicBool::new(false);

// ── Wire shapes ───────────────────────────────────────────────────────────
// GET /players on the mod port answers {"data":[{...PlayerStateToTable...}]}

#[derive(Deserialize)]
#[serde(default)]
struct RawPlayer {
    #[serde(rename = "PlayerName")]
    player_name: String,
    #[serde(rename = "CharacterGuid")]
    character_guid: String,
}

impl Default for RawPlayer {
    fn default() -> Self {
        Self {
            player_name: String::new(),
            character_guid: String::new(),
        }
    }
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct Envelope {
    data: Vec<RawPlayer>,
}

/// `{"detail": "..."}` — the shape the backend answers errors with.
#[derive(Deserialize, Default)]
#[serde(default)]
struct Detail {
    detail: String,
}

fn get_json(url: &str) -> Result<String, String> {
    match ureq::get(url).timeout(Duration::from_secs(8)).call() {
        Ok(resp) => resp.into_string().map_err(|e| e.to_string()),
        // A 404 from the parts endpoint means "no active vehicle", a 503 means
        // the mod server is down: the body says which. "status code 404" tells
        // the operator nothing.
        Err(ureq::Error::Status(code, resp)) => {
            let body = resp.into_string().unwrap_or_default();
            let detail = serde_json::from_str::<Detail>(&body)
                .ok()
                .map(|d| d.detail)
                .unwrap_or_default();
            Err(if detail.is_empty() {
                format!("HTTP {code}")
            } else {
                detail
            })
        }
        Err(e) => Err(e.to_string()),
    }
}

fn parse_players(body: &str) -> Result<Vec<Player>, String> {
    let env: Envelope =
        serde_json::from_str(body).map_err(|e| format!("bad /players payload: {e}"))?;
    let mut list: Vec<Player> = env
        .data
        .into_iter()
        .filter(|p| is_guid(&p.character_guid))
        .map(|p| Player {
            name: if p.player_name.is_empty() {
                p.character_guid.clone()
            } else {
                p.player_name
            },
            guid: p.character_guid,
        })
        .collect();
    list.sort_by_key(|p| p.name.to_lowercase());
    Ok(list)
}

/// Refresh the picker. Called once per window open, never per poll.
///
/// The list comes from the backend, not from the mod's own HTTP API: that one
/// listens on the game server's loopback (`modApiUrl` defaults to
/// `http://127.0.0.1:5001`), which a player's client cannot reach — asking it
/// is what made the picker say "Connection Failed" and fall back to just "me".
/// The backend proxies the same table. `api_url` stays as the fallback for a
/// build running on the server itself.
pub fn ensure_players(api_url: &str) {
    if PLAYERS_BUSY.swap(true, Ordering::SeqCst) {
        return;
    }
    let api_url = api_url.trim_end_matches('/').to_string();
    *lock(&PLAYERS) = Players::Loading;
    std::thread::spawn(move || {
        let mut sources = vec![PLAYERS_BACKEND.to_string()];
        if !api_url.is_empty() {
            sources.push(format!("{api_url}/players"));
        }
        let mut why = String::from("no player source configured");
        for url in sources {
            match get_json(&url) {
                Ok(body) => match parse_players(&body) {
                    Ok(list) => {
                        log::info(&format!("report: {} players from {url}", list.len()));
                        *lock(&PLAYERS) = Players::Loaded(list);
                        PLAYERS_BUSY.store(false, Ordering::SeqCst);
                        return;
                    }
                    Err(e) => why = e,
                },
                Err(e) => {
                    log::warn(&format!("report: {url} failed: {e}"));
                    why = e;
                }
            }
        }
        *lock(&PLAYERS) = Players::Failed(why);
        PLAYERS_BUSY.store(false, Ordering::SeqCst);
    });
}

/// Kick off one report. `kind` is the backend's mode selector
/// (`parts` | `mods`); `who` is only for the loading line.
pub fn fetch(guid: &str, who: &str, kind: &str) {
    if !is_guid(guid) {
        *lock(&REPORT) = Report::Failed(
            who.to_string(),
            "no character guid yet — the mod has not pushed one".into(),
        );
        return;
    }
    if REPORT_BUSY.swap(true, Ordering::SeqCst) {
        return;
    }
    *lock(&REPORT) = Report::Loading(who.to_string());
    let url = format!("{BACKEND}/{guid}/parts/?mode={kind}");
    let who = who.to_string();
    let kind = kind.to_string();
    std::thread::spawn(move || {
        let state = match get_json(&url) {
            Ok(body) => match serde_json::from_str::<Doc>(&body) {
                Ok(doc) => {
                    log::info(&format!("report: {} ok ({kind})", who));
                    Report::Loaded(who, doc)
                }
                Err(e) => Report::Failed(who, format!("bad report payload: {e}")),
            },
            // The endpoint answers 404 with a reason we cannot read through
            // ureq's error, so surface the status and let the text say why.
            Err(e) => {
                log::warn(&format!("report: {who} fetch failed: {e}"));
                Report::Failed(who, e)
            }
        };
        *lock(&REPORT) = state;
        REPORT_BUSY.store(false, Ordering::SeqCst);
    });
}

/// The picker: names plus a note when the list did not come from the API.
pub fn players() -> (Vec<Player>, Option<String>) {
    match &*lock(&PLAYERS) {
        Players::Idle => (Vec::new(), Some("No player list yet.".into())),
        Players::Loading => (Vec::new(), Some("Loading players...".into())),
        Players::Loaded(list) => (list.clone(), None),
        Players::Failed(why) => (
            Vec::new(),
            Some(format!("Player list unavailable ({})", clip(why))),
        ),
    }
}

/// True before the first attempt. The caller must NOT re-fetch on `Failed`:
/// `players_loaded()` stays false then, so an unguarded retry spawns a thread
/// with an 8 s timeout on every rendered frame.
pub fn players_idle() -> bool {
    matches!(&*lock(&PLAYERS), Players::Idle)
}

/// Drop the cached list so the next `ensure_players` actually retries.
pub fn reset_players() {
    if !PLAYERS_BUSY.load(Ordering::SeqCst) {
        *lock(&PLAYERS) = Players::Idle;
    }
}

pub fn current() -> Report {
    match &*lock(&REPORT) {
        Report::Idle => Report::Idle,
        Report::Loading(who) => Report::Loading(who.clone()),
        Report::Loaded(who, doc) => Report::Loaded(who.clone(), doc.clone()),
        Report::Failed(who, why) => Report::Failed(who.clone(), why.clone()),
    }
}

fn lock<T>(m: &'static Mutex<T>) -> std::sync::MutexGuard<'static, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

/// A player without a character yet reports the all-zero guid; it is not a
/// character id and asking the backend for it is pointless.
fn is_guid(guid: &str) -> bool {
    !guid.is_empty()
        && guid != "0000"
        && !guid.starts_with("00000000-0000-0000-0000-000000000000")
}

fn clip(why: &str) -> String {
    why.chars().take(70).collect()
}
