#!/usr/bin/env python3
"""Offline gates: RaceCam hot paths must avoid GUObjectArray scans on the O(1) path.

When Helpers.lua's GetMyPlayerController()/GetCachedWorld() are available,
FindFirstOf/FindAllOf must not be called at all by the hot lookups exercised
below. Every harness runs real Lua 5.4 on the NixOS host with mocked UE4SS
userdata; no live client, server or deployment is touched.

Run: python3 -B -m unittest tests.test_racecam_o1_lookup -v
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

# Shared prelude: O(1) seams are present and return fresh mocks. The scan
# functions are instrumented and MUST stay at zero on every asserted path.
PRELUDE = r'''
local DATA_DIR = "__DATA_DIR__"
local ROOT = "__REPO_ROOT__/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

local real_getenv = os.getenv
os.getenv = function(k)
  if k == "RACECAM_DIR" then return DATA_DIR end
  return real_getenv(k)
end
RequireSafe = function() return nil end
CreateInvalidObject = function() return { IsValid = function() return false end } end
LogOutput = function() end
LoopInGameThreadWithDelay = function() return true end
LoopInGameThreadAfterFrames = function() return true end
IsValid = function(o) return o ~= nil end
StaticFindObject = function() return nil end
package.preload["socket"] = function()
  return { bind = function() error("socket.bind must not be called here") end }
end

local find_first_calls, find_all_calls = 0, 0
FindFirstOf = function(cls) find_first_calls = find_first_calls + 1; return nil end
FindAllOf = function(cls) find_all_calls = find_all_calls + 1; return {} end

local function fname(s) return { ToString = function() return s end } end
local function mk_pawn(name, x)
  return {
    IsValid = function() return true end,
    PlayerState = {
      IsValid = function() return true end,
      GetPlayerName = function() return fname(name) end,
    },
    K2_GetActorLocation = function() return { X = x, Y = 0, Z = 0 } end,
    K2_GetActorRotation = function() return { Yaw = 0 } end,
  }
end
local function mk_ps(name, pawn)
  return {
    IsValid = function() return true end,
    GetPlayerName = function() return fname(name) end,
    PawnPrivate = pawn,
  }
end

local alice, bob = mk_pawn("Alice", 1), mk_pawn("Bob", 2)
local game_state = {
  IsValid = function() return true end,
  -- Two streamed-in pawns, a duplicate PlayerState for Alice (dedupe check)
  -- and a culled remote driver with no PawnPrivate (must stay in player_states).
  PlayerArray = {
    mk_ps("Alice", alice),
    mk_ps("Bob", bob),
    mk_ps("Alice", alice),
    mk_ps("Remote", nil),
  },
}
local world = { IsValid = function() return true end, GameState = game_state }
local local_pawn = mk_pawn("Local", 0)
local pc = {
  IsValid = function() return true end,
  StationaryCamera = { IsValid = function() return true end },
  K2_GetPawn = function() return local_pawn end,
  GetWorld = function() return world end,
  GetName = function() return fname("LocalPC") end,
  GetFullName = function() return fname("LocalPC_Full") end,
  GetViewTarget = function() return {} end,
  SetViewTargetWithBlend = function() end,
  ServerRemoveEvent = function() end,
}
-- O(1) seams: both return the same fresh world/controller objects (matching
-- Helpers.lua semantics) without any GUObjectArray enumeration.
GetCachedWorld = function() return world end
GetMyPlayerController = function() return pc end

local function reset_scans() find_first_calls, find_all_calls = 0, 0 end
local function assert_zero_scans(label)
  assert(find_first_calls == 0 and find_all_calls == 0,
    label .. ": FindFirstOf=" .. find_first_calls .. " FindAllOf=" .. find_all_calls)
end

package.preload["RaceCam/live_events"] = function()
  return {
    current_event = function() return nil end,
    list = function() return {} end,
    find_event_guid_parts = function(s)
      if s ~= "0123456789abcdef0123456789abcdef" then return nil end
      return { A = 1, B = 2, C = 3, D = 4, player_count = 2, waypoint_count = 2 }
    end,
  }
end
'''


class RaceCamO1LookupTests(unittest.TestCase):
    def _run(self, body: str, token: str, prefix: str) -> None:
        tmpdir = Path(tempfile.mkdtemp(prefix=f"racecam_o1_{prefix}_", dir=SCRATCH))
        try:
            harness = (PRELUDE + body).replace("__DATA_DIR__", str(tmpdir)).replace(
                "__REPO_ROOT__", str(REPO)
            )
            harness_path = tmpdir / "harness.lua"
            harness_path.write_text(harness, encoding="utf-8")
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
            self.assertEqual(
                0, proc.returncode,
                f"O(1) harness failed:\n{proc.stdout}\n{proc.stderr}",
            )
            self.assertIn(token, proc.stdout, f"{proc.stdout}\n{proc.stderr}")
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)

    def test_shot_engine_hot_lookups_zero_scans(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")
local Core = { apply_pose = function() end, rehearsal = true }
local e = Engine.new(Core, Presets, { shots = {} }, nil)

reset_scans()
local states = e:player_states()
assert(#states == 4, "player_states expected 4 (incl. duplicate + culled), got " .. tostring(#states))
assert_zero_scans("player_states")

reset_scans()
local pawns = e:pawns()
assert(#pawns == 2, "pawns must dedupe by object and skip culled remote, got " .. tostring(#pawns))
assert(pawns[1] == alice and pawns[2] == bob, "pawns must come from PawnPrivate")
assert_zero_scans("pawns")

reset_scans()
local roster = e:list_targets()
assert(#roster == 3 and roster[1] == "Alice" and roster[2] == "Bob" and roster[3] == "Remote",
  "unexpected roster: " .. table.concat(roster, ","))
assert_zero_scans("list_targets")

reset_scans()
assert(e:set_target_by_index(2) == "target 2", "set_target_by_index failed")
assert(e.target == bob, "set_target_by_index must use pawns()")
assert_zero_scans("set_target_by_index")
print("O1_SHOT_ENGINE_OK")
''', "O1_SHOT_ENGINE_OK", "shot_engine")

    def test_native_spectate_get_pc_zero_scans(self) -> None:
        self._run(r'''
local ns = require("RaceCam/native_spectate")
ns.set_enabled(true)
reset_scans()
ns.tick(nil, { rehearsal = true }, false)
assert_zero_scans("native_spectate.get_pc")
print("O1_NATIVE_SPECTATE_OK")
''', "O1_NATIVE_SPECTATE_OK", "native_spectate")

    def test_event_control_get_pc_zero_scans(self) -> None:
        self._run(r'''
local ec = require("RaceCam/event_control")
reset_scans()
local ok, msg = ec.close_event("0123456789abcdef0123456789abcdef")
assert(ok, "close_event failed: " .. tostring(msg))
assert_zero_scans("event_control.get_pc")
print("O1_EVENT_CONTROL_OK")
''', "O1_EVENT_CONTROL_OK", "event_control")

    def test_core_acquire_and_reclaim_view_zero_scans(self) -> None:
        self._run(r'''
local C = require("RaceCam/core")
reset_scans()
assert(C.reclaim_view() == true, "reclaim_view should restore the local pawn")
assert_zero_scans("Core.reclaim_view")

reset_scans()
assert(C.acquire() == nil, "Core.acquire should succeed via O(1) seams")
assert(C.pc == pc, "Core.acquire must use GetMyPlayerController()")
assert(C.cam == pc.StationaryCamera, "Core.acquire must use pc.StationaryCamera")
assert_zero_scans("Core.acquire")
print("O1_CORE_OK")
''', "O1_CORE_OK", "core")


if __name__ == "__main__":
    unittest.main(verbosity=2)
