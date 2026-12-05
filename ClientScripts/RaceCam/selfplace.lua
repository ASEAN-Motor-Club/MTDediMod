---RaceCam/selfplace.lua
---Put the BROADCASTER (the local player's own character) where the camera is and
---hold it in the air, instead of dragging an anchor drone across the map.
---
---Why this exists: the anchor drone is pawn-anchored (ServerSpawnDrone takes no
---location) and ServerSetDroneMovement rejects any delta over 100 m, silently, so
---a km-scale shot can only be served by dozens of paced reliable RPCs. Moving the
---player costs ONE teleport RPC - ServerTeleportCharacter(AbsoluteLocation,
---bCharge, bIsRespawn), the same RPC /tp uses - and the drone then spawns where
---the operator actually is.
---
---Staying in the air: the character movement component is switched to MOVE_Flying
---(Engine_enums.lua MOVE_Flying = 5) with GravityScale 0. Both are re-asserted
---periodically, because the server replicates the movement component and will put
---the pawn back on the ground otherwise. MOVE_Walking = 1 restores it.
---
---Safety: disabled until explicitly asked. restore() always returns the pawn to
---walking mode with normal gravity, and the movement mode is re-checked every tick
---so a stale flying character cannot survive teardown.
local M = {}

local MOVE_WALKING = 1
local MOVE_FLYING = 5
local REASSERT_S = 0.25
local DEFAULT_HEIGHT_CM = 3000.0 -- 30 m above the shot

local AUTO_DELAY_S = 1.5 -- let the new target's pawn resolve before moving
local AUTO_MIN_GAP_S = 8.0 -- never thrash between two placements

local S = {
  -- OFF by default: the anchor drone is the normal far-shot mechanism and an
  -- automatic teleport would drag the broadcaster away from the sample point the
  -- drone is holding. Opt in from the panel when broadcasting without the drone.
  auto = false,
  auto_pending_since = nil,
  auto_last_t = -1e30,
  auto_count = 0,
  auto_reason = nil,
  flying = false,
  placed = false,
  pos = nil,
  reassert_t = -1e30,
  last_error = nil,
}

local function clock_s()
  if type(os) == "table" and type(os.clock) == "function" then return os.clock() end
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

local function get_pawn(pc)
  if not is_actor_live(pc) then return nil end
  local ok, pawn = pcall(function() return pc.Pawn end)
  if ok and is_actor_live(pawn) then return pawn end
  if is_callable(pc.K2_GetPawn) then
    local ok2, p2 = pcall(function() return pc:K2_GetPawn() end)
    if ok2 and is_actor_live(p2) then return p2 end
  end
  return nil
end

local function get_movement(pawn)
  if not is_actor_live(pawn) then return nil end
  local ok, cm = pcall(function() return pawn.CharacterMovement end)
  if ok and is_valid(cm) then return cm end
  if is_callable(pawn.GetCharacterMovement) then
    local ok2, cm2 = pcall(function() return pawn:GetCharacterMovement() end)
    if ok2 and is_valid(cm2) then return cm2 end
  end
  return nil
end

local function note(fmt, ...)
  if type(_G.RACECAM_TRACE_NOTE) ~= "function" then return end
  local ok, s = pcall(string.format, "SP " .. fmt, ...)
  if ok then pcall(_G.RACECAM_TRACE_NOTE, s) end
end

local function engine()
  local e = _G.RACECAM_SHOTS
  if type(e) == "table" then return e end
  return nil
end

---Location of the player RaceCam is currently following, or nil.
---This is the position that matters: the shot camera is often orbiting the
---subject or holding a stale pose (TARGET LOST), so placing the broadcaster at
---the camera can drop them nowhere near the player they are supposed to cover.
---@return table|nil {X,Y,Z}
function M.followed_location()
  local e = engine()
  if not e then return nil end
  local t = e.target
  if t and is_valid(t) then
    local ok, loc = pcall(function() return t:K2_GetActorLocation() end)
    if ok and loc and loc.X and loc.Y and loc.Z then
      return { X = loc.X, Y = loc.Y, Z = loc.Z }
    end
  end
  local ps = e.target_ps
  if ps and is_valid(ps) then
    local ok, loc = pcall(function() return ps.Location end)
    if ok and loc and loc.X and loc.Y and loc.Z then
      return { X = loc.X, Y = loc.Y, Z = loc.Z }
    end
  end
  return nil
end

---Current camera position (the shot camera), or the pawn's own location.
---@return table|nil {X,Y,Z}
function M.camera_location()
  local pc = get_pc()
  if not is_actor_live(pc) then return nil end
  local ok_cm, cm = pcall(function() return pc.PlayerCameraManager end)
  if ok_cm and is_valid(cm) and is_callable(cm.GetCameraLocation) then
    local ok_l, loc = pcall(function() return cm:GetCameraLocation() end)
    if ok_l and loc and loc.X and loc.Y and loc.Z then
      return { X = loc.X, Y = loc.Y, Z = loc.Z }
    end
  end
  local pawn = get_pawn(pc)
  if is_actor_live(pawn) and is_callable(pawn.K2_GetActorLocation) then
    local ok_l2, loc2 = pcall(function() return pawn:K2_GetActorLocation() end)
    if ok_l2 and loc2 and loc2.X and loc2.Z then
      return { X = loc2.X, Y = loc2.Y, Z = loc2.Z }
    end
  end
  return nil
end

local function set_movement_mode(cm, mode)
  if not is_valid(cm) then return false end
  if is_callable(cm.SetMovementMode) then
    local ok = pcall(function() cm:SetMovementMode(mode, 0) end)
    if ok then return true end
    local ok2 = pcall(function() cm:SetMovementMode(mode) end)
    if ok2 then return true end
  end
  -- Fall back to the replicated property if the UFunction is not exposed.
  local ok_p = pcall(function() cm.MovementMode = mode end)
  return ok_p
end

local function set_gravity(cm, scale)
  if not is_valid(cm) then return false end
  return pcall(function() cm.GravityScale = scale end)
end

local function apply_fly(cm, on)
  local mode = on and MOVE_FLYING or MOVE_WALKING
  local grav = on and 0.0 or 1.0
  local ok_m = set_movement_mode(cm, mode)
  local ok_g = set_gravity(cm, grav)
  return ok_m or ok_g
end

---Teleport the local character and hold it in the air there.
---@param x number|nil   target X (nil = current shot camera)
---@param y number|nil
---@param z number|nil
---@param height_cm number|nil extra altitude
---@return boolean ok
---@return string|table result
function M.place(x, y, z, height_cm, is_respawn)
  local pc = get_pc()
  if not is_actor_live(pc) then return false, "no player controller" end
  local pawn = get_pawn(pc)
  if not is_actor_live(pawn) then return false, "no pawn" end

  local loc
  if x and y and z then
    loc = { X = tonumber(x), Y = tonumber(y), Z = tonumber(z) }
    S.loc_source = "explicit"
  else
    -- Prefer the followed player's position: the camera may be orbiting them or
    -- holding a stale pose, and either way the broadcaster belongs next to the
    -- subject, not wherever the lens happens to be.
    loc = M.followed_location()
    S.loc_source = "target"
    if not loc then
      loc = M.camera_location()
      S.loc_source = "camera"
    end
  end
  if not loc then return false, "no location" end
  loc.Z = loc.Z + (tonumber(height_cm) or DEFAULT_HEIGHT_CM)

  -- Server-authoritative teleport (same RPC /tp uses); bCharge=false so a
  -- broadcast move is not billed as fast travel.
  local moved = false
  if is_callable(pc.ServerTeleportCharacter) then
    -- is_respawn takes MT's respawn path, which re-registers the client's world
    -- streaming source for the new cell. Without it a km-scale jump can leave the
    -- client showing "Loading" while the server has already moved the pawn.
    moved = pcall(function() pc:ServerTeleportCharacter(loc, false, is_respawn == true) end)
  end
  if not moved and is_callable(pawn.K2_SetActorLocation) then
    moved = pcall(function() pawn:K2_SetActorLocation(loc, false, nil, true) end)
  end
  if not moved then
    S.last_error = "teleport RPC unavailable"
    return false, S.last_error
  end

  S.pos = loc
  S.placed = true
  S.flying = true
  local cm = get_movement(pawn)
  apply_fly(cm, true)
  S.reassert_t = -1e30
  note("place %.0f %.0f %.0f fly=%s", loc.X, loc.Y, loc.Z, tostring(S.flying))
  return true, M.status()
end

---Put the character back on its feet with normal gravity.
---@return boolean ok
---@return table status
function M.restore()
  local pc = get_pc()
  local pawn = get_pawn(pc)
  local cm = get_movement(pawn)
  apply_fly(cm, false)
  S.flying = false
  S.placed = false
  S.pos = nil
  -- A queued automatic placement must not fire after the operator released the
  -- pawn; otherwise the release is silently undone 1.5 s later.
  S.auto_pending_since = nil
  note("restore fly=false")
  return true, M.status()
end

---Keep the flight state applied. Cheap: a property write and a UFunction call at
---4 Hz, no RPC, no actor lookup beyond the pawn.
---@return boolean flying
---Ask for an automatic placement, e.g. because the followed player changed.
---Deliberately deferred: the new target's pawn needs a moment to stream in, and
---an immediate teleport would land at a stale position (or not at all).
---@param reason string|nil
---@return boolean queued
function M.request_auto(reason)
  if not S.auto then return false end
  local now = clock_s()
  if (now - (S.auto_last_t or -1e30)) < AUTO_MIN_GAP_S then return false end
  S.auto_pending_since = now
  S.auto_reason = reason
  note("auto queued (%s) +%.1fs", tostring(reason or "target"), AUTO_DELAY_S)
  return true
end

---@param enabled boolean
function M.set_auto(enabled)
  S.auto = enabled and true or false
  if not S.auto then S.auto_pending_since = nil end
  note("auto=%s", tostring(S.auto))
  return S.auto
end

function M.tick()
  local now = clock_s()
  if S.auto_pending_since and (now - S.auto_pending_since) >= AUTO_DELAY_S then
    S.auto_pending_since = nil
    if (now - (S.auto_last_t or -1e30)) >= AUTO_MIN_GAP_S then
      S.auto_last_t = now
      S.auto_count = (S.auto_count or 0) + 1
      local ok, res = pcall(function() return M.place() end)
      note("auto place ok=%s %s", tostring(ok), tostring(res))
    end
  end
  if not S.flying then return false end
  if (now - S.reassert_t) < REASSERT_S then return true end
  S.reassert_t = now
  local pc = get_pc()
  local pawn = get_pawn(pc)
  if not is_actor_live(pawn) then return S.flying end
  local cm = get_movement(pawn)
  if not cm then return S.flying end
  -- Re-assert only if the component has drifted back to a ground mode; the
  -- write itself is harmless but there is no reason to fight a settled value.
  local ok_mode, mode = pcall(function() return cm.MovementMode end)
  if not ok_mode or tonumber(mode) ~= MOVE_FLYING then
    apply_fly(cm, true)
    S.reassert_count = (S.reassert_count or 0) + 1
  end
  -- Altitude telemetry: proves whether the pawn is held or being pulled down.
  if (now - (S.last_ztrace_t or -1e30)) >= 1.0 then
    S.last_ztrace_t = now
    local ok_z, loc = pcall(function() return pawn:K2_GetActorLocation() end)
    if ok_z and loc and loc.Z then
      local drift = S.last_ztrace_z and (loc.Z - S.last_ztrace_z) or 0.0
      S.last_ztrace_z = loc.Z
      local ok_g, grav = pcall(function() return cm.GravityScale end)
      note("z=%.0f dz=%.0f mode=%s grav=%s", loc.Z, drift, tostring(mode),
        tostring(ok_g and grav or "?"))
    end
  end
  return S.flying
end

---@return table
function M.status()
  return {
    flying = S.flying,
    placed = S.placed,
    pos = S.pos,
    reasserts = S.reassert_count or 0,
    loc_source = S.loc_source,
    auto = S.auto,
    auto_count = S.auto_count or 0,
    auto_pending = S.auto_pending_since ~= nil,
    error = S.last_error,
  }
end

---Test seam.
function M._reset()
  S.flying = false
  S.placed = false
  S.pos = nil
  S.reassert_t = -1e30
  S.reassert_count = 0
  S.last_error = nil
  S.loc_source = nil
  S.auto = false
  S.auto_pending_since = nil
  S.auto_last_t = -1e30
  S.auto_count = 0
  S.auto_reason = nil
  S.last_ztrace_t = nil
  S.last_ztrace_z = nil
end

return M
