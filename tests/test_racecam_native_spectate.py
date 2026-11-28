#!/usr/bin/env python3
"""Behavioral verification for RaceCam's opt-in native spectate adapter.

All tests are OFFLINE / MOCKED. They exercise real Lua 5.4 execution of
ClientScripts/RaceCam/native_spectate.lua against UE4SS-style userdata mocks.
A Lua pcall that accepts an RPC is NOT evidence of a server-side effect; no
live client, deployment or native session is touched here.

Run: python3 -B -m unittest tests.test_racecam_native_spectate -v
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
ADAPTER = REPO / "ClientScripts" / "RaceCam" / "native_spectate.lua"
HOSTRUN = Path("/opt/data/scripts/hostrun.sh")
SCRATCH = Path("/opt/data/cache/scratch")


# Shared prelude: plain Lua mocks for the controller, PlayerStates and engine.
# The controller's SpectatingTargetActor is synthesised from `spectators` so a
# simulated asynchronous native stop can leave a stale actor visible.
NATIVE_PRELUDE = r'''
local DATA_DIR = "__DATA_DIR__"
local ROOT = "__REPO_ROOT__/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

RequireSafe = function() return nil end
CreateInvalidObject = function() return { IsValid = function() return false end } end
FindAllOf = function() return {} end
StaticFindObject = function() return nil end
GetCachedWorld = function() return CreateInvalidObject() end
LogOutput = function() end
LoopInGameThreadWithDelay = function() return true end
LoopInGameThreadAfterFrames = function() return true end
IsValid = function(o) return o ~= nil end
package.preload["socket"] = function()
  return { bind = function() error("socket.bind must not be called in this test") end }
end

local T = 0.0
local start_calls, stop_calls = 0, 0
local start_ps_arg = nil
local spectators = nil          -- simulated server-side spectate target (player name)
local throw_read = false        -- simulate a throwing SpectatingTargetActor read
local current_pc = nil

local function fname(s) return { ToString = function() return s end } end
local function mk_ps(name)
  return {
    IsValid = function() return true end,
    GetPlayerName = function() return fname(name) end,
  }
end
local PS = { mk_ps("Alice"), mk_ps("Bob") }

-- Engine deliberately exposes NO pawns()/seated_vehicle() and the controller
-- exposes NO ServerStartSpectatingActor: the named-PlayerState path is the
-- only supported path, and any actor-fallback call would be a test failure.
local engine = {
  target_lost = false,
  player_states = function(self) return PS end,
  ps_name = function(self, ps)
    local v = ps:GetPlayerName()
    if type(v) == "table" and v.ToString then return v:ToString() end
    return v
  end,
}

local function start_ok(self, ps)
  start_calls = start_calls + 1
  start_ps_arg = ps
  -- The simulated server does not publish SpectatingTargetActor here: a
  -- start-only tick must remain PENDING until the harness opts in via
  -- `spectators`, which also keeps 'observed' an explicit scenario.
end
local function stop_ok(self)
  stop_calls = stop_calls + 1
  -- asynchronous: the native stop does NOT immediately clear `spectators`
end
local function forbidden_actor(self)
  error("ServerStartSpectatingActor must never be called")
end

local function make_pc(fname_str, full_str)
  local pc = {
    IsValid = function() return true end,
    GetFName = function() return fname(fname_str) end,
    GetFullName = function() return full_str end,
    ServerStartSpectatingPlayer = start_ok,
    ServerStopSpectatingPlayer = stop_ok,
    ServerStartSpectatingActor = forbidden_actor,
  }
  setmetatable(pc, { __index = function(_, k)
    if k == "SpectatingTargetActor" then
      if throw_read then error("spectate read exploded") end
      if not spectators then return nil end
      return {
        IsValid = function() return true end,
        GetFName = function() return fname("Pawn_" .. spectators) end,
        PlayerState = {
          IsValid = function() return true end,
          GetPlayerName = function() return fname(spectators) end,
        },
      }
    end
    if k == "Server_SpectatingPC" then return nil end
    return nil
  end })
  return pc
end

local pc_a = make_pc("MotorTownPlayerController_0",
                     "/Game/Maps/MotorTown.MotorTown:PersistentLevel.MotorTownPlayerController_0")
local pc_b = make_pc("MotorTownPlayerController_1",
                     "/Game/Maps/MotorTown.MotorTown:PersistentLevel.MotorTownPlayerController_1")
local invalid_pc = { IsValid = function() return false end }

_G.FindFirstOf = function(cls)
  if cls == "MotorTownPlayerController" then return current_pc end
  return nil
end
_G.GetMyPlayerController = function() return current_pc end

local function check(cond, msg)
  if not cond then error("ASSERT: " .. tostring(msg), 2) end
end

local function reset()
  package.loaded["RaceCam/native_spectate"] = nil
  local NS = require("RaceCam/native_spectate")
  NS._set_clock(function() return T end)
  NS._reset()
  T = 0.0
  start_calls, stop_calls = 0, 0
  start_ps_arg = nil
  spectators = nil
  throw_read = false
  current_pc = pc_a
  pc_a.ServerStartSpectatingPlayer = start_ok
  pc_a.ServerStopSpectatingPlayer = stop_ok
  pc_b.ServerStartSpectatingPlayer = start_ok
  pc_b.ServerStopSpectatingPlayer = stop_ok
  engine.target_lost = false
  _G.RACECAM_CORE = nil
  return NS
end
'''

# One deterministic behavioural harness with independent scenarios. Each
# scenario resets the adapter state through the public _reset test seam.
NATIVE_HARNESS = r'''
-- 1. Disabled no-op: nothing is ever sent while OFF.
local NS = reset()
NS.tick(engine, { running = true }, true)
check(start_calls == 0 and stop_calls == 0, "disabled tick must issue no RPC")
check(NS.status().state == "off" and NS.status().enabled == false, "initial state must be off")

-- 2. Enable + named-PlayerState dispatch; observation via the pawn's player
--    name (the UObject name differs, which used to break observation).
NS = reset()
NS.set_enabled(true, "Alice")
check(NS.status().state == "requested", "enable must queue a requested session")
NS.tick(engine, { running = true }, true)
check(start_calls == 1 and stop_calls == 0, "armed tick must send exactly one start")
check(NS.status().state == "pending", "state must be pending after start")
check(start_ps_arg ~= nil, "a fresh PlayerState must be passed to the RPC")
spectators = "Alice"   -- server publishes the (pawn) spectate target on a later tick
NS.tick(engine, { running = true }, true)
check(NS.status().state == "observed",
      "observation must match the pawn's player name, not only its UObject name")

-- 3. Same-name OFF -> ON must re-queue (regression: stale target_name skipped).
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)       -- start #1
spectators = "Alice"                            -- session visible from the server
NS.set_enabled(false)
check(stop_calls == 1, "disable must stop our owned session")
check(NS.status().state == "off", "disabled state after OFF")
NS.set_enabled(true, "Alice")                   -- SAME name
check(NS.status().state == "requested", "same-name re-enable must requeue")
NS.tick(engine, { running = true }, true)       -- async stop left "Alice" visible
check(start_calls == 2, "same-name OFF->ON must dispatch a new start")

-- 4. Target notified while OFF then enabled (no target arg) must dispatch.
NS = reset()
NS.set_target("Bob")
NS.set_enabled(true)
check(NS.status().state == "requested", "enable after OFF target must queue")
NS.tick(engine, { running = true }, true)
check(start_calls == 1, "must dispatch after enabling a pre-set target")

-- 5. External native session: refuse activation and never stop it.
NS = reset()
spectators = "External"
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
check(start_calls == 0, "must refuse a preexisting external session")
check(NS.status().state == "failed" and NS.status().reason:find("refused", 1, true),
      "external refusal reason")
NS.set_enabled(false)
check(stop_calls == 0, "must never send a stop for an external session")

-- 6. Preexisting-session READ failure must fail closed.
NS = reset()
throw_read = true
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
check(start_calls == 0, "a throwing spectate read must fail closed (no dispatch)")
check(NS.status().reason:find("read failed", 1, true), "read-failure reason")
throw_read = false

-- 7. Target switch with an asynchronous native stop: bounded transition must
--    allow the new dispatch when the still-visible actor is OUR old target.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)       -- start Alice
spectators = "Alice"                            -- async stop leaves this visible
NS.set_target("Bob")
check(stop_calls == 1, "switch must stop the old owned session")
check(NS.status().state == "requested", "switch must queue the new target")
NS.tick(engine, { running = true }, true)       -- "Alice" still visible
check(start_calls == 2, "switch must dispatch despite a lingering async stop")

-- 8. The transition window is bounded: a stale actor beyond the guard is an
--    unverifiable external session and must be refused.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
spectators = "Alice"                            -- stale target beyond the guard
NS.set_target("Bob")
T = 3.0
NS.tick(engine, { running = true }, true)
check(start_calls == 1, "stale actor beyond transition window must be refused")

-- 9. Pending timeout without observation.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)       -- pending at T=0
T = 6.0
spectators = nil
NS.tick(engine, { running = true }, true)
check(NS.status().state == "failed" and NS.status().reason:find("timeout", 1, true),
      "unconfirmed pending session must fail on timeout")
check(NS.status().owned == true, "pending timeout must retain ownership for OFF/Stop cleanup")
check(NS.status().reason:find("ownership retained", 1, true) ~= nil,
      "single accepted-start timeout policy must be documented in status")
check(start_calls == 1, "pending timeout must not issue a second start")
T = 7.0
NS.tick(engine, { running = true }, true)
check(start_calls == 1, "no automatic repeat start after an accepted-start timeout")

-- 10. RPC error -> bounded retry; no dispatch before the retry interval.
NS = reset()
pc_a.ServerStartSpectatingPlayer = function() error("rpc boom") end
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
check(NS.status().state == "failed" and NS.status().rpc_errors == 1, "RPC error handling")
check(NS._state.needs_dispatch == true, "RPC error must schedule a retry")
T = 0.5
NS.tick(engine, { running = true }, true)
check(start_calls == 0, "no retry before the interval elapses")
T = 1.0
pc_a.ServerStartSpectatingPlayer = start_ok
NS.tick(engine, { running = true }, true)
check(start_calls == 1 and NS.status().state == "pending", "retry must dispatch")

-- 11. Stop RPC failure keeps ownership, records an explicit stop_pending
--     failure and retries only inside the bounded budget (no spam). A failed
--     stop must never be silently overwritten by set_enabled(false).
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
pc_a.ServerStopSpectatingPlayer = function() error("stop boom") end
NS.set_enabled(false)
check(NS.status().stop_calls == 0 and NS.status().rpc_errors == 1, "stop error counted")
check(NS.status().owned == true and NS.status().stop_pending == true,
      "failed stop must keep ownership + stop_pending")
check(NS.status().state == "failed" and NS.status().reason:find("stop RPC failed", 1, true),
      "stop failure must be explicit, not overwritten by 'disabled'")
check(NS._state.stop_attempts == 1, "first stop attempt recorded")
-- The disabled tick still drains a failed stop, but only after the interval.
T = 0.5
NS.tick(engine, { running = true }, true)
check(NS._state.stop_attempts == 1, "no stop retry before the retry interval")
T = 1.0
NS.tick(engine, { running = true }, true)
check(NS._state.stop_attempts == 2 and NS.status().rpc_errors == 2,
      "bounded stop retry after the interval")
T = 2.0
NS.tick(engine, { running = true }, true)
check(NS._state.stop_attempts == 3 and NS.status().state == "failed",
      "third stop attempt exhausts the retry budget")
T = 3.0
NS.tick(engine, { running = true }, true)
check(NS._state.stop_attempts == 3 and NS.status().rpc_errors == 3,
      "exhausted stop cleanup must not retry forever")
check(NS.status().owned == true, "exhausted cleanup still blocks new starts via retained ownership")
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
check(start_calls == 1, "no new start while a failed stop is outstanding")

-- 12. Controller replacement: never send a delayed stop to the new controller.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)       -- owned on pc_a
current_pc = pc_b
NS.tick(engine, { running = true }, true)
check(stop_calls == 0, "replacement controller must not receive our stop")
check(NS.status().owned == true and NS.status().reason:find("replaced", 1, true),
      "replacement controller keeps ownership, sends no stop and blocks new starts")

-- 13. Missing / invalid controller: fail closed with no RPC.
NS = reset()
NS.set_enabled(true, "Alice")
current_pc = nil
NS.tick(engine, { running = true }, true)
check(start_calls == 0 and NS.status().reason:find("controller unavailable", 1, true),
      "missing controller must fail closed")
current_pc = invalid_pc
NS.tick(engine, { running = true }, true)
check(start_calls == 0, "invalid controller must fail closed")

-- 14. Rehearsal suppression releases our session and re-arms requeue.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
NS.tick(engine, { running = true, rehearsal = true }, true)
check(stop_calls == 1, "rehearsal must release our session")
check(NS.status().state == "idle" and NS.status().suppressed == true, "rehearsal suppressed")
spectators = "Alice"                            -- async stop still visible after rehearsal
NS.tick(engine, { running = true, rehearsal = false }, true)
check(start_calls == 2, "re-arm after rehearsal must requeue and dispatch")

-- 15. Disarm suppression and re-arm.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
NS.tick(engine, { running = false }, false)
check(stop_calls == 1 and NS.status().suppressed == true, "disarm must release and suppress")
spectators = "Alice"                            -- async stop still visible
NS.tick(engine, { running = true }, true)
check(start_calls == 2, "re-arm after disarm must requeue and dispatch")

-- 16. Plain state: no userdata/function may leak across ticks.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
for k, v in pairs(NS._state) do
  local t = type(v)
  check(t ~= "userdata" and t ~= "function",
        "state field " .. tostring(k) .. " leaked a " .. t)
  if t == "table" then
    for kk, vv in pairs(v) do
      local tt = type(vv)
      check(tt ~= "userdata" and tt ~= "function",
            "nested state field " .. tostring(kk) .. " leaked a " .. tt)
    end
  end
end

-- 17. Camera guard only while disarmed, inside its bounded window.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
NS.set_enabled(false)
local reclaims = 0
_G.RACECAM_CORE = { running = false,
  reclaim_view = function() reclaims = reclaims + 1 return true end }
check(NS.guard_tick() == true and reclaims == 1, "guard reclaims while disarmed")
_G.RACECAM_CORE.running = true
check(NS.guard_tick() == false and reclaims == 1, "guard must not write camera while armed")
T = 2.0
_G.RACECAM_CORE.running = false
check(NS.guard_tick() == false, "guard must expire")

-- 18. Retry attempts are capped (no unbounded RPC spam).
NS = reset()
pc_a.ServerStartSpectatingPlayer = function() error("boom") end
NS.set_enabled(true, "Alice")
for i = 1, 6 do
  T = (i - 1) * 1.1
  NS.tick(engine, { running = true }, true)
end
check(NS.status().attempts <= 3, "dispatch attempts must be bounded")
check(NS._state.needs_dispatch == false, "exhausted retries must stop dispatching")
for _ = 1, 3 do NS.set_target("Alice") end
NS.tick(engine, { running = true }, true)
check(NS.status().attempts == 3 and NS._state.needs_dispatch == false,
      "repeated same-target notifications must not reset exhaustion")

-- 19. Stale OBSERVED is rechecked and invalidated once (no per-frame spam).
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
spectators = "Alice"
NS.tick(engine, { running = true }, true)
check(NS.status().state == "observed", "session observed before the native target changed")
spectators = "Bob"                          -- native target is no longer ours
NS.tick(engine, { running = true }, true)
check(NS.status().state == "failed" and NS.status().reason:find("no longer observed", 1, true),
      "stale observation must be invalidated")
check(start_calls == 1, "stale observation must not trigger a new start")
local stale_reason = NS.status().reason
NS.tick(engine, { running = true }, true)
check(NS.status().reason == stale_reason, "stale observation must not churn reason each tick")

-- 20. core.stop()/panic style DIRECT release while enabled keeps the rearm
--     path alive, but never restarts while disarmed or rehearsing.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)    -- start #1
spectators = "Alice"
NS.release("core_stop")                     -- direct release, no suppressed flag
check(NS.status().state == "idle" and NS.status().owned == false,
      "direct release while enabled must clear ownership")
NS.tick(engine, { running = false }, false)  -- disarmed: no restart
check(start_calls == 1, "must not restart while disarmed after release")
NS.tick(engine, { running = true, rehearsal = true }, true)
check(start_calls == 1, "must not restart during rehearsal after release")
NS.set_enabled(true, "Alice")               -- rearm same selected target
check(NS.status().state == "requested", "same-target rearm after direct release must queue")
NS.tick(engine, { running = true }, true)
check(start_calls == 2, "rearm after core.stop-style release must restart the new armed session")

-- Actual Stop cancels the frame loop: re-arm need not pass through an
-- intermediate disarmed tick or send an explicit set_enabled notification.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
NS.release("core_stop")
NS.tick(engine, { running = true }, true)
check(start_calls == 2, "direct Stop -> Arm without target notification must restart")

-- A successful deferred stop must resume the target switch it blocked.
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
pc_a.ServerStopSpectatingPlayer = function() error("transient stop") end
NS.set_target("Bob")
NS.tick(engine, { running = true }, true)
check(start_calls == 1 and NS.status().stop_pending, "switch blocked on failed stop")
pc_a.ServerStopSpectatingPlayer = function() stop_calls = stop_calls + 1 end
T = 1.1
NS.guard_tick()
NS.tick(engine, { running = true }, true)
check(start_calls == 2 and NS.status().target_name == "Bob", "successful stop retry resumes selected target")

-- Repeated unchanged director notifications must not reset PRE-RPC attempts.
NS = reset()
pc_a.ServerStartSpectatingPlayer = function() error("transient start") end
NS.set_enabled(true, "Alice")
for i = 1, 8 do
  T = i * 1.1
  NS.set_target("Alice")
  NS.tick(engine, { running = true }, true)
end
check(NS.status().attempts == 3 and NS.status().rpc_errors == 3,
      "same target between retries must not reset attempt budget")

-- 21. Camera guard is bound to the stop's controller identity and cancelled
--     on replacement (never writes the new controller's camera).
NS = reset()
NS.set_enabled(true, "Alice")
NS.tick(engine, { running = true }, true)
NS.set_enabled(false)                       -- successful stop arms guard on pc_a
local reclaims = 0
_G.RACECAM_CORE = { running = false,
  reclaim_view = function() reclaims = reclaims + 1 return true end }
current_pc = pc_b
check(NS.guard_tick() == false and reclaims == 0,
      "guard must not reclaim on a replacement controller")
check(NS._state.guard_until == 0, "replacement must cancel the guard window")

-- 22. Post-hook re-pins RaceCam camera synchronously on ClientStartSpectatingActor
--     / ClientStopSpectatingPlayer while armed, and is a no-op when disarmed,
--     rehearsing, OFF, or on a different controller.
local hooked = {}
local next_hid = 1
_G.RegisterHook = function(path, pre, post)
  local id = next_hid
  next_hid = next_hid + 1
  hooked[path] = { pre = pre, post = post, id = id }
  return id, id + 100
end
_G.UnregisterHook = function(path) hooked[path] = nil end
NS = reset()
check(hooked["/Script/MotorTown.MotorTownPlayerController:ClientStartSpectatingActor"] == nil,
      "hooks must stay unregistered while OFF")
local repins = 0
local repin_pc = nil
_G.RACECAM_CORE = {
  running = true, rehearsal = false,
  pin_camera = function(pc) repins = repins + 1 repin_pc = pc return true end,
}
NS.set_enabled(true, "Alice")
NS.tick(engine, _G.RACECAM_CORE, true)
local h_start = hooked["/Script/MotorTown.MotorTownPlayerController:ClientStartSpectatingActor"]
local h_stop = hooked["/Script/MotorTown.MotorTownPlayerController:ClientStopSpectatingPlayer"]
check(h_start ~= nil and type(h_start.post) == "function", "ClientStart post-hook must register")
check(h_stop ~= nil and type(h_stop.post) == "function", "ClientStop post-hook must register")
h_start.post({ get = function() return pc_a end })
check(repins == 1 and repin_pc == pc_a, "ClientStart post-hook must re-pin RaceCam camera while armed")
h_start.post({ get = function() return pc_b end })
check(repins == 1, "post-hook must ignore non-owning controller")
_G.RACECAM_CORE.rehearsal = true
h_start.post({ get = function() return pc_a end })
check(repins == 1, "post-hook must not touch camera in rehearsal")
_G.RACECAM_CORE.rehearsal = false
_G.RACECAM_CORE.running = false
h_stop.post({ get = function() return pc_a end })
check(repins == 1, "post-hook must not touch camera when disarmed")
_G.RegisterHook = nil
_G.UnregisterHook = nil

-- 23+. Late ClientStopSpectatingPlayer reclaim regressions. The stop hook is
--     now distinct from the start hook; re-install the hook mocks after the
--     previous scenario tore them down.
local START_PATH = "/Script/MotorTown.MotorTownPlayerController:ClientStartSpectatingActor"
local STOP_PATH  = "/Script/MotorTown.MotorTownPlayerController:ClientStopSpectatingPlayer"
_G.RegisterHook = function(path, pre, post)
  hooked[path] = { pre = pre, post = post }
  return 1, 2
end
_G.UnregisterHook = function(path) hooked[path] = nil end
local function stop_post()
  local h = hooked[STOP_PATH]
  check(h ~= nil and type(h.post) == "function", "stop hook must be registered")
  return h.post
end
local function start_post()
  local h = hooked[START_PATH]
  check(h ~= nil and type(h.post) == "function", "start hook must be registered")
  return h.post
end
local hook_reclaims, hook_pins = 0, 0
local core = { running = true, rehearsal = false,
  pin_camera = function() hook_pins = hook_pins + 1 return true end,
  reclaim_view = function() hook_reclaims = hook_reclaims + 1 return true end }

-- 23. A disarmed stop post-hook reclaims the camera synchronously (the exact
--     bug: the old single hook returned early when core.running == false).
NS = reset()
hook_reclaims, hook_pins = 0, 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
NS.release("core_stop")
core.running = false
local sp = stop_post()
sp({ get = function() return pc_a end })
check(hook_reclaims == 1 and hook_pins == 0,
      "disarmed stop hook must reclaim camera synchronously")
sp(nil)  -- identity fallback through get_pc() when ctx has no get()
check(hook_reclaims == 2, "stop hook must also work via the get_pc() fallback")

-- 24. The stated regression: Native Spectate OFF at T=0 (owner cleared, 1.5s
--     guard armed), Core.stop() at T=2 (guard expired), THEN a late native
--     stop RPC arrives. The bounded last-owned window must still cover it.
NS = reset()
hook_reclaims, hook_pins = 0, 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
NS.set_enabled(false)                 -- successful stop at T=0
check(NS.status().owned == false, "OFF must clear ownership")
T = 2.0
NS.release("core_stop")               -- Core.stop-style release with no owner
core.running = false
check(NS._state.guard_until < T, "short guard window must have expired")
check(NS._state.last_owned_identity ~= nil and NS._state.last_owned_until >= T,
      "last-owned identity/window must survive past the guard")
sp = stop_post()
sp({ get = function() return pc_a end })
check(hook_reclaims == 1, "late stop RPC after Core.stop must reclaim past guard window")

-- 25. A replacement / different controller identity must never be reclaimed.
NS = reset()
hook_reclaims = 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
NS.release("core_stop")
core.running = false
sp = stop_post()
sp({ get = function() return pc_b end })
check(hook_reclaims == 0, "stop on another controller must not reclaim")

-- 26. Hook registered but no session we ever owned: unrelated manual native
--     spectating must be left completely alone. The start hook stays a no-op
--     while disarmed (no camera write of any kind).
NS = reset()
hook_reclaims, hook_pins = 0, 0
core.running, core.rehearsal = false, false
_G.RACECAM_CORE = core
NS.set_enabled(true)                  -- registers hooks, no target/session
NS.set_enabled(false)
check(NS._state.last_owned_identity == nil, "no session must not arm the reclaim window")
sp = stop_post()
sp({ get = function() return pc_a end })
check(hook_reclaims == 0, "unrelated manual spectate stop must not touch camera")
local st = start_post()
st({ get = function() return pc_a end })
check(hook_reclaims == 0 and hook_pins == 0, "disarmed start hook must stay a no-op")

-- 27. Rehearsal must never touch the camera from either hook.
NS = reset()
hook_reclaims, hook_pins = 0, 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
NS.release("core_stop")
core.running, core.rehearsal = false, true
sp = stop_post()
st = start_post()
sp({ get = function() return pc_a end })
st({ get = function() return pc_a end })
check(hook_reclaims == 0 and hook_pins == 0, "rehearsal must never touch the camera")
core.rehearsal = false

-- 28. While armed the stop hook keeps its unchanged re-pin behaviour.
NS = reset()
hook_reclaims, hook_pins = 0, 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
sp = stop_post()
sp({ get = function() return pc_a end })
check(hook_pins == 1 and hook_reclaims == 0, "armed stop hook must re-pin, not reclaim")

-- 29. The reclaim window is bounded: a very late RPC past it is ignored.
NS = reset()
hook_reclaims = 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
NS.release("core_stop")
T = 6.0
core.running = false
sp = stop_post()
sp({ get = function() return pc_a end })
check(hook_reclaims == 0, "reclaim window must be bounded")

-- 30. A failed stop retains ownership; the late stop RPC still reclaims on
--     that exact controller identity via stop_identity.
NS = reset()
hook_reclaims = 0
core.running, core.rehearsal = true, false
_G.RACECAM_CORE = core
NS.set_enabled(true, "Alice")
NS.tick(engine, core, true)
pc_a.ServerStopSpectatingPlayer = function() error("stop boom") end
NS.release("core_stop")
check(NS.status().owned == true and NS.status().stop_pending == true,
      "failed stop must retain ownership")
core.running = false
sp = stop_post()
sp({ get = function() return pc_a end })
check(hook_reclaims == 1, "failed stop still owns controller -> reclaim")

print("NATIVE_SPECTATE_OK")
'''


class NativeSpectateTests(unittest.TestCase):
    def _run(self, body: str, token: str, prefix: str) -> None:
        tmpdir = Path(tempfile.mkdtemp(prefix=f"racecam_native_{prefix}_", dir=SCRATCH))
        try:
            harness = (NATIVE_PRELUDE + body).replace(
                "__DATA_DIR__", str(tmpdir)
            ).replace("__REPO_ROOT__", str(REPO))
            harness_path = tmpdir / "harness.lua"
            harness_path.write_text(harness, encoding="utf-8")
            # hostrun.sh stages scripts to /tmp/hr-<basename>; a unique
            # basename prevents concurrent harnesses sharing a staged file.
            wrapper_path = tmpdir / f"run_{tmpdir.name}.sh"
            wrapper_path.write_text(
                "#!/usr/bin/env bash\nset -u\n"
                f'nix shell nixpkgs#lua5_4 -c lua "{harness_path}"\n',
                encoding="utf-8",
            )
            proc = subprocess.run(
                [str(HOSTRUN), str(wrapper_path)],
                capture_output=True, text=True, timeout=180,
            )
            # A missing Lua runtime and a failing harness are NOT the same:
            # never gate a real harness failure into a skip.
            self.assertEqual(
                0, proc.returncode,
                f"native spectate harness failed:\n{proc.stdout}\n{proc.stderr}",
            )
            self.assertIn(token, proc.stdout, f"{proc.stdout}\n{proc.stderr}")
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)

    def test_native_spectate_behaviour(self) -> None:
        """Real Lua 5.4 lifecycle/safety harness (all scenarios, mocked)."""
        self._run(NATIVE_HARNESS, "NATIVE_SPECTATE_OK", "behaviour")

    def test_native_spectate_static_surface(self) -> None:
        """Adapter API present; forbidden movement/watch/defer APIs absent."""
        src = ADAPTER.read_text(encoding="utf-8")
        # Header prose documents what we deliberately avoid; inspect code only.
        code = "\n".join(
            line for line in src.splitlines()
            if not line.lstrip().startswith("--")
        )
        for needle in (
            "function M.set_enabled(", "function M.set_target(",
            "function M.release(", "function M.tick(",
            "function M.guard_tick()", "function M.status()",
            "ServerStartSpectatingPlayer", "ServerStopSpectatingPlayer",
            "preexisting_state", "observed_target_matches", "actor_matches",
            "suppress", "requeue_after_suppression", "transition_until",
            "stop_pending", "stop_attempt", "maybe_retry_stop",
            "guard_identity", "observed_state",
            "owns_or_recently_released", "last_owned_identity",
            "reclaim_camera_on_native_stop",
        ):
            with self.subTest(needle=needle):
                self.assertIn(needle, src, f"native_spectate.lua missing {needle}")
        for forbidden in (
            "ServerStartSpectatingActor", "ServerAddRGWatchActor",
            "ServerRemoveRGWatchActor", "Server_RGWatchActorsBySpectating",
            "pc:ClientStartSpectating", "pc.ClientStartSpectating",
            "pc:ClientStopSpectating", "pc.ClientStopSpectating",
            "seated_vehicle",
            "ExecuteInGameThread", "LoopInGameThreadWithDelay",
            "K2_SetActorLocation", "SetActorLocation", "SetViewTargetWithBlend",
            "Teleport", "SetWorldGravity", "MoveComponentTo",
        ):
            with self.subTest(forbidden=forbidden):
                self.assertNotIn(
                    forbidden, code,
                    f"native_spectate.lua must not reference {forbidden}",
                )
        # No cross-tick retention of UObjects via module-level locals either.
        self.assertNotIn("ExecuteWithDelay", code)


if __name__ == "__main__":
    unittest.main(verbosity=2)
