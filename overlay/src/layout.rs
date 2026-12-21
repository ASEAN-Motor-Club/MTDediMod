//! Where the user dragged each window and where they resized it, saved
//! next to the DLL so the panels come back the same way next session.

use std::collections::BTreeMap;
use std::sync::Mutex;

use crate::log;

const FILE: &str = "mt_overlay_layout.json";
const SIZE_FILE: &str = "mt_overlay_size.json";

static POSITIONS: Mutex<Option<BTreeMap<String, [f32; 2]>>> = Mutex::new(None);
static SIZES: Mutex<Option<BTreeMap<String, [f32; 2]>>> = Mutex::new(None);

fn with_pos<R>(f: impl FnOnce(&mut BTreeMap<String, [f32; 2]>) -> R) -> R {
    let mut guard = POSITIONS.lock().unwrap_or_else(|p| p.into_inner());
    let map = guard.get_or_insert_with(|| {
        std::fs::read_to_string(log::beside_dll(FILE))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    });
    f(map)
}

fn with_size<R>(f: impl FnOnce(&mut BTreeMap<String, [f32; 2]>) -> R) -> R {
    let mut guard = SIZES.lock().unwrap_or_else(|p| p.into_inner());
    let map = guard.get_or_insert_with(|| {
        std::fs::read_to_string(log::beside_dll(SIZE_FILE))
            .ok()
            .and_then(|s| serde_json::from_str(&s).ok())
            .unwrap_or_default()
    });
    f(map)
}

/// Saved top-left of window `key`, in points.
pub fn get(key: &str) -> Option<egui::Pos2> {
    with_pos(|m| m.get(key).map(|p| egui::pos2(p[0], p[1])))
}

/// Saved user-picked size of window `key`, in points; None = content-sized.
pub fn size(key: &str) -> Option<egui::Vec2> {
    with_size(|m| m.get(key).map(|s| egui::vec2(s[0], s[1])))
}

/// Forget every saved position and size: the panels go back to their default
/// spots and content sizes. Only the admin dock has a reset tile.
#[cfg(feature = "admin")]
pub fn reset() {
    let pos = with_pos(|m| {
        m.clear();
        serde_json::to_string_pretty(m).ok()
    });
    if let Some(json) = pos {
        let _ = std::fs::write(log::beside_dll(FILE), json);
    }
    let sizes = with_size(|m| {
        m.clear();
        serde_json::to_string_pretty(m).ok()
    });
    if let Some(json) = sizes {
        let _ = std::fs::write(log::beside_dll(SIZE_FILE), json);
    }
}

/// Record a window position; writes the file only when it actually moved.
pub fn set(key: &str, pos: egui::Pos2) {
    let changed = with_pos(|m| {
        let new = [pos.x.round(), pos.y.round()];
        if m.get(key) == Some(&new) {
            return None;
        }
        m.insert(key.to_owned(), new);
        serde_json::to_string_pretty(m).ok()
    });
    if let Some(json) = changed {
        if let Err(e) = std::fs::write(log::beside_dll(FILE), json) {
            log::warn(&format!("layout save failed: {e}"));
        }
    }
}

/// Record a user-picked window size; writes the file only when it changed.
pub fn set_size(key: &str, size: egui::Vec2) {
    let changed = with_size(|m| {
        let new = [size.x.round(), size.y.round()];
        if m.get(key) == Some(&new) {
            return None;
        }
        m.insert(key.to_owned(), new);
        serde_json::to_string_pretty(m).ok()
    });
    if let Some(json) = changed {
        if let Err(e) = std::fs::write(log::beside_dll(SIZE_FILE), json) {
            log::warn(&format!("layout size save failed: {e}"));
        }
    }
}
