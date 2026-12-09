//! The Command log panel's backing store: every line the overlay sends, with
//! the time it went out. Chat replies stay in game chat (this overlay cannot
//! render them), so this is the operator's only record of what was asked for.
//!
//! Bounded (200 lines) because the overlay runs for a whole session; oldest
//! entries fall off. `copy()` puts the whole log on the Windows clipboard.

use std::sync::Mutex;

use crate::log;

const MAX: usize = 200;

pub struct Entry {
    pub clock: String,
    pub line: String,
}

static ENTRIES: Mutex<Vec<Entry>> = Mutex::new(Vec::new());

/// Wall-clock `HH:MM:SS`. `SystemTime` only: no allocation-heavy formatting
/// crate, and the panel shows local time via the same `GetLocalTime` call the
/// rest of Windows uses.
fn clock() -> String {
    #[cfg(target_os = "windows")]
    {
        use windows_sys::Win32::Foundation::SYSTEMTIME;
        use windows_sys::Win32::System::SystemInformation::GetLocalTime;
        let mut t: SYSTEMTIME = unsafe { std::mem::zeroed() };
        unsafe { GetLocalTime(&mut t) };
        format!("{:02}:{:02}:{:02}", t.wHour, t.wMinute, t.wSecond)
    }
    #[cfg(not(target_os = "windows"))]
    {
        "--:--:--".to_string()
    }
}

/// Record one line as it is handed to the bridge.
pub fn push(line: impl Into<String>) {
    let line = line.into();
    if let Ok(mut v) = ENTRIES.lock() {
        v.push(Entry {
            clock: clock(),
            line,
        });
        if v.len() > MAX {
            let excess = v.len() - MAX;
            v.drain(0..excess);
        }
    }
}

/// Newest first, the way the panel lists them.
pub fn snapshot() -> Vec<(String, String)> {
    match ENTRIES.lock() {
        Ok(v) => v
            .iter()
            .rev()
            .map(|e| (e.clock.clone(), e.line.clone()))
            .collect(),
        Err(_) => Vec::new(),
    }
}

/// Put the whole log on the clipboard as `HH:MM:SS  line` rows.
pub fn copy_to_clipboard() -> bool {
    let rows = snapshot();
    let mut text = String::new();
    for (clock, line) in rows.into_iter().rev() {
        text.push_str(&clock);
        text.push_str("  ");
        text.push_str(&line);
        text.push('\n');
    }
    #[cfg(target_os = "windows")]
    {
        match clipboard_text(&text) {
            Ok(()) => true,
            Err(e) => {
                log::warn(&format!("clipboard: {e}"));
                false
            }
        }
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = text;
        false
    }
}

#[cfg(target_os = "windows")]
fn clipboard_text(text: &str) -> Result<(), String> {
    use windows_sys::Win32::Foundation::HANDLE;
    use windows_sys::Win32::System::DataExchange::{
        CloseClipboard, EmptyClipboard, OpenClipboard, SetClipboardData,
    };
    /// CF_UNICODETEXT, spelled out: windows-sys does not re-export it.
    const CF_UNICODETEXT: u32 = 13;
    use windows_sys::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};

    // Widen once, with the terminating NUL the clipboard format expects.
    let wide: Vec<u16> = text.encode_utf16().chain(Some(0)).collect();
    let bytes = wide.len() * std::mem::size_of::<u16>();

    unsafe {
        let hmem = GlobalAlloc(GMEM_MOVEABLE, bytes);
        if hmem.is_null() {
            return Err("GlobalAlloc failed".into());
        }
        let dst = GlobalLock(hmem);
        if dst.is_null() {
            return Err("GlobalLock failed".into());
        }
        std::ptr::copy_nonoverlapping(wide.as_ptr() as *const u8, dst as *mut u8, bytes);
        GlobalUnlock(hmem);

        if OpenClipboard(std::ptr::null_mut()) == 0 {
            return Err("OpenClipboard failed (another app owns it)".into());
        }
        let ok = EmptyClipboard() != 0
            && !SetClipboardData(CF_UNICODETEXT as u32, hmem as HANDLE).is_null();
        CloseClipboard();
        if ok {
            Ok(())
        } else {
            Err("SetClipboardData failed".into())
        }
    }
}
