//! Lua <-> overlay bridge over two named pipes, one line of JSON each way.
//!
//! Lua cannot call into this DLL (UE4SS does not export the Lua C API), but
//! its `io.open` can open a named pipe like a file. So Lua drives the
//! exchange from the game thread on a timer:
//!
//!   Lua  → `\\.\pipe\mt_overlay_up`   : `{"state":{..}|null,"events":[..]}\n`
//!   Rust → `\\.\pipe\mt_overlay_down` : `{"visible":bool,"commands":[..]}\n`
//!
//! Every request gets exactly one immediate reply, so Lua's blocking read
//! returns at once. If this thread dies its handles close and Lua's read sees
//! EOF instead of hanging the game thread.

use std::fs::File;
use std::io::{BufRead, BufReader, Write};
use std::os::windows::io::FromRawHandle;

use std::sync::Mutex;

use serde::{Deserialize, Serialize};
use windows_sys::Win32::Foundation::{
    CloseHandle, GetLastError, ERROR_PIPE_CONNECTED, HANDLE, INVALID_HANDLE_VALUE,
};
use windows_sys::Win32::Storage::FileSystem::{PIPE_ACCESS_INBOUND, PIPE_ACCESS_OUTBOUND};
use windows_sys::Win32::System::Pipes::{
    ConnectNamedPipe, CreateNamedPipeW, PIPE_READMODE_BYTE, PIPE_TYPE_BYTE, PIPE_WAIT,
};

use crate::log;

const PIPE_UP: &str = r"\\.\pipe\mt_overlay_up";
const PIPE_DOWN: &str = r"\\.\pipe\mt_overlay_down";

/// Admin-only RaceCam snapshot. Never sent by player builds or by an older
/// Lua mod, which is why GameState's field defaults to `None`. Gated with the
/// feature so `--no-default-features` compiles with zero dead-code warnings.
#[cfg(feature = "admin")]
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct RaceCamStatus {
    pub armed: bool,
    pub plan_id: String,
    pub current_event: Option<String>,
    pub port: u16,
}

/// Lua sends plain strings for the existing toggles, and a small object for
/// URL launches. `#[serde(untagged)]` keeps both shapes in one array; the
/// object variant defaults its fields so an unknown/malformed event cannot
/// break the whole bridge request.
#[derive(Deserialize)]
#[serde(untagged)]
enum Event {
    Named(String),
    Detail {
        #[serde(default)]
        kind: String,
        #[serde(default)]
        url: String,
    },
}

// `ShellExecuteW` lives in shell32, which is not behind a feature of any
// Win32 crate currently in Cargo.toml. Declaring it here keeps the launcher
// self-contained and avoids an extra dependency feature just for one call.
#[link(name = "shell32")]
extern "system" {
    fn ShellExecuteW(
        hwnd: HANDLE,
        operation: *const u16,
        file: *const u16,
        parameters: *const u16,
        directory: *const u16,
        show_cmd: i32,
    ) -> HANDLE;
}

/// Open a loopback URL in the default Windows browser. The URL carries a
/// `#token=` fragment: it must never be written to the log, and must never
/// escape to a remote host. `ShellExecuteW` is used deliberately — no
/// `cmd /c start`, so no shell parsing of an attacker-influenced string.
pub(crate) fn open_url(url: &str) {
    if !url.starts_with("http://127.0.0.1:") || url.contains('\0') {
        log::warn("bridge: refused open_url (not a loopback URL)");
        return;
    }
    let file: Vec<u16> = url.encode_utf16().chain(Some(0)).collect();
    let open: Vec<u16> = "open".encode_utf16().chain(Some(0)).collect();
    // 1 == SW_SHOWNORMAL. > 32 means the shell accepted the request.
    let result = unsafe {
        ShellExecuteW(
            std::ptr::null_mut(),
            open.as_ptr(),
            file.as_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            1,
        )
    };
    if result as isize <= 32 {
        log::warn("bridge: ShellExecuteW failed for open_url");
    }
}

/// A point in game world coordinates (cm), as Lua sends one: `{X, Y, Z}`.
#[cfg(feature = "admin")]
#[derive(Debug, Clone, Copy, Default, Deserialize)]
pub struct Point {
    #[serde(rename = "X")]
    pub x: f64,
    #[serde(rename = "Y")]
    pub y: f64,
    #[serde(rename = "Z")]
    pub z: f64,
}

#[cfg(feature = "admin")]
impl Point {
    /// The same point as the panel's three numbers.
    pub fn cm(self) -> [f32; 3] {
        [self.x as f32, self.y as f32, self.z as f32]
    }
}

/// One poll's worth of state from Lua.
///
/// Lua does not send the whole snapshot every poll: the aim trace runs every
/// ~500 ms, the identity (`self_*`, `api_url`) every few seconds, and RaceCam
/// only when the mod is loaded. Every field is therefore optional and a poll
/// that leaves a key out means "unchanged" — assigning the payload wholesale
/// would reset the rest to defaults and make the HUD, the aimed-actor meter
/// and the player picker flicker as the slow keys come round.
#[derive(Debug, Default, Deserialize)]
pub struct StatePatch {
    #[cfg(feature = "admin")]
    pub impulse_mode: Option<String>,
    #[cfg(feature = "admin")]
    pub impulse_strength: Option<f64>,
    #[cfg(feature = "admin")]
    pub speed_kmh: Option<f64>,
    #[cfg(feature = "admin")]
    pub direction: Option<String>,
    #[cfg(feature = "admin")]
    pub origin: Option<String>,
    #[cfg(feature = "admin")]
    pub right_click: Option<String>,
    /// `Some(None)` when Lua sent null, `None` when it skipped the trace.
    #[cfg(feature = "admin")]
    pub aimed_mass_kg: Option<Option<f64>>,
    #[cfg(feature = "admin")]
    pub aimed_class: Option<String>,
    #[cfg(feature = "admin")]
    pub aimed_distance_m: Option<Option<f64>>,
    /// `Some(None)` when Lua traced and found nothing; `None` when it skipped.
    #[cfg(feature = "admin")]
    pub aim: Option<Option<Point>>,
    #[cfg(feature = "admin")]
    pub feet: Option<Option<Point>>,
    #[cfg(feature = "admin")]
    pub hit_actor: Option<Option<Point>>,
    #[cfg(feature = "admin")]
    pub racecam: Option<Option<RaceCamStatus>>,
    #[cfg(feature = "admin")]
    pub api_url: Option<String>,
    #[cfg(feature = "admin")]
    pub self_guid: Option<String>,
    pub self_name: Option<String>,
}

impl GameState {
    /// Fold a poll into the snapshot, keeping whatever the poll did not carry.
    ///
    /// `pending` are the commands Lua has not picked up yet. A reply that
    /// arrives in the same poll as a fresh command still carries the value
    /// from *before* that command ran, so merging it verbatim makes the panel
    /// snap back to the old setting for a poll (~50 ms) and then forward
    /// again — a visible flicker on every mode/strength/direction change. A
    /// field whose command is still queued is left alone; the next poll, after
    /// Lua has applied it, carries the authoritative value.
    pub fn merge(&mut self, patch: StatePatch, pending: &[Command]) {
        #[cfg(feature = "admin")]
        {
            macro_rules! take {
                ($field:ident) => {
                    if let Some(v) = patch.$field {
                        self.$field = v;
                    }
                };
            }
            macro_rules! take_unless_queued {
                ($field:ident, $variant:pat) => {
                    if !pending.iter().any(|c| matches!(c, $variant)) {
                        take!($field);
                    }
                };
            }
            take_unless_queued!(impulse_mode, Command::SetImpulseMode(_));
            take_unless_queued!(impulse_strength, Command::SetImpulseStrength(_));
            take_unless_queued!(speed_kmh, Command::SetSpeedKmh(_));
            take_unless_queued!(direction, Command::SetDirection(_));
            take_unless_queued!(origin, Command::SetOrigin(_));
            take_unless_queued!(right_click, Command::SetRightClick(_));
            take!(aimed_mass_kg);
            take!(racecam);
            take!(api_url);
            take!(self_guid);
            take!(aimed_distance_m);
            take!(aim);
            take!(feet);
            take!(hit_actor);
            if let Some(class) = patch.aimed_class {
                self.aimed_class = class.clone();
                if class.is_empty() {
                    // Nothing aimed: drop the stale distance with the class,
                    // so the meter cannot show " · 18 m" on its own.
                    self.aimed_distance_m = None;
                }
            }
        }
        if let Some(name) = patch.self_name {
            self.self_name = name;
        }
    }
}

/// Snapshot of the Lua-side settings, pushed up on every poll.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct GameState {
    #[cfg(feature = "admin")]
    pub impulse_mode: String,
    #[cfg(feature = "admin")]
    pub impulse_strength: f64,
    #[cfg(feature = "admin")]
    pub speed_kmh: f64,
    #[cfg(feature = "admin")]
    pub direction: String,
    #[cfg(feature = "admin")]
    pub origin: String,
    #[cfg(feature = "admin")]
    pub right_click: String,
    /// `None` when Lua skipped the aim trace this poll (it traces every ~500 ms).
    #[cfg(feature = "admin")]
    pub aimed_mass_kg: Option<f64>,
    /// `None` on player builds, when RaceCam is not loaded, or when an older
    /// Lua mod predates the field.
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub racecam: Option<RaceCamStatus>,
    /// The instance's own mod API base (`modApiUrl`): the report window reads
    /// the live player list from it. Empty on an older Lua mod.
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub api_url: String,
    /// The local character's guid, so the report window can default to "me".
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub self_guid: String,
    /// Name of the local character (moderation commands need it for
    /// `/tpto <who> <me>`; the HUD shows it in both builds).
    #[serde(default)]
    pub self_name: String,
    /// Aimed actor's class name and distance, for the Impulse panel's meter.
    /// Empty/None when the last aim trace found nothing.
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub aimed_class: String,
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub aimed_distance_m: Option<f64>,
    /// Where the crosshair's line trace hit, in game world cm. `None` when the
    /// trace found nothing or Lua skipped this poll (it traces every ~500 ms).
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub aim: Option<Point>,
    /// Where the player stands, in game world cm, already dropped to ground
    /// level — "spawn at my feet" sends this point unchanged.
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub feet: Option<Point>,
    /// Where the actor under the crosshair stands, in game world cm. The props
    /// panel matches it against the backend's spawned-object list for the id.
    #[cfg(feature = "admin")]
    #[serde(default)]
    pub hit_actor: Option<Point>,
}

/// One change for Lua to apply through the Shortcuts API.
#[derive(Debug, Clone, Serialize)]
#[serde(tag = "op", content = "value", rename_all = "snake_case")]
pub enum Command {
    #[cfg(feature = "admin")]
    SetImpulseMode(String),
    #[cfg(feature = "admin")]
    SetImpulseStrength(f64),
    #[cfg(feature = "admin")]
    SetSpeedKmh(f64),
    #[cfg(feature = "admin")]
    SetDirection(String),
    #[cfg(feature = "admin")]
    SetOrigin(String),
    #[cfg(feature = "admin")]
    SetRightClick(String),
    /// "despawn" | "impulse" | "door" | "engine" — runs on the aimed actor.
    /// Admin overlay also sends "racecam_open", "racecam_load_event" and
    /// "racecam_stop" through this same string channel.
    #[cfg(feature = "admin")]
    Trigger(String),
    /// Teleport point name; Lua sends `/tp <name>` through chat.
    Teleport(String),
    /// Chat emote command, e.g. "/Wave".
    Emote(String),
    /// Any in-game chat line — backend admin commands (`/spawn_assets`, …).
    /// Their reply lands in game chat, which this overlay cannot render.
    #[cfg(feature = "admin")]
    Chat(String),
}

#[derive(Deserialize)]
struct Request {
    state: Option<StatePatch>,
    #[serde(default)]
    events: Vec<Event>,
    /// TeleportManager's point names, sent once per connection.
    teleport_points: Option<Vec<String>>,
}

#[derive(Serialize)]
struct Response {
    visible: bool,
    commands: Vec<Command>,
    /// Admin only: sorted `.json` filenames currently in the RaceCam inbox.
    /// `None` on player builds and on polls that did not rescan (the directory
    /// is only read once every ~2 s so pipe traffic stays tiny).
    #[cfg(feature = "admin")]
    #[serde(skip_serializing_if = "Option::is_none")]
    inbox_files: Option<Vec<String>>,
}

/// Admin only: list the `.json` files an operator dropped into the RaceCam
/// inbox. Runs on this background bridge thread (never the game thread), uses
/// plain `std::fs::read_dir` (no `cmd.exe` / console flash), and never panics
/// when the folder is missing. Names must match ASCII `[A-Za-z0-9._-]+\.json`
/// so a `GET /api/inbox_file` can never be pointed outside the inbox.
#[cfg(feature = "admin")]
fn valid_inbox_json_name(name: &str) -> bool {
    let stem_len = name.len().saturating_sub(".json".len());
    stem_len > 0
        && name.ends_with(".json")
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'_' || b == b'-')
}

#[cfg(feature = "admin")]
fn inbox_dir() -> std::path::PathBuf {
    const REL: &str = "ue4ss/Mods/MotorTownClientMod/racecam/inbox";

    // The DLL lives next to the game .exe, so current_exe()'s directory is the
    // game's Binaries/Win64. Fall back to the same path relative to the cwd
    // (e.g. a dev harness) when the exe path cannot be resolved or has no
    // inbox yet.
    let mut dir = std::env::current_exe()
        .ok()
        .and_then(|exe| exe.parent().map(|parent| parent.join(REL)))
        .unwrap_or_else(|| std::path::PathBuf::from(REL));
    if !dir.is_dir() {
        dir = std::path::PathBuf::from(REL);
    }
    dir
}

/// Inbox scan, moved off the reply path.
///
/// Lua's pipe read blocks on the game thread until the reply arrives, so a
/// `read_dir` performed while building that reply stalls a frame whenever the
/// disk is slow, antivirus is watching the folder, or the inbox is big. A
/// background thread stats the directory every 2 s and only reads it when the
/// mtime moved; the reply path just takes the cached list (and only when it
/// changed since the last poll, so the poll cadence does not flood the pipe).
#[cfg(feature = "admin")]
mod inbox {
    use std::sync::Mutex;
    use std::time::SystemTime;

    #[derive(Default)]
    struct Cache {
        files: Option<Vec<String>>,
        fresh: bool,
        dir_mtime: Option<SystemTime>,
    }

    static CACHE: Mutex<Cache> = Mutex::new(Cache {
        files: None,
        fresh: false,
        dir_mtime: None,
    });

    /// Mark the cached list for re-sending on the next reply. Called when a new
    /// Lua state connects: `fresh` is cleared once one reply carried the list, so
    /// after a hot reload the new state would otherwise wait for a file change
    /// before RaceCam's "Dropped Files" panel had anything to show.
    pub fn mark_fresh() {
        let mut cache = match CACHE.lock() {
            Ok(c) => c,
            Err(poisoned) => poisoned.into_inner(),
        };
        if cache.files.is_some() {
            cache.fresh = true;
        }
    }

    /// The list to put on this reply, or `None` when nothing changed.
    pub fn snapshot() -> Option<Vec<String>> {
        let mut cache = match CACHE.lock() {
            Ok(c) => c,
            Err(poisoned) => poisoned.into_inner(),
        };
        if !cache.fresh {
            return None;
        }
        cache.fresh = false;
        cache.files.clone()
    }

    fn read_names(dir: &std::path::Path) -> Vec<String> {
        let mut names = Vec::new();
        if let Ok(entries) = std::fs::read_dir(dir) {
            for entry in entries.flatten() {
                let os_name = entry.file_name();
                let name = os_name.to_string_lossy();
                if super::valid_inbox_json_name(&name) {
                    names.push(name.into_owned());
                }
            }
        }
        names.sort();
        names.dedup();
        names.truncate(100);
        names
    }

    /// One poll: a `stat` of the folder, a `read_dir` only when it changed.
    fn tick() {
        let dir = super::inbox_dir();
        let mtime = std::fs::metadata(&dir).and_then(|m| m.modified()).ok();

        let mut cache = match CACHE.lock() {
            Ok(c) => c,
            Err(poisoned) => poisoned.into_inner(),
        };
        // First tick (mtime unknown / None) always reads; a vanished folder
        // clears the list the same way.
        if cache.dir_mtime == mtime && cache.files.is_some() {
            return;
        }
        cache.dir_mtime = mtime;
        let names = read_names(&dir);
        if cache.files.as_deref() != Some(names.as_slice()) {
            cache.files = Some(names);
            cache.fresh = true;
        } else if cache.files.is_none() {
            cache.files = Some(names);
            cache.fresh = true;
        }
    }

    pub fn start() {
        std::thread::spawn(|| loop {
            tick();
            std::thread::sleep(std::time::Duration::from_secs(2));
        });
    }
}


#[derive(Default)]
pub struct Shared {
    pub state: GameState,
    pub connected: bool,
    pending: Vec<Command>,
}


/// Read a NUL-terminated UTF-8 field out of an `mt_state` mirror.
#[cfg(feature = "admin")]
fn fixed_str(buf: &[u8]) -> String {
    let end = buf.iter().position(|&b| b == 0).unwrap_or(buf.len());
    String::from_utf8_lossy(&buf[..end]).into_owned()
}

/// One snapshot for the UI: the piped state, with the host's settings written
/// over it when the C++ host owns them (phase 2).
///
/// The six impulse settings live in the host, so reading them back from a pipe
/// reply is what used to make a mode switch snap back: a reply can predate the
/// click that changed the value, and the stale copy then overwrote the panel's
/// optimistic paint for one poll.
pub fn snapshot() -> (GameState, bool) {
    let (mut state, connected) = match SHARED.lock() {
        Ok(shared) => (shared.state.clone(), shared.connected),
        Err(poisoned) => {
            let shared = poisoned.into_inner();
            (shared.state.clone(), shared.connected)
        }
    };

    #[cfg(feature = "admin")]
    if let Some(host) = crate::host::read_state() {
        // An unseeded host is all zeroes; leave the piped values alone until
        // Lua has pushed the persisted settings, or the panel would show an
        // empty mode and a 0 strength on the first frames.
        if host.impulse_mode[0] != 0 {
            state.impulse_mode = fixed_str(&host.impulse_mode);
            state.direction = fixed_str(&host.direction);
            state.origin = fixed_str(&host.origin);
            state.right_click = fixed_str(&host.right_click);
            state.impulse_strength = host.impulse_strength;
            state.speed_kmh = host.speed_kmh;
        }
        if host.api_url[0] != 0 {
            state.api_url = fixed_str(&host.api_url);
        }
        // Aim sample: `has_aimed_distance` is the "a sample exists" marker, and a
        // negative distance means the trace hit nothing — clear, do not freeze.
        // Identity: the host reads it on the game thread now, so the report
        // window no longer waits for the 10th poll's identity round trip.
        if host.racecam_status[0] != 0 {
            // Same JSON Lua used to put in the reply; parsed here so the panel
            // does not care where it came from.
            if let Ok(status) = serde_json::from_str(&crate::host::text(&host.racecam_status)) {
                state.racecam = Some(status);
            }
        }
        if host.self_name[0] != 0 {
            state.self_name = fixed_str(&host.self_name);
        }
        if host.self_guid[0] != 0 {
            state.self_guid = fixed_str(&host.self_guid);
        }
        if host.has_aimed_distance != 0 {
            if host.aimed_distance_m < 0.0 {
                state.aimed_class.clear();
                state.aimed_distance_m = None;
                state.aimed_mass_kg = None;
            } else {
                state.aimed_class = fixed_str(&host.aimed_class);
                state.aimed_distance_m = Some(host.aimed_distance_m);
                state.aimed_mass_kg = if host.has_aimed_mass != 0 {
                    Some(host.aimed_mass_kg)
                } else {
                    None
                };
            }
        }
    }

    (state, connected)
}


pub static SHARED: Mutex<Shared> = Mutex::new(Shared {
    state: GameState {
        #[cfg(feature = "admin")]
        impulse_mode: String::new(),
        #[cfg(feature = "admin")]
        impulse_strength: 0.0,
        #[cfg(feature = "admin")]
        speed_kmh: 0.0,
        #[cfg(feature = "admin")]
        direction: String::new(),
        #[cfg(feature = "admin")]
        origin: String::new(),
        #[cfg(feature = "admin")]
        right_click: String::new(),
        #[cfg(feature = "admin")]
        aimed_mass_kg: None,
        #[cfg(feature = "admin")]
        racecam: None,
        #[cfg(feature = "admin")]
        api_url: String::new(),
        #[cfg(feature = "admin")]
        self_guid: String::new(),
        self_name: String::new(),
        #[cfg(feature = "admin")]
        aimed_class: String::new(),
        #[cfg(feature = "admin")]
        aimed_distance_m: None,
        #[cfg(feature = "admin")]
        aim: None,
        #[cfg(feature = "admin")]
        feet: None,
        #[cfg(feature = "admin")]
        hit_actor: None,
    },
    connected: false,
    pending: Vec::new(),
});

/// Queue a command for the next Lua poll, or hand it to the C++ host when the
/// direct path is attached and the command is already ported.
///
/// Phase 1 ports teleport, emote and chat; everything else still goes down the
/// pipe. `host::enqueue_command` returns false for both "not attached" and "not
/// ported", which is exactly the fallback condition.
pub fn send(cmd: Command) {
    if crate::host::enqueue_command(&cmd) {
        return;
    }
    if let Ok(mut s) = SHARED.lock() {
        s.pending.push(cmd);
    }
}

pub fn start() {
    #[cfg(feature = "admin")]
    inbox::start();
    std::thread::spawn(|| loop {
        if let Err(e) = serve_one_client() {
            log::warn(&format!("bridge: {e}"));
        }
        if let Ok(mut s) = SHARED.lock() {
            s.connected = false;
        }
        // Lua reconnects after a mod hot-reload; be ready for it.
        std::thread::sleep(std::time::Duration::from_millis(500));
    });
}

fn create_pipe(name: &str, access: u32) -> std::io::Result<HANDLE> {
    let wide: Vec<u16> = name.encode_utf16().chain(Some(0)).collect();
    let h = unsafe {
        CreateNamedPipeW(
            wide.as_ptr(),
            access,
            PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
            1,
            64 * 1024,
            64 * 1024,
            0,
            std::ptr::null(),
        )
    };
    if h == INVALID_HANDLE_VALUE {
        return Err(std::io::Error::last_os_error());
    }
    Ok(h)
}

fn connect(h: HANDLE) -> std::io::Result<()> {
    let ok = unsafe { ConnectNamedPipe(h, std::ptr::null_mut()) };
    // The client opening before we call Connect is success, not an error.
    if ok == 0 && unsafe { GetLastError() } != ERROR_PIPE_CONNECTED {
        let err = std::io::Error::last_os_error();
        unsafe { CloseHandle(h) };
        return Err(err);
    }
    Ok(())
}

fn serve_one_client() -> std::io::Result<()> {
    // Create both ends before waiting on either, so Lua can open them in order.
    let up = create_pipe(PIPE_UP, PIPE_ACCESS_INBOUND)?;
    let down = match create_pipe(PIPE_DOWN, PIPE_ACCESS_OUTBOUND) {
        Ok(h) => h,
        Err(e) => {
            unsafe { CloseHandle(up) };
            return Err(e);
        }
    };
    connect(up)?;
    connect(down)?;
    // A (re)connected Lua state needs the current list, not the next delta.
    #[cfg(feature = "admin")]
    inbox::mark_fresh();
    // From here the Files own the handles and close them on drop.
    let mut reader = BufReader::new(unsafe { File::from_raw_handle(up as _) });
    let mut writer = unsafe { File::from_raw_handle(down as _) };
    log::info("bridge: Lua connected");
    if let Ok(mut s) = SHARED.lock() {
        s.connected = true;
    }

    let mut line = String::new();
    loop {
        line.clear();
        if reader.read_line(&mut line)? == 0 {
            log::info("bridge: Lua disconnected");
            return Ok(());
        }

        let commands = match serde_json::from_str::<Request>(line.trim()) {
            Ok(req) => {
                for ev in &req.events {
                    match ev {
                        Event::Named(kind) => match kind.as_str() {
                            #[cfg(feature = "admin")]
                            "toggle" => crate::toggle(&crate::ADMIN_OPEN, "admin panel"),
                            "toggle_teleport" => {
                                crate::toggle(&crate::TELEPORT_OPEN, "teleport menu")
                            }
                            _ => log::warn(&format!("bridge: unknown event {kind}")),
                        },
                        Event::Detail { kind, url } => {
                            if kind.as_str() == "open_url" {
                                // open_url never logs `url`: it holds a #token=.
                                open_url(url);
                            } else {
                                log::warn(&format!("bridge: unknown event {kind}"));
                            }
                        }
                    }
                }
                if let Some(points) = req.teleport_points {
                    crate::teleports::set_fallback(points);
                }
                let mut s = SHARED.lock().unwrap_or_else(|p| p.into_inner());
                // Merge, never replace: see `StatePatch`.
                if let Some(patch) = req.state {
                    // `pending` is still populated here: it is drained below.
                    // Split the guard so the borrow checker sees two disjoint
                    // fields instead of one DerefMut.
                    let shared = &mut *s;
                    shared.state.merge(patch, &shared.pending);
                }
                std::mem::take(&mut s.pending)
            }
            Err(e) => {
                log::warn(&format!("bridge: bad request ({e}): {}", line.trim()));
                Vec::new()
            }
        };

        // Cache read only: the inbox scan runs on its own thread (see the
        // `inbox` module), so a slow disk can never stall the game thread that
        // is blocked on this reply. `None` means "unchanged since last poll".
        #[cfg(feature = "admin")]
        let inbox_files_now = inbox::snapshot();

        // Always reply, even to a bad request: Lua is blocked on this line.
        let resp = Response {
            visible: crate::any_open(),
            commands,
            #[cfg(feature = "admin")]
            inbox_files: inbox_files_now,
        };
        let mut out = serde_json::to_string(&resp).unwrap_or_else(|_| "{}".into());
        out.push('\n');
        writer.write_all(out.as_bytes())?;
        writer.flush()?;
    }
}
