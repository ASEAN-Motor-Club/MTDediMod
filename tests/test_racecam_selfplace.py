"""Harness tests for RaceCam/selfplace.lua (teleport the broadcaster, hold it in the air).

The module exists because the anchor drone cannot be teleported: ServerSpawnDrone
takes no location and ServerSetDroneMovement rejects deltas over 100 m. Moving the
player is one RPC, and staying airborne is a movement-mode change that has to be
re-asserted because the server replicates the movement component.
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
    with tempfile.TemporaryDirectory(prefix="rc_sp_", dir=base_dir) as tmp:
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


PRELUDE = r'''
package.path = "__REPO_ROOT__/ClientScripts/?.lua;" .. package.path
local notes = {}
_G.RACECAM_TRACE_NOTE = function(s) notes[#notes + 1] = s end

local teleports = {}
local fake_cm = {
  MovementMode = 1,
  GravityScale = 1.0,
  SetMovementMode = function(self, mode) self.MovementMode = mode end,
}
local fake_pawn = {
  IsValid = function() return true end,
  CharacterMovement = fake_cm,
  K2_GetActorLocation = function(self) return { X = 100.0, Y = 200.0, Z = 300.0 } end,
  K2_SetActorLocation = function(self, loc) self.loc = loc; return true end,
}
local fake_cam_mgr = {
  GetCameraLocation = function(self) return { X = 5000.0, Y = 6000.0, Z = 700.0 } end,
}
local fake_pc = {
  IsValid = function() return true end,
  Pawn = fake_pawn,
  PlayerCameraManager = fake_cam_mgr,
  K2_GetPawn = function() return fake_pawn end,
  ServerTeleportCharacter = function(self, loc, charge, respawn)
    teleports[#teleports + 1] = { loc = loc, charge = charge, respawn = respawn }
  end,
}
GetMyPlayerController = function() return fake_pc end

local SP = require("RaceCam/selfplace")
SP._reset()
'''


class TestRaceCamSelfPlace(unittest.TestCase):
    def _run(self, body: str) -> str:
        return _run_lua(PRELUDE.replace("__REPO_ROOT__", str(REPO)) + body)

    def test_default_off(self) -> None:
        out = self._run(r'''
assert(SP.status().flying == false, "must default to not flying")
assert(#teleports == 0, "must not teleport until asked")
print("OK_OFF")
''')
        self.assertIn("OK_OFF", out)

    def test_place_teleports_to_camera_and_flies(self) -> None:
        out = self._run(r'''
local ok, st = SP.place()
assert(ok == true, "place() must succeed: " .. tostring(st))
assert(#teleports == 1, "exactly one teleport RPC, got " .. tostring(#teleports))
local t = teleports[1]
assert(t.charge == false, "a broadcast move must not be billed")
assert(math.abs(t.loc.X - 5000.0) < 1.0 and math.abs(t.loc.Y - 6000.0) < 1.0,
  "must target the camera position")
assert(math.abs(t.loc.Z - (700.0 + 3000.0)) < 1.0,
  "default altitude is camera + 30 m, got " .. tostring(t.loc.Z))
assert(fake_cm.MovementMode == 5, "must switch to MOVE_Flying, got " .. tostring(fake_cm.MovementMode))
assert(fake_cm.GravityScale == 0.0, "must clear gravity, got " .. tostring(fake_cm.GravityScale))
assert(SP.status().flying == true, "status must report flying")
print("OK_PLACE")
''')
        self.assertIn("OK_PLACE", out)

    def test_explicit_location_and_height(self) -> None:
        out = self._run(r'''
local ok = SP.place(1000, 2000, 300, 500)
assert(ok == true, "place(x,y,z,h) must succeed")
local t = teleports[1]
assert(math.abs(t.loc.X - 1000.0) < 0.1 and math.abs(t.loc.Z - 800.0) < 0.1,
  "explicit location plus height, got z=" .. tostring(t.loc.Z))
print("OK_EXPLICIT")
''')
        self.assertIn("OK_EXPLICIT", out)

    def test_tick_reasserts_flying_when_the_component_is_reset(self) -> None:
        out = self._run(r'''
SP.place()
-- The server replicates the movement component and puts the pawn back on the ground
fake_cm.MovementMode = 1
fake_cm.GravityScale = 1.0
SP.tick()   -- first call inside the reassert window is a no-op by design
assert(SP.status().reasserts == 0 or fake_cm.MovementMode == 5, "tick must be cheap")
-- Force the window open and tick again
for i = 1, 3 do SP.tick() end
assert(fake_cm.MovementMode == 5, "tick must restore MOVE_Flying, got " .. tostring(fake_cm.MovementMode))
assert(fake_cm.GravityScale == 0.0, "tick must restore zero gravity")
print("OK_REASSERT")
''')
        self.assertIn("OK_REASSERT", out)

    def test_place_prefers_the_followed_player_over_the_camera(self) -> None:
        """The camera can orbit the subject or hold a stale pose; the broadcaster
        belongs next to the player being covered, so the target wins."""
        out = self._run(r'''
local target_pawn = {
  IsValid = function() return true end,
  K2_GetActorLocation = function() return { X = 1111.0, Y = 2222.0, Z = 333.0 } end,
}
_G.RACECAM_SHOTS = { target = target_pawn, target_ps = nil, target_name = "subject" }

local ok = SP.place()
assert(ok == true, "place() must succeed")
local t = teleports[1]
assert(math.abs(t.loc.X - 1111.0) < 1.0 and math.abs(t.loc.Y - 2222.0) < 1.0,
  "must teleport to the followed player, got " .. tostring(t.loc.X) .. "," .. tostring(t.loc.Y))
assert(math.abs(t.loc.Z - (333.0 + 3000.0)) < 1.0, "altitude is added to the target position")
assert(SP.status().loc_source == "target", "status must report the target source, got " .. tostring(SP.status().loc_source))

-- With no resolvable target it falls back to the camera
_G.RACECAM_SHOTS = nil
SP.restore()
assert(SP.place() == true, "fallback placement must succeed")
local t2 = teleports[2]
assert(math.abs(t2.loc.X - 5000.0) < 1.0, "fallback must use the camera")
assert(SP.status().loc_source == "camera", "status must report the camera source")
print("OK_TARGET_PREFERENCE")
''')
        self.assertIn("OK_TARGET_PREFERENCE", out)

    def test_auto_places_on_target_switch_after_a_delay(self) -> None:
        """Switching subject must move the broadcaster by itself, once the new
        pawn has had a moment to stream in - and must not thrash."""
        out = self._run(r'''
local t = 100.0
os.clock = function() return t end

_G.RACECAM_SHOTS = {
  target = { IsValid = function() return true end,
             K2_GetActorLocation = function() return { X = 777.0, Y = 888.0, Z = 999.0 } end },
  target_name = "subject",
}

assert(SP.status().auto == false, "auto place is OFF by default (the anchor drone owns far shots)")
SP.set_auto(true)
assert(SP.status().auto == true, "set_auto(true) must enable it")
assert(SP.request_auto("subject") == true, "first switch queues a placement")
SP.tick()
assert(#teleports == 0, "must not teleport immediately - the pawn has not resolved yet")

t = t + 2.0
SP.tick()
assert(#teleports == 1, "expected one automatic teleport, got " .. #teleports)
assert(math.abs(teleports[1].loc.X - 777.0) < 1.0, "must land on the followed player")

-- A second switch right away is suppressed by the gap guard
assert(SP.request_auto("other") == false, "gap guard must refuse back-to-back placements")
t = t + 10.0
assert(SP.request_auto("other") == true, "after the gap a new switch queues again")
t = t + 2.0
SP.tick()
assert(#teleports == 2, "expected a second automatic teleport, got " .. #teleports)
assert(SP.status().auto_count == 2, "auto_count must count both placements")

-- Turning it off stops scheduling entirely
SP.set_auto(false)
t = t + 20.0
assert(SP.request_auto("third") == false, "disabled auto must not queue")
SP.tick()
assert(#teleports == 2, "disabled auto must not teleport")
print("OK_AUTO")
''')
        self.assertIn("OK_AUTO", out)

    def test_restore_returns_to_walking(self) -> None:
        out = self._run(r'''
SP.place()
local ok = SP.restore()
assert(ok == true, "restore() must succeed")
assert(fake_cm.MovementMode == 1, "restore must return MOVE_Walking, got " .. tostring(fake_cm.MovementMode))
assert(fake_cm.GravityScale == 1.0, "restore must restore gravity")
assert(SP.status().flying == false, "status must report not flying")
assert(#teleports == 1, "restore must not teleport")
print("OK_RESTORE")
''')
        self.assertIn("OK_RESTORE", out)

    def test_place_without_pawn_fails_cleanly(self) -> None:
        out = self._run(r'''
local saved = fake_pc.Pawn
fake_pc.Pawn = nil
fake_pc.K2_GetPawn = function() return nil end
local ok, err = SP.place()
assert(ok == false, "place() must refuse without a pawn")
assert(#teleports == 0, "no RPC without a pawn")
assert(#err > 0, "must explain why")
fake_pc.Pawn = saved
print("OK_NO_PAWN")
''')
        self.assertIn("OK_NO_PAWN", out)


if __name__ == "__main__":
    unittest.main()
