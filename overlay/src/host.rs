//! Direct host path: `mt_overlay.dll` → `MotorTownClientMods` (UE4SS C++ mod).
//!
//! The C++ mod loads this DLL, calls `mt_overlay_attach` with its function
//! table, and from then on the overlay can put commands on the game thread
//! without the Lua pipe: `enqueue` from any thread, drained by an engine-tick
//! callback the tick the command arrives.
//!
//! Everything here is `#[repr(C)]` and mirrored by hand from
//! `client-src/mt_client_api.h`. The size asserts below fail the build if the
//! two sides drift, and `mt_overlay_attach` refuses a host whose
//! `api_version` does not match, so a stale DLL can never read our table.
//!
//! Every command goes through `enqueue`; kinds without a C++ body are dispatched
//! back to Lua on the same tick. State (settings, identity, the aim sample, the
//! RaceCam status, the teleport list and Lua events) comes from `read_state`,
//! so the pipe now carries nothing but its own fallback path.

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Mutex, OnceLock};

use crate::bridge::Command;
use crate::log;

pub const MT_API_VERSION: u32 = 2;

// mt_cmd_kind (client-src/mt_client_api.h)
pub const MT_CMD_TELEPORT: u32 = 1;
pub const MT_CMD_EMOTE: u32 = 2;
#[cfg(feature = "admin")]
pub const MT_CMD_CHAT: u32 = 3;
// Aimed actions and RaceCam triggers: executed by Lua from the host tick.
#[cfg(feature = "admin")]
pub const MT_CMD_IMPULSE_AIMED: u32 = 4;
#[cfg(feature = "admin")]
pub const MT_CMD_DESPAWN_AIMED: u32 = 5;
#[cfg(feature = "admin")]
pub const MT_CMD_DOOR_AIMED: u32 = 6;
#[cfg(feature = "admin")]
pub const MT_CMD_ENGINE_AIMED: u32 = 7;
// Settings: handled by the C++ tick.
#[cfg(feature = "admin")]
pub const MT_CMD_SET_IMPULSE_MODE: u32 = 8;
#[cfg(feature = "admin")]
pub const MT_CMD_SET_IMPULSE_STRENGTH: u32 = 9;
#[cfg(feature = "admin")]
pub const MT_CMD_SET_SPEED_KMH: u32 = 10;
#[cfg(feature = "admin")]
pub const MT_CMD_SET_DIRECTION: u32 = 11;
#[cfg(feature = "admin")]
pub const MT_CMD_SET_ORIGIN: u32 = 12;
#[cfg(feature = "admin")]
pub const MT_CMD_SET_RIGHT_CLICK: u32 = 13;
#[cfg(feature = "admin")]
pub const MT_CMD_LUA_EVENT: u32 = 14;

// set_flags bits
pub const MT_WANT_VISIBLE: u32 = 1;
pub const MT_WANT_AIM: u32 = 2;

const MT_CMD_TEXT: usize = 256;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MtCmd {
    pub kind: u32,
    pub num: f64,
    /// UTF-8, NUL-terminated, at most 255 bytes of payload.
    pub text: [u8; MT_CMD_TEXT],
    /// Set by the host; used only for log correlation.
    pub seq: u32,
}

/// Mirror of `mt_state`. Field order and types must match the C header — the
/// size assert below is the tripwire.
#[repr(C)]
#[derive(Clone, Copy)]
pub struct MtState {
    pub seq: u32,
    pub impulse_mode: [u8; 32],
    pub direction: [u8; 32],
    pub origin: [u8; 32],
    pub right_click: [u8; 32],
    pub impulse_strength: f64,
    pub speed_kmh: f64,
    pub aimed_mass_kg: f64,
    pub has_aimed_mass: u8,
    pub aimed_class: [u8; 128],
    pub aimed_distance_m: f64,
    pub has_aimed_distance: u8,
    pub self_name: [u8; 64],
    pub self_guid: [u8; 40],
    pub api_url: [u8; 256],
    pub racecam_armed: u8,
    pub racecam_status: [u8; 192],
    pub teleport_points: [u8; 1024],
    pub events: [u8; 512],
    pub events_seq: u32,
}

impl Default for MtState {
    fn default() -> Self {
        // Safe: all fields are integers/fixed arrays, zero is a valid value.
        unsafe { std::mem::zeroed() }
    }
}

#[repr(C)]
#[derive(Clone, Copy)]
pub struct MtHostApi {
    pub api_version: u32,
    pub state_size: u32,
    pub cmd_size: u32,
    pub reserved: u32,
    pub enqueue: Option<unsafe extern "C" fn(*const MtCmd) -> i32>,
    pub read_state: Option<unsafe extern "C" fn(*mut MtState)>,
    pub set_flags: Option<unsafe extern "C" fn(u32)>,
}

// A host whose table has a different layout would corrupt memory silently;
// these fail the build instead. Keep the numbers in sync with the static
// asserts in client-src/mt_client_api.h.
const _: () = assert!(std::mem::size_of::<MtCmd>() == 280);
const _: () = assert!(std::mem::size_of::<MtState>() == 2400);
const _: () = assert!(std::mem::size_of::<MtHostApi>() == 40);

static HOST: OnceLock<MtHostApi> = OnceLock::new();

fn copy_text(dst: &mut [u8; MT_CMD_TEXT], src: &str) {
    let mut len = src.len().min(MT_CMD_TEXT - 1);
    // Never split a UTF-8 sequence: the C++ side hands this straight to FString.
    while len > 0 && !src.is_char_boundary(len) {
        len -= 1;
    }
    dst[..len].copy_from_slice(&src.as_bytes()[..len]);
    dst[len] = 0;
}

/// Wire form of every command. Admin builds route all of them through the
/// host; a player build has only teleport and emote, so the catch-all arm is
/// unreachable there rather than here.
#[allow(unreachable_patterns)]
fn to_wire(cmd: &Command) -> Option<MtCmd> {
    let mut wire = MtCmd { kind: 0, num: 0.0, text: [0; MT_CMD_TEXT], seq: 0 };
    match cmd {
        Command::Teleport(point) => {
            wire.kind = MT_CMD_TELEPORT;
            copy_text(&mut wire.text, point);
        }
        Command::Emote(emote) => {
            wire.kind = MT_CMD_EMOTE;
            copy_text(&mut wire.text, emote);
        }
        #[cfg(feature = "admin")]
        Command::Chat(line) => {
            wire.kind = MT_CMD_CHAT;
            copy_text(&mut wire.text, line);
        }
        #[cfg(feature = "admin")]
        Command::SetImpulseMode(value) => {
            wire.kind = MT_CMD_SET_IMPULSE_MODE;
            copy_text(&mut wire.text, value);
        }
        #[cfg(feature = "admin")]
        Command::SetImpulseStrength(value) => {
            wire.kind = MT_CMD_SET_IMPULSE_STRENGTH;
            wire.num = *value;
        }
        #[cfg(feature = "admin")]
        Command::SetSpeedKmh(value) => {
            wire.kind = MT_CMD_SET_SPEED_KMH;
            wire.num = *value;
        }
        #[cfg(feature = "admin")]
        Command::SetDirection(value) => {
            wire.kind = MT_CMD_SET_DIRECTION;
            copy_text(&mut wire.text, value);
        }
        #[cfg(feature = "admin")]
        Command::SetOrigin(value) => {
            wire.kind = MT_CMD_SET_ORIGIN;
            copy_text(&mut wire.text, value);
        }
        #[cfg(feature = "admin")]
        Command::SetRightClick(value) => {
            wire.kind = MT_CMD_SET_RIGHT_CLICK;
            copy_text(&mut wire.text, value);
        }
        #[cfg(feature = "admin")]
        Command::Trigger(name) => match name.as_str() {
            "impulse" => wire.kind = MT_CMD_IMPULSE_AIMED,
            "despawn" => wire.kind = MT_CMD_DESPAWN_AIMED,
            "door" => wire.kind = MT_CMD_DOOR_AIMED,
            "engine" => wire.kind = MT_CMD_ENGINE_AIMED,
            // RaceCam opens/closes by name and runs Lua-side.
            other => {
                wire.kind = MT_CMD_LUA_EVENT;
                copy_text(&mut wire.text, other);
            }
        },
        _ => return None,
    }
    Some(wire)
}

/// NUL-terminated UTF-8 out of a fixed field.
pub fn text(buf: &[u8]) -> String {
    let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    String::from_utf8_lossy(&buf[..end]).into_owned()
}

static LAST_EVENT_SEQ: AtomicU32 = AtomicU32::new(0);
static LAST_POINTS: Mutex<Option<Vec<String>>> = Mutex::new(None);

/// Consume the snapshot's push channels: the teleport point list and Lua→overlay
/// events. These are the last things the pipe reply carried, so this is what
/// makes deleting the pipe a deletion rather than a redesign.
///
/// Called once per frame, before the draw decision: events have to fire while
/// the overlay is closed (a console `toggle` is exactly that case).
pub fn pump() {
    let Some(state) = read_state() else { return };

    if state.teleport_points[0] != 0 {
        let joined = text(&state.teleport_points);
        let names: Vec<String> = joined
            .split('\n')
            .filter(|name| !name.is_empty())
            .map(str::to_owned)
            .collect();
        let changed = {
            let mut last = match LAST_POINTS.lock() {
                Ok(guard) => guard,
                Err(poisoned) => poisoned.into_inner(),
            };
            if last.as_deref() == Some(names.as_slice()) {
                false
            } else {
                *last = Some(names.clone());
                true
            }
        };
        if changed && !names.is_empty() {
            log::info(&format!("host: teleport fallback list, {} names", names.len()));
            crate::teleports::set_fallback(names);
        }
    }

    let produced = state.events_seq;
    let seen = LAST_EVENT_SEQ.load(Ordering::Relaxed);
    if produced > seen {
        let buffer = text(&state.events);
        for line in buffer.split('\n') {
            let mut fields = line.splitn(3, '\t');
            let Some(seq) = fields.next().and_then(|s| s.parse::<u32>().ok()) else { continue };
            if seq <= seen {
                continue;
            }
            let kind = fields.next().unwrap_or_default();
            let payload = fields.next().unwrap_or_default();
            match kind {
                #[cfg(feature = "admin")]
                "toggle" => crate::toggle(&crate::ADMIN_OPEN, "admin panel"),
                "toggle_teleport" => crate::toggle(&crate::TELEPORT_OPEN, "teleport menu"),
                // The URL carries #token=: never log it.
                "open_url" => crate::bridge::open_url(payload),
                other => log::warn(&format!("host: unknown event {other}")),
            }
        }
        LAST_EVENT_SEQ.store(produced, Ordering::Relaxed);
    }
}

/// True once the C++ mod has handed us its table.
/// Kept for the phase-3 send funnel, which routes per command kind.
#[allow(dead_code)]
pub fn attached() -> bool {
    HOST.get().is_some()
}

/// Queue a command on the game thread. Returns false when the host is absent
/// or the command is not ported yet — the caller then falls back to the pipe.
pub fn enqueue_command(cmd: &Command) -> bool {
    let Some(host) = HOST.get() else { return false };
    let Some(wire) = to_wire(cmd) else { return false };
    let Some(enqueue) = host.enqueue else { return false };

    let rc = unsafe { enqueue(&wire) };
    if rc == 0 {
        log::verbose(&format!("host: queued kind {} via {enqueue:p}", wire.kind));
        true
    } else {
        log::warn(&format!("host: enqueue rejected (rc={rc}), falling back to the pipe"));
        false
    }
}

/// Push the MT_WANT_* bits the C++ tick applies (cursor now, aim trace in 2b).
pub fn set_flags(flags: u32) {
    let Some(host) = HOST.get() else { return };
    let Some(set) = host.set_flags else { return };
    unsafe { set(flags) };
    log::verbose(&format!("host: set_flags 0x{flags:x}"));
}

/// Read the whole snapshot the C++ side last published.
#[allow(dead_code)] // phase 2 consumes it; the attach path already proves it links
pub fn read_state() -> Option<MtState> {
    let host = HOST.get()?;
    let reader = host.read_state?;
    let mut out = MtState::default();
    unsafe { reader(&mut out) };
    Some(out)
}

/// Called by the C++ mod once it has loaded this DLL.
///
/// # Safety
/// `host` must point to a live `MtHostApi` whose function pointers stay valid
/// for the lifetime of the process (the C++ mod keeps them in static storage).
#[no_mangle]
pub extern "C" fn mt_overlay_attach(host: *const MtHostApi) -> u32 {
    if host.is_null() {
        log::error("host: mt_overlay_attach called with a null table");
        // Refusal is 0, never a version: the caller sets its "attached" flag from
        // this value, and a version return on failure marks a half-attached host
        // as healthy.
        return 0;
    }
    let api = unsafe { *host };
    log::info(&format!(
        "host: attach request api_version={} state_size={} cmd_size={}",
        api.api_version, api.state_size, api.cmd_size
    ));

    if api.api_version != MT_API_VERSION {
        log::error(&format!(
            "host: API mismatch (host {} != overlay {}), keeping the Lua pipe",
            api.api_version, MT_API_VERSION
        ));
        return 0;
    }
    if api.state_size as usize != std::mem::size_of::<MtState>()
        || api.cmd_size as usize != std::mem::size_of::<MtCmd>()
    {
        log::error(&format!(
            "host: struct size mismatch (state {} vs {}, cmd {} vs {})",
            api.state_size,
            std::mem::size_of::<MtState>(),
            api.cmd_size,
            std::mem::size_of::<MtCmd>()
        ));
        return 0;
    }

    if HOST.set(api).is_err() {
        log::warn("host: already attached, keeping the first table");
        return MT_API_VERSION; // idempotent re-attach is a success
    }

    log::info("host: attached — teleport/emote/chat now go straight to the game thread");
    // The host may have loaded us after a panel was already open.
    crate::push_flags();
    MT_API_VERSION
}
