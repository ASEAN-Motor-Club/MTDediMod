# Changelog

All notable changes to MTDediMod are documented in this file.

Format follows [Keep a Changelog](https://keepachangelog.com/). Server and client mods are versioned independently.

## Server

### [server/v0.44.15] - 2026-12-29

#### Added
- `Diagnostics/DealerSpawnProbe`: Dealer-spawn diagnostics for `VehicleManager.SpawnVehicleDealer` — calls `actor:SpawnVehicle()` explicitly and logs `#gs.Vehicles` before/after the call (`spawn key=… before=… after=… ok=…`), plus (for `Toyota_Fortuner` only) a class histogram of `gs.Vehicles` (`hist total=… nonvanilla=…`), every `ToyotaFortuner` actor with its world position, and the six nearest vehicles to the Slot17/Slot02 dealer points. Written during the 2026-12-29 Overseas Import Fortuner investigation: `POST /dealers/spawn` answers 201 as soon as the pad actor exists whether or not a vehicle appears, so the census is the only reliable "did it spawn" signal. Module header documents the findings, the lag caveat on `#gs.Vehicles` (a car shows in the NEXT call's `before`, not the same line's `after`) and how to read each output line; kept for future dealer-spawn debugging.

### [server/v0.44.14] - 2026-12-24

#### Fixed
- `BuildingDPGuid`: Re-derived the `ApplyBuildingStep` AOB for Motor Town 0.7.21 — the function was recompiled (shorter prologue, no `r13` push, `sub rsp, 0x80` frame), so the 0.7.20 61-byte pattern had 0 hits on the 0.7.21 server exe. New 31-byte anchor starts at the function entry (one hit on 0.7.21, zero on 0.7.20); the 0.7.20 pattern stays as a fallback so instances still on 0.7.20 keep installing.
- `CompanyVehicleSpawner`: Re-derived the `SpawnVehicleInternal` AOB for 0.7.21 — recompiled (7-push prologue without `r13`, `lea rbp,[rsp-0x230]`, `sub rsp, 0x330` frame), 0 hits for the 0.7.20 pattern. New 50-byte anchor starts at the function entry (one hit on 0.7.21 at the 0.7.21 exe's primary `.pdata` record, zero on 0.7.20); 0.7.20 pattern kept as fallback.

### [server/v0.44.13] - 2026-12-10

#### Added
- `DepotSettlement`: Emits one `DepotResupply` webhook event per cargo handover into a vanilla `Depot_01`/`Depot_02` depot — building GUID, land plot GUID (`HouseGuid`, the identity that survives a rent reset), depot name, building key, pallet count, cargo keys, arrival storage level and the player's Steam ID — so the backend can pay the storage-scaled depot restock subsidy. Hooks `ServerCargoArrived` and `ServerAcceptDelivery`; attribution resolves the receiver delivery point first, then the cargo's `Net_DestinationLocation` within 25 m, and groups several pallets handed over together into a single event. AMC custom depots (`AMC_Centrifuge_01`, `AMC_MissileFactory_01`) are filtered out at the emitter because they are stocked by factory chains, not hauler handovers.
- `main.lua`: Requires `DepotSettlement` **before** `CargoManager`, because hook order follows require order and CargoManager's own arrival hook can abort the chain.

### [server/v0.44.12] - 2026-12-08

#### Added
- `CompanyVehicleSpawner`: Added native headless corporation vehicle spawning and AI handover (`src/CompanyVehicleSpawner.{h,cpp}`) using dynamic `.text` AOB resolution (`BuildSpawnParams`, `SpawnVehicleInternal`, `HandoverToAI`, `IsAdminCheck`) and a non-replicated helper `MotorTownPlayerController`/`MotorTownPlayerState` so `GameState->PlayerArray` (`/players`) is never polluted. Filters `Company.OwnVehicleParts` by `InstalledVehicleId` before building spawn params and caches `MTCompanySystem` for ~8–18 ms per-vehicle spawns.
- `CompanyManager`: Added `GET /companies/corporations` (with optional `company_guid`, `company_guids`, `include_non_corp` filters), `GET /companies/spawner_status`, `POST /companies/spawn_vehicles`, and `POST /companies/:guid/spawn_vehicles` supporting per-company/per-vehicle `targets`, `companyGuids`, `vehicleIds`, `onlyRouted` (default `true` unless `vehicleIds` is explicit), `handoverToAI`, `sync`, and `dryRun`.
- `main.lua`: Added opt-in boot auto-spawn hook gated behind `MOD_AUTO_SPAWN_CORP_VEHICLES=1` (defaults to OFF; supports fail-closed boot whitelists via `MOD_AUTO_SPAWN_CONFIG_FILE` JSON, `MOD_AUTO_SPAWN_TARGETS` JSON array or compact `GUID:id1,id2;GUID2` syntax, `MOD_AUTO_SPAWN_COMPANY_GUIDS`, `MOD_AUTO_SPAWN_VEHICLE_IDS`, `MOD_AUTO_SPAWN_ONLY_ROUTED`, `MOD_AUTO_SPAWN_DELAY_MS`, and `MOD_AUTO_SPAWN_STAGGER_MS`).

### [server/v0.44.11] - 2026-12-07

#### Added
- `HangWatchdog`: After resuming `GameThread` on a stall, sample sibling thread CPU deltas (`GetThreadTimes` over 100 ms, with a fallback to named Unreal worker threads when `GameThread` is waiting in `ntdll.dll`/`kernelbase.dll`) and capture `module+0xRVA` stack traces for up to 4 active worker threads one at a time using the same suspend-safe snapshot path.

### [server/v0.44.10] - 2026-12-07

#### Fixed
- `BuildingDPGuid`: Set `bAlwaysRelevant = true` and `bNetUseOwnerRelevancy = false` on dynamically spawned building `ChildActor` `MTDeliveryPoint` actors so distant clients receive the replicated DP actor and resolve custom non-`.locres` `MissionPointName` values on the delivery board instead of rendering `""`.

### [server/v0.44.9] - 2026-12-07

#### Fixed
- `BuildingDPGuid`: Eliminated an O(N_buildings × N_total_UObjects) `FindAllOf("ChildActorComponent")` global scan inside `SyncBuildingChildDPs(filterBuilding)` on the `ApplyBuildingStep` / `OnRep_BuildingGuid` hook path. Per-building sync now inspects only the building's own `BlueprintCreatedComponents`, `InstanceComponents`, and `Children` (and exits early if `Net_BuildingGuid` is zero), removing the multi-minute `GameThread` startup stall on large saves.

### [server/v0.44.8] - 2026-12-07

#### Fixed
- `BuildingDPGuid`: Assign deterministic, restart-persistent `DeliveryPointGuid` values (`{Net_BuildingGuid.A, B, C, D + 3 + slotIdx}`) synchronously after `AMTBuilding::ApplyBuildingStep` (and on `OnRep_BuildingGuid`) to `ChildActorComponent`-hosted `AMTDeliveryPoint` actors on constructible/tiered buildings, skipping `Server_ConstructionDeliveryPoint` (`D + 1`) and `Net_DepotDeliveryPoint` (`D + 2`) so multi-tier buildings with both a construction site and an operational DP never collide.

#### Added
- Exposed `SyncAndAuditBuildingDPGuids()` to Lua and scheduled a one-shot startup audit in `Scripts/main.lua` (`ExecuteInGameThreadWithDelay(10000, ...)`) logging any zero or duplicate live `DeliveryPointGuid`s.

### [server/v0.44.7] - 2026-12-04

#### Fixed
- `CreateNewEvent` with no `EventGuid` in the payload appended the event and then answered 400 with an unconfigured event left in `Net_Events`: the fallback key came from `GuidToString(StringToGuid(nil))`, which is `"0000"` for a plain Lua table and never matches the native `FGuid` the engine stores. The generated guid words are now formatted into the same 32-hex string the engine produces.
- The auto-joined owner entry omitted `FMTEventPlayer.PC`, leaving engine-side start/countdown checks with a player that has no controller. It now carries the resolved controller plus the flag/score defaults.

### [server/v0.44.6] - 2026-12-04

#### Fixed
- `POST /events` now auto-joins the host into `Event.Players`, which the native `ServerAddEvent` used to do and a direct `Net_Events` append does not. Without that entry the owner has no `GameEventCharacter` row, so backend commands such as `/auto_grid` and `/staggered_start` failed for the very player who created the event. The entry is only added while the owner is online; the ownerless create path is unchanged.

### [server/v0.44.5] - 2026-12-04

#### Fixed
- `POST /events` (the backend `/setup_event` path) answered HTTP 400 on the dedicated server: `CreateNewEvent` relied on `PC:ServerAddEvent` populating `EventSystem.Net_Events`, which it does not do when invoked from Lua on a dedicated server (`Count=0` afterwards), so every event creation failed with `event <guid> not found in Net_Events after add`. The handler now appends the event directly (`Net_Events[#Net_Events + 1] = Event`), the same pattern `CreateEventWithoutOwner` has always used, and emits the `ServerAddEvent` webhook itself. Race setup is still applied from the guid-matched entry, the queued `ServerSetEventRaceSetup` / `ServerSetEventCaptureFlagSetup` callbacks re-resolve that entry and re-check the player controller, and a payload without `EventGuid` no longer leaves an unmatched event behind.

### [server/v0.44.4] - 2026-12-03

#### Added
- Automatic in-game house rent: the `ServerRentHouse` / `ServerRentExtendHouse` hooks still cancel the player's in-game transaction, but the emitted webhook event now lets the backend verify the linked Discord account, check the bank, pay the net cost, float the full rent into the wallet and re-execute the rent through `POST /houses/*/rent` / `POST /houses/*/rent/extend`. `POST /houses/*/rent/extend` accepts an optional `Money` charge, and backend-driven executions tag their event `AutoManaged = true` so the accounting is not applied twice.

### [server/v0.44.3] - 2026-11-29

#### Changed
- `GET /delivery/points` no longer serializes `DemandConfigs[].CargoGameplayTagQuery`; the backend reads only `CargoKey` and `PaymentMultiplier`. Response drops from ~233 KB to ~121 KB and the handler from ~28 ms to an estimated ~12 ms.

### [server/v0.44.2] - 2026-11-28

#### Added
- `ServerAcceptDelivery` webhook events now carry the accepted delivery's `CargoKey`, `SenderPoint` and `ReceiverPoint`, so the backend can attribute the haul to a DeliveryJob at accept time.

### [server/v0.44.1] - 2026-11-28

#### Changed
- Versioning now uses a stable `SERVER_VERSION` file with single-run automated stable releases on `master` merges (#101, #102). Prerelease suffixes (`-rc*`, `-exp.*`) are reserved for manual branch preview tags.

### [server/v0.44.0-rc14] - 2026-11-27

#### Fixed
- `UpdateEventRaceSetup` wrote race waypoints, engine keys and vehicle keys at zero-based `TArray` indices, so the first entry of each list was dropped and the rest shifted by one; all three lists now use 1-based indexing (#93).
- `CreateNewEvent` and `UpdateEventRaceSetup` now normalize `Location -> Translation` when writing `RaceSetup.Route.Waypoints`, so setups built from backend payloads that carry `Location` no longer land at the origin (#93).

### [server/v0.44.0-rc13] - 2026-11-27

#### Fixed
- The event-create guid lookup compared a plain Lua GUID table (which `GuidToString` renders as `0000`) against the stored native FGuid, so every create returned HTTP 400 ("event not found in Net_Events after add"). It now matches against the original request `EventGuid` string (#91).

### [server/v0.44.0-rc12] - 2026-11-27

#### Fixed
- Backported the UE4SS delayed-action re-entrancy fix (#88): a game-thread Lua callback that registered another delayed action could invalidate `std::erase_if` iterators in `process_delayed_actions`, causing an `EXCEPTION_ACCESS_VIOLATION` that wedged `UEngine::Tick` and made all Lua HTTP routes return 504.

### [server/v0.44.0-rc11] - 2026-11-27

#### Fixed
- `/setup_event` event creation now resolves the created event by `EventGuid` instead of deriving the index from `#Net_Events` immediately after the add (#85). A deferred `ServerAddEvent` or a concurrent add/remove made that index stale or out of range (`TArray index out of range`, HTTP 500) and could silently write the setup onto a different event. Both create paths now return a clean 400 with a diagnostic log when the event cannot be found.

### [server/v0.44.0-rc10] - 2026-11-26

#### Added
- Native AI traffic density normalizer (`TrafficNormalizer` in `src/TrafficNormalizer.{h,cpp}`, documented in `docs/TrafficNormalizer.md`) (#82): hooks `Nav_GetRandomRoadNode` with `250 m` spatial-grid stratified sampling within `1 km` of online player clusters (`FPlayerCluster +0x28`) and post-hooks `Traffic_CanMaterialize` with a universal local cap (`8` materialized AI vehicles within `400 m`, handling `TSparseArray` heap `SecondaryData` past 128 slots). Cross-version AOBs + dynamic offset extraction for `0.7.19` and `0.7.20`, compiled with `/EHa` SEH guards, configurable via `MOD_TRAFFIC_*` env vars (`MOD_TRAFFIC_NORM_ENABLE=0` disables).

### [server/v0.44.0-rc9] - 2026-11-25

#### Fixed
- Cached `GetCachedWorld()` via `UEHelpers.GetGameInstance():GetWorld()` (#76), eliminating `UEHelpers.GetWorld()`'s un-cached `FindAllOf("PlayerController")` (~100–200 ms) scan on every spawn/despawn/tag lookup; skip redundant `LoadAsset` when `StaticFindObject` already resolves.
- Replaced deprecated off-GameThread `ExecuteWithDelay` with `ExecuteInGameThreadWithDelay` in `VehicleManager.lua` and `ServerManager.lua`, and fixed undefined `attachmentCount` in `VerifyAndRetryVehicleParts` error log (#76).
- Lazy field evaluation in `CargoManager.lua` `GetDeliveryPoints` (#76) so filtered `GET /delivery/points?fields=...` polls skip reading unrequested UObject properties.

### [server/v0.44.0-rc8] - 2026-11-25

#### Fixed
- `RPManager.lua` / `BalanceManager.lua` (#74): guard `LoopInGameThreadWithDelay` boot-retry loops and explicitly cancel via `CancelDelayedAction` once initialized (UE4SS `LuaMod.cpp:3772` ignores callback return values, so `RPManager.lua:433` was previously calling `FindAllOf("MTGameResource")` across ~1.16M UObjects for ~110 ms every 5.0 s forever).

### [server/v0.44.0-rc7] - 2026-11-25

#### Added
- Deadlock-safe GameThread `HangWatchdog` in `TickProfiler` (#72): monitors `UEngine::Tick` stalls past `MOD_HANG_WATCHDOG_MS` (default `5000 ms`, `0` disables) across 4 escalating capture stages (`1×`, `3×`, `6×`, `12×` threshold), snapshots GameThread `CONTEXT` + raw stack while suspended (<2 ms) and unwinds/resolves `module+0xRVA` frames after `ResumeThread` (safe under Wine/Proton). Appends full traces to `MotorTown/Saved/ServerLog/hang_traces.log` and summaries to `UE4SS.log`.

### [server/v0.44.0-rc6] - 2026-11-21

#### Fixed
- `ServerAcceptDelivery` now reaches the backend: the hook used the deprecated `webhook.RegisterEventHook` path, which is gated by `MOD_WEBHOOK_ENABLE_EVENTS` and queues into a table whose HTTP dispatch loop was removed, so accept events were never emitted on any configuration. It now registers with `RegisterHook` and emits through `EnqueueWebhookEvent` — the same stream `ServerCargoArrived` uses. Payload unchanged (`PlayerId`, `DeliveryId`), so no backend change is required.

### [server/v0.44.0-rc5] - 2026-11-21

#### Added
- Chat `/repair` for backend-less instances: zero every damaged vehicle part through `ServerSetPartDamage` and fill the tank through `ServerSetFuel`, with per-player confirmation. Adds `GET/POST /repair` and `POST /repair/fuel_probe` for host-side verification; the chat gate remains opt-in through `MOD_CHAT_COMMANDS` or the teleport-locations file.

### [server/v0.44.0-rc4] - 2026-11-18

#### Fixed
- Cross-compile: `nix run .#configure` died at the header download with `Error: unable to find x86_64 headers for Win11SDK_10.0.26100`, so `server/v0.44.0-rc3` produced no artifact. Recent VS2022 manifests ship that SDK's headers under a payload name xwin cannot map to an architecture, and xwin 0.7.0 (the nixpkgs pin) cannot select an older SDK at all. Adds a `nixpkgs-xwin` input carrying xwin 0.9.0 and pins `--sdk-version 10.0.22621` in `setup_cross_compile.sh`, which resolves to `Win11SDK_10.0.22621_x64_headers` and is the SDK UE5 targets anyway. No mod code changes; contents are identical to rc3.

### [server/v0.44.0-rc3] - 2026-11-18

#### Added
- Chat `/tp` with named destinations. `TeleportLocations` reads `MOD_TP_LOCATIONS_FILE` (a store JSON, so the list is declarative) or `tp_locations.json` in the instance state dir, and re-reads it per command — editing the file takes effect with no reload and no restart. `/tp <name>` teleports the player (on foot, or the vehicle they are seated in), `/tps` lists the destinations as a popup, one per line. The `ServerSendChat` hook arms only when `MOD_CHAT_COMMANDS=1` or a locations file exists, so backend-driven production servers are unchanged; a missing or malformed file fails closed.

#### Fixed
- Motor Town 0.7.20 changed 24 RPC signatures and removed others. The vehicle-reset family gained a trailing `ResetOperationId` (`ServerResetVehicleAt`, `ClientResetVehicleAt`, `MulticastResetVehicle`, `ServerResetVehicleAtResponse`), so every mod call site now passes one, built by `NewResetOperationId()` as a per-process random salt plus a monotonic counter — unique within a process by construction, and not repeating across processes. `AMTVehicle:ServerSetEngineColdState` moved to `AMotorTownPlayerController:ServerSetVehicleEngineColdState(Vehicle, Generation, State)`; the admin engine shortcut now sends an incrementing generation, since the RPC orders cold-state writes by it.
- `/tp` in a vehicle no longer fails silently: the reset RPC rejects the call when the id is missing, and the mod previously reported success regardless.

### [server/v0.43.0-rc7] - 2026-11-02

#### Fixed
- LocationSampler: an empty `PlayerArray` (null data pointer) no longer aborts the sample. The sampler stopped publishing the moment the last player logged out, so `/players/locations` kept serving a frozen snapshot (`seq`/`timestamp_ms` frozen) and every stream surface replayed that departed player as a nameless phantom entry until someone else joined. Empty rosters now publish a normal `count: 0` snapshot at the usual cadence.

### [server/v0.43.0-rc6] - 2026-10-31

#### Added
- AdminHide: env-gated (`MOD_HIDE_ADMIN_FLAG=1`) hook that forces `AMotorTownPlayerState.bIsAdmin` to serialize as `false`. Clients never render the admin star or the ` (Admin)` suffix; the server keeps the real value, so the admin panel and every admin RPC keep their authority.

#### Fixed
- Cross-compile: add `gcc` to the build inputs so cargo build scripts can link on a Linux build host (`cc` not found otherwise).

### [server/v0.43.0-rc5] - 2026-10-20

#### Fixed
- rc4 build failure: `Output::send` formats in a wide-char fmt context — narrow `to_string()`-wrapped arguments fail the character-type static assert; pass `GetFullName()` (already `std::wstring`) through unconverted.

### [server/v0.43.0-rc4] - 2026-10-20

#### Fixed
- rc3 build failure: UE4SS's `StringType` is `basic_string<wchar_t>`, so the vehicle-id lookup compiled against `std::u16string` failed; use `std::wstring` and `to_string()` directly.

### [server/v0.43.0-rc3] - 2026-10-20

#### Fixed
- Welded-cargo fallback vehicle id lookup used `GetClass()`, which does not exist on RC::Unreal::UObject and broke the rc2 CI build; resolve the id from the class full name's Blueprint leaf instead.

### [server/v0.43.0-rc2] - 2026-10-19

#### Fixed
- Welded/strapped cargo weight fallback: welded or strapped cargo merges into the carrier's physics body, so `GetMass()` reported vehicle + parts + cargo (Tavan 2672 kg for one 174 kg CornPallet, payment scaling off the inflated weight). Resolution order is now: cargo `BodyInstance.MassInKgOverride` (exact, welding-proof), then unwelded `GetMass()`, then welded `GetMass()` minus carrier self mass (chassis + default parts table generated from gamedata, 165 vehicles). Falls back to the raw combined mass with a warning when implausible - never returns 0, so no false claw path is reintroduced.

### [server/v0.43.0-rc1] - 2026-10-18

#### Added
- Cargo weight fallback (`ResolveCargoUnitWeight` in C++ hooks, `EffectiveCargoWeight` in CargoManager.lua): when the game's replicated `Net_Weight` is 0 (pallet/box-class cargo — 60 of 87 spawnable), report the cargo actor's runtime root-component mass via reflective `GetMass()` in the same `Net_Weight` payload field. Same payload schema, backend unchanged; containers unaffected (always nonzero). Lets the backend weight-banded fraud consensus engage for pallet cargo.

### [server/v0.42.0-rc16] - 2026-09-29

#### Added
- Cargo strap blocking (`StrapBlockManager.lua`): a backend-pushed blocked cargo KEY list (`POST/GET /cargo/blocked_keys`, full replace, memory-only) — strap attempts on a blocked key land and are immediately unstrapped via `ServerUnstrapCargo` from the post-callback of a two-callback `ServerStrapCargo` hook. Domain-agnostic: the mod only knows which cargo keys must not stay strapped, not why. Webhook event `StrapBlocked`; malformed list bodies are rejected (400) fail-closed.

### [server/v0.42.0-rc15] - 2026-09-28

#### Changed
- No-teleport is now a domain-agnostic per-GUID BLOCK SET (freeman: "no teleport should be agnostic — accept flags for each type of teleport, whether they should be allowed or not"): five independent flags per GUID — `block_teleport_character`, `block_teleport_vehicle`, `block_respawn_character`, `block_reset_vehicle_keep_cargo` (bRemoveCargo=false), `block_reset_vehicle_strip_cargo` (bRemoveCargo=true). The four movement hooks each consult one flag; the named MODES (`all` / `wanted_roadside` / `reset_cargo_keep`) are gone from the mod. Legacy `{"Enabled", "Mode"}` POST bodies are still mapped for one release; unknown block keys are rejected (400) so a typo can never silently weaken a lock.

### [server/v0.42.0-rc14] - 2026-09-28

#### Fixed
- `GetNoTeleportMode` was defined but never exported from `NoTeleportManager.lua`'s return table — every no-teleport hook hit `attempt to call a nil value` on first invocation, silently killing ALL mod-side no-teleport enforcement (including the rc13 `ServerResetVehicleAt` pin). Found by the new smoke-load test before release.

#### Changed
- `reset_cargo_keep` mode now also blocks `ServerTeleportCharacter` (house TP): on-duty police were being teleported into houses while roadside was pinned, and the "cargo kept" semantics cover character TP with carried state. `MODE_ALL` behaviour unchanged (already blocked all four movement RPCs). TeleportAllow token still bypasses.

#### Added
- `tests/smoke_load.lua`: loads all Scripts in real Lua 5.4 with a stubbed UE4SS environment and invokes every `RegisterHook`ed callback with permissive stub args, failing on `attempt to call a nil value` — the missing-module-field bug class that `luac -p` cannot see. Includes an instruction watchdog so runaway load-time loops fail fast.

### [server/v0.42.0-rc13] - 2026-09-27

#### Fixed
- No-teleport flag now blocks `ServerResetVehicleAt` (roadside): flagged GUIDs (on-duty police / wanted / admin hold) had their vehicle teleport to the nearest roadside via the roadside-service flow because this RPC was exempted as "no escape value" — premise false (prod evidence: roadside moves 214-449 m). Flag outranks the racetrack event allowance, same precedence as the other three movement hooks; TeleportAllow token (backend tp2marker/garage-tow) still bypasses. Legit roadside for unflagged players untouched.

#### Added
- No-teleport flag MODES ("allow different types of teleport blocking", freeman 2026-09-27): `POST /players/{guid}/no_teleport` accepts `{"Mode": ...}` — `"all"` (default; blocks every movement RPC) or `"reset_cargo_keep"` (blocks ONLY `ServerResetVehicleAt` with `bRemoveCargo=false`; `bRemoveCargo=true` passes, and the other three movement hooks are unaffected). On-duty police get `reset_cargo_keep` (backend push). Absent body defaults to `all` (back-compat); unknown modes rejected with 400. `GET /players/no_teleport` now returns `[{Guid, Mode}]`.

### [server/v0.42.0-rc12] - 2026-09-25

#### Removed
- All universal `ServerResetVehicleAt` restrictions (freeman call, 2026-09-25): the anti-teleport-with-cargo distance gate (rc10) and its roadside road-proximity whitelist (rc11) are removed - they false-flagged legit roadside tows on prod (214-449 m pinned for a non-RP, cargo-free player). RP/wanted/no-teleport enforcement on this RPC is unchanged; `ServerTeleportVehicle` pinning is unchanged.
### [server/v0.42.0-rc11] — 2026-09-25

#### Fixed
- Anti-teleport-with-cargo guard no longer blocks legit roadside tows: when `ServerResetVehicleAt` with cargo kept exceeds the 100 m limit, it is allowed if the destination sits within 6 m of a `MotorTownRoad` spline and within that road's `MaxRoadSideTowDistance` (fallback 600 m) of the vehicle. Roads are cached once (world-static); `ROAD_DEBUG=true` (off after validation) logs allow/pin reasons. False flag hit prod 2026-09-25: roadside destinations 214-449 m pinned for a non-RP player with no cargo.
### [server/v0.42.0-rc10] — 2026-09-24

#### Added
- Universal anti-teleport-with-cargo guard in `RPManager.lua` (not RP-gated): `ServerResetVehicleAt` is pinned to the current transform when `bRemoveCargo=false` and the destination is > 100 m; `ServerTeleportVehicle` is pinned for everyone (admin-only RPC the game never calls itself). Backend-initiated teleports (`/tp`, `/tp2marker`, `/rescue`) bypass via `Scripts/TeleportAllow.lua` one-shot tokens. Blocked lines log player + requested distance.

### [server/v0.42.0-rc9] — 2026-09-24

#### Fixed
- `NoTeleportManager`: the POST handler crashed with `attempt to index a nil value (global 'json')` — the file never required `JsonParser`, so EVERY backend flag push 500ed and the no-teleport lock never took effect on prod (hit 2026-09-24, rc8). Add the missing require.

### [server/v0.42.0-rc8] — 2026-09-23

#### Added
- Backend-pushed invisible no-teleport flag (`NoTeleportManager.lua`): per-GUID in-memory set driven by `POST/DELETE /players/{guid}/no_teleport` (+ `GET /players/no_teleport`), with no display-name involvement. `RPManager` blocks `ServerTeleportCharacter`, `ServerTeleportVehicle` and `ServerRespawnCharacter` for flagged GUIDs — WITHOUT the racetrack event-member allowance (the flag is deliberate enforcement, not an RP rule). `ServerResetVehicleAt` is deliberately NOT flagged (recovers at the current position — no escape value). Replaces the [R] name tag as the teleport-lock carrier for wanted suspects (incl. the 30 s grace window) and on-duty police (amc-backend PR #195).

### [server/v0.42.0-rc7] — 2026-09-10

#### Fixed
- `AssetManager.SpawnActor` static-mesh spawn: re-find the asset object after `LoadAsset` (`StaticFindObject` only resolves in-memory objects, so first-ever spawns of non-preloaded assets always failed), guard the mesh attach on component + mesh validity, and make the post-spawn wiring (replication, cull distance) best-effort per step — a failure there used to 500 the request AFTER the actor was already spawned, leaving a ghost actor. The explicit `MarkRenderStateDirty` calls were removed: on UE5.5/UE4SS they error with a nullptr instance on freshly spawned server-side components, and they are redundant (`SetStaticMesh`/`SetWorldScale3D` dirty the render state internally). Verified on staging: first-ever mesh spawn now returns 200 with the mesh attached.

### [server/v0.42.0-rc6] — 2026-09-03

#### Added
- Cargo-strip branch for API teleports: `POST /players/{guid}/teleport` with a `bRemoveCargo` field now goes through the server-authoritative `ServerResetVehicleAt` — loaded cargo (on the vehicle and any hitched trailer) is despawned and the trailer stays behind; only the vehicle moves. Without the field, the legacy `ClientResetVehicleAt` path is unchanged. Opt-in per request — the backend's paid `/tp2marker` sends it (amc-backend PR #74).

### [server/v0.42.0-rc5] — 2026-09-02

#### Fixed
- Autopilot enforcement now reliably starts at server boot. The boot-deferred poll (`NotifyOnNewObject` on `MTGameResource`) silently never fired on some boots — autopilot warn→eject was dead while the teleport/reset hooks (independent mechanism) kept working. The poll now starts idempotently via whichever of these fires first: any RP-hook invocation, backend-polled HTTP requests (`/status/general`, `/events` GET wrappers in main.lua), the retained `NotifyOnNewObject` path, or a `FindAllOf` retry belt; the registration line logs which trigger won.
- Enforcement log lines (`Blocked`/`Allowed`/`Neutralized`) now carry the affected player's name — attribution was guesswork before.

#### Added
- Racetrack allowance: while an RP player is joined to an event (`PlayerState.JoinedEventGuids`, server-readable), vehicle reset / roadside / vehicle-teleport / respawn restrictions are waived so racetrack Reset Vehicle and race towing work. `ServerTeleportCharacter` (all `/tp`, including the fire-death house-TP path) and autopilot warn→eject remain enforced for everyone, event-joined or not.

### [server/v0.42.0-rc4] — 2026-08-31

#### Added
- Server-side autopilot enforcement for RP players: a 3s game-thread poll of the vehicle's replicated AI-driving flag; RP players get a warning popup and are ejected from the driver seat if autopilot stays on. Toggling autopilot off at any point resets the cycle. (Fuel-starvation, engine-latch and parking-brake levers were live-tested and rejected — the client sim ignores server-set vehicle state; seat ejection is the only server-authoritative physical action.)
- The server-side RP name check now matches `R`/`*` anywhere in the first bracket, so muted+RP players (`[XR] Name`) no longer bypass the server-side RP hooks (matches the retired C++ `should_block_teleport` semantics).
- Fully managed house rent flow; player rent/extend attempts emit webhook events (`Blocked=true` when intercepted) with native popup feedback.
- Balance editing support (server-side balance table overrides).
- `/players` API now exposes `ViewLocation` from the PlayerController.
- Server API support for the paginated teleport widget.

#### Fixed
- `ModConfig.lua` directory lookup is reload-safe (no more `io.popen` crash on mod reload — a failed reload used to brick the mod API until a game restart).
- RP hook registration is pcall-wrapped (`SafeRegisterHook`): a hook that cannot register logs a warning instead of killing `main.lua` mid-chunk.
- The RP autopilot poll loop defers registration until the game world exists (avoids a boot-time race where the loop silently never ticks).

### [server/v0.42.0-rc3] — 2026-05-08

#### Changed
- `ServerRentHouse` and `ServerRentExtendHouse` hooks now send webhook events with `Blocked=true` when a player-initiated rent/extend is intercepted, allowing the backend to handle popup messages.

### [server/v0.42.0-rc2] — 2026-05-08

#### Fixed
- `io.popen("cd")` crash during hot reload — now guarded with `pcall`.

### [server/v0.42.0-rc1] — 2026-05-05

#### Added
- `POST /player_vehicles/{id}/capture_vehicle` — captures current vehicle config (parts, customization, decal) into an in-memory store.
- `POST /player_vehicles/{id}/apply_captured_vehicle` — applies captured config to the player's current vehicle, including full nested array data (attachments, float values, string values).
- `POST /players/{id}/enter_last_vehicle` — enters player into their last driven vehicle.
- `GET /player_vehicles/{id}/exit` — exits player from current vehicle.
- `POST /vehicles/despawn_by_id` — despawns a specific vehicle by VehicleId.
- `ServerSpawnVehicle` RPC hook for spawn param logging.
- Timing instrumentation in `ApplyPartsToVehicle` for monitoring game thread blocking.

#### Fixed
- Parts with nested arrays (StringValues, FloatValues, Int64Values, VectorValues) are now correctly applied when spawning or restoring vehicles. Previously, nested TArray fields inside struct arrays were silently dropped.
- Attachment parts (e.g. `Attachment_Light_08`) with mesh paths and position/rotation offsets now properly restored.
- `HandleSetWorldVehicleDecal` now delegates to the shared `ApplyPartsToVehicle` function for consistent parts handling.

### [server/v0.40.1-rc1] — 2026-05-03

#### Added
- `GET /player_vehicles/{id}/counts` — lightweight endpoint returning `spawnedVehicleCount` and `trailerCount` for a player without the overhead of full vehicle serialization.

### [server/v0.40.0-rc6] — 2026-04-29

#### Added
- `CreateEventWithoutOwner` — new function that creates events with no owner; first player to join is auto-assigned as owner via `ServerJoinEvent` post-hook.
- `ServerLeaveEvent` post-hook — clears owner back to empty when the last player leaves.

#### Changed
- `HandleCreateNewEvent` branches on whether `OwnerCharacterId` is provided, routing to `CreateEventWithoutOwner` or `CreateNewEvent`.
- `CreateNewEvent` and `CreateEventWithoutOwner` now initialize both `RaceSetup` and `CaptureTheFlagSetup` in the event struct, and branch on `EventType` (1=Race, 2=CTF) to populate the correct setup.
- Fixed waypoint `Location` field not persisting — FTransform struct expects `Translation`, not `Location`.

### [server/v0.40.0-rc5] — 2026-04-29

#### Changed
- HTTP response JSON serialization moved from Lua to C++. Handlers now return raw Lua tables; `__CppDispatchRequest` passes the table through to C++ which converts it via `lua_table_to_json_value` (same algorithm as `EnqueueWebhookEvent`). Eliminates the Lua-side `json.stringify` / `cjson.encode` call and its intermediate Lua string allocation from the game thread.

### [server/v0.40.0-rc4] — 2026-04-29

#### Added
- `MOD_LOCATION_SAMPLER_ENABLE` env var — set to `0` to disable LocationSampler (default: enabled). For FPS comparison testing.
- `MOD_TICK_PROFILER_ENABLE` env var — set to `0` to disable TickProfiler (default: enabled). For FPS comparison testing.

### [server/v0.40.0-rc3] — 2026-04-29

#### Fixed
- LocationSampler `ResolveGameState()` now caches the GameState pointer across ticks with `HasAnyFlags`/`HasAnyInternalFlags` validity checks — eliminates the O(UObject-count) `FindFirstOf` scan every 500ms. FindFirstOf now runs only on startup and after map transitions. `PlayerArray` FProperty is also cached since it's stable across GameState instances.

### [server/v0.40.0-rc2] — 2026-04-29

#### Added
- `TickProfiler` C++ subsystem — lightweight game-thread tick profiler that measures wall-clock tick time and per-component mod cost (LuaHttp, LocationSampler, UFunction hooks). Registers pre/post engine tick hooks; logs a summary every 300 ticks (~10 s at 30 Hz) with avg/max tick time, over-budget count, and component breakdown. All state is game-thread-only (no locks). `ScopedTimer` RAII helper added to `HookManager.h` pre/post hooks for automatic per-hook timing.

### [server/v0.40.0-rc1] — 2026-04-28

#### Added
- `LocationSampler` + `LocationBroadcaster` C++ subsystem that snapshots every player's `CharacterGuid`, `Location`, `yaw`, and `VehicleKey` on a game-thread tick. Default sample rate is 2 Hz; overridable via `MOD_LOCATION_SNAPSHOT_HZ` (clamped to `[0.5, 10]`). Property offsets are cached on first resolution; GameState is re-resolved each sample to survive map transitions. Zero Lua involvement; projected <50 µs/s game-thread cost at 60 players.
- `GET /players/locations` — latest snapshot as JSON (`seq`, `timestamp_ms`, `boot_epoch`, `count`, `entries[]`).
- `GET /players/locations/stream` — SSE channel delivering one batched snapshot per tick. Uses the same `epoch:seq` `Last-Event-ID` format as `/events/stream` with independent connection cap (`MOD_LOCATION_SSE_MAX_CONNS`, default 8) so location subscribers do not starve the events channel.

### [server/v0.39.0-rc8] — 2026-04-27

#### Changed
- ServerLoadCargo: disabled both C++ post-hook and Lua hook. The C++ hook had multiple safety checks that silently returned false, causing the event to never reach the backend. The Lua hook also failed to fire (neither pre-hook nor post-hook callback was invoked). The Unreal function may not be called in the current game version, or UE4SS hook dispatch is broken for this specific UFunction. Both hooks are commented out pending investigation.

### [server/v0.39.0-rc7] — 2026-04-26

#### Added
- `DELETE /players/*/suspect` endpoint — clears a player's police suspect status by removing every active `UGE_PoliceSuspect_C` gameplay effect via `UAbilitySystemComponent:RemoveActiveGameplayEffectBySourceEffect`. The GE's on-remove lifecycle drops the `Net_Suspects` entry and strips the granted suspect GameplayTags automatically, clearing the blue overlay. Returns diagnostic JSON (`{status, removed, asc_valid, ge_class_valid}`) mirroring the existing `POST /players/*/suspect` handler. Safe to call on a non-suspect — the GAS remove-by-source API is a no-op when no matching GE is active. Resolves `Net_MyDrivingCharacter` first with `K2_GetPawn()` fallback so the correct pawn is targeted regardless of vehicle state.

### [server/v0.39.0-rc6] — 2026-04-26

#### Added
- `GET /players/*/customization` endpoint — returns the current costume/customization snapshot for a player's character. Payload:
  - `Costume`: `FName` of the currently-worn costume (e.g. `Costume_Police_01`), derived from `Net_EquipmentInventory.EquipmentSlots[Slot=Costume]`
  - `MeshAsset`: the active rendered skeletal mesh (e.g. `SK_Character_Male_Police`) — ground truth for what's being rendered, since wearing a costume replaces the character's main body mesh
  - `Equipment[]`: all 4 equipment slots (Hat=1, Glasses=2, Beard=3, Costume=4) with `ItemKey`
  - `Slots[]`: per-slot `Net_CustomizationParts` entries (Hair/Body)
  - `bHideCostume`: derived from `Net_CharacterFlags & EMTCharacterFlags.HideCostume`
  - `UniqueID`, `CharacterGuid`
  Path param is CharacterGuid. Falls back to `Net_MyDrivingCharacter` when the player is in a vehicle.
- `ServerSetEquipmentInventory` webhook — fires when a player equips/unequips a hat, glasses, beard, or costume. Emits `{UniqueID, CharacterGuid, Equipped[], Unequipped[]}` per-slot diffs (skips no-op applies). This is the authoritative signal for costume changes — slot 4 (`EMTEquipmentSlot.Costume`) is the worn costume.
- Spawned static mesh actors now call `MarkRenderStateDirty` after scale changes and disable `bAllowCullDistanceVolume` to prevent level Cull Distance Volumes from overriding the 500m draw distance.

#### Changed
- **`ServerSetCustomizationParts` webhook shape (breaking)** — the event payload now carries `Added` and `Removed` diffs instead of the full `Slots` array, so consumers can distinguish *wear* from *take-off* per slot. Also includes `CostumeBodyKey` / `CostumeItemKey` for additional context (may be nil on characters where UE4SS cannot read the FMTCharacterCustomization struct fields — the authoritative costume lives on the character's equipment inventory / rendered mesh, exposed by the new endpoint). The hook snapshots the character's pre-apply slots, diffs against the incoming RPC arg, and skips emitting when the diff is empty (no-op applies).

### [server/v0.39.0-rc3] — 2026-04-23

#### Changed
- **LuaHttpServer game-thread dispatch optimized** — reduces idle overhead and prevents frame hitches under burst load:
  - Early return when `pending_` is empty: `LuaMod::m_thread_actions_mutex` is no longer acquired on every frame when idle
  - `MAX_PER_TICK` reduced from 8 to 1: spreads burst requests across frames instead of processing up to 8 handlers in a single tick
  - Added 2 ms per-tick time budget: if a single handler exceeds the budget, remaining requests are re-queued for the next frame

### [server/v0.38.0-rc15] — 2026-04-22

#### Fixed
- Webserver `send_all` chunk size increased from 42 bytes to 4096 bytes — cuts syscall overhead ~100x and reduces response latency for large JSON payloads

### [server/v0.38.0-rc14] — 2026-04-22

#### Fixed
- Webserver request read latency: `handleClient` now loops to drain all buffered request lines in a single frame instead of one line per `process()` call. Per-client sockets changed from blocking (`settimeout(1)`) to non-blocking (`settimeout(0)`), eliminating the ~1–1.7 s wait at 30 fps for typical 7–10 line HTTP requests.

### [server/v0.38.0-rc13] — 2026-04-22

#### Added
- `/player_vehicles/*/last` endpoint — lightweight last vehicle info with trailer chain
- `/player_vehicles/*/last/decals` endpoint — decals and customization for last vehicle
- `/player_vehicles/*/last/parts` endpoint — minimal parts by default, `?complete=1` for full values
- `/vehicles/spawn` native spawn path via `ServerSpawnVehicle` with `FMTVehicleSpawnParams`
- Table conversion helpers for vehicle spawn params, state, cold state, and owner settings

### [server/v0.38.0-rc11] — 2026-04-22

#### Fixed
- **Actually applied** UE4SS Lua GC corruption patches (rc10 was a no-op due to Nix store caching the old unpatched `ue4ss-patched` derivation). Both patches are now compiled into the binary:
  - Lua 5.4.7 `lgc.c` weak-table metatable fix
  - Skip delegate/function properties in `convert_struct_to_lua_table`

### [server/v0.38.0-rc10] — 2026-04-22

#### Fixed
- UE4SS Lua GC corruption crash during `/player_vehicles/*/list?complete=1` — applied upstream Lua 5.4.7 bug fix for weak-table + metatable interaction in `lgc.c` that caused null-deref in `luaC_checkfinalizer`
- UE4SS `convert_struct_to_lua_table` now skips delegate/function properties (`FDelegateProperty`, `FMulticastDelegateProperty`, etc.) — prevents `UFunction::construct` → `lua_setmetatable` path that triggers the GC bug under heavy nested struct conversion

### [server/v0.38.0-rc9] — 2026-04-22

#### Added
- Cross-compilation build pipeline now generates PDB debug symbols (`/Zi` + `/DEBUG:FULL`) for crash-dump analysis on Linux/macOS
- New flake apps: `analyze-crash` (LLDB minidump inspector) and `archive-symbols` (per-release PDB archiving)

#### Fixed
- `VehicleManager` crash hardening: `IsUObjectSafe` guards added across `VehicleToTable`, `VehiclePartToTable`, `PlayerVehicleToTable`, `GetVehicles`, `GetVehiclesByTag`, `DespawnVehicleById`, `HandleSetVehicleParameter`, `HandleDetachPlayerVehicle`, and `HandleGetPlayerVehicles` — prevents `EXCEPTION_ACCESS_VIOLATION` when iterating vehicles, seats, hooks, or parts that are mid-destruction

### [server/v0.38.0-rc8] — 2026-04-22

#### Added
- `IsUObjectSafe` C++ global function exposed to Lua — checks `RF_BeginDestroyed`, `RF_FinishDestroyed`, `PendingKill`, and `Unreachable` flags that `:IsValid()` misses

#### Fixed
- `DespawnPlayerVehicle` crash when despawning vehicles mid-destruction: every UObject in the tractor-trailer chain is now gated with `IsUObjectSafe` before property access or `ServerDespawnVehicle` calls

### [server/v0.38.0-rc7] — 2026-04-22

#### Added
- `asyncSafe` handler flag — GET/HEAD endpoints can now opt in to run directly on the async thread instead of being queued to the game thread via `ExecuteInGameThread`
- `HEAD` added to the HTTP method enum

#### Changed
- `registerHandler` signature simplified: removed the `authenticate` parameter (all handlers require auth by default; opt-out is done by setting `handler.authenticate = false` after registration)

#### Fixed
- `getInFlight` counter leak for sessions closed before game thread completion: cleanup now tracks `inFlightCounted` per session and decrements the throttle counter for **both** `state == "close"` and timeout removals — fixes permanent `503 Server busy` after client disconnects under load
- `GetPlayerStates` now builds both a full list cache and a `byId` map cache, making `/players/{id}` O(1) instead of O(n) — eliminates full `PlayerArray` scan on every individual lookup
- `PlayerStateToTable` is now fully wrapped in `pcall` with validity guards on every TArray access; pawn rotation read is additionally `pcall`-wrapped so a single bad UObject doesn't take down the server
- Disabled vehicle parts setting in `HandleSpawnVehicle` — `ExecuteInGameThreadWithDelay` block was not working reliably and has been commented out

### [server/v0.38.0-rc6] — 2026-04-21

#### Fixed
- `getInFlight` counter leak in unified async dispatch: response loop and timeout cleanup now decrement the throttle counter for **all** HTTP methods, not just GET/HEAD — prevents `503 Server busy` after 10 mutating requests

### [server/v0.38.0-rc5] — 2026-04-21

#### Changed
- Unified async dispatch for all HTTP methods (GET/HEAD/POST/PUT/PATCH/DELETE) — all requests now use fire-and-forget `ExecuteInGameThread` with `pendingResponse` polled by the async thread
- Global request throttle (`maxInFlight`/`inFlight`) replaces the previous GET-only throttle, applying to all methods equally

#### Removed
- `ExecuteInGameThreadSync` blocking spin-wait path for mutating HTTP methods — no longer needed since all dispatch is now async

### [server/v0.38.0-rc4] — 2026-04-21

#### Fixed
- Webserver stalls under GET load: added `maxClients` (64) connection cap, `maxGetInFlight` (10) GET throttle, and 15 s session age timeout to prevent `FD_SETSIZE` exhaustion and game-thread queue flooding
- `GetPlayerStates()` now caches the full player list for 1 s, eliminating redundant UObject property access on every concurrent GET request

#### Changed
- `LoopAsync` poll interval restored to 1 ms for responsive request dispatch

### [server/v0.38.0-rc3] — 2026-04-21

#### Fixed
- C++ `EnqueueWebhookEvent` compile errors: `lua_value_to_json` and `lua_table_to_json_value` hoisted to file scope (nested function definitions are not valid C++)
- Stale `_gameThreadDepth` reference in GET dispatch caused nil arithmetic error, preventing `pendingResponse` from being set and causing GET requests to hang

#### Changed
- `ExecuteInGameThreadSync` now performs the real async→game-thread blocking dispatch with spin-wait timeout; used by the webserver dispatcher for mutating methods
- Removed all `ExecuteInGameThreadSync` wrappers from handler files (VehicleManager, PlayerManager, ServerManager, PropertyManager, CargoManager, ViewportManager) — handlers run directly on the game thread since the webserver centrally dispatches them

### [server/v0.38.0-rc2] — 2026-04-21

#### Fixed
- Deadlock when handlers internally call `ExecuteInGameThreadSync` after central game-thread dispatch — `_gameThreadDepth` is now incremented in the webserver's `ExecuteInGameThread` callback so nested calls execute inline

#### Changed
- Restored real `ExecuteInGameThreadSync` with `_gameThreadDepth` re-entrancy detection to prevent deadlocks in nested dispatch
- Webserver loop moved from `LoopInGameThreadWithDelay` back to `LoopAsync` — socket I/O no longer blocks the game thread
- GET/HEAD endpoints dispatch via fire-and-forget `ExecuteInGameThread`; mutating methods (POST/PUT/DELETE/PATCH) use blocking `ExecuteInGameThreadSync` with 5s timeout
- JSON stringify offloaded from game thread to async thread — all handlers now return Lua tables and the webserver stringifies centrally
- `EnqueueWebhookEvent` now accepts a Lua table directly instead of a JSON string, eliminating the Lua→C++ serialize/parse roundtrip that previously blocked the game thread

### [server/v0.37.5] — 2026-04-20

#### Changed
- Removed 500ms delay when setting vehicle parts on spawn — parts are now set synchronously

### [server/v0.37.4] — 2026-04-20

#### Added
- `EnqueueWebhookEvent` C++ function exposed to Lua — emits events directly to the C++ EventManager/SSE pipeline, bypassing the Lua webhook HTTP pipeline
- `ServerSendChat` hook now emits original (pre-mute) chat events via `EnqueueWebhookEvent` so the backend receives unmodified category and message
- `amc-backend` `ServerSendChat` webhook handler that processes chat messages (Discord forwarding, command execution, SSE bot events, chat log) with original category from the event payload
- Chat dedup between webhook and log pipelines: webhook-processed messages are skipped in the log handler via cache-based dedup

#### Changed
- Muted players' chat is now redirected based on mute type: soft mute → SmallArea (7), hard mute → Company (2)
- `MuteFor` parameter replaces `MuteUntil` in the mute endpoint payload (input is a duration, not a timestamp)
- `Hard` boolean parameter added to mute endpoint — defaults to false (soft mute)
- Removed `ChatManager.lua` `RegisterEventHook("ServerSendChat", ...)` — event emission is now handled by the Lua `ServerSendChat` hook directly via `EnqueueWebhookEvent`

### [server/v0.37.3] — 2026-04-20

#### Added
- Player mute system: hook `ServerSendChat` to redirect muted players' chat from Normal (0) to Company (7)
- `DELETE /players/*/mute` endpoint to unmute a player
- `GET /players/muted` endpoint to list currently muted players
- `IsPlayerMuted`, `MutePlayer`, `UnmutePlayer`, `GetMutedPlayers` helpers with expiry support

#### Changed
- `HandleMutePlayer` now returns JSON status and supports unmute via `MuteUntil: false/null`

### [server/v0.37.1] — 2026-04-20

#### Changed
- Restore `Net_Parts` reading in `PlayerVehicleToTable` — vehicle parts are now returned in `/player_vehicles/*/list?complete=true` responses again

### [server/v0.37.0] — 2026-04-19

#### Added
- Register `/vehicles/spawn` POST route (was missing, caused 404s from backend)
- Register `/world_vehicles/*/decal` POST route (was missing, caused 404s from backend)
- Re-enable vehicle parts setting on spawn via `ExecuteWithDelay(500ms)` with pcall error handling and validity checks, restoring display vehicle functionality

### [server/v0.36.3] — 2026-04-19

#### Added
- ServerRentHouse hook: extracts House data (HousegKey, HouseGuid, owner info, RentLeftTimeSeconds)
- ServerRentExtendHouse hook: extracts House data, Money (FMTShadowedInt64), and Seconds

#### Fixed
- CargoManager: adapt for new game version — `TimeSinceLastProduction` and `ProductionFlags` moved from `FMTProductionConfig` to new `FMTProductionStatus` struct
- CargoManager: add `Net_ProductionStatuses` serialization (Progress, ProductionSpeedMultiplier, ProductionFlags)
- CargoManager: guard `Net_Deliveries` access with validity check (field removed in new game version)

### [server/v0.36.2-rc1] — 2026-04-19

#### Added
- ServerSelectPolicePullOverPenaltyResponse hook now extracts SuspectCharacter data: Net_ResidentKey, CharacterGuid, AccountNickname, Net_CharacterFlags

### [server/v0.36.1-rc2] — 2026-04-19

#### Added
- House transfer endpoints: `POST /houses/{guid}/transfer/direct`, `direct_extend`
- House rent extend endpoint: `POST /houses/{guid}/rent/extend` (no player controller needed)
- `FindHouseByGuid` and `FindOnlinePCByCharacterGuid` helpers in PropertyManager
- `HouseGuid` field in `/houses` response

#### Changed
- Webserver wildcard pattern changed from `.*` (greedy) to `[^/]*` (single segment) — fixes multi-segment wildcard route matching

### [server/v0.36.1-rc1] — 2026-04-19

#### Fixed
- ServerSignContract: switched from pre-hook to post-hook so the new ContractInProgress is in the Companies array when traversed
- ServerSignContract: match CIP by contract data (Item, Amount, CompletionPayment) instead of picking the last element by position — eliminates wrong-GUID duplicates
- Removed Lua isPostHook hardcode for ServerSignContract (C++ post-hook handles GUID resolution)

### [server/v0.36.0-rc1] — 2026-04-12

#### Changed
- **Webserver loop migrated to game thread**: replaced `LoopAsync` with `LoopInGameThreadWithDelay`, eliminating all `socket.sleep`-based spin-wait synchronization
- `ExecuteInGameThreadSync` is now a transparent passthrough (direct inline call) since handlers already run on the game thread
- `AssetManager.SpawnActor` no longer uses a spin-wait polling loop; calls `LoadAsset`/`SpawnActor` directly on the game thread

#### Removed
- `Sleep()` helper and its `socket` require from `Helpers.lua`
- `procAmount` / `MOD_SERVER_PROCESS_AMOUNT` env var usage in webserver (no longer needed)
- Spin-wait loop in shared `MTHelpers/Execution.lua`

### [server/v0.35.0-rc4] — 2026-04-11

#### Fixed
- ExecuteInGameThreadSync: added optional `label` and `maxMs` parameters; returns `false` on timeout and logs a WARN (prevents indefinite async thread stalls)
- All Lua webserver handlers that read UObject properties now return HTTP 503 when the game thread does not respond within the time budget (instead of silently returning empty/nil data)
- HandleGetPlayerStates, HandleGetParties: wrapped in ExecuteInGameThreadSync (200ms / 100ms)
- HandleGetPlayerVehicleDecal, HandleDetachPlayerVehicle: wrapped in ExecuteInGameThreadSync (200ms)
- HandleGetVehicleCargos: wrapped in ExecuteInGameThreadSync (300ms); full vehicle chain and nested TArray traversal moved to game thread
- HandleGetServerState, HandleSetServerConfig, HandleGetPolicePatrolAreas: wrapped in ExecuteInGameThreadSync (100ms / 200ms / 150ms)
- VehicleManager: removed three unsafe Net_Parts ForEach iterations from the async thread (primary EXCEPTION_ACCESS_VIOLATION crash sites)

### [server/v0.35.0-rc3] — 2026-04-11

#### Fixed
- ServerLoadCargo: switched from pre-hook to post-hook to avoid racing with FAsyncLoadingThread during rapid successive cargo loads
- ServerLoadCargo: added UObject flag validation (RF_BeginDestroyed, RF_NeedLoad, AsyncLoading, PendingKill) before reading cargo properties

### [server/v0.35.0-rc2] — 2026-04-11

#### Removed
- Disabled ServerLoadCargo C++ hook to mitigate FAsyncLoadingThread crash (EXCEPTION_ACCESS_VIOLATION during rapid successive cargo loads)

### [server/v0.35.0-rc1] — 2026-04-08

#### Added
- C++ hooks for event system: ServerAddEvent, ServerChangeEventState, ServerPassedRaceSection, ServerRemoveEvent, ServerJoinEvent, ServerLeaveEvent
- Events now flow through SSE /events/stream pipeline (replacing Lua webhook POSTs)
- ServerChangeEventState post-hook traverses AMTEventSystem::Net_Events for full event data
- ServerAddEvent extracts full FMTEvent struct including players, race setup, and waypoints

### [server/v0.34.0-rc8] — 2026-04-08

#### Added
- Exposed `Net_bAFK` field in `/players` endpoint response

### [server/v0.34.0-rc7] — 2026-04-05

#### Added
- ServerEnterVehicle hook with seat info and current driver's CharacterGuid

### [server/v0.34.0-rc6] — 2026-04-05

Re-release for test container deployment (no server-side code changes since rc5).

### [server/v0.34.0-rc5] — 2026-04-05

#### Changed
- Teleport: bypass suspect gate with force flag using K2_SetActorLocation + ClientTeleportedCharacter

### [server/v0.34.0-rc4] — 2026-04-04

#### Added
- Experimental aimed impulse endpoint (server-side physics)

### [server/v0.34.0-rc3] — 2026-04-04

#### Added
- Teleport and respawn hooks
- Drive info included in vehicle check response

### [server/v0.34.0-rc2] — 2026-04-04

#### Added
- ServerDespawnCargo hook

### [server/v0.34.0-rc1] — 2026-04-04

#### Added
- Clear vehicle cargo endpoint

---

## Client

### [client/v0.9.4] - 2026-12-21

Live chat panel follow-up: reads like in-game chat, and the translation sits tight under its line.

#### Changed
- `overlay/src/ui.rs`: the chat list now runs oldest-first top to bottom and sticks to the newest line. Each `HH:MM name message` row is one `LayoutJob` label instead of a `horizontal_wrapped` row, so the translated line sits directly under its message (18 px gap, was 38 px).

### [client/v0.9.3] - 2026-12-20

Admin overlay gains a live game-chat panel fed by the backend's chat SSE stream.

#### Added
- `overlay/src/chatfeed.rs`: background thread holds the backend SSE chat stream (`GET /api/v1/chat/stream/?target=en`), parses `data:` JSON lines into a bounded 200-line ring buffer and reconnects with 3→60 s backoff; the render frame only reads a snapshot.
- `overlay/src/ui.rs`: admin-only **Live chat** panel (dock tile 💬) with fixed-height scrolling rows showing `HH:MM name message` and the translated line underneath, newest first. Exempt from the "waiting for the Lua mod" gate since it needs no bridge.
- Overlay font fallbacks (`install_style`) for the Windows CJK/Thai faces (`msyh.ttc`, `YuGothM.ttc`, `malgun.ttf`, `leelawui.ttf`) so Chinese/Japanese/Thai chat renders instead of tofu boxes.

### [client/v0.9.1] - 2026-12-12

Players panel fixes: the report no longer draws two scrollbars, its sections are
tabs instead of one long scroll, and both columns are the same height.

#### Fixed
- `players_ui`/`report_tab`: the Report tab wrapped its body in a `ScrollArea`
  and the report card put the document in a second one, so the panel drew two
  vertical handles 24 px apart (one reporting an almost-full thumb). The report
  now renders straight into the column and the card owns the only scroller.
- The Players panel kept the position it was given in its first frames, so a
  report landing after the panel opened grew the window over the Vehicles panel
  below it. The card now fills a fixed `TAB_H` region, and the panel height no
  longer depends on how long the report or the roster is.

#### Changed
- Report sections are tabs: **Summary | Parts | Mods** replaces the single
  scrolling document. Summary is the document's first section in either mode, so
  it needs no fetch; Parts and Mods are the backend's `mode=parts|mods` and
  refetch on switch. Title and subtitle stay pinned above the tab's scroller.
- The player list caps at `LIST_H` (340) and the report region is held to the
  same height, so a long roster scrolls inside its cap and the details card is
  as tall as the list beside it.

### [client/v0.9.0] - 2026-12-12

The overlay's commands and state move to a C++ host mod, so the admin panel no
longer waits on a named-pipe round trip. The pipe remains only for RaceCam, and
every path falls back to it when the mod is not installed.

#### Added
- `MotorTownClientMods`: a client-side UE4SS C++ mod that hosts the egui overlay. It owns a command queue and drains it from an engine-tick callback, so teleport, emote and admin chat reach the game through a function call instead of a named-pipe round trip, a JSON encode/parse pair and a 50 ms Lua poll. The C++ tick does nothing until work arrives (one atomic load). The pipe remains only as a fallback path: every command goes through the host queue, and all state — settings, identity, the aim sample, the RaceCam status, the teleport list and Lua events — is published in the snapshot.
- Overlay ownership moves to the C++ mod, which `LoadLibraryW`s `ue4ss/Mods/MotorTownClientMod/overlay/mt_overlay.dll` and hands it a `MtHostApi` table (`enqueue` / `read_state` / `set_flags`, `mt_client_api.h`). Lua's `package.loadlib` is skipped while the host reports the overlay active, so the DLL is mapped once (one DXGI hook, one pipe pair). Removing the mod from `mods.txt` restores the previous Lua-only path unchanged.
- Teleport, emote and admin chat are ported to the direct path (`PC:ServerSendChat` via `ProcessEvent`), and every other command kind is dispatched to Lua on the same tick, so the overlay never waits for a pipe round trip. The pipe stays as the fallback when the C++ mod is not installed.
- Two build targets from one source (`client-src/`): `MotorTownClientMods` (admin) and `MotorTownClientModsPlayer`, which compiles `MT_CMD_CHAT` out so a player zip cannot carry admin actions. The package ships the matching one as `ue4ss/Mods/MotorTownClientMods/dlls/main.dll`. Both list *before* the Lua mod in `mods.txt` / `mods.json`, so the host is attached before `OverlayBridge` asks for it.
- `MTClient` Lua table (`OverlayActive`, `ApiVersion`, `Enqueue`, `Stats`), registered into `MotorTownClientMod`'s Lua state on every start — including after a hot reload, which creates a fresh state.
- `MTClient.GetSetting(name)` / `MTClient.SetSetting(name, value)` in `MotorTownClientMods`. The host validates and clamps every value with the same rules `Shortcuts.lua` uses, so a value set from the admin panel and the same value set by a keybind cannot disagree.
- The six impulse settings are published in the host's state snapshot, and the overlay reads them from there instead of from the pipe reply.
- `MTClient.SetAim(class, distance_m, mass_kg)` / `MTClient.WantsAim()`: Lua keeps the centre line trace (UEPseudo ships `FHitResult` as an empty struct, so a C++ trace would mean hand-coding the engine layout and re-deriving it on every game patch) and pushes the three sampled values into the host, which publishes them in the state snapshot the overlay reads. The meter no longer waits for a pipe reply.
- The overlay requests the aim trace for a **pinned** Impulse panel too, not only while a menu is open, so the meter keeps updating with the overlay closed — the stale-meter bug the Lua-only path had.
- Host command dispatch: the overlay queues **every** command on the host, and kinds without a C++ body run in Lua on the same game-thread tick through `__MTCommandDispatch` (the pattern the server's `LuaHttpServer` already uses). The aimed actions (impulse, despawn, door, engine) and the three RaceCam triggers therefore no longer wait for a pipe round trip.
- The aimed actions keep their Lua bodies on purpose: they own the centre line trace, the class checks and the RPC parameter shapes, and UEPseudo ships `FHitResult` as an empty struct — porting them would mean hand-coding the engine layout and moving `pcall`-guarded code into a path where a mistake kills the game. Dispatch gives the latency win without that risk.
- `on_lua_stop` disconnects the dispatch pointer, so a hot reload cannot leave the tick calling into a torn-down `lua_State`.
- The three remaining reply-only values moved into the host snapshot: the RaceCam status blob (`MTClient.SetRaceCamStatus`), the teleport point list (`MTClient.SetTeleportPoints`) and Lua→overlay events (`MTClient.PushEvent`, drained by the overlay each frame with a sequence number so nothing is missed and nothing repeats). `MT_API_VERSION` is now 2; the size asserts on both sides moved to 2400 bytes.

#### Fixed (in-game and review rounds)
- **The six settings, the guid and the aim sample never worked over the host.** `LuaMadeSimple`'s `get_string` / `get_number` / `get_integer` *remove* the stack slot they read, so `SetSetting(name, value)` consumed the name first and then looked for the value in an already-removed slot: every call failed validation, the host stayed unseeded, and the Impulse panel opened with no mode, direction, origin or right-click selection and a strength of 0. `SetAim` read the distance as the mass, `SetIdentity` always sent an empty guid, `PushEvent` and `Enqueue` were off by one. All of them read their arguments highest index first now.
- `MTClient` was registered into UE4SS's shared `main_lua` state instead of the calling mod's state, so `OverlayBridge` never saw the table.
- A `LuaMadeSimple` table defaults to `m_has_userdata = true`, which pushes functions as `LuaFunctionType::Local`; every `MTClient.X()` call then raised "requires userdata as param #1". `set_has_userdata(false)` makes the table a plain namespace.
- The C++ identity read is removed: a `FString` returned through `ProcessEvent` is not ours to destroy, and the guid struct property never resolved. Identity stays Lua's and is pushed with `MTClient.SetIdentity`.
- `load_overlay` no longer calls `FreeLibrary` on a refused attach — `DllMain` has already installed the DXGI hook and started the pipe thread. `MTClient.OverlayLoaded()` lets the bridge skip a redundant `package.loadlib`.
- `mt_overlay_attach` returns `0` on every refusal and the version only on success, so a half-attached host cannot look healthy.
- `SampleAimNow` was called before its declaration, which broke the no-host fallback on every tenth poll.
- The RaceCam gate ignored `enableRaceCam`, so an admin with RaceCam disabled still opened and polled the pipe.
- `config.json` was written once per frame while dragging a slider. Writes now use `RetriggerableExecuteInGameThreadWithDelay` (500 ms after the last change) and flush when the panel closes, and the getters read a pending value first so the impulse force, the right-click action and the cycle key use the value the slider shows.
- The debounce takes its handle from `MakeActionHandle()` rather than a fixed number: UE4SS allocates delayed-action handles from one counter shared by every mod and the retrigger lookup matches on the handle alone, so a hard-coded value could reset another mod's timer. If the retrigger call fails (no engine-tick hook) the change is written immediately and the reason is logged once.
- The menu-close flush fires only on the falling edge of `MT_WANT_VISIBLE`, not on any flag change, and the player build defines the dispatch stub so a menu close no longer logs a warning there.
- The per-tick queries (`OverlayActive`, `WantsVisible`, `WantsAim`) logged every call — 1,500 lines in two minutes. They are silent, `OverlayBridge` memoises the probes, and `publish_state` / `SetAim` log only on change.
- RaceCam's "Dropped Files" list is re-sent to a freshly connected Lua state, so a hot reload no longer leaves the panel empty.

#### Changed
- Cursor visibility has one owner: the overlay pushes `MT_WANT_VISIBLE`, the tick sets `bShowMouseCursor` on change, and Lua's poll no longer writes it while the host owns the overlay (two writers could disagree for a frame).
- Verbose tracing is a `MT_CLIENT_VERBOSE_LOG` CMake option, OFF by default (`MT_CLIENT_VERBOSE=1` at configure time turns it on for a debug build). It never touches UE4SS's global log level, which every other mod shares.
- The player's controller is resolved by walking `engine → GameViewport → World → OwningGameInstance → LocalPlayers[0] → PlayerController` instead of `UObjectGlobals::FindFirstOf`, which scans the whole GUObjectArray (~110 ms over 1.16M objects) on the game thread for every command and every cursor change.
- The RaceCam inbox `read_dir` moved to its own thread with a cached, change-detected list, so building a pipe reply can no longer stall the game thread on a slow disk or a large inbox.
- Local packages are named `MotorTownClientMod-<ver>-dev.<sha>.<YYYYMMDD-HHMM>-<variant>.zip` (`.#package-client-all-dev`), so a test build cannot be mistaken for a published release.
- One value for the impulse settings: the C++ host owns the runtime value, and the admin panel, the keybinds and Lua all read the same number (Lua's getters see a pending change immediately). `config.json` remains the persistence layer and is still written only by Lua's `ModConfig` — a single writer, so a lost-update race between the two paths is impossible.
- `Shortcuts.lua` pushes every persisted setting into the host at load and on each write, and re-seeds on `OverlayBridge.Init` because a hot reload can load `Shortcuts` before `MTClient` exists. Without the host installed it is a no-op and the Lua path is unchanged.
- The settings commands (`MT_CMD_SET_*`) are now handled on the host's tick drain, so an overlay that enqueues them directly gets the same validation as the Lua path.
- The state snapshot bumps `seq` only when a setter ran, so the overlay can tell a new snapshot from a repeat without diffing every field.
- The bridge poll is adaptive: with no menu open, no pinned aim meter and no queued events, the round trip (JSON encode plus a blocking write and read) happens every fifth tick — ~4/s instead of 20/s. Any of those three states restores the 50 ms cadence, so a slider drag and a pinned panel keep their latency. With every command now on the host queue, the pipe carries state only.

#### Fixed
- `nix run .#configure-client` failed with `SCCACHE_PATH: unbound variable` on any machine that does not export it: the generated `toolchain.cmake` heredoc is unquoted, so a bare `$SCCACHE_PATH` inside a comment was expanded by the generating shell under `set -u`. The dollars in that comment are escaped now.
- Changing an impulse mode or strength in the admin panel snapped back to the previous value for one poll before settling. A reply carries state built before Lua applies the queued command, so the merge now skips any setting whose command is still pending.
- Switching impulse mode or dragging the strength no longer depends on the pipe reply arriving after the change: the panel reads the value the host just accepted, so the one-poll snap-back is gone at the source rather than being suppressed in the merge.

### [client/v0.8.0] - 2026-12-10

#### Added
- The admin panel is the redesigned overlay, drawn by the design's own `ui.rs` rather than a hand-rebuilt approximation: dock with Impulse, Vehicle Builder, Vehicles, Players, Command Log and World Builder panels. The old palette/icon-atlas modules are gone; the UI file carries its own theme and dock glyphs.
- The Players panel reads `https://server.aseanmotorclub.com/api/v1/players/`, a backend proxy of the mod's live player table (`PlayerName` + `CharacterGuid`). The old source was `{modApiUrl}/players`, and `modApiUrl` is the mod's HTTP API on the game server's loopback — on a player's PC that addressed their own machine, giving "Player list unavailable … Connection Failed" and a one-entry list with no GUID to report on.
- The report window renders the backend's document for every case, including "no active vehicle" and "unknown character", so the panel explains the state instead of showing a status code.

#### Fixed
- HUD self name, aimed actor and the player list no longer flash in and out. Lua polls its state keys on different cadences (aim trace ~500 ms, identity every few seconds); the DLL replaced the whole state on each poll, resetting anything not sent in that tick to its default. State is now merged field by field.
- The parts report no longer reads as a failure for a player who is simply on foot: the endpoint answers 200 with a document naming the reason, and a 404 from it now means a wrong URL.
- Character GUID lookup is case-insensitive, so a GUID whose casing differs from the store no longer reads as an unknown character.

### [client/v0.7.1] - 2026-12-05

#### Fixed
- `Install-AMCAdminMod.ps1` resolves a plain game root (`<...>\Motor Town\MotorTown`) to `Binaries\Win64`. It previously fell through to `return $Root` when no candidate matched and installed a complete duplicate `ue4ss\` tree plus `dwmapi.dll` one directory above the game binaries, reporting `INSTALL OK` while leaving the real install untouched. A path that is not a Win64 folder now fails loudly.
- The installer merges `ue4ss\Mods\mods.txt` instead of overwriting it, so reinstalling no longer drops mod lines the operator added by hand.

### [client/v0.7.0] - 2026-11-29

#### Added
- Auto Heli: a fourth Auto Director mode for free roam. It keeps the Heli shot locked and rotates the followed driver on a time-weighted activity score (nearby group, in a vehicle, moving, not `bAFK`), changing target at most once every 10 s with immediate switch on AFK/disconnect. Streamed-in players are preferred as targets while out-of-relevancy neighbours still count toward the group score. The panel badge shows the winning factors and the next-cut countdown.

#### Fixed
- Auto Heli now refuses to run while an event is loaded instead of silently replacing the race director: it rotates nothing and names the reason, so a free-roam mode can never take over a race.
- A panel driver click (or `select` command) for a name that has already left the roster is refused before any UE4SS object resolution, instead of walking `PlayerArray` for a player who disconnected since the panel fetched the list — the window that faults inside `UE4SS ProcessEvent` with an uncatchable access violation.
- The roster sampler no longer loses driving players: a player whose `PawnPrivate` is an `AMTVehicle` is reported as `in_vehicle` (previously always false), a character-only probe is no longer called as a method, and pawn positions are read through UE4SS `userdata` UFunctions instead of a `type(v) == "function"` guard that is never true on a live client.
- A pawn whose pose cannot be read no longer shadows its own `PlayerState`: the row degrades to the coarse ~1.5 Hz position instead of dropping out of the roster entirely.
- Auto Heli seeds a newly seen player from the mean of the already-smoothed candidates instead of its raw instantaneous score, so someone driving back into network relevancy can no longer win the shot on a one-tick spike.
- Auto Heli keeps its 10 s floor and the manual target override in an all-AFK lobby, where previously every candidate counted as ineligible and both gates were off by construction.

### [client/v0.6.3] - 2026-11-29

#### Added
- RaceCam broadcast framing v2, telephoto trackside director, Auto Director, and opt-in Native Spectate adapter (#105).
- Fully automated, client-only `MTDrone` ViewTarget Anchor in RaceCam (`ClientSpawnDroneResponse` hook, hold-on-pawn during first-Arm spawn, `1e9` limits, O(1) `DroneHUD` hide, `K2_TeleportTo` + `ServerSetDroneMovement` tracking, auto-respawn on battery expiry, automatic teardown on Stop/Panic/Rehearsal/Native Spectate) (#107).

#### Changed
- RaceCam `/api/state` now caches the target roster for 2.5 s using a single-pass O(1) `GameState.PlayerArray` walk without `FindAllOf`/`FindFirstOf` fallbacks, and the panel background poll interval is relaxed from 700 ms to 1500 ms to eliminate Game-Thread hitches (#108).

#### Fixed
- Prevented client crashes when a followed player disconnects mid-shot by guarding UE4SS `userdata` `IsValid` and `IsActorBeingDestroyed()` before dereferencing cached target UObjects (#107).
- Isolated the `IsActorBeingDestroyed` check inside `shot_engine.lua`'s `is_live()` so non-`AActor` UObjects (`UWorld`) stay valid and `GameState.PlayerArray` populates the panel roster cleanly (#109).
- Guarded `streamed_pawn()`, `ps_name()`, and `pawn_name()` with `is_live()` and removed the `ps:GetPawn()` UFunction call in `streamed_pawn()` (reading `ps.PawnPrivate` directly) to prevent `UE4SS+0x456d6` access violations when a `PlayerState` in `PlayerArray` tears down (#111).

### [client/v0.6.2] - 2026-11-28

#### Added
- RaceCam local broadcast camera panel (#84), network camera smoothing, full-server roster, and Broadcast Desk v2 (#98).
- Stable semantic version files (`VERSION` / `SERVER_VERSION`) and single-run automated releases from `master` merges (#101, #102).

#### Fixed
- Removed arrest shortcut from client mod (#100).

### [client/v0.6.1-rc4] - 2026-11-26

#### Fixed
- Replaced 1 s `FindFirstOf("MotorTownGameState_C")` full `GUObjectArray` scan in `ClientScripts/RPRestrictions.lua` with O(1) `GetCachedWorld().GameState`, and guarded the 1 s loop with a single `IsRPPlayer()` check (#78).
- Added cached `GetCachedWorld()` in `ClientScripts/Helpers.lua`, replaced `UEHelpers.GetWorld()` in `/spawn_vehicle` (`ClientScripts/Commands.lua`), and removed unused `Sleep`/`ExecuteInGameThreadSync` (#78).
- Guarded boot `FindFirstOf("W_RoadSideService_C")` behind `IsRPPlayer()` in `ClientScripts/RoadsideServiceFilter.lua`, skipped redundant `LoadAsset` in `ClientScripts/ModManager.lua`, and nil-guarded `CancelDelayedAction` in `EmoteWidget.lua` and `TeleportWidget.lua` (#78).

### [Unreleased]

#### Added
- `SERVER_VERSION` is the server's source of truth for its stable version; `VERSION` is now the client's stable version without an RC suffix. `scripts/check_version.py` validates both files and release tags. RC tags remain valid only as explicit prereleases.
- `VERSION` is the single source of truth for the client version. Generated `ClientScripts/BuildConfig.lua` supplies it to `Statics.lua` at package time; git tags only trigger the release and must match the file.
- `nix run .#package-client-all` builds both distributable variants in one command: `MotorTownClientMod-<version>-admin.zip` and `MotorTownClientMod-<version>-player.zip`. `nix run .#build-overlay -- player` compiles the DLL without admin UI.
- Static build guard: the player package physically excludes admin shortcuts, commands, bridge and vehicle/integrity modules, replaces them with player-only implementations, and fails the build if admin symbols leak. The Rust overlay uses a default-on `admin` cargo feature that the player DLL disables.

### [client/v0.6.0] — 2026-11-23

#### Added
- egui overlay (`overlay/` Rust crate, `OverlayBridge.lua`): DXGI Present-hook windows for Teleport + Emotes (Tab / `tpmenu`) and an admin panel (Ctrl+Shift+F10 / `adminpanel`). The DLL consumes its own keys and clicks, unlike the UMG widgets; window positions persist in `mt_overlay_layout.json`. Teleport points are fetched by the DLL from the server API with TeleportManager names as fallback. Configurable with `useEguiOverlay` (default true); without the DLL the UMG widgets still load.
- Config-driven impulse settings (`impulseStrength`, `impulseMode`, `impulseSpeedKmh`, `impulseDirection`, `impulseOrigin`, `rightClickAction`) shared by the keyboard shortcuts and the overlay admin panel. Ctrl+Shift+RMB now follows the selected right-click action.
- `nix run .#build-overlay` builds `mt_overlay.dll` with the cross-compile toolchain; `package-client` bundles it when present.

#### Fixed
- `main.lua` / `ModConfig.lua` resolved the game root with `io:popen("cd")` (bad self on Windows) when `PWD` was unset, aborting the whole client mod at load. Both now use `ModPath.game_root()`.
- `client-signatures/FText_Constructor.lua` updated for Motor Town 0.7.20: the carried 0.7.19 pattern matched 0 addresses on the current client, so UMG FText construction could fail. Pinned to the single 0.7.20 constructor (re-derive on the next game update).

### [client/v0.4.0] — 2026-08-29

#### Added
- Engine toggle shortcut (`Ctrl+Shift+E`) — raycast the aimed vehicle and stop/start its engine via `ServerSetEngineColdState` (admin-gated, reversible).

#### Fixed
- Generated proxy stubs (`dwmapi.dll`) now jump indirect through `mProcs` (`QWORD PTR`). llvm-ml mis-assembled the previous form into direct jumps that executed function pointers as code, crashing UE4SS on the game's first dwmapi call — every client release up to and including v0.3.3 shipped a broken proxy.

### [client/v0.3.3] — 2026-05-14

#### Added
- Despawn shortcut now trashes `MTBreakable` actors via `ServerTrashItem` (Ctrl+Shift+RMB on breakable objects).

### [client/v0.3.0] — 2026-04-29

#### Added
- `/spawn_vehicle2` (`/spv2`) command — spawns saved vehicles via native `ServerSpawnVehicle` RPC. Requires VehicleKey (re-save old configs with `/save_vehicle` to populate it).
- `BuildSpawnParams` and `GetVehicleKeyFromAssetPath` exports in VehicleSaveSpawn module.
- Client CI release pipeline (`nix-client-release.yml`) — automated build and GitHub release on `client/v*` tags.

#### Changed
- Removed SatNav PoC (`/satnav`, `/nav` commands, `Ctrl+Shift+N` keybind) — deleted `SatNav.lua`.
- RP tag detection now matches `[R1]`, `[R*]`, etc. in addition to `[RP]` (RPRestrictions, RoadsideServiceFilter).
- Vehicle serialization uses counter-based indexing instead of `table.insert` for performance.
- Simplified main.lua requires — removed unused `json`, `config`, `viewportManager` locals.

#### Fixed
- Wrong import in main.lua: `RoadsideServiceFilter` → `RPRestrictions`.
- Asset path parsing strips `BlueprintGeneratedClass` prefix (not just `Class`).
- `VehicleDecalLayerToTable` uses namespaced `types.ColorToTable` / `types.Vector2DToTable` / `types.RotatorToTable`.
- `TableToItemInventory` handles nil input and nil `Slots` safely.
- `VehiclePartToTable` guards `IsUObjectSafe` as optional global to avoid crash when unavailable.
- BPModLoaderMod/BPML_GenericFunctions path in `package-client` uses Nix store interpolation instead of hardcoded `$HOME/Downloads`.

### [client/v0.2.12] — 2026-04-22

#### Added
- Single-player vehicle save/spawn commands (`/save_vehicle [name]`, `/spawn_vehicle [name]`) with aliases `/sv` and `/spv` — stores vehicle config (asset, paint, decals, parts) as local JSON in `saved_vehicles/`
- `VehicleSaveSpawn` client module: pure client-side serialize/deserialize with direct `world:SpawnActor` and server RPC application (no networking)
- Quick-save keybind: `Ctrl+Shift+F5` saves the current vehicle to `saved_vehicles/quicksave.json`
- Shared `VehicleSerialization` module extracted from server `VehicleManager.lua` for bidirectional customization/decal/part serialization

### [client/v0.2.11] — 2026-04-08

#### Fixed
- Correct cargo class path from `AMTCargo` to `MTCargo` (fixes cargo despawn for Blueprint subclasses like TrashBag)
- Use `ServerTrashItem` RPC for item despawn instead of client-only `K2_DestroyActor` (replicates on dedicated servers)

---

### [client/v0.2.10] — 2026-04-07

#### Added
- Despawn selection dialog (Ctrl+Shift+D): modal widget with Current / All / Others vehicle despawn options

---

### [client/v0.2.0] — 2026-04-06

#### Added
- IntegrityChecker: reads local vehicle tire physics (FMTTirePhysicsParams) on vehicle entry and reports to backend for anti-cheat monitoring (observe-only PoC)
- Aimed despawn shortcut: toggle nearest vehicle door when aiming at a vehicle instead of despawning

### [client/v0.1.0] — 2026-04-05

Initial client mod release.

#### Added
- Teleport dialog shortcut (Ctrl+Shift+T) — opens text input, delegates to teleport manager
- Ctrl+Shift+LMB alias for aimed impulse
- Ctrl+Shift+X aimed despawn shortcut
- Ctrl+Shift+I aimed impulse shortcut
- Police arrest keyboard shortcut (configurable)
- Gamepad arrest shortcut using IsInputKeyDown polling (100ms tick)

#### Changed
- Refactored gamepad shortcut from InputKey hook to IsInputKeyDown polling for reliable combo detection
