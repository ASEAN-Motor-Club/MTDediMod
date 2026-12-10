//! Bakes a build stamp into the DLL so a test build can be identified from
//! the game: `mt_overlay.log` on load, and the Admin Tools footer.
//!
//! `MT_BUILD_STAMP` wins when the release script sets it (that keeps the DLL,
//! the package version and the zip filename identical). Otherwise the stamp
//! is derived here from git + UTC time, with a `-dirty` marker when the tree
//! has uncommitted changes — exactly what you need to tell two builds apart.

use std::process::Command;

fn run(cmd: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(cmd).args(args).output().ok()?;
    if !out.status.success() {
        return None;
    }
    let s = String::from_utf8(out.stdout).ok()?;
    let s = s.trim().to_string();
    (!s.is_empty()).then_some(s)
}

fn main() {
    println!("cargo:rerun-if-env-changed=MT_BUILD_STAMP");
    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=../.git/HEAD");

    let stamp = std::env::var("MT_BUILD_STAMP")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| {
            let sha = run("git", &["rev-parse", "--short", "HEAD"])
                .unwrap_or_else(|| "nogit".into());
            let dirty = run("git", &["status", "--porcelain"])
                .map(|s| !s.is_empty())
                .unwrap_or(false);
            let date = run("date", &["-u", "+%Y%m%d-%H%M"]).unwrap_or_else(|| "nodate".into());
            if dirty {
                format!("{sha}-dirty.{date}")
            } else {
                format!("{sha}.{date}")
            }
        });

    println!("cargo:rustc-env=MT_OVERLAY_BUILD={stamp}");
}
