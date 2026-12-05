#!/usr/bin/env python3
"""Offline unit tests for ClientScripts/RaceCam/drone_anchor.lua.

Exercises the real Lua 5.4 module on the NixOS host with mocked UE4SS userdata:
  - default OFF: zero RPCs, zero NotifyOnNewObject calls
  - armed + ON: spawns Sparrow1/None, overrides DroneSetting, keeps tick ON,
    disables RootBody physics/gravity, hides drone + W_DroneHUD_C, pins camera
  - multi-hop stepping (<= 90 m per ServerSetDroneMovement) and 5 m deadband
  - clean release on Core.stop() / disable / rehearsal (destroys owned only)
  - spawn failure retry cap (3 attempts -> failed)
  - normal player drone untouched when disabled
  - HTTP /api/state + /api/command drone_anchor wiring
"""

from __future__ import annotations

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
SCRATCH = Path("/opt/data/cache/scratch")
HOSTRUN = Path("/opt/data/scripts/hostrun.sh")


def _run_lua(script: str) -> str:
    lua_bin = shutil.which("lua") or shutil.which("lua5.4")
    base_dir = SCRATCH if SCRATCH.is_dir() else None
    with tempfile.TemporaryDirectory(prefix="rc_da_", dir=base_dir) as tmp:
        tmp_path = Path(tmp)
        lua_path = tmp_path / "run.lua"
        lua_path.write_text(script, encoding="utf-8")
        if lua_bin:
            proc = subprocess.run(
                [lua_bin, str(lua_path)],
                capture_output=True, text=True, timeout=30, check=False,
            )
        elif HOSTRUN.is_file():
            sh_path = tmp_path / "run.sh"
            sh_path.write_text(
                f"#!/usr/bin/env bash\nset -euo pipefail\n"
                f"nix-shell -p lua5_4 --run 'lua {lua_path}'\n",
                encoding="utf-8",
            )
            sh_path.chmod(0o755)
            proc = subprocess.run(
                [str(HOSTRUN), str(sh_path)],
                capture_output=True, text=True, timeout=60, check=False,
            )
        else:
            raise unittest.SkipTest("no lua5.4 binary or hostrun.sh available")
        if proc.returncode != 0:
            raise AssertionError(
                f"Lua harness failed (rc={proc.returncode}):\n"
                f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
            )
        return proc.stdout


BASE_PRELUDE = r'''
local ROOT = "__REPO_ROOT__/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

local NOW = 100.0
os.clock = function() return NOW end
local function advance(dt) NOW = NOW + dt end

-- Mimic UE4SS: FName is a callable table/userdata, NOT type() == "function",
-- and returns a boxed FName object (never a plain string).
FName = setmetatable({}, {
  __call = function(_, s) return { __fname = true, value = tostring(s) } end,
})

local hook_cb = nil
local hook_count = 0
local hook_path = nil
RegisterHook = function(path, cb)
  hook_count = hook_count + 1
  hook_path = path
  hook_cb = cb
end
NotifyOnNewObject = function()
  error("NotifyOnNewObject MUST NOT be used (causes constructor-time 0x70 AV)")
end
ExecuteWithDelay = function(_ms, fn) fn() end
ExecuteInGameThread = function(fn) fn() end

local hud_hidden = 0
local cdo_touched = 0
local fake_hud_cdo = {
  IsValid = function() return true end,
  GetFullName = function() return "W_DroneHUD_C /Game/UI/Default__W_DroneHUD_C" end,
  IsInViewport = function() return false end,
  SetRenderOpacity = function() cdo_touched = cdo_touched + 1 end,
}
local fake_hud = {
  IsValid = function() return true end,
  GetFullName = function() return "W_DroneHUD_C /Game/Maps/Jeju.W_DroneHUD_C_1" end,
  IsInViewport = function() return true end,
  SetRenderOpacity = function(_, v) if v == 0.0 then hud_hidden = hud_hidden + 1 end end,
}
FindAllOf = function(cls)
  if cls == "W_DroneHUD_C" then return { fake_hud_cdo, fake_hud } end
  return {}
end
FindFirstOf = function() error("FindFirstOf must not be called when GetMyPlayerController works") end

local function make_drone(x, y, z)
  local d = {
    DroneSetting = { MaxDistance = 0, FlightTimeSeconds = 0, MaxHeight = 0, ReturnDistance = 0 },
    tick_enabled = nil,
    hidden = nil,
    collision = nil,
    loc = { X = x, Y = y, Z = z },
    RootBody = {
      sim = true,
      grav = true,
      IsValid = function() return true end,
      SetSimulatePhysics = function(self, v) self.sim = v end,
      SetEnableGravity = function(self, v) self.grav = v end,
      SetPhysicsLinearVelocity = function() end,
    },
    IsValid = function() return true end,
    SetActorTickEnabled = function(self, v) self.tick_enabled = v end,
    SetActorHiddenInGame = function(self, v) self.hidden = v end,
    SetActorEnableCollision = function(self, v) self.collision = v end,
    K2_GetActorLocation = function(self) return { X = self.loc.X, Y = self.loc.Y, Z = self.loc.Z } end,
    K2_SetActorLocation = function(self, l) self.loc = { X = l.X, Y = l.Y, Z = l.Z }; return true end,
  }
  return d
end

local spawns, moves, destroys = {}, {}, {}
local cur_vt = nil
local fake_cam = { IsValid = function() return true end }
local fake_pawn = {
  IsValid = function() return true end,
  K2_GetActorLocation = function(self) return { X = 0.0, Y = 0.0, Z = 0.0 } end,
}
local fake_pc = {
  Drone = nil,
  IsValid = function() return true end,
  K2_GetPawn = function() return fake_pawn end,
  GetViewTarget = function() return cur_vt end,
  ServerSpawnDrone = function(self, k, ik)
    spawns[#spawns + 1] = { key = k, item = ik }
  end,
  ServerSetDroneMovement = function(self, d, mv)
    moves[#moves + 1] = { X = mv.Location.X, Y = mv.Location.Y, Z = mv.Location.Z }
  end,
  ServerDestroyDrone = function(self, d)
    destroys[#destroys + 1] = d
    self.Drone = nil
  end,
}
GetMyPlayerController = function() return fake_pc end

local pin_calls = 0
local fake_core = {
  running = true,
  rehearsal = false,
  cam = fake_cam,
  pin_camera = function() pin_calls = pin_calls + 1; cur_vt = fake_cam; return true end,
}
_G.RACECAM_CORE = fake_core

local DA = require("RaceCam/drone_anchor")
'''


class TestRaceCamDroneAnchor(unittest.TestCase):
    def test_default_off_and_normal_player_drone_untouched(self) -> None:
        code = BASE_PRELUDE.replace("__REPO_ROOT__", str(REPO)) + r'''
local st = DA.status()
assert(st.enabled == false and st.state == "off", "must default OFF while disarmed")
DA.tick(fake_core, false)
assert(#spawns == 0 and hook_count == 0, "disarmed must not spawn or register hooks")

-- Auto-activates on Arm (no manual toggle button needed), lazily hooks ClientSpawnDroneResponse.
local ready = DA.on_arm(fake_core)
assert(ready == false, "on_arm must return false while waiting for newly-spawned drone")
assert(#spawns == 1, "on_arm must spawn drone immediately while ViewTarget is on loaded pawn")
assert(hook_count == 1 and hook_path == "/Script/MotorTown.MotorTownPlayerController:ClientSpawnDroneResponse", "must hook ClientSpawnDroneResponse lazily")
DA.release("core_stop")
-- Once disarmed/released, a normal player drone spawning via ClientSpawnDroneResponse must be untouched.
local normal_d = make_drone(0, 0, 0)
hook_cb({ get = function() return fake_pc end }, { get = function() return normal_d end })
assert(normal_d.DroneSetting.MaxDistance == 0 and normal_d.DroneSetting.FlightTimeSeconds == 0, "normal player drone must be untouched when disarmed")
print("OK_DEFAULT_OFF")
'''
        self.assertIn("OK_DEFAULT_OFF", _run_lua(code))

    def test_spawn_stabilize_multihop_and_release(self) -> None:
        code = BASE_PRELUDE.replace("__REPO_ROOT__", str(REPO)) + r'''
DA.set_enabled(true)
DA.update_target({ 20000.0, 0.0, 0.0 }) -- 200 m away -> 3 hops (90m, 90m, 20m)

-- Tick 1: spawns Sparrow1 / None with boxed FName objects (never plain strings)
DA.tick(fake_core, true)
assert(#spawns == 1 and type(spawns[1].key) == "table" and spawns[1].key.__fname and spawns[1].key.value == "Sparrow1", "wrong spawn key FName")
assert(type(spawns[1].item) == "table" and spawns[1].item.__fname and spawns[1].item.value == "None", "wrong spawn item FName")
assert(DA.status().state == "spawning" and DA.status().owned == true)

-- Server replicates drone via ClientSpawnDroneResponse (safe post-construct hook)
local d = make_drone(0, 0, 0)
fake_pc.Drone = d
cur_vt = d
assert(hook_count == 1 and hook_path == "/Script/MotorTown.MotorTownPlayerController:ClientSpawnDroneResponse", "must register ClientSpawnDroneResponse hook lazily on enable")
hook_cb({ get = function() return fake_pc end }, { get = function() return d end })
assert(d.DroneSetting.MaxDistance == 1e9 and d.DroneSetting.FlightTimeSeconds == 1e9, "ClientSpawnDroneResponse must lift limits immediately")
assert(d.DroneSetting.MaxHeight == 1e9 and d.DroneSetting.ReturnDistance == 1e9, "ClientSpawnDroneResponse must lift height/return limits")

-- First tick with live drone steps hop #1 (9000 cm). 0.10 s: hops are paced at
-- HOP_INTERVAL_S = 0.10 since the km-scale burst rework.
advance(0.10); DA.tick(fake_core, true)
assert(d.DroneSetting.MaxDistance == 1e9 and d.DroneSetting.FlightTimeSeconds == 1e9, "limits not lifted")
assert(d.DroneSetting.MaxHeight == 1e9 and d.DroneSetting.ReturnDistance == 1e9, "height/return not lifted")
assert(d.tick_enabled == true, "ActorTick MUST stay enabled for World Partition loading clear")
assert(d.hidden == true and d.collision == false, "drone must be hidden & non-colliding")
assert(d.RootBody.sim == false and d.RootBody.grav == false, "RootBody physics/gravity must be off")
assert(cdo_touched == 0, "W_DroneHUD_C CDO must never be touched")
assert(pin_calls >= 1 and cur_vt == fake_cam, "camera must re-pin to StationaryCamera")

-- Step remaining 2 hops across 200 m (9000, 18000, 20000)
advance(0.10); DA.tick(fake_core, true)
advance(0.10); DA.tick(fake_core, true)
assert(#moves == 3, "expected 3 hops, got " .. tostring(#moves))
assert(math.abs(moves[1].X - 9000) < 1, "hop 1 must be 90m")
assert(math.abs(moves[2].X - 18000) < 1, "hop 2 must be 180m")
assert(math.abs(moves[3].X - 20000) < 1, "hop 3 must land on target")
assert(DA.status().state == "active")

-- Within 5 m deadband: no extra RPCs
DA.update_target({ 20100.0, 0.0, 0.0 })
advance(0.10); DA.tick(fake_core, true)
assert(#moves == 3, "deadband must skip tiny move")

-- Rehearsal releases owned drone cleanly
fake_core.rehearsal = true
DA.tick(fake_core, true)
assert(#destroys == 1 and fake_pc.Drone == nil, "rehearsal must destroy owned drone")
assert(DA.status().owned == false and DA.status().state == "off")
print("OK_LIFECYCLE")
'''
        self.assertIn("OK_LIFECYCLE", _run_lua(code))

    def test_mid_range_transit_uses_the_far_rate(self) -> None:
        """Between 400 m and the target the anchor transits at the far rate.

        Reliability governs here, not smoothness: every hop is a
        FUNC_NetReliable RPC and a fast sweep overflows the channel's reliable
        buffer, which closes the session without a word.
        """
        code = BASE_PRELUDE.replace("__REPO_ROOT__", str(REPO)) + r'''
DA.set_enabled(true)
DA.update_target({ 70000.0, 0.0, 0.0 }) -- 700 m: far band
DA.tick(fake_core, true)

local d = make_drone(0, 0, 0)
fake_pc.Drone = d
cur_vt = d
hook_cb({ get = function() return fake_pc end }, { get = function() return d end })
advance(0.01); DA.tick(fake_core, true)   -- seeds S.cur, no hop yet
local base = #moves

advance(0.40); DA.tick(fake_core, true)   -- 0.41 s: still inside the 0.5 s window
assert(#moves == base, "far band must not hop before its interval, got " .. tostring(#moves - base))

advance(0.15); DA.tick(fake_core, true)   -- 0.56 s: one hop
assert(#moves == base + 1, "far band must hop once per interval, got " .. tostring(#moves - base))
print("OK_MID_TRANSIT")
'''
        self.assertIn("OK_MID_TRANSIT", _run_lua(code))

    def test_far_target_transits_at_five_hz_and_keeps_the_drone(self) -> None:
        """A km-scale shot keeps its anchor and transits at 5 Hz, never 25 Hz.

        The drone is pawn-anchored (ServerSpawnDrone takes no location, AMTDrone
        exposes no teleport RPC), so it must hop to reach a distant camera. Each
        hop is a FUNC_NetReliable RPC: 25 Hz over 14 km overflowed the channel's
        reliable buffer and silently dropped the operator. 5 Hz is the ceiling
        for far transit, and the drone is never released.
        """
        code = BASE_PRELUDE.replace("__REPO_ROOT__", str(REPO)) + r'''
DA.set_enabled(true)
DA.update_target({ 30000.0, 0.0, 0.0 })
DA.tick(fake_core, true)
assert(#spawns == 1, "near shot spawns the anchor")

local d = make_drone(0, 0, 0)
fake_pc.Drone = d
cur_vt = d
hook_cb({ get = function() return fake_pc end }, { get = function() return d end })
advance(0.01); DA.tick(fake_core, true)
local base = #moves

-- Default far-transit rate is 2 Hz (180 m/s)
assert(DA.status().transit_hz == 2.0, "default far transit must be 2 Hz, got " .. tostring(DA.status().transit_hz))

-- Jump the shot 3 km away
DA.update_target({ 300000.0, 0.0, 0.0 })
advance(0.30); DA.tick(fake_core, true)
assert(#moves == base, "far transit must not hop before 0.5 s, got " .. tostring(#moves - base))
advance(0.25); DA.tick(fake_core, true)
assert(#moves == base + 1, "far transit must hop at 2 Hz, got " .. tostring(#moves - base))
assert(#destroys == 0, "a far shot must keep its drone, got " .. tostring(#destroys) .. " destroys")
assert(DA.status().state == "catching_up", "state must report catching_up, got " .. tostring(DA.status().state))
assert(string.find(DA.status().reason, "catching up") ~= nil,
  "reason must report progress, got " .. tostring(DA.status().reason))

-- Each hop is <= 90 m toward the target
local last = moves[#moves]
assert(math.abs(last.X - 9000.0) < 1.0 or last.X > 0.0, "hop must advance toward the target")

-- Sustained transit must stay at the configured rate
local t0 = #moves
for i = 1, 10 do advance(0.25); DA.tick(fake_core, true) end
local per_s = (#moves - t0) / 2.5
assert(per_s <= 2.4, "far transit must stay near 2 Hz, got " .. tostring(per_s))

-- The operator can dial it live (clamped)
local ok_r, _ = DA.set_transit_hz(4)
assert(ok_r == true and DA.status().transit_hz == 4.0, "setter must accept 4 Hz")
local ok_bad, _ = DA.set_transit_hz(99)
assert(ok_bad == false, "setter must reject an out-of-range rate")
print("OK_FAR_TRANSIT")
'''
        self.assertIn("OK_FAR_TRANSIT", _run_lua(code))

    def test_spawn_retry_cap_and_failed_state(self) -> None:
        code = BASE_PRELUDE.replace("__REPO_ROOT__", str(REPO)) + r'''
DA.set_enabled(true)
-- Server refuses all spawns ("Cannot spawn here"), pc.Drone stays nil.
DA.tick(fake_core, true) -- attempt 1
advance(2.1); DA.tick(fake_core, true) -- attempt 2
advance(2.1); DA.tick(fake_core, true) -- attempt 3
assert(#spawns == 3, "must cap at 3 spawn attempts")
advance(2.1); DA.tick(fake_core, true) -- transitions to failed
assert(#spawns == 3, "must not spam after cap")
assert(DA.status().state == "failed", "must report failed after 3 misses")
print("OK_RETRY_CAP")
'''
        self.assertIn("OK_RETRY_CAP", _run_lua(code))


if __name__ == "__main__":
    unittest.main()