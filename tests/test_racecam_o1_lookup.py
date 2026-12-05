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

    def test_disconnected_target_never_dereferenced(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")
local Core = { apply_pose = function() end, rehearsal = true }
local shot = { id = "chase", kind = "follow", preset = "chase_close", name = "Chase" }
local e = Engine.new(Core, Presets, { shots = { shot } }, nil)

local bad_calls = 0
local destroyed_pawn = {
  IsValid = function() return false end,
  K2_GetActorLocation = function() bad_calls = bad_calls + 1; error("AV on destroyed pawn loc") end,
  K2_GetActorRotation = function() bad_calls = bad_calls + 1; error("AV on destroyed pawn rot") end,
  GetVehicle = function() bad_calls = bad_calls + 1; error("AV on destroyed pawn GetVehicle") end,
}
local destroyed_ps = {
  IsValid = function() return false end,
  PawnPrivate = destroyed_pawn,
  Location = { X = 1, Y = 2, Z = 3 },
}
local tearing_down_pawn = {
  IsValid = function() return true end,
  IsActorBeingDestroyed = function() return true end,
  K2_GetActorLocation = function() bad_calls = bad_calls + 1; error("AV on tearing-down pawn loc") end,
  K2_GetActorRotation = function() bad_calls = bad_calls + 1; error("AV on tearing-down pawn rot") end,
  GetVehicle = function() bad_calls = bad_calls + 1; error("AV on tearing-down pawn GetVehicle") end,
}

-- Case 1: followed player disconnected -> both pawn & PlayerState invalid
e.target = destroyed_pawn
e.target_ps = destroyed_ps
e.target_name = "DisconnectedPlayer"
e:pose_of(shot)
assert(bad_calls == 0, "must never dereference destroyed pawn, got " .. tostring(bad_calls))
assert(e.target ~= destroyed_pawn and e.target_ps ~= destroyed_ps, "stale target UObjects must be cleared on disconnect")

-- Case 2: actor mid-teardown (IsValid=true but IsActorBeingDestroyed=true)
e.target = tearing_down_pawn
e.target_ps = nil
e.target_name = "TearingDownPlayer"
e:pose_of(shot)
assert(bad_calls == 0, "must never dereference tearing-down pawn, got " .. tostring(bad_calls))
assert(e.target ~= tearing_down_pawn, "tearing-down pawn must be cleared")
print("DISCONNECT_SAFE_OK")
''', "DISCONNECT_SAFE_OK", "disconnect")

    def test_list_targets_skips_players_on_foot(self) -> None:
        """The roster feeds the panel's contestant list and /api/target: a player
        standing around on foot is not a contestant. A player with no streamed
        pawn is kept - that is a culled far driver, exactly who this list exists
        for."""
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")

local function mk_class(name)
  return {
    GetFName = function() return fname(name) end,
    GetSuperClass = function() return nil end,
  }
end
local vehicle_class = mk_class("AMTVehicle")
local character_class = mk_class("MTPlayerCharacter_C")

-- EMTSeatType: 1 = Driver, 2 = Passenger
local function pawn_with_class(cls, seated, seat_type)
  local p = mk_pawn("X", 9)
  p.GetClass = function() return cls end
  p.GetVehicle = function() return nil end
  if seated then
    local veh = mk_pawn("Seat", 8)
    veh.GetClass = function() return vehicle_class end
    p.GetVehicle = function() return veh end
    if seat_type then p.Net_Seat = { SeatType = seat_type } end
  end
  return p
end

local driver   = pawn_with_class(vehicle_class, false)          -- sits IN the car
local ped      = pawn_with_class(character_class, false)        -- standing on the verge
local seated   = pawn_with_class(character_class, true, 1)      -- driver's seat
local passenger= pawn_with_class(character_class, true, 2)      -- passenger seat
local unseated = pawn_with_class(character_class, true, nil)    -- seat unreadable

local gs = {
  IsValid = function() return true end,
  PlayerArray = {
    mk_ps("Driver", driver),
    mk_ps("Pedestrian", ped),
    mk_ps("Seated", seated),
    mk_ps("Passenger", passenger),
    mk_ps("UnknownSeat", unseated),
    mk_ps("Remote", nil),
  },
}
GetCachedWorld = function() return { IsValid = function() return true end, GameState = gs } end

local e = Engine.new({ apply_pose = function() end, rehearsal = true }, Presets, { shots = {} }, nil)
local roster = e:list_targets(true)
local joined = table.concat(roster, ",")
assert(not joined:find("Pedestrian", 1, true),
  "a streamed player on foot must not be a target: " .. joined)
assert(joined:find("Driver", 1, true), "a driving player must stay: " .. joined)
assert(joined:find("Seated", 1, true), "a character seated in a car must stay: " .. joined)
assert(not joined:find("Passenger", 1, true),
  "a PASSENGER is not a contestant: " .. joined)
assert(joined:find("UnknownSeat", 1, true),
  "an unreadable seat must keep the player: " .. joined)
assert(joined:find("Remote", 1, true), "a culled far driver must stay: " .. joined)
print("ON_FOOT_FILTER_OK")
''', "ON_FOOT_FILTER_OK", "onfoot")

    def test_list_targets_ttl_cache_avoids_playerarray_rewalk(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")
local fake_now = 100.0
os.clock = function() return fake_now end

-- Count every read of GameState.PlayerArray: a cache hit must not walk it.
local reads = 0
local real_array = {
  mk_ps("Alice", alice),
  mk_ps("Bob", bob),
  mk_ps("Remote", nil),
}
local instrumented_gs = setmetatable(
  { IsValid = function() return true end },
  { __index = function(_, key)
      if key == "PlayerArray" then reads = reads + 1; return real_array end
    end })
GetCachedWorld = function()
  return { IsValid = function() return true end, GameState = instrumented_gs }
end

local Core = { apply_pose = function() end, rehearsal = true }
local e = Engine.new(Core, Presets, { shots = {} }, nil)
reset_scans()
local r1 = e:list_targets(false)
assert(table.concat(r1, ",") == "Alice,Bob,Remote", "first roster: " .. table.concat(r1, ","))
assert(reads == 1, "expected one PlayerArray read, got " .. tostring(reads))

fake_now = fake_now + 2.0   -- inside the 2.5 s TTL
local r2 = e:list_targets(false)
assert(reads == 1, "TTL cache re-walked PlayerArray: reads=" .. tostring(reads))
assert(table.concat(r2, ",") == table.concat(r1, ","), "cached roster changed")
assert_zero_scans("list_targets cache hit")

fake_now = fake_now + 1.0   -- 3.0 s since first call: TTL expired
local r3 = e:list_targets(false)
assert(reads == 2, "cache must expire after 2.5 s, reads=" .. tostring(reads))
assert(table.concat(r3, ",") == table.concat(r1, ","), "refreshed roster changed")
assert_zero_scans("list_targets cache expiry")
print("LIST_TARGETS_TTL_CACHE_OK")
''', "LIST_TARGETS_TTL_CACHE_OK", "ttl_cache")

    def test_list_targets_strict_uworld_proxy_is_live(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")

-- UE4SS-like strict UWorld proxy: indexing IsActorBeingDestroyed (an AActor
-- member that UWorld does not have) RAISES, exactly like the live client.
-- All other properties are served through __index without any GUObjectArray
-- scan. The probe counter proves the throwing path was really exercised.
local destroy_probe_errors, gs_reads = 0, 0
local real_array = {
  mk_ps("Alice", alice),
  mk_ps("Bob", bob),
  mk_ps("Remote", nil),
}
local game_state_proxy = setmetatable(
  { IsValid = function() return true end },
  { __index = function(_, key)
      if key == "PlayerArray" then gs_reads = gs_reads + 1; return real_array end
      if key == "IsActorBeingDestroyed" then
        destroy_probe_errors = destroy_probe_errors + 1
        error("GameState has no property IsActorBeingDestroyed", 0)
      end
      return nil
    end })
local world_fields = {
  IsValid = function() return true end,
  GameState = game_state_proxy,
}
local uworld = setmetatable({}, {
  __index = function(_, key)
    if key == "IsActorBeingDestroyed" then
      destroy_probe_errors = destroy_probe_errors + 1
      error("attempt to index UWorld.IsActorBeingDestroyed (not an AActor)", 0)
    end
    return world_fields[key]
  end,
})
GetCachedWorld = function() return uworld end
-- Disable the second O(1) seam: the roster can only come from this UWorld,
-- so a regression in is_live(world) cannot be masked by GetMyPlayerController.
GetMyPlayerController = function() return nil end

local Core = { apply_pose = function() end, rehearsal = true }
local e = Engine.new(Core, Presets, { shots = {} }, nil)
reset_scans()
local roster = e:list_targets(false)
assert(type(roster) == "table" and #roster > 0,
  "live UWorld must yield a non-empty roster, got " .. tostring(#roster))
assert(table.concat(roster, ",") == "Alice,Bob,Remote",
  "unexpected roster: " .. table.concat(roster, ","))
assert(gs_reads == 1, "expected one PlayerArray read, got " .. tostring(gs_reads))
assert(destroy_probe_errors >= 1,
  "strict UWorld proxy must have thrown on IsActorBeingDestroyed")
assert_zero_scans("list_targets(false) with strict UWorld")
print("LIST_TARGETS_STRICT_UWORLD_OK")
''', "LIST_TARGETS_STRICT_UWORLD_OK", "strict_uworld")

    def test_list_targets_no_slow_scan_without_game_state(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")
local Core = { apply_pose = function() end, rehearsal = true }
local e = Engine.new(Core, Presets, { shots = {} }, nil)
GetCachedWorld = function() return nil end
GetMyPlayerController = function() return nil end

-- Record every GUObjectArray scan, including the class name requested.
local scanned = {}
FindFirstOf = function(cls)
  find_first_calls = find_first_calls + 1
  scanned[#scanned + 1] = "first:" .. tostring(cls)
  return nil
end
FindAllOf = function(cls)
  find_all_calls = find_all_calls + 1
  scanned[#scanned + 1] = "all:" .. tostring(cls)
  return {}
end

reset_scans()
local r1 = e:list_targets(false)
assert(type(r1) == "table" and #r1 == 0, "expected empty roster without GameState")
local r2 = e:list_targets(false)
assert(type(r2) == "table" and #r2 == 0, "expected empty roster on repeated call")
assert(#scanned == 0, "slow scan fallback called: " .. table.concat(scanned, ","))
assert_zero_scans("list_targets(false) without GameState")
print("LIST_TARGETS_NO_SLOW_SCAN_OK")
''', "LIST_TARGETS_NO_SLOW_SCAN_OK", "no_slow_scan")

    def test_list_targets_single_pass_ordering(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")
local reads = 0
local real_array = {
  mk_ps("Bob", bob),        -- streamed-in, deliberately not alphabetical
  mk_ps("Zoe", nil),        -- culled remote
  mk_ps("Alice", alice),    -- streamed-in
  mk_ps("Aaron", nil),      -- culled remote
  mk_ps("Bob", bob),        -- duplicate streamed pawn, must be deduped
}
local instrumented_gs = setmetatable(
  { IsValid = function() return true end },
  { __index = function(_, key)
      if key == "PlayerArray" then reads = reads + 1; return real_array end
    end })
GetCachedWorld = function()
  return { IsValid = function() return true end, GameState = instrumented_gs }
end

local Core = { apply_pose = function() end, rehearsal = true }
local e = Engine.new(Core, Presets, { shots = {} }, nil)
reset_scans()
local roster = e:list_targets(false)
assert(table.concat(roster, ",") == "Bob,Alice,Aaron,Zoe",
  "streamed pawns must precede sorted remotes: " .. table.concat(roster, ","))
assert(reads == 1, "single pass over PlayerArray required, reads=" .. tostring(reads))
assert_zero_scans("list_targets single pass")
print("LIST_TARGETS_SINGLE_PASS_OK")
''', "LIST_TARGETS_SINGLE_PASS_OK", "single_pass")

    def test_list_targets_never_calls_get_pawn_and_skips_destroying_ps(self) -> None:
        self._run(r'''
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")

local get_pawn_calls = 0
local bad_calls = 0
local live_pawn = {
  IsValid = function() return true end,
  IsActorBeingDestroyed = function() return false end,
  GetFullName = function() return "MTPlayerCharacter_C Live1" end,
}
local live_ps = {
  IsValid = function() return true end,
  IsActorBeingDestroyed = function() return false end,
  PawnPrivate = live_pawn,
  GetPawn = function() get_pawn_calls = get_pawn_calls + 1; return live_pawn end,
  GetPlayerName = function() return { ToString = function() return "LiveDriver" end } end,
}
local dying_ps = {
  IsValid = function() return true end,
  IsActorBeingDestroyed = function() return true end,
  GetPawn = function() bad_calls = bad_calls + 1; return nil end,
  GetPlayerName = function() bad_calls = bad_calls + 1; return { ToString = function() return "Dying" end } end,
}

GetCachedWorld = function()
  return {
    IsValid = function() return true end,
    GameState = {
      IsValid = function() return true end,
      PlayerArray = { live_ps, dying_ps },
    },
  }
end

local Core = { apply_pose = function() end, rehearsal = true }
local e = Engine.new(Core, Presets, { shots = {} }, nil)
reset_scans()
local roster = e:list_targets(false)
assert(table.concat(roster, ",") == "LiveDriver", "unexpected roster: " .. table.concat(roster, ","))
assert(get_pawn_calls == 0, "streamed_pawn must read PawnPrivate directly without ps:GetPawn(), got " .. tostring(get_pawn_calls))
assert(bad_calls == 0, "destroying PlayerState must be skipped before GetPlayerName/GetPawn, got " .. tostring(bad_calls))
assert_zero_scans("list_targets destroying ps safety")
print("ROSTER_SAFETY_OK")
''', "ROSTER_SAFETY_OK", "roster_safety")


if __name__ == "__main__":
    unittest.main(verbosity=2)
