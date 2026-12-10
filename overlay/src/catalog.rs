//! Dealership vehicle labels for the admin panel's spawn list.
//!
//! `/spawn_dealership` resolves its argument through `VehicleKeyByLabel`, so
//! the panel must offer exactly `VehicleKey` labels — fetched from the public
//! catalog rather than embedded in the DLL, which would drift on every game
//! version. One fetch per session: the list does not change while playing.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Duration;

use serde::Deserialize;

use crate::log;

const API_URL: &str = "https://server.aseanmotorclub.com/api/v1/vehicles/enums/";

#[derive(Clone)]
pub enum Labels {
    Idle,
    Loading,
    Loaded(Vec<String>),
    Failed(String),
}

static STARTED: AtomicBool = AtomicBool::new(false);
static API: Mutex<Labels> = Mutex::new(Labels::Idle);

#[derive(Deserialize)]
struct Enums {
    #[serde(default)]
    vehicles: Vec<Choice>,
}

#[derive(Deserialize)]
struct Choice {
    #[serde(default)]
    label: String,
}

/// Fetch once per session. Safe to call every frame: the flag is set before
/// the thread starts, and a failed fetch stays `Failed` until `reset`.
pub fn ensure_fetched() {
    if STARTED.swap(true, Ordering::SeqCst) {
        return;
    }
    *lock() = Labels::Loading;
    std::thread::spawn(|| {
        let state = match ureq::get(API_URL)
            .timeout(Duration::from_secs(8))
            .call()
            .map_err(|e| e.to_string())
            .and_then(|r| r.into_string().map_err(|e| e.to_string()))
            .and_then(|body| serde_json::from_str::<Enums>(&body).map_err(|e| e.to_string()))
        {
            Ok(enums) => {
                let mut labels: Vec<String> = enums
                    .vehicles
                    .into_iter()
                    .map(|c| c.label)
                    .filter(|l| !l.is_empty())
                    .collect();
                labels.sort();
                labels.dedup();
                if labels.is_empty() {
                    Labels::Failed("vehicle enums returned no labels".into())
                } else {
                    log::info(&format!("catalog: {} vehicle labels", labels.len()));
                    Labels::Loaded(labels)
                }
            }
            Err(e) => {
                log::warn(&format!("catalog: enums fetch failed: {e}"));
                Labels::Failed(e)
            }
        };
        *lock() = state;
    });
}

/// Labels to show, plus a note when they did not come from the API.
pub fn current() -> (Vec<String>, Option<String>) {
    match &*lock() {
        Labels::Idle => (Vec::new(), Some("Vehicle labels not loaded yet.".into())),
        Labels::Loading => (Vec::new(), Some("Loading vehicle labels...".into())),
        Labels::Loaded(labels) => (labels.clone(), None),
        Labels::Failed(why) => (
            Vec::new(),
            Some(format!(
                "Vehicle list unavailable ({})",
                why.chars().take(60).collect::<String>()
            )),
        ),
    }
}

/// True only before the first attempt, so the UI never spawns a thread per
/// frame on a failed fetch.
pub fn idle() -> bool {
    matches!(&*lock(), Labels::Idle)
}

/// Retry after a failure (the panel's Refresh button).
pub fn reset() {
    STARTED.store(false, Ordering::SeqCst);
    *lock() = Labels::Idle;
}

fn lock() -> std::sync::MutexGuard<'static, Labels> {
    API.lock().unwrap_or_else(|p| p.into_inner())
}
