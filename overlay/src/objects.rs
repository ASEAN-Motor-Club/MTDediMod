//! The props panel's list of spawned objects, for its Edit tab.
//!
//! The panel cannot read an object's id off the actor under the crosshair. A
//! spawned prop is a plain `StaticMeshActor` made by the server, and actor
//! tags are not replicated, so the client sees the mesh and its transform but
//! nothing that names it. `amc-backend` keeps one `WorldObject` row per
//! `/spawn_object` spawn, which IS the id `/transform_object` and
//! `/delete_object` take — so the game reports where the actor it hit stands
//! and the nearest row within [`MATCH_CM`] is the object being pointed at.
//!
//! The list changes whenever anything is spawned, moved, scaled or deleted
//! (all of it goes through the backend), so it is refetched on a short timer
//! while the panel is open rather than once per session like the catalog.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde::Deserialize;

use crate::log;
use crate::props::{Target, Xf};

const API_URL: &str = "https://server.aseanmotorclub.com/api/v1/world_objects/spawned/";
/// How stale the list may get while the panel is open.
const MAX_AGE: Duration = Duration::from_secs(3);
/// How far the actor under the crosshair may stand from a row's stored
/// position and still be that row, in cm. The row holds the actor's origin,
/// which the game reports back unchanged; the slack covers a transform the
/// backend applied but has not stored yet.
const MATCH_CM: f64 = 100.0;

#[derive(Clone, Deserialize)]
struct Row {
    id: u32,
    #[serde(default)]
    alias: String,
    x: f64,
    y: f64,
    z: f64,
    #[serde(default)]
    yaw: f64,
    #[serde(default)]
    pitch: f64,
    #[serde(default)]
    roll: f64,
    #[serde(default = "unit")]
    sx: f64,
    #[serde(default = "unit")]
    sy: f64,
    #[serde(default = "unit")]
    sz: f64,
}

fn unit() -> f64 {
    1.0
}

impl Row {
    /// Distance from `p` (game cm) to this object's origin, squared.
    fn dist2(&self, p: [f64; 3]) -> f64 {
        let dx = self.x - p[0];
        let dy = self.y - p[1];
        let dz = self.z - p[2];
        dx * dx + dy * dy + dz * dz
    }

    fn xf(&self) -> Xf {
        Xf {
            // The panel works in metres; the row and the commands in cm.
            pos: [
                (self.x / 100.0) as f32,
                (self.y / 100.0) as f32,
                (self.z / 100.0) as f32,
            ],
            rot: [self.yaw as f32, self.pitch as f32, self.roll as f32],
            scale: [self.sx as f32, self.sy as f32, self.sz as f32],
        }
    }
}

#[derive(Deserialize, Default)]
struct Body {
    #[serde(default)]
    objects: Vec<Row>,
}

#[derive(Default)]
struct Snapshot {
    objects: Vec<Row>,
    /// `None` before the first successful fetch.
    at: Option<Instant>,
    error: Option<String>,
    loading: bool,
}

/// Set before a fetch thread starts so a slow or dead request cannot spawn one
/// per frame. Mirrors the guard style in `catalog`: the state machine, not a
/// "not loaded" test, is what gates the next attempt.
static BUSY: AtomicBool = AtomicBool::new(false);
static LIST: Mutex<Option<Snapshot>> = Mutex::new(None);

/// Refetch when the list is older than [`MAX_AGE`]. Safe to call every frame.
pub fn ensure_fresh() {
    {
        let mut guard = lock();
        let snap = guard.get_or_insert_with(Snapshot::default);
        if snap.loading {
            return;
        }
        if snap.at.is_some_and(|at| at.elapsed() < MAX_AGE) {
            return;
        }
        snap.loading = true;
    }
    if BUSY.swap(true, Ordering::SeqCst) {
        return;
    }
    std::thread::spawn(|| {
        let result = ureq::get(API_URL)
            .timeout(Duration::from_secs(8))
            .call()
            .map_err(|e| e.to_string())
            .and_then(|r| r.into_string().map_err(|e| e.to_string()))
            .and_then(|body| serde_json::from_str::<Body>(&body).map_err(|e| e.to_string()));
        let mut guard = lock();
        let snap = guard.get_or_insert_with(Snapshot::default);
        snap.loading = false;
        match result {
            Ok(body) => {
                snap.objects = body.objects;
                snap.at = Some(Instant::now());
                snap.error = None;
            }
            Err(e) => {
                // Keep the last good list: a blip must not empty the panel.
                log::warn(&format!("objects: list fetch failed: {e}"));
                snap.error = Some(e);
                snap.at = Some(Instant::now());
            }
        }
        BUSY.store(false, Ordering::SeqCst);
    });
}

/// The spawned object standing where the crosshair's actor does, if any:
/// the id the transform/delete commands take, which block model to draw and
/// the transform as the backend has it.
pub fn target(hit: Option<[f64; 3]>, feet: Option<[f64; 3]>) -> Option<Target> {
    ensure_fresh();
    let hit = hit?;
    let guard = lock();
    let rows = &guard.as_ref()?.objects;
    let (row, _) = rows
        .iter()
        .map(|r| (r, r.dist2(hit)))
        .filter(|(_, d2)| *d2 <= MATCH_CM * MATCH_CM)
        .min_by(|a, b| a.1.total_cmp(&b.1))?;
    // An alias the panel does not model is not ours to edit (an object spawned
    // from a raw asset path, or a game version whose alias list moved on).
    let prop = crate::props::PROPS
        .iter()
        .position(|p| p.alias == row.alias)?;
    let distance_m = feet
        .map(|f| (row.dist2(f).sqrt() / 100.0) as f32)
        .unwrap_or(0.0);
    Some(Target {
        id: row.id,
        prop,
        distance_m,
        xf: row.xf(),
    })
}

fn lock() -> std::sync::MutexGuard<'static, Option<Snapshot>> {
    LIST.lock().unwrap_or_else(|p| p.into_inner())
}
