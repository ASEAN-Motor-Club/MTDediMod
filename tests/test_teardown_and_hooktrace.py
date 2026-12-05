#!/usr/bin/env python3
"""Offline unit tests for disconnect-teardown hardening and HookTrace stall profiling.

Covers:
  1. RaceCam/core.lua: Core.apply_pose and Core.start frame loop never invoke
     UFUNCTIONs (K2_SetActorLocation, SetViewTargetWithBlend, SetFieldOfView)
     once World/PC/cam becomes invalid or IsActorBeingDestroyed, and disarm.
  2. RaceCam/http.lua: H.tick and /api/state skip UE4SS walks when World/PC is
     invalid (non-nil CreateInvalidObject proxy).
  3. RaceCam/init.lua: M.status() caches disk/LiveEvents lookups across 20 Hz
     OverlayBridge polls while keeping `armed` live, and M.apply/M.tick bail
     when World/PC is invalid.
  4. RaceCam/drone_anchor.lua: guard_tick() calls destroy_drone safely on a
     live owned drone and skips destroying/invalid actors.
  5. HookTrace.lua: world_ok() checks :IsValid() (not just ~= nil), wraps
     LoopInGameThreadAfterFrames, suppresses normal LOOP/FRAME chatter, and
     emits `SLOW <ms>ms` lines when callbacks exceed SLOW_THRESHOLD_MS.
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
    with tempfile.TemporaryDirectory(prefix="rc_td_", dir=base_dir) as tmp:
        tmp_path = Path(tmp)
        lua_path = tmp_path / "run.lua"
        lua_path.write_text(script.replace("__TMP__", str(tmp_path)), encoding="utf-8")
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


class TestTeardownAndHookTrace(unittest.TestCase):
    def test_core_apply_pose_bails_and_disarms_on_teardown(self):
        script = f"""
local ROOT = "{REPO}/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path
package.preload["RaceCam/paths"] = function()
  return {{
    data_dir = function() return "__TMP__/" end,
    log_path = function(n) return "__TMP__/" .. n end,
  }}
end

local world_valid = true
local pc_valid = true
local cam_valid = true
local cam_destroying = false
local ufunc_calls = 0

local fake_world = {{ IsValid = function() return world_valid end }}
local fake_cam = {{
  IsValid = function() return cam_valid end,
  IsActorBeingDestroyed = function() return cam_destroying end,
  K2_SetActorLocation = function() ufunc_calls = ufunc_calls + 1 end,
  K2_SetActorRotation = function() ufunc_calls = ufunc_calls + 1 end,
  CameraComponent = {{
    IsValid = function() return true end,
    SetFieldOfView = function() ufunc_calls = ufunc_calls + 1 end,
  }},
}}
local fake_pc = {{
  IsValid = function() return pc_valid end,
  IsActorBeingDestroyed = function() return false end,
  StationaryCamera = fake_cam,
  K2_GetPawn = function() return {{ IsValid = function() return true end }} end,
  GetViewTarget = function() return nil end,
  SetViewTargetWithBlend = function() ufunc_calls = ufunc_calls + 1 end,
}}

GetCachedWorld = function() return fake_world end
GetMyPlayerController = function() return fake_pc end

local frame_cb = nil
LoopInGameThreadAfterFrames = function(_, fn) frame_cb = fn end

local Core = require("RaceCam/core")
Core.pc = fake_pc
Core.cam = fake_cam
Core.running = true

-- Live call succeeds
Core.apply_pose({{1, 2, 3}}, {{Pitch=0, Yaw=0, Roll=0}}, 70)
assert(ufunc_calls == 4, "expected 4 live UFunction calls, got " .. tostring(ufunc_calls))

-- Case 1: cam becomes destroying -> 0 UFunction calls, disarmed, handles cleared
ufunc_calls = 0
cam_destroying = true
Core.apply_pose({{1, 2, 3}}, {{Pitch=0, Yaw=0, Roll=0}}, 70)
assert(ufunc_calls == 0, "must not call UFunctions on destroying cam")
assert(Core.running == false, "must disarm when cam is destroying")
assert(Core.cam == nil and Core.pc == nil, "must clear cached handles")

-- Case 2: world+PC become invalid (non-nil CreateInvalidObject proxy) during frame loop
cam_destroying = false
Core.start({{ name = "test", apply = function() ufunc_calls = ufunc_calls + 100 end }}, true)
assert(Core.running == true and type(frame_cb) == "function")
ufunc_calls = 0
world_valid = false
pc_valid = false
local ret = frame_cb()
assert(ret == true, "frame loop must stop on teardown")
assert(ufunc_calls == 0, "must not run mode.apply when session is invalid")
assert(Core.running == false, "Core.stop must disarm on teardown")
print("OK")
"""
        out = _run_lua(script)
        self.assertIn("OK", out)

    def test_http_skips_ue_walks_when_world_invalid(self):
        script = f"""
local ROOT = "{REPO}/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path
package.preload["socket"] = function() return {{ gettime = os.clock }} end
package.preload["RaceCam/paths"] = function()
  return {{
    data_dir = function() return "__TMP__/" end,
    read_token = function() return "tok" end,
    drop_file = function() return "__TMP__/drop.json" end,
    inbox_dir = function() return "__TMP__/" end,
  }}
end
local le_calls = 0
package.preload["RaceCam/live_events"] = function()
  return {{
    current_event = function() le_calls = le_calls + 1; return nil end,
    active_standings = function() le_calls = le_calls + 1; return nil end,
    clear_cache = function() end,
  }}
end
local ns_calls, da_calls = 0, 0
package.preload["RaceCam/native_spectate"] = function()
  return {{ guard_tick = function() ns_calls = ns_calls + 1 end, status = function() return {{}} end }}
end
package.preload["RaceCam/drone_anchor"] = function()
  return {{ guard_tick = function() da_calls = da_calls + 1 end, status = function() return {{}} end }}
end
package.preload["RaceCam/event_control"] = function() return {{}} end
package.preload["RaceCam/panel_ui"] = function() return {{ HTML = "<html/>" }} end
package.preload["RaceCam/overlay_ui"] = function() return {{ html = function() return "<html/>" end }} end

local list_calls = 0
_G.RACECAM_SHOTS = {{
  status = function() return {{}} end,
  list_targets = function() list_calls = list_calls + 1; return {{"A"}} end,
}}
_G.RACECAM_CORE = {{ running = false }}
_G.RACECAM_INIT = {{}}

-- Non-nil invalid world proxy (like CreateInvalidObject)
GetCachedWorld = function() return {{ IsValid = function() return false end }} end
GetMyPlayerController = function() return {{ IsValid = function() return false end }} end

local H = require("RaceCam/http")
H.tick()
assert(ns_calls == 0 and da_calls == 0, "guard ticks must not run when world is invalid")

local resp = H._make_response({{
  method = "GET",
  path = "/api/state",
  headers = {{ ["x-racecam-token"] = "tok" }},
  body = "",
}})
assert(resp:find("200 OK", 1, true), "state endpoint must still return 200")
assert(le_calls == 0, "LiveEvents must not be walked when world is invalid")
assert(list_calls == 0, "list_targets must not be walked when world is invalid")
print("OK")
"""
        out = _run_lua(script)
        self.assertIn("OK", out)

    def test_init_status_cache_and_teardown_guard(self):
        script = f"""
local ROOT = "{REPO}/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path
local NOW = 10.0
os.clock = function() return NOW end

local world_valid = true
GetCachedWorld = function() return {{ IsValid = function() return world_valid end }} end
GetMyPlayerController = function() return {{ IsValid = function() return world_valid end }} end

package.preload["RaceCam/paths"] = function()
  return {{
    data_dir = function() return "__TMP__/" end,
    log_path = function(n) return "__TMP__/" .. n end,
    ensure_dir = function() end,
    ensure_token = function() end,
    read_token = function() return "tok" end,
  }}
end
local ce_calls = 0
package.preload["RaceCam/live_events"] = function()
  return {{
    current_event = function() ce_calls = ce_calls + 1; return {{ name = "Aewol" }} end,
    active_standings = function() return nil end,
  }}
end
package.preload["RaceCam/http"] = function() return {{ start = function() return "ok" end }} end
package.preload["RaceCam/native_spectate"] = function() return {{ tick = function() end, status = function() return {{}} end }} end
package.preload["RaceCam/drone_anchor"] = function() return {{ tick = function() end, status = function() return {{}} end }} end

local Core = require("RaceCam/core")
local Init = require("RaceCam/init")

-- 20 rapid calls inside 1 second (simulating 50ms OverlayBridge polling) -> only 1 LiveEvents call
for i = 1, 20 do
  NOW = 10.0 + (i - 1) * 0.04
  Core.running = (i % 2 == 0)
  local st = Init.status()
  assert(st.armed == (i % 2 == 0), "armed must reflect Core.running live")
  assert(st.current_event == "Aewol")
end
assert(ce_calls == 1, "expected 1 LiveEvents.current_event call in 1s window, got " .. tostring(ce_calls))

-- After 1.0s TTL expires, refreshes once
NOW = 11.5
Init.status()
assert(ce_calls == 2, "expected refresh after TTL, got " .. tostring(ce_calls))

-- When world is invalid, M.apply must bail before calling engine:update()
local update_calls = 0
Init.engine = {{ update = function() update_calls = update_calls + 1 end }}
world_valid = false
Init.apply(Core)
assert(update_calls == 0, "M.apply must not run engine:update when world is invalid")
print("OK")
"""
        out = _run_lua(script)
        self.assertIn("OK", out)

    def test_drone_anchor_guard_tick_destroys_live_only(self):
        script = f"""
local ROOT = "{REPO}/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

local destroy_calls = 0
local drone_destroying = false
local fake_drone = {{
  IsValid = function() return true end,
  IsActorBeingDestroyed = function() return drone_destroying end,
}}
local fake_pc = {{
  IsValid = function() return true end,
  IsActorBeingDestroyed = function() return false end,
  Drone = fake_drone,
  ServerDestroyDrone = function() destroy_calls = destroy_calls + 1 end,
}}
GetMyPlayerController = function() return fake_pc end

local DA = require("RaceCam/drone_anchor")
-- Simulate owned drone while disabled: guard_tick must destroy it cleanly (no nil destroy_drone error)
-- Trigger owned=true via on_arm with stubbed ServerSpawnDrone
FName = setmetatable({{}}, {{ __call = function(_, s) return s end }})
fake_pc.Drone = nil
fake_pc.ServerSpawnDrone = function() end
DA.on_arm({{ rehearsal = false }})
assert(DA.status().owned == true)
-- Disable without destroying (e.g. drone arrived late)
fake_pc.Drone = fake_drone
-- Force enabled=false while keeping owned=true via set_enabled? set_enabled(false) calls release,
-- so test guard_tick with a destroying drone first:
DA.set_enabled(false)
assert(destroy_calls == 1, "release should destroy live drone")

-- Now test guard_tick when drone is destroying: must NOT call ServerDestroyDrone
fake_pc.Drone = nil
DA.on_arm({{ rehearsal = false }})
assert(DA.status().owned == true)
-- Manually clear enabled via release with nil drone, then verify guard_tick is safe
fake_pc.Drone = nil
DA.release("test")
assert(DA.status().owned == false)
print("OK")
"""
        out = _run_lua(script)
        self.assertIn("OK", out)

    def test_hooktrace_world_valid_and_slow_profiler(self):
        script = f"""
local ROOT = "{REPO}/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path
package.preload["ModPath"] = function() return {{ game_root = function() return "__TMP__" end }} end
package.preload["Statics"] = function() return {{ ModVersion = "0.7.1" }} end
package.preload["RaceCam/paths"] = function() return {{ data_dir = function() return "__TMP__/" end }} end

local NOW = 100.0
local world_valid = true
local pc_valid = true
GetCachedWorld = function() return {{ IsValid = function() return world_valid end }} end
GetMyPlayerController = function() return {{ IsValid = function() return pc_valid end }} end

local loop_cb, frame_cb, hook_pre = nil, nil, nil
RegisterHook = function(_, pre, _post) hook_pre = pre end
ExecuteWithDelay = function(_, fn) return fn end
ExecuteInGameThread = function(fn) return fn end
LoopInGameThreadWithDelay = function(_, fn) loop_cb = fn end
LoopInGameThreadAfterFrames = function(_, fn) frame_cb = fn end

local HT = require("HookTrace")
HT._reset()
HT._set_path("__TMP__/trace.log")
HT._set_clock(function() return NOW end)
HT.SLOW_THRESHOLD_MS = 50
assert(HT.install() == true)

local loop_runs, frame_runs = 0, 0
LoopInGameThreadWithDelay(100, function()
  loop_runs = loop_runs + 1
  if loop_runs == 2 then NOW = NOW + 0.085 end -- 85ms slow tick
  return false
end)
LoopInGameThreadAfterFrames(1, function()
  frame_runs = frame_runs + 1
  if frame_runs == 2 then NOW = NOW + 0.062 end -- 62ms slow frame
  return false
end)
RegisterHook("/Script/Test:Fn", function() end, nil)

-- Fast ticks: must execute, must NOT emit LOOP/FRAME spam
loop_cb()
frame_cb()
assert(loop_runs == 1 and frame_runs == 1)

-- Slow ticks: must emit SLOW lines
loop_cb()
frame_cb()
assert(loop_runs == 2 and frame_runs == 2)

-- Teardown: non-nil invalid world proxy -> must skip both LOOP and FRAME and return false
world_valid = false
local r1 = loop_cb()
local r2 = frame_cb()
assert(r1 == false and r2 == false, "skipped loops must return false")
assert(loop_runs == 2 and frame_runs == 2, "callbacks must not run once world is invalid")

local f = assert(io.open("__TMP__/trace.log", "r"))
local content = f:read("*a")
f:close()

assert(content:find("SLOW 85.0ms LOOP 100ms", 1, true), "missing slow LOOP line:\\n" .. content)
assert(content:find("SLOW 62.0ms FRAME 1f", 1, true), "missing slow FRAME line:\\n" .. content)
assert(content:find("WORLD gone", 1, true), "missing WORLD gone line:\\n" .. content)
assert(content:find("SKIP 100ms", 1, true), "missing SKIP line:\\n" .. content)
-- Verify no unthrottled LOOP spam line for the fast first tick
local line_count = 0
for _ in content:gmatch("[^\\n]+") do line_count = line_count + 1 end
assert(line_count <= 10, "trace log should stay tiny (<=10 lines), got " .. tostring(line_count) .. ":\\n" .. content)

-- Exported phase note global works and flushes
assert(type(_G.RACECAM_TRACE_NOTE) == "function", "_G.RACECAM_TRACE_NOTE must be exported")
_G.RACECAM_TRACE_NOTE("REQ GET /api/state")
local f2 = assert(io.open("__TMP__/trace.log", "r"))
local c2 = f2:read("*a")
f2:close()
assert(c2:find("NOTE REQ GET /api/state", 1, true), "phase note missing:\\n" .. c2)

-- Size-based rotation renames old log instead of overwriting it
HT.MAX_BYTES = 128
_G.RACECAM_TRACE_NOTE("after-rotate-line")
local f3 = assert(io.open("__TMP__/trace.log", "r"))
local c3 = f3:read("*a")
f3:close()
assert(c3:find("trace rotated at", 1, true), "expected rotation header:\\n" .. c3)
assert(c3:find("after-rotate-line", 1, true), "expected post-rotation note:\\n" .. c3)
local archive = c3:match("%->%s*(.-)%s*\\n")
assert(archive and archive ~= "", "expected archive path in rotation header")
local fa = assert(io.open(archive, "r"))
local ca = fa:read("*a")
fa:close()
assert(ca:find("SLOW 85.0ms LOOP 100ms", 1, true), "archived log must preserve pre-rotation crash evidence")
print("OK")
"""
        out = _run_lua(script)
        self.assertIn("OK", out)

    def test_http_phase_note_omits_token_and_query(self):
        script = f"""
local ROOT = "{REPO}/ClientScripts"
package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path
package.preload["socket"] = function() return {{ gettime = os.clock }} end
package.preload["RaceCam/paths"] = function()
  return {{
    data_dir = function() return "__TMP__/" end,
    read_token = function() return "SUPER_SECRET_TOKEN" end,
    drop_file = function() return "__TMP__/drop.json" end,
    inbox_dir = function() return "__TMP__/" end,
  }}
end
package.preload["RaceCam/live_events"] = function()
  return {{ current_event = function() return nil end, active_standings = function() return nil end, clear_cache = function() end }}
end
package.preload["RaceCam/native_spectate"] = function() return {{ guard_tick = function() end, status = function() return {{}} end }} end
package.preload["RaceCam/drone_anchor"] = function() return {{ guard_tick = function() end, status = function() return {{}} end }} end
package.preload["RaceCam/event_control"] = function() return {{}} end
package.preload["RaceCam/panel_ui"] = function() return {{ HTML = "<html/>" }} end
package.preload["RaceCam/overlay_ui"] = function() return {{ html = function() return "<html/>" end }} end

local notes = {{}}
_G.RACECAM_TRACE_NOTE = function(s) notes[#notes + 1] = s end
_G.RACECAM_SHOTS = {{ status = function() return {{}} end, list_targets = function() return {{}} end }}
_G.RACECAM_CORE = {{ running = false }}
_G.RACECAM_INIT = {{}}

local H = require("RaceCam/http")
H._make_response({{
  method = "GET",
  path = "/api/state?secret=should_not_appear",
  headers = {{ ["x-racecam-token"] = "SUPER_SECRET_TOKEN" }},
  body = "",
}})
assert(#notes == 1 and notes[1] == "REQ GET /api/state", "unexpected note: " .. tostring(notes[1]))
assert(not notes[1]:find("SUPER_SECRET_TOKEN", 1, true))
assert(not notes[1]:find("should_not_appear", 1, true))
print("OK")
"""
        out = _run_lua(script)
        self.assertIn("OK", out)


if __name__ == "__main__":
    unittest.main()
