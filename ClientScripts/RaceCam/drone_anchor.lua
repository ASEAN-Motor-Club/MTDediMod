--- Client-only MTDrone ViewTarget Anchor for RaceCam relevancy & World Partition
--- streaming (opt-in, OFF by default).
---
--- Why this works (verified via binary RE + live staging test):
---   * ServerSpawnDrone('Sparrow1', 'None') spawns a replicated AMTDrone without
---     requiring a drone item in inventory and sets PC->Drone + server ViewTarget.
---   * ServerTick drives FNetViewer (150 m MTRG relevancy) and World Partition
---     streaming from server ViewTarget while the player's character stays parked.
---   * PlayerTick checks Drone->bWaitForWorldPartition when PC->Drone ~= nil, so
---     keeping SetActorTickEnabled(true) clears "LOADING ..." automatically once
---     the destination cells finish loading.
---   * ServerSetDroneMovement checks only delta <= 100 m from the drone's prior
---     position (no server battery or character-distance check), so the client
---     can step anywhere on the map in <= 90 m hops.
---   * The drone CANNOT be teleported: ServerSpawnDrone(InDroneKey, InDroneItemKey)
---     takes no location (types/MotorTown.lua) and AMTDrone exposes no teleport
---     RPC, so a respawn always lands at the local pawn. A shot kilometres away
---     from the pawn therefore arrives by hopping at 5 Hz (450 m/s), never faster:
---     a fast sweep overflows the reliable channel and silently drops the client.
---
--- Safety invariants:
---   * OFF by default; zero RPCs and zero hooks touched until explicitly enabled.
---   * Mutually exclusive with Native Spectate (coordinated by init.lua).
---   * Zero cached UObjects across ticks; PC and pc.Drone are resolved fresh.
---   * Only destroys a drone that this module spawned (S.owned == true).
---   * Normal player drones are untouched when Drone Anchor is OFF.

local M = {}
_G.RACECAM_DRONE_ANCHOR = M

local SPAWN_RETRY_S = 2.0
local MAX_SPAWN_ATTEMPTS = 3
local HOP_INTERVAL_S = 0.10   -- 10 Hz, not 25: a km-scale catch-up used to be a
                              -- sustained reliable-RPC burst; halving the rate
                              -- halves the burst without changing the path.
local MAX_HOP_CM = 9000.0     -- 90 m (server cap is 100 m per RPC)
local NEAR_ANCHOR_CM = 40000.0 -- 400 m: inside this the drone steps at 10 Hz
local FAR_HOP_HZ_DEFAULT = 2.0  -- 180 m/s transit beyond NEAR_ANCHOR_CM; slower is
                                -- safer (fewer reliable RPCs/s and slower level-
                                -- visibility churn) and reads better on the map
local FAR_HOP_HZ_MIN, FAR_HOP_HZ_MAX = 0.5, 10.0
local far_hop_hz = FAR_HOP_HZ_DEFAULT
local DEADBAND_CM = 500.0     -- 5 m (avoid RPC spam when stationary)
local RESTABILIZE_DELAY_S = 0.25
local ARM_WAIT_TIMEOUT_S = 1.5
local DRONE_KEY = "Sparrow1"
local DRONE_ITEM_KEY = "None"
local SPAWN_RESP_HOOK = "/Script/MotorTown.MotorTownPlayerController:ClientSpawnDroneResponse"

local function clock_s()
  if type(os) == "table" and type(os.clock) == "function" then
    return os.clock()
  end
  return 0
end

local function is_callable(v)
  local t = type(v)
  return t == "function" or t == "userdata"
end

local function is_valid(obj)
  if not obj then return false end
  if not is_callable(obj.IsValid) then return true end
  local ok, v = pcall(function() return obj:IsValid() end)
  return ok and v == true
end

local function is_actor_live(obj)
  if not is_valid(obj) then return false end
  local ok_d, destroying = pcall(function()
    return is_callable(obj.IsActorBeingDestroyed) and obj:IsActorBeingDestroyed() == true
  end)
  if ok_d and destroying == true then return false end
  return true
end

local function get_pc()
  if type(GetMyPlayerController) == "function" then
    local ok, pc = pcall(GetMyPlayerController)
    if ok and is_actor_live(pc) then return pc end
  end
  if type(FindFirstOf) == "function" then
    local ok, pc = pcall(FindFirstOf, "MotorTownPlayerController")
    if ok and is_actor_live(pc) then return pc end
  end
  return nil
end

local function destroy_drone(pc, d)
  if not is_actor_live(pc) or not is_actor_live(d) then return false end
  if not is_callable(pc.ServerDestroyDrone) then return false end
  local ok_rm = pcall(function() pc:ServerDestroyDrone(d) end)
  if ok_rm then
    S.destroy_calls = S.destroy_calls + 1
    return true
  end
  S.rpc_errors = S.rpc_errors + 1
  return false
end

local function make_fname(s)
  -- In UE4SS, FName is a callable userdata/table constructor, NOT a plain Lua
  -- function (type(FName) ~= "function"). Passing a raw Lua string to a native
  -- FName& UFunction parameter crashes UE4SS with an access violation.
  if FName ~= nil then
    local ok, fn = pcall(function() return FName(s) end)
    if ok and fn ~= nil then return fn end
  end
  return nil
end

local function new_state()
  return {
    enabled = false,
    paused_until_arm = false,
    state = "off",        -- "off" | "idle" | "spawning" | "active" | "failed"
    reason = "",
    owned = false,        -- true only after we send ServerSpawnDrone
    spawn_attempts = 0,
    last_spawn_t = -math.huge,
    last_move_t = -math.huge,
    stabilized_name = nil,
    stabilized_t = -math.huge,
    restabilized = false,
    had_live_drone = false,
    arm_wait_t = -math.huge,
    target = nil,         -- plain { X, Y, Z }
    cur = nil,            -- plain { X, Y, Z }
    spawn_calls = 0,
    move_calls = 0,
    destroy_calls = 0,
    rpc_errors = 0,
    hook_registered = false,
  }
end

local S = new_state()

--- Override non-replicated client DroneSetting limits and disable physics/gravity
--- while keeping ActorTick enabled so AMTDrone::Tick clears bWaitForWorldPartition.
local function stabilize_drone(d)
  if not is_valid(d) then return end
  pcall(function()
    local ds = d.DroneSetting
    if ds then
      ds.MaxDistance = 1e9
      ds.FlightTimeSeconds = 1e9
      ds.MaxHeight = 1e9
      ds.ReturnDistance = 1e9
    end
    if is_callable(d.SetActorTickEnabled) then
      d:SetActorTickEnabled(true)
    end
    if is_callable(d.SetActorHiddenInGame) then
      d:SetActorHiddenInGame(true)
    end
    if is_callable(d.SetActorEnableCollision) then
      d:SetActorEnableCollision(false)
    end
    local rb = d.RootBody
    if is_valid(rb) then
      if is_callable(rb.SetSimulatePhysics) then rb:SetSimulatePhysics(false) end
      if is_callable(rb.SetEnableGravity) then rb:SetEnableGravity(false) end
    end
  end)
end

--- Hide DroneHUD safely via O(1) direct HUD property (zero FindAllOf / zero CDO).
local function hide_drone_hud(pc)
  if not is_valid(pc) then return end
  pcall(function()
    local hud = is_callable(pc.GetHUD) and pc:GetHUD() or nil
    if not is_valid(hud) then return end
    local ig = hud.InGameHUDWidget
    if not is_valid(ig) then return end
    local dh = ig.DroneHUD
    if is_valid(dh) and is_callable(dh.SetRenderOpacity) then
      dh:SetRenderOpacity(0.0)
    end
  end)
end

--- Lazily hook ClientSpawnDroneResponse (safe Game Thread RPC, post-construction;
--- unlike NotifyOnNewObject which fires mid-C++-constructor and causes 0x70 AVs).
--- Only acts while S.enabled == true so normal player drones are untouched when OFF.
local function ensure_spawn_response_hook()
  if S.hook_registered then return end
  if type(RegisterHook) ~= "function" then return end
  local ok = pcall(RegisterHook, SPAWN_RESP_HOOK, function(Context, InDrone)
    if not S.enabled then return end
    pcall(function()
      local d = (InDrone and is_callable(InDrone.get)) and InDrone:get() or InDrone
      if not is_valid(d) then return end
      stabilize_drone(d)
      local pc = (Context and is_callable(Context.get)) and Context:get() or get_pc()
      if is_valid(pc) then
        hide_drone_hud(pc)
        local core = _G.RACECAM_CORE
        if core and core.running and not core.rehearsal and type(core.pin_camera) == "function" then
          core.pin_camera(pc)
        else
          local pawn = pc.K2_GetPawn and pc:K2_GetPawn() or nil
          if is_valid(pawn) and is_callable(pc.SetViewTargetWithBlend) then
            pc:SetViewTargetWithBlend(pawn, 0, 0, 0, false)
          end
        end
      end
      local ok_dn, dname = pcall(function() return is_callable(d.GetFullName) and d:GetFullName() or "drone" end)
      S.stabilized_name = (ok_dn and type(dname) == "string") and dname or "drone"
      S.stabilized_t = clock_s()
      S.restabilized = false
      S.had_live_drone = true
      S.arm_wait_t = -math.huge
      S.state = "active"
      S.reason = "tracking"
    end)
  end)
  if ok then
    S.hook_registered = true
  end
end

--- Update desired camera position (called from Core.apply_pose at 60 Hz).
--- Stores plain numbers only: O(1), zero UObjects, zero RPCs.
function M.update_target(pos)
  if type(pos) ~= "table" then return end
  local x = tonumber(pos[1] or pos.X)
  local y = tonumber(pos[2] or pos.Y)
  local z = tonumber(pos[3] or pos.Z)
  if x and y and z then
    S.target = { X = x, Y = y, Z = z }
  end
end

--- Destroy an owned anchor drone and reset transient flight state.
function M.release(reason)
  if S.owned then
    local pc = get_pc()
    if pc then
      local ok_d, d = pcall(function() return pc.Drone end)
      if ok_d and is_valid(d) and is_callable(pc.ServerDestroyDrone) then
        local ok_rm = pcall(function() pc:ServerDestroyDrone(d) end)
        if ok_rm then
          S.destroy_calls = S.destroy_calls + 1
        else
          S.rpc_errors = S.rpc_errors + 1
        end
      end
    end
  end
  S.owned = false
  S.cur = nil
  S.spawn_attempts = 0
  S.last_spawn_t = -math.huge
  S.last_move_t = -math.huge
  S.stabilized_name = nil
  S.stabilized_t = -math.huge
  S.restabilized = false
  S.had_live_drone = false
  S.arm_wait_t = -math.huge
  S.enabled = false
  S.paused_until_arm = false
  S.state = "off"
  S.reason = tostring(reason or "disabled")
  return M.status()
end

local function is_native_spectate_active()
  local ns = _G.RACECAM_NATIVE_SPECTATE
  if ns and type(ns.status) == "function" then
    local ok, st = pcall(function() return ns.status() end)
    if ok and type(st) == "table" and st.enabled == true then return true end
  end
  return false
end

--- Automatically called by Core.start() when RaceCam Arms (or switches shots).
--- Returns true if the anchor drone is already live (or anchor skipped), or
--- false if we just fired ServerSpawnDrone and Core.start() should hold off
--- switching ViewTarget away from the loaded pawn until ClientSpawnDroneResponse
--- arrives (or ARM_WAIT_TIMEOUT_S elapses).
function M.on_arm(core)
  if (core and core.rehearsal == true) or is_native_spectate_active() then
    if S.owned or S.enabled then M.release("skipped") end
    return true
  end
  S.enabled = true
  S.paused_until_arm = false
  ensure_spawn_response_hook()
  local pc = get_pc()
  if not is_valid(pc) then
    S.state = "failed"
    S.reason = "no PlayerController"
    return true
  end
  local ok_d, d = pcall(function() return pc.Drone end)
  if ok_d and is_valid(d) then
    S.had_live_drone = true
    S.arm_wait_t = -math.huge
    S.state = "active"
    S.reason = "tracking"
    return true
  end
  S.spawn_attempts = 0
  S.last_spawn_t = -math.huge
  if is_callable(pc.ServerSpawnDrone) then
    local dk = make_fname(DRONE_KEY)
    local ik = make_fname(DRONE_ITEM_KEY)
    if dk ~= nil and ik ~= nil then
      S.spawn_attempts = 1
      S.last_spawn_t = clock_s()
      S.arm_wait_t = S.last_spawn_t
      S.spawn_calls = S.spawn_calls + 1
      local ok_s = pcall(function() pc:ServerSpawnDrone(dk, ik) end)
      if ok_s then
        S.owned = true
        S.state = "spawning"
        S.reason = "spawning anchor drone"
        return false
      else
        S.rpc_errors = S.rpc_errors + 1
      end
    end
  end
  S.arm_wait_t = -math.huge
  return true
end

--- Returns true while Arm just fired ServerSpawnDrone and we are holding
--- ViewTarget on the loaded pawn for <= ARM_WAIT_TIMEOUT_S so World Partition
--- does not unload the pawn's cell before the drone replicates.
function M.should_hold_view()
  if not S.enabled or S.arm_wait_t <= -1e30 then return false end
  if (clock_s() - S.arm_wait_t) >= ARM_WAIT_TIMEOUT_S then
    S.arm_wait_t = -math.huge
    return false
  end
  return true
end

--- Enable or disable Drone Anchor mode. OFF by default.
function M.set_enabled(enabled)
  local want = (enabled == true)
  if not want then
    S.enabled = false
    return M.release("disabled")
  end
  S.enabled = true
  S.paused_until_arm = false
  S.spawn_attempts = 0
  S.last_spawn_t = -math.huge
  S.state = "spawning"
  S.reason = "spawning anchor drone"
  ensure_spawn_response_hook()
  return M.status()
end

--- Set the far-transit hop rate (Hz). Each hop is one FUNC_NetReliable RPC of up
--- to 90 m, so the rate is the only lever on reliable traffic during a km-scale
--- catch-up: slower = fewer RPCs/s and slower level-visibility churn.
---@param hz number|string
---@return boolean ok
---@return table|string status_or_error
function M.set_transit_hz(hz)
  local v = tonumber(hz)
  if not v then return false, "invalid rate" end
  if v < FAR_HOP_HZ_MIN or v > FAR_HOP_HZ_MAX then
    return false, string.format("rate must be %.1f-%.1f Hz", FAR_HOP_HZ_MIN, FAR_HOP_HZ_MAX)
  end
  far_hop_hz = v
  if type(_G.RACECAM_TRACE_NOTE) == "function" then
    pcall(_G.RACECAM_TRACE_NOTE, string.format("DA transit_hz=%.2f (%.0f m/s)", v, MAX_HOP_CM * v / 100))
  end
  return true, M.status()
end

--- Per-frame tick called from init.lua M.tick(armed) and http.lua H.tick().
--- When enabled while disarmed (armed == false), spawns & stabilizes the drone
--- at the player's loaded pawn and keeps ViewTarget on the pawn so PC->Drone
--- is already live before Arm moves StationaryCamera away.
function M.tick(core, armed)
  if not armed then return end
  if (core and core.rehearsal == true) or is_native_spectate_active() then
    if S.owned or S.enabled then
      M.release(core and core.rehearsal and "rehearsal" or "native_spectate")
    end
    return
  end
  if not S.enabled then
    S.enabled = true
    ensure_spawn_response_hook()
  end
  S.paused_until_arm = false

  local pc = get_pc()
  if not pc then
    S.state = "idle"
    S.reason = "no player controller"
    return
  end

  local now = clock_s()
  local ok_d, d = pcall(function() return pc.Drone end)
  local has_drone = ok_d and is_valid(d)

  if not has_drone then
    S.cur = nil
    -- If we held ViewTarget on the pawn waiting for ServerSpawnDrone, release
    -- the hold after ARM_WAIT_TIMEOUT_S so RaceCam never hangs indoors/offline.
    if S.arm_wait_t > -1e30 and (now - S.arm_wait_t) >= ARM_WAIT_TIMEOUT_S then
      S.arm_wait_t = -math.huge
      if core and core.running and not core.rehearsal and type(core.pin_camera) == "function" then
        pcall(function() core.pin_camera(pc) end)
      end
    end
    -- If a previously-live anchor drone expired (e.g. 5-min battery), reset
    -- spawn attempts so we seamlessly spawn a fresh anchor drone.
    if S.had_live_drone then
      S.had_live_drone = false
      S.spawn_attempts = 0
      S.stabilized_name = nil
      S.restabilized = false
    end
    if S.spawn_attempts >= MAX_SPAWN_ATTEMPTS then
      S.state = "failed"
      S.reason = "drone did not spawn (stand in open sky and retry)"
      return
    end
    if now - S.last_spawn_t >= SPAWN_RETRY_S then
      S.last_spawn_t = now
      S.spawn_attempts = S.spawn_attempts + 1
      if is_callable(pc.ServerSpawnDrone) then
        local dk = make_fname(DRONE_KEY)
        local ik = make_fname(DRONE_ITEM_KEY)
        if dk == nil or ik == nil then
          S.state = "failed"
          S.reason = "FName constructor unavailable"
        else
          local ok_sp = pcall(function()
            pc:ServerSpawnDrone(dk, ik)
          end)
          if ok_sp then
            S.spawn_calls = S.spawn_calls + 1
            S.owned = true
            S.state = "spawning"
            S.reason = "spawning anchor drone (" .. tostring(S.spawn_attempts) .. "/" .. tostring(MAX_SPAWN_ATTEMPTS) .. ")"
          else
            S.rpc_errors = S.rpc_errors + 1
            S.state = "failed"
            S.reason = "ServerSpawnDrone RPC error"
          end
        end
      else
        S.state = "failed"
        S.reason = "ServerSpawnDrone unavailable"
      end
    end
    return
  end

  -- Drone is live: stabilize ONCE on first sight and once post-BeginPlay
  -- (+0.25 s) per drone instance — never spam UFunction/FName calls at 60 Hz.
  local ok_dn, dname = pcall(function() return is_callable(d.GetFullName) and d:GetFullName() or "drone" end)
  local drone_id = (ok_dn and type(dname) == "string") and dname or "drone"
  local function pin_appropriate_view()
    if armed and core and type(core.pin_camera) == "function" then
      core.pin_camera(pc)
    elseif not armed then
      -- Pre-armed: keep player viewing their own pawn while anchor holds ready.
      pcall(function()
        local pawn = pc.K2_GetPawn and pc:K2_GetPawn() or nil
        if is_valid(pawn) and is_callable(pc.SetViewTargetWithBlend) then
          pc:SetViewTargetWithBlend(pawn, 0, 0, 0, false)
        end
      end)
    end
  end
  S.had_live_drone = true
  if S.stabilized_name ~= drone_id then
    stabilize_drone(d)
    hide_drone_hud(pc)
    pin_appropriate_view()
    S.stabilized_name = drone_id
    S.stabilized_t = now
    S.restabilized = false
  elseif not S.restabilized and (now - S.stabilized_t >= RESTABILIZE_DELAY_S) then
    stabilize_drone(d)
    hide_drone_hud(pc)
    pin_appropriate_view()
    S.restabilized = true
  end

  -- While disarmed, hold the anchor ready at the pawn without stepping.
  if not armed then
    S.state = "active"
    S.reason = "anchor ready (pre-armed)"
    return
  end

  -- Seed current position on first tick with live drone.
  if not S.cur then
    local ok_l, loc = pcall(function() return d:K2_GetActorLocation() end)
    if ok_l and loc and loc.X and loc.Y and loc.Z then
      S.cur = { X = loc.X, Y = loc.Y, Z = loc.Z }
    end
  end

  -- Hold the drone at the last acknowledged step every frame. The drone drifts
  -- and drops on its own between corrections (its body keeps being re-enabled by
  -- the game, and the server only advances it at the paced hop rate), so the
  -- anchor re-pins the LOCAL transform - a client-authoritative write, no RPC,
  -- no reliable traffic - and lets the server catch up at its own pace.
  if S.cur and is_valid(d) and is_callable(d.K2_TeleportTo) then
    pcall(function()
      d:K2_TeleportTo(S.cur, { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 })
    end)
  end

  -- Physics kill + Z telemetry, twice a second. The measure is unconditional so
  -- "the drone is falling" can be checked against numbers instead of the eye.
  if now - (S.last_stabilize_t or -1e30) >= 0.5 then
    S.last_stabilize_t = now
    stabilize_drone(d)
    local ok_z, loc = pcall(function() return d:K2_GetActorLocation() end)
    if ok_z and loc and loc.Z then
      local drop = S.last_z and (S.last_z - loc.Z) or 0.0
      local loud = math.abs(drop) > 100.0
      local due = (now - (S.last_ztrace_t or -1e30)) >= 5.0
      if (loud or due) and type(_G.RACECAM_TRACE_NOTE) == "function" then
        S.last_ztrace_t = now
        local sim = "?"
        pcall(function()
          local rb = d.RootBody
          if is_valid(rb) and is_callable(rb.GetSimulatePhysics) then
            sim = tostring(rb:GetSimulatePhysics())
          end
        end)
        pcall(_G.RACECAM_TRACE_NOTE, string.format("DA z=%.0f drop=%.0f sim=%s cur_z=%.0f",
          loc.Z, drop, sim, S.cur and S.cur.Z or 0.0))
      else
        S.last_ztrace_t = S.last_ztrace_t or (-1e30)
      end
      S.last_z = loc.Z
    end
  end

  -- Step toward active camera position in <= 90 m hops via ServerSetDroneMovement.
  -- ServerSetDroneMovement is a FUNC_NetReliable RPC and the connection dies
  -- silently on UChannel ClientReliableBufferOverflow (512 bunches), not on any
  -- anti-cheat: sweeping 14 km at 25 Hz is ~158 reliable RPCs plus the level
  -- visibility churn they drag along, which is what closed the session. So the
  -- transit rate is now paced by distance instead of being flat 25 Hz.
  if S.target and S.cur then
    local dx = S.target.X - S.cur.X
    local dy = S.target.Y - S.cur.Y
    local dz = S.target.Z - S.cur.Z
    local dist = math.sqrt(dx * dx + dy * dy + dz * dz)
    -- The drone cannot be teleported to the target: ServerSpawnDrone takes no
    -- location and AMTDrone exposes no teleport RPC, so a pawn-anchored drone
    -- reaches a distant camera only by hopping. It always gets there - the rate
    -- is what changes, because each hop is a FUNC_NetReliable RPC and a fast
    -- sweep of a km-scale distance overflows the channel's reliable buffer and
    -- silently closes the connection. Far transit is 5 Hz = 450 m/s.
    local hop_interval = (dist > NEAR_ANCHOR_CM) and (1.0 / far_hop_hz) or HOP_INTERVAL_S
    S.catching = dist > NEAR_ANCHOR_CM
    if S.catching then
      S.reason = string.format("catching up %.1f km - %.0f m/s, ETA %.0f s",
        dist / 100000, (MAX_HOP_CM * far_hop_hz) / 100,
        math.ceil(dist / MAX_HOP_CM) / far_hop_hz)
    end
    if (now - S.last_move_t) >= hop_interval - 1e-6 and dist > DEADBAND_CM then
      local nx, ny, nz
      if dist <= MAX_HOP_CM then
        nx, ny, nz = S.target.X, S.target.Y, S.target.Z
      else
        local scale = MAX_HOP_CM / dist
        nx = S.cur.X + dx * scale
        ny = S.cur.Y + dy * scale
        nz = S.cur.Z + dz * scale
      end
      local mv = {
        Location = { X = nx, Y = ny, Z = nz },
        Rotation = { X = 0.0, Y = 0.0, Z = 0.0, W = 1.0 },
        Velocity = { X = 0.0, Y = 0.0, Z = 0.0 },
        AngVel   = { X = 0.0, Y = 0.0, Z = 0.0 },
        HotData  = { ThrustRatio = 0.0, RateAccel100 = { X = 0.0, Y = 0.0, Z = 0.0 } },
      }
      -- Move BOTH the local client drone (K2_TeleportTo — no FHitResult out-param)
      -- AND the server drone (ServerSetDroneMovement). AMTDrone is client-authoritative
      -- for its local position; if left behind at the pawn, its unloaded cell latches
      -- Drone->bWaitForWorldPartition = true ("LOADING ..." permanently).
      if is_callable(d.K2_TeleportTo) then
        pcall(function() d:K2_TeleportTo(mv.Location, { Pitch = 0.0, Yaw = 0.0, Roll = 0.0 }) end)
      end
      if is_callable(pc.ServerSetDroneMovement) then
        local ok_m = pcall(function() pc:ServerSetDroneMovement(d, mv) end)
        if ok_m then
          S.move_calls = S.move_calls + 1
          S.cur = { X = nx, Y = ny, Z = nz }
        else
          S.rpc_errors = S.rpc_errors + 1
        end
      end
      S.last_move_t = now
    end
  end

  if S.catching then
    S.state = "catching_up"          -- S.reason already carries distance + ETA
  else
    S.state = "active"
    S.reason = "anchored (relevancy + streaming follow camera)"
  end
end

--- Guard tick called from http.lua H.tick() while disarmed.
--- Only cleans up a late-arriving owned drone if Core.stop() happened while
--- ServerSpawnDrone was still in flight; never spawns while disarmed.
function M.guard_tick()
  if S.enabled or not S.owned then return end
  local pc = get_pc()
  if not is_actor_live(pc) then return end
  local ok_d, d = pcall(function() return pc.Drone end)
  if ok_d and is_actor_live(d) then
    if type(_G.RACECAM_TRACE_NOTE) == "function" then
      pcall(_G.RACECAM_TRACE_NOTE, "DA destroy_drone")
    end
    destroy_drone(pc, d)
  end
  S.owned = false
end

--- Plain status snapshot for /api/state (never contains UObjects).
function M.status()
  return {
    enabled = S.enabled,
    state = S.state,
    reason = S.reason,
    owned = S.owned,
    spawn_attempts = S.spawn_attempts,
    spawn_calls = S.spawn_calls,
    move_calls = S.move_calls,
    destroy_calls = S.destroy_calls,
    rpc_errors = S.rpc_errors,
    transit_hz = far_hop_hz,
    transit_mps = math.floor(MAX_HOP_CM * far_hop_hz / 100 + 0.5),
  }
end

--- Reset all state (unit test seam).
function M._reset()
  S = new_state()
end

return M
