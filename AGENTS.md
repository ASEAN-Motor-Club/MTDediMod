# MTDediMod — Agent Guide

## Overview

**MTDediMod** is a C++ and Lua mod for Motor Town. It is built on top of [RE-UE4SS](https://github.com/ASEAN-Motor-Club/RE-UE4SS), an Unreal Engine 4 script system and mod loader.

This repository produces **two independent artifacts**:

| Artifact | Output | Proxy DLL | Source | Distribution |
|----------|--------|-----------|--------|-------------|
| **Server mod** | `MotorTownMods-package.zip` | `version.dll` | `src/`, `Scripts/`, `shared/` | Downloaded by game server at startup |
| **Client mod** | `MotorTownClientMod-<version>-<admin\|player>.zip` | `dwmapi.dll` | `ClientScripts/`, `shared/`, `ClientScripts/variants/player/` | Two variants; version comes from `VERSION` |

---

## Code Organization

- `src/` — C++ source code. Compiles into `MotorTownMods.dll`.
  - `dllmain.cpp`: Entry point, registers Lua functions, hooks Unreal Engine functions (e.g., Event Owner creation, Webhooks).
- `Scripts/` — **Server-side** Lua scripts loaded by UE4SS at runtime.
- `ClientScripts/` — **Client-side** Lua scripts bundled into the client mod.
- `shared/` — Shared Lua utilities used by both server and client scripts.
- `client-signatures/` — UE4SS_Signatures for Motor Town client binary.
- `types/` — Lua type annotations for server-side game APIs (for IntelliSense).
- `client-types/` — Lua type annotations for client-side game APIs.

### Dependencies
- **RE-UE4SS**: The underlying mod loader. Points to the `main` branch of the AMC fork (`ASEAN-Motor-Club/RE-UE4SS`).
- **UEPseudo**: A private submodule of RE-UE4SS. Requires valid GitHub authentication to fetch during the Nix build phase.

---

## Versioning

Client and server are versioned independently with **stable semantic versions**.
The version files are the source of truth; git tags only publish them:

- `VERSION` — client version, plain `MAJOR.MINOR.PATCH` (e.g. `0.6.1`)
- `SERVER_VERSION` — server version, plain `MAJOR.MINOR.PATCH` (e.g. `0.44.0`)

No prerelease suffix belongs in either file. Merge the version bump together with
its CHANGELOG entry: a merge to `master` that changes a version file builds once,
tags the merge commit as `client/v<VERSION>` or `server/v<SERVER_VERSION>`, and
publishes the GitHub release automatically. Do not hand-tag a normal release.

**Patch numbers replace `-rcN`:** every bugfix, tweak, or staging-to-prod
iteration bumps PATCH (`0.44.1`, `0.44.2`, …). Use MINOR for new features or
Motor Town game-update compatibility, and MAJOR for breaking changes.

Prerelease tags (`-exp.<name>.<N>` or `-rc.<N>` / `-rcN`, e.g.
`server/v0.45.0-exp.junction-priority.1`) are manual branch previews only. They
publish as GitHub prereleases (`make_latest: false`), may be pushed from any
branch, and never belong in `VERSION` / `SERVER_VERSION`. Stable tags require
`master` ancestry.

Validate files and tags with:

```bash
python3 scripts/check_version.py
python3 scripts/check_version.py --tag client/v$(cat VERSION)
python3 scripts/check_version.py --tag server/v$(cat SERVER_VERSION)-exp.demo.1
```

### When to bump what

- Server-only change (`Scripts/`, `src/`, `shared/`): bump `SERVER_VERSION`.
- Client-only change (`ClientScripts/`, overlay, `shared/`): bump `VERSION`.
- Change affecting both: bump both.
- Patch for a fix, minor for a new feature, major for a breaking change.
- Docs/CI-only change with no shipped artifact: no bump.

### Listing existing tags

```bash
git tag -l 'client/v*' --sort=-v:refname | head -5
git tag -l 'server/v*' --sort=-v:refname | head -5
```

> **Note**: Legacy `rc-*` tags and the old `v0.20.x`–`v0.34.0-rc4` tags are
> historical prereleases. Do not copy their naming into new releases.

---

## Changelog

Every release **must** update [`CHANGELOG.md`](CHANGELOG.md) before tagging.

The changelog uses [Keep a Changelog](https://keepachangelog.com/) format with separate **Server** and **Client** sections. Each version gets a `### [tag] — YYYY-MM-DD` heading with categorized entries (Added, Changed, Fixed, Removed).

### Rules

1. Add the entry **before tagging** — the changelog update should be part of the tagged commit
2. New entries go **at the top** of their section (Server or Client)
3. One entry per tag — each tag gets exactly one version block
4. Keep descriptions concise — one line per change

---

## Development & Build Pipeline

The entire build pipeline is managed by **Nix**. It provisions the Clang compiler, downloads Windows MSVC headers (via `xwin`), and compiles the C++ codebase for the `x86_64-windows` target.

### Server Mod Build

```bash
# 1. Download MSVC headers and run CMake configuration
nix run --no-update-lock-file .#configure

# 2. Compile the C++ DLL
nix run --no-update-lock-file .#build

# 3. Package the final release zip (MotorTownMods-package.zip)
nix run --no-update-lock-file .#package
```

### Client Mod Build

```bash
# 1. Download MSVC headers and configure with dwmapi.dll proxy
nix run --no-update-lock-file .#configure-client

# 2. Cross-compile UE4SS with dwmapi.dll proxy
nix run --no-update-lock-file .#build-client

# 3. Build both overlay DLLs (default = admin, `player` drops admin UI)
nix run --no-update-lock-file .#build-overlay -- admin
nix run --no-update-lock-file .#build-overlay -- player

# 4. Package both variants in one command:
#    MotorTownClientMod-<VERSION>-admin.zip / -player.zip
nix run --no-update-lock-file .#package-client-all
```

The client package bundles `dwmapi.dll`, `UE4SS.dll`, client Lua scripts from `ClientScripts/`, shared Lua libraries, and `UE4SS_Signatures`. UE4SS settings are patched for client use (console + hot reload enabled).

`.#configure-client` also adds `client-src/` to the CMake wrapper, so `.#build-client` compiles **two** client C++ targets in the same tree:

- `build-cross-client/MotorTownClientMods/MotorTownClientMods.dll` — admin build (`MT_CLIENT_ADMIN`: chat + aimed actions).
- `build-cross-client/MotorTownClientMods/MotorTownClientModsPlayer.dll` — player build, admin commands compiled out.

Both link into the *same* directory: it is the `add_subdirectory("client-src")` binary dir, and a per-target directory only appears if the target is declared in its own `CMakeLists.txt`.

**Settings ownership (client):** the six impulse settings are owned by `MotorTownClientMods` at runtime (`MTClient.GetSetting` / `SetSetting`, mirrored into the host state snapshot the overlay reads), while `config.json` stays the persistence layer and is written only by Lua's `ModConfig`. One owner for the value, one writer for the file — never add a second writer, and push new persisted keys into the host from `Shortcuts.SeedHostSettings` so a reload cannot leave the host on defaults.

Verbose tracing of the client mod (`[MTClient]` lines at Verbose level) is a CMake option, OFF by default: `MT_CLIENT_VERBOSE=1` before `.#configure-client` turns it on for the two client targets only. It never changes UE4SS's global log level. In `mods.txt` / `mods.json` the C++ mod must stay listed **before** `MotorTownClientMod` so the host has attached the overlay by the time `OverlayBridge.Load()` asks `MTClient.OverlayActive()`.

`.#package-client` copies the variant that matches `CLIENT_VARIANT` to `ue4ss/Mods/MotorTownClientMods/dlls/main.dll` and adds its `mods.txt`/`mods.json` entries. That mod is the game-thread host for `overlay/mt_overlay.dll`: the overlay calls `enqueue`/`read_state`/`set_flags` (`client-src/mt_client_api.h`) and an engine-tick callback runs each queued command, so the overlay path never touches Lua. Removing it from `mods.txt` falls back to the Lua pipe bridge unchanged.

> **Note**: The `--no-update-lock-file` flag is crucial to prevent Nix from attempting to hit the GitHub API to update locked upstream inputs (like `nixpkgs` or `flake-parts`), which can cause unnecessary authentication errors if a restricted PAT is configured system-wide.

### Client artifact naming

Local zips must be distinguishable from releases:

    MotorTownClientMod-<VER>-dev.<sha>.<YYYYMMDD-HHMM>-<variant>.zip
    MotorTownClientMod-0.7.1-dev.11f25b8.20261210-0359-admin.zip

`nix run .#package-client-all-dev` sets `MT_DEV_LABEL` for you. Plain
`.#package-client-all` is the *release* naming `<VER>-<variant>` and is what CI
runs — using it locally produces an artifact that looks like a published
release and collides between worktrees.

> **Note**: a cold `build-cross-client` compiles 622 objects (UE4SS, polyhook2/asmjit, zydis, glfw, fmt, plus the mod targets) and takes ~70 min at `-j4`. CI only looks fast because it runs sccache with the GitHub Actions cache backend. Locally, export `USE_SCCACHE=1` and an absolute `SCCACHE_BIN` **before `.#configure-client`** — `flake.nix`'s `sccacheEnv` bakes it into `toolchain.cmake` as `CMAKE_<LANG>_COMPILER_LAUNCHER`, so a tree configured without it can never use the cache, and re-configuring later rebuilds every object.

### GitHub Actions CI

- `.github/workflows/nix-release.yml` builds and releases the **server mod** on `master` pushes, `server/v*` tags, and server-affecting PRs.
- `.github/workflows/nix-client-release.yml` builds and releases the **client mod** (admin + player variants) on `master` pushes, `client/v*` tags, and client-affecting PRs.
- Bumping `VERSION` or `SERVER_VERSION` on `master` tags and publishes that release automatically from the same build run.

**Authentication Note:**
Because `UEPseudo` is a private submodule of the `Re-UE4SS` organization, the Nix daemon requires authentication to fetch it. The CI uses a **Classic GitHub PAT** (with `repo` scope) passed to the Nix installer via `access-tokens = github.com=PAT`.
*Do not use a fine-grained PAT.* Fine-grained PATs are scoped to specific organizations and will cause Nix to throw HTTP 401 Unauthorized errors when it attempts to fetch public inputs (like `flake-parts`) via the GitHub API using that token.

---

## Debugging Crash Dumps

The cross-compilation build pipeline generates **PDB debug symbols** for every C++ build, enabling crash-dump analysis on Linux/macOS without Visual Studio.

### How it works

- **Compiler flag** `/Zi` — embeds debug info in object files (Release builds)
- **Linker flag** `/DEBUG:FULL` — produces `.pdb` files next to every `.dll`
- **PE debug directory patcher** (`tools/patch-pe-debug-dir.py`) — `lld-link` creates valid PDBs but fails to write the `IMAGE_DEBUG_DIRECTORY` entry; the patcher fixes this post-link so minidumps contain matching CV records
- **Package scripts** copy PDBs to local `symbols/` (server) and `symbols-client/` (client) directories; they are **not** shipped in release zips

### Quick analysis with `minidump_stackwalk`

The `breakpad` package provides `minidump_stackwalk` and `minidump_dump`:

```bash
# Find latest dump on server
ssh root@amc-peripheral 'ls -lt /var/lib/motortown-server/MotorTown/Saved/Crashes/*/UEMinidump.dmp | head -5'

# Copy locally
scp root@amc-peripheral:.../UEMinidump.dmp /tmp/latest.dmp

# Generate Breakpad .sym from PDB
nix-shell -p dump_syms --run "dump_syms symbols-archive/<tag>/UE4SS.pdb > /tmp/UE4SS.sym"

# Run stackwalk
nix-shell -p breakpad --run "minidump_stackwalk /tmp/latest.dmp symbols-archive/<tag>/"
```

Look for `Thread 0 (crashed)` to find the faulting instruction. The `.sym` file resolves function names and source lines.

### Quick analysis with LLDB

The dev shell includes `lldb`, which can read Windows minidumps directly:

```bash
nix run --no-update-lock-file .#analyze-crash -- /path/to/crash.dmp
```

This loads the minidump and attaches `MotorTownMods.dll` + its PDB for basic inspection.

### Important: PDBs must match the crashing build exactly

A PDB is cryptographically bound to its DLL by a GUID + age stamp generated at link time. A new build produces a new PDB — it **will not work** for an old crash dump. You must archive PDBs for every release so you can debug historical crashes.

### Archiving symbols per release

After packaging, archive the PDBs with the current git tag:

```bash
nix run --no-update-lock-file .#archive-symbols
```

This copies `symbols/` and `symbols-client/` into `symbols-archive/<git-tag>/` and records the exact git revision. When a crash arrives, use the matching tag's PDB.

### Prerequisites

1. Build and package the mod so PDBs are generated:
   ```bash
   nix run --no-update-lock-file .#configure
   nix run --no-update-lock-file .#build
   nix run --no-update-lock-file .#package
   ```
2. Archive the symbols:
   ```bash
   nix run --no-update-lock-file .#archive-symbols
   ```
3. Verify PDBs exist in `symbols/` or `symbols-archive/<tag>/` before analyzing a dump.

---

## Important: Never use `LoopAsync`

`LoopAsync` runs its callback on a **background thread**. Accessing UObject properties from a non-game thread causes undefined behavior and crashes the engine.

**Always use `LoopInGameThreadWithDelay` instead** — it runs on the game thread directly:

```lua
-- WRONG — runs on background thread, will crash
LoopAsync(200, function()
    ExecuteInGameThread(function()
        -- UObject access here is unsafe because LoopAsync already ran off-thread
        local vehicle = GetMyVehicle()
    end)
    return false
end)

-- CORRECT — runs on game thread
LoopInGameThreadWithDelay(200, function()
    local vehicle = GetMyVehicle()
end)
```

For one-shot delays, use `ExecuteInGameThreadWithDelay(ms, callback)`.

> **Do NOT use `ExecuteWithDelay`** — it runs on a background thread (same problem as `LoopAsync`). Always use `ExecuteInGameThreadWithDelay` for one-shot game-thread delays, and `LoopInGameThreadWithDelay` for repeating game-thread delays. See the [UE4SS Delayed Actions API](https://docs.ue4ss.com/dev/lua-api/global-functions/delayedactions.html).

### Summary of safe delayed-action APIs

| API | Thread | One-shot / Repeating | Use |
|-----|--------|---------------------|-----|
| `ExecuteInGameThreadWithDelay(ms, fn)` | Game | One-shot | Delayed game-thread work |
| `LoopInGameThreadWithDelay(ms, fn)` | Game | Repeating | Polling / periodic game-thread work |
| `ExecuteInGameThread(fn)` | Game | Immediate (next tick) | Queue work on game thread now |
| ~~`ExecuteWithDelay(ms, fn)`~~ | **Background** | One-shot | **NEVER USE** — unsafe for UObject access |
| ~~`LoopAsync(ms, fn)`~~ | **Background** | Repeating | **NEVER USE** — unsafe for UObject access |

---

## Known Issues

### lld-link PE debug directory bug

`lld-link` with `/DEBUG:FULL` creates valid PDBs and embeds RSDS CodeView records in the PE binary, but **fails to write the `IMAGE_DEBUG_DIRECTORY` entry** that points to the RSDS record. This means:
- PDBs exist and have matching GUIDs to the DLLs
- The DLL contains the RSDS record with the GUID
- But the PE header's debug directory is empty/all-zero
- UE5's crash reporter writes minidumps that **lack CV records** (no GUIDs in the module list)
- `minidump-stackwalk` and LLDB cannot auto-match PDBs to modules in the dump

**Fix**: `tools/patch-pe-debug-dir.py` locates the embedded RSDS record and writes the missing `IMAGE_DEBUG_DIRECTORY` (type=2 CODEVIEW) entry. Integrated into `buildScript` and `buildClientScript` in `flake.nix` so it auto-runs after `cmake --build`.

### UE4SS Lua GC corruption (luaC_checkfinalizer crash)

**Symptom**: `EXCEPTION_ACCESS_VIOLATION_READ` at `0x0` in `UE4SS.dll`, crash inside `luaC_checkfinalizer` at `lgc.c:1035`. Call stack includes `convert_struct_to_lua_table` → `UFunction::construct` → `lua_setmetatable` → `luaC_checkfinalizer`.

**Trigger**: Heavy nested struct-to-table conversion, e.g. `/player_vehicles/*/list?complete=1` iterating through `Net_Parts` with nested TArrays.

**Root cause**: Two interacting bugs:

1. **Lua 5.4.7 weak-table + metatable GC bug** (upstream, fixed in Lua master but not 5.4.7):
   When a metatable is created on an all-weak table during the GC propagate phase, the table must be re-linked to `grayagain` so its metatable is traversed. Without this the GC lists become corrupted.
   
   Fix: `patches-ue4ss/lua-lgc-weak-table-metatable-fix.patch`

2. **UE4SS `convert_struct_to_lua_table` creates userdata via `UFunction::construct`**:
   Delegate/function properties trigger `UFunction::construct` which calls `lua_setmetatable` on fresh userdata. This is the exact path that crashes when GC lists are corrupted.
   
   Fix: `patches-ue4ss/ue4ss-skip-delegate-properties-in-struct-conversion.patch` — skips delegate/function properties during struct-to-table conversion.

**Related upstream PRs**:
- PR #1201 "Increased stability for Lua mods" — thread safety and callback deferral, does NOT fix this GC bug directly
- PR #1130 "Exposes AsyncCompute and JSON to Lua API" — unrelated

### Delayed-action re-entrancy crash (process_delayed_actions)

**Symptom**: `EXCEPTION_ACCESS_VIOLATION` in `UE4SS.dll` inside `std::vector::erase`
/`std::erase_if` while a game-thread Lua callback is running.

**Root cause**: at pinned RE-UE4SS, `process_delayed_actions` invoked the Lua callback
from inside `std::erase_if(m_delayed_game_thread_actions, ...)`. Callbacks that call
`LoopInGameThreadWithDelay` / `ExecuteInGameThreadWithDelay` (e.g. RPManager autopilot
poll, VehicleManager part verification) `emplace_back` into the same vector,
reallocating it while `erase_if` still holds iterators into the freed buffer. Erasing
an action in that same pass then memmoves with stale iterators and reads unmapped heap.

**Fix**: `patches-ue4ss/ue4ss-delayed-actions-reentrancy-fix.patch` — surgical
backport of the relevant part of upstream PR #1201 (272ce2f8): pending queues for
registrations made during hook iteration, snapshot-before-execute in
`process_delayed_actions` / `process_simple_actions`, and cleanup `erase_if` with no
Lua callback in flight. Applied by `patchedUE4SS` in `flake.nix` for both Nix and CI
builds (CI overrides only the `ue4ss` input, not the patch list).

## Deployment

For the full end-to-end deployment workflow (uploading, NixOS config, cache purging, server restart, client distribution), see the [mtdedimod-deploy skill](../.agents/skills/mtdedimod-deploy/SKILL.md) in the parent `amc-server` repository.
