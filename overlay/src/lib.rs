//! mt_overlay — egui panels for MotorTownClientMod.
//!
//! Replaces the UMG widgets (AdminPanel.lua, TeleportWidget.lua,
//! EmoteWidget.lua: StaticConstructObject trees + IsPressed polls) with
//! immediate-mode egui panels drawn on top of the game's swapchain.
//!
//! Split of responsibilities:
//! - Rust (this crate): rendering, input (and *consuming* it — the thing
//!   UE4SS keybinds cannot do), window layout, the teleport list fetch.
//! - Lua (OverlayBridge.lua): everything that touches UObjects. It polls the
//!   bridge pipe from the game thread, pushes state up, applies commands down.
//!
//! Load order: Lua calls `package.loadlib(dll, "*")` → DllMain → init thread
//! → bridge pipe server + DXGI hooks. Nothing here calls into UE directly.

mod bridge;
#[cfg(feature = "admin")]
mod cmdlog;
mod hook;
mod input;
mod layout;
mod log;
mod painter;
#[cfg(feature = "admin")]
mod catalog;
#[cfg(feature = "admin")]
mod report;
mod teleports;
mod theme;
mod ui;

use std::ffi::c_void;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::Instant;

use windows::Win32::Foundation::{BOOL, HMODULE, TRUE};
use windows::Win32::System::SystemServices::DLL_PROCESS_ATTACH;

/// Every panel the dock can open. The admin ones are compiled out of the
/// player build, which keeps only Teleport and Emotes.
pub(crate) const PANELS: usize = 8;
pub(crate) const P_IMPULSE: usize = 0;
pub(crate) const P_RACECAM: usize = 1;
pub(crate) const P_BUILD: usize = 2;
pub(crate) const P_VEHICLES: usize = 3;
pub(crate) const P_PLAYERS: usize = 4;
pub(crate) const P_TELEPORT: usize = 5;
pub(crate) const P_EMOTES: usize = 6;
pub(crate) const P_LOG: usize = 7;

/// The overlay is "on": HUD and dock show, panels are interactive.
pub(crate) static OVERLAY_ON: AtomicBool = AtomicBool::new(false);
/// Per-panel visibility (the dock's toggles).
static OPEN: [AtomicBool; PANELS] = [const { AtomicBool::new(false) }; PANELS];
/// Pinned panels stay drawn (dimmed, inert) after the overlay is closed.
static PINNED: [AtomicBool; PANELS] = [const { AtomicBool::new(false) }; PANELS];

/// Transient "Sent: …" line above the dock, like the mock's toast.
static TOAST: Mutex<Option<(String, Instant)>> = Mutex::new(None);

pub(crate) fn overlay_on() -> bool {
    OVERLAY_ON.load(Ordering::Relaxed)
}

pub(crate) fn panel_open(i: usize) -> bool {
    OPEN.get(i).map(|f| f.load(Ordering::Relaxed)).unwrap_or(false)
}

pub(crate) fn panel_pinned(i: usize) -> bool {
    PINNED
        .get(i)
        .map(|f| f.load(Ordering::Relaxed))
        .unwrap_or(false)
}

/// Any panel showing, in either mode: we draw and Lua shows the cursor.
pub(crate) fn any_open() -> bool {
    if overlay_on() {
        return true;
    }
    (0..PANELS).any(|i| panel_open(i) && panel_pinned(i))
}

pub(crate) fn set_overlay(on: bool) {
    if OVERLAY_ON.swap(on, Ordering::Relaxed) != on {
        log::info(&format!("overlay {}", if on { "shown" } else { "hidden" }));
    }
}

pub(crate) fn toggle_overlay() {
    set_overlay(!overlay_on());
}

pub(crate) fn set_panel(i: usize, open: bool) {
    if let Some(flag) = OPEN.get(i) {
        if flag.swap(open, Ordering::Relaxed) != open {
            log::info(&format!("panel {i} {}", if open { "shown" } else { "hidden" }));
            if open {
                set_overlay(true);
            }
            if open && i == P_TELEPORT {
                teleports::ensure_fetched();
            }
        }
    }
}

pub(crate) fn toggle_panel(i: usize) {
    set_panel(i, !panel_open(i));
}

pub(crate) fn toggle_pinned(i: usize) {
    if let Some(flag) = PINNED.get(i) {
        let now = !flag.load(Ordering::Relaxed);
        flag.store(now, Ordering::Relaxed);
        log::info(&format!("panel {i} pinned {now}"));
    }
}

/// Show a short toast for ~1.6 s, the mock's confirmation line.
pub(crate) fn toast(msg: impl Into<String>) {
    if let Ok(mut t) = TOAST.lock() {
        *t = Some((msg.into(), Instant::now()));
    }
}

/// The toast to draw right now, if it has not expired.
pub(crate) fn current_toast() -> Option<String> {
    let t = TOAST.lock().ok()?;
    let (msg, at) = t.as_ref()?;
    (at.elapsed().as_millis() < 1600).then(|| msg.clone())
}

#[no_mangle]
#[allow(non_snake_case)]
extern "system" fn DllMain(module: HMODULE, reason: u32, _reserved: *mut c_void) -> BOOL {
    if reason == DLL_PROCESS_ATTACH {
        log::init(module);
        // DllMain holds the loader lock: do no real work here. A thread
        // started now runs once the lock is released.
        std::thread::spawn(|| {
            log::info(&format!(
                "mt_overlay {} (build {}) loaded",
                env!("CARGO_PKG_VERSION"),
                env!("MT_OVERLAY_BUILD")
            ));
            // The mock opens these on first run: the two the operator needs to
            // see the game state, plus the log that records what was sent.
            #[cfg(feature = "admin")]
            for i in [P_IMPULSE, P_BUILD, P_VEHICLES, P_PLAYERS, P_LOG] {
                OPEN[i].store(true, Ordering::Relaxed);
            }
            bridge::start();
            if let Err(e) = unsafe { hook::install() } {
                log::error(&format!("hook install failed: {e}"));
            }
        });
    }
    TRUE
}
