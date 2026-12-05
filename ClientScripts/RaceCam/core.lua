-- RaceCam/core.lua — canonical verified CameraActor seam.
-- Mode modules provide init(core), apply(core), optional log(core).
local Paths = require("RaceCam/paths")
local Core = { rehearsal = false }
Core.VERSION = "0.7.20-mod-v14"
_G.RACECAM_CORE = Core

local function log(s)
  if _G.RACECAM_LOG == 1 then
    local f = io.open(Paths.log_path("core.txt"), "a")
    if f then f:write(tostring(s) .. "\n") f:close() end
  end
end

local function safe(fn, tag)
  local ok, err = pcall(fn)
  if not ok then log("ERR " .. tostring(tag) .. " " .. tostring(err)) end
  return ok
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

-- O(1) local controller via GameInstance.LocalPlayers. Never cached here:
-- the caller uses the userdata only inside its current tick.
local function my_pc()
  if type(GetMyPlayerController) ~= "function" then return nil end
  local ok, pc = pcall(GetMyPlayerController)
  if ok and is_actor_live(pc) then return pc end
  return nil
end

--- True while the local session/controller is alive. On the real client,
--- GetMyPlayerController() is the authoritative O(1) liveness check (it goes
--- invalid/destroying on disconnect); fall back to GetCachedWorld() when
--- GetMyPlayerController is absent.
local function session_alive()
  if type(GetMyPlayerController) == "function" then
    return my_pc() ~= nil
  end
  if type(GetCachedWorld) == "function" then
    local ok_w, w = pcall(GetCachedWorld)
    return ok_w and is_valid(w)
  end
  return true
end

local function clear_handles()
  Core.pc = nil
  Core.cam = nil
  Core.pawn = nil
end

function Core.acquire()
  -- O(1) controller + its StationaryCamera first; FindAllOf scans the whole
  -- GUObjectArray (16-22 ms with many streaming levels) and is a fallback only.
  local pc = my_pc()
  if not pc then
    local ok, pcs = pcall(function() return FindAllOf("PlayerController") or {} end)
    if ok and type(pcs) == "table" and #pcs > 0 and is_valid(pcs[1]) then pc = pcs[1] end
  end
  if not is_valid(pc) then return "NOPC" end
  local cam = nil
  local ok_cam, station = pcall(function() return pc.StationaryCamera end)
  if ok_cam and is_valid(station) then cam = station end
  if not cam then
    local ok, cams = pcall(function() return FindAllOf("CameraActor") or {} end)
    if ok and type(cams) == "table" and #cams > 0 and is_valid(cams[1]) then cam = cams[1] end
  end
  if not is_valid(cam) then return "NOCAM" end
  Core.pc = pc
  Core.cam = cam
  local ok_pawn, pawn = pcall(function() return pc:K2_GetPawn() end)
  Core.pawn = ok_pawn and pawn or nil
  if not Core.pawn then return "NOPAWN" end
  return nil
end

function Core.apply_pose(pos, rot, fov)
  if Core.rehearsal then return end
  if not session_alive() then
    clear_handles()
    Core.running = false
    Core.gen = (Core.gen or 0) + 1
    Core.mode = nil
    return
  end
  local cam, pc = Core.cam, Core.pc
  if not is_actor_live(cam) or not is_actor_live(pc) then
    clear_handles()
    Core.running = false
    Core.gen = (Core.gen or 0) + 1
    Core.mode = nil
    return
  end
  safe(function() cam:K2_SetActorLocation({ X = pos[1], Y = pos[2], Z = pos[3] }, false, {}, false) end, "loc")
  safe(function() cam:K2_SetActorRotation(rot, false) end, "rot")
  local da = _G.RACECAM_DRONE_ANCHOR
  local hold_view = false
  if da and type(da.should_hold_view) == "function" then
    local ok_h, h = pcall(function() return da.should_hold_view() end)
    if ok_h and h == true then hold_view = true end
  end
  if not hold_view then
    safe(function()
      if not pc.GetViewTarget or pc:GetViewTarget() ~= cam then
        pc:SetViewTargetWithBlend(cam, 0, 0, 0, false)
      end
    end, "view")
  end
  local ok_cc, cc = pcall(function() return cam.CameraComponent end)
  if ok_cc and is_valid(cc) and fov then safe(function() cc:SetFieldOfView(fov) end, "fov") end
  if da and type(da.update_target) == "function" then
    safe(function() da.update_target(pos) end, "drone_anchor_target")
  end
end

--- Synchronously re-pin RaceCam's active CameraActor while armed. Used by the
--- native spectate post-hook so server-resent ClientStartSpectatingActor RPCs
--- cannot flash a frame from the native spectate camera.
function Core.pin_camera(pc)
  if Core.rehearsal or not Core.running or not session_alive() then return false end
  local ok, did = pcall(function()
    local target_pc = pc or Core.pc
    local cam = Core.cam
    if not is_actor_live(target_pc) then return false end
    if not is_actor_live(cam) then return false end
    target_pc:SetViewTargetWithBlend(cam, 0, 0, 0, false)
    return true
  end)
  return ok and did == true
end

--- Bounded post-release camera reclaim for the opt-in native spectate path.
--- This is NOT a second cinematic camera writer: apply_pose() above remains the
--- only writer while armed. This runs only from native_spectate.guard_tick()
--- after a native stop, while disarmed, and re-resolves the local pawn fresh
--- (never a cached UObject restore target).
function Core.reclaim_view()
  if Core.rehearsal or not session_alive() then return false end
  local ok, did = pcall(function()
    -- O(1) first: GetMyPlayerController via GameInstance.LocalPlayers.
    local pc = my_pc()
    if not pc and type(FindFirstOf) == "function" then
      local ok_f, p = pcall(FindFirstOf, "MotorTownPlayerController")
      if ok_f and is_actor_live(p) then pc = p end
    end
    if not is_actor_live(pc) then return false end
    local pawn = pc.K2_GetPawn and pc:K2_GetPawn() or nil
    if not is_actor_live(pawn) then return false end
    if pc.GetViewTarget and pc:GetViewTarget() ~= pawn then
      pc:SetViewTargetWithBlend(pawn, 0, 0, 0, false)
    end
    return true
  end)
  return ok and did == true
end

function Core.stop()
  -- Release an owned native spectate session BEFORE restoring the camera.
  -- The module only sends a stop for a session it requested on this controller
  -- identity, so unrelated preexisting spectating is never touched.
  local ns = _G.RACECAM_NATIVE_SPECTATE
  if ns and type(ns.release) == "function" then
    safe(function() ns.release("core_stop") end, "native_spectate_release")
  end
  local da = _G.RACECAM_DRONE_ANCHOR
  if da and type(da.release) == "function" then
    safe(function() da.release("core_stop") end, "drone_anchor_release")
  end
  Core.running = false
  Core.gen = (Core.gen or 0) + 1
  -- Respawn or native spectate may have changed possession since acquire().
  -- Never dereference the cached restore pawn/controller here.
  Core.reclaim_view()
  clear_handles()
  Core.mode = nil
  log("stopped frame=" .. tostring(Core.n or 0))
end

function Core.stop_all()
  for _, c in ipairs(_G.RACECAM_CORES or {}) do
    if c.running and type(c.stop) == "function" then c.stop() end
  end
  _G.RACECAM_CORES = {}
end

function Core.start(mode, resume)
  _G.RACECAM_CORES = _G.RACECAM_CORES or {}
  _G.RACECAM_CORES[#_G.RACECAM_CORES + 1] = Core
  local err = Core.acquire()
  if err then log("acquire " .. err) return err end
  Core.gen = (Core.gen or 0) + 1
  local gen = Core.gen
  Core.mode, Core.last_mode = mode, mode
  Core.n = 0
  Core.running = true
  local ready = true
  if not Core.rehearsal then
    local da = _G.RACECAM_DRONE_ANCHOR
    if da and type(da.on_arm) == "function" then
      local ok_da, res = pcall(function() return da.on_arm(Core) end)
      if ok_da and res == false then ready = false end
    end
  end
  if not resume then
    if mode.init then safe(function() mode.init(Core) end, "init") end
    local ok = safe(function() mode.apply(Core) end, "apply")
    if not ok then Core.stop() return "APPLYERR" end
  end
  if not Core.rehearsal and ready then
    safe(function() Core.pc:SetViewTargetWithBlend(Core.cam, 0, 0, 0, false) end, "pin")
  end
  log("start " .. tostring(os.date()) .. " resume=" .. tostring(resume and true or false) .. " mode=" .. tostring(mode.name))
  LoopInGameThreadAfterFrames(1, function()
    if not Core.running or Core.gen ~= gen then return true end
    if not session_alive() or not is_actor_live(Core.cam) or not is_actor_live(Core.pc) then
      log("session/handles lost during teardown; disarming")
      Core.stop()
      return true
    end
    Core.n = Core.n + 1
    local aok, aerr = pcall(function() mode.apply(Core) end)
    if not aok then
      log("ERR tick " .. tostring(aerr))
      Core.stop()
      return true
    end
    if mode.log and (Core.n % (mode.log_every or 5)) == 0 then
      safe(function() mode.log(Core) end, "log")
    end
    return true
  end)
  return mode.name or "ok"
end

function Core.restart()
  if Core.running then return "already running" end
  if not Core.last_mode then return "NOMODE" end
  return Core.start(Core.last_mode, true)
end

return Core
