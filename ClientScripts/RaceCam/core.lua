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

function Core.acquire()
  local pcs = FindAllOf("PlayerController") or {}
  if #pcs < 1 then return "NOPC" end
  local cams = FindAllOf("CameraActor") or {}
  if #cams < 1 then return "NOCAM" end
  Core.pc = pcs[1]
  Core.cam = cams[1]
  Core.pawn = Core.pc:K2_GetPawn()
  if not Core.pawn then return "NOPAWN" end
  return nil
end

function Core.apply_pose(pos, rot, fov)
  if Core.rehearsal then return end
  local cam, pc = Core.cam, Core.pc
  safe(function() cam:K2_SetActorLocation({ X = pos[1], Y = pos[2], Z = pos[3] }, false, {}, false) end, "loc")
  safe(function() cam:K2_SetActorRotation(rot, false) end, "rot")
  safe(function()
    if not pc.GetViewTarget or pc:GetViewTarget() ~= cam then
      pc:SetViewTargetWithBlend(cam, 0, 0, 0, false)
    end
  end, "view")
  local cc = cam.CameraComponent
  if cc and fov then safe(function() cc:SetFieldOfView(fov) end, "fov") end
end

--- Synchronously re-pin RaceCam's active CameraActor while armed. Used by the
--- native spectate post-hook so server-resent ClientStartSpectatingActor RPCs
--- cannot flash a frame from the native spectate camera.
function Core.pin_camera(pc)
  if Core.rehearsal or not Core.running then return false end
  local ok, did = pcall(function()
    local target_pc = pc or Core.pc
    local cam = Core.cam
    if not target_pc or (target_pc.IsValid ~= nil and target_pc:IsValid() == false) then return false end
    if not cam or (cam.IsValid ~= nil and cam:IsValid() == false) then return false end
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
  if Core.rehearsal then return false end
  local ok, did = pcall(function()
    local pc = nil
    if type(FindFirstOf) == "function" then pc = FindFirstOf("MotorTownPlayerController") end
    if not pc and type(GetMyPlayerController) == "function" then pc = GetMyPlayerController() end
    if not pc or (pc.IsValid ~= nil and pc:IsValid() == false) then return false end
    local pawn = pc.K2_GetPawn and pc:K2_GetPawn() or nil
    if not pawn or (pawn.IsValid ~= nil and pawn:IsValid() == false) then return false end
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
  Core.running = false
  Core.gen = (Core.gen or 0) + 1
  -- Respawn or native spectate may have changed possession since acquire().
  -- Never dereference the cached restore pawn/controller here.
  Core.reclaim_view()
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
  if not Core.rehearsal then
    safe(function() Core.pc:SetViewTargetWithBlend(Core.cam, 0, 0, 0, false) end, "pin")
  end
  if not resume then
    if mode.init then safe(function() mode.init(Core) end, "init") end
    local ok = safe(function() mode.apply(Core) end, "apply")
    if not ok then Core.stop() return "APPLYERR" end
  end
  log("start " .. tostring(os.date()) .. " resume=" .. tostring(resume and true or false) .. " mode=" .. tostring(mode.name))
  LoopInGameThreadAfterFrames(1, function()
    if not Core.running or Core.gen ~= gen then return true end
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
