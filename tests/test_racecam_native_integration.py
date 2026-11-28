"""Offline behavioral gates for native-spectate integration (not native effects)."""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRATCH = Path('/opt/data/cache/scratch')

PRELUDE = r'''
package.path = '__ROOT__/ClientScripts/?.lua;__ROOT__/ClientScripts/?/init.lua;' .. package.path
local D = '__DATA__/'
package.preload['RaceCam/paths'] = function() return {
 data_dir=function() return D end, read_token=function() return 'offline-test' end,
 log_path=function(n) return D..n end,
} end
package.preload['socket'] = function() return {} end
package.preload['RaceCam/live_events'] = function() return {
 current_event=function() return nil end, list=function() return {} end,
} end
local calls = {}
local ns = {
 status=function() return {enabled=false,state='off',experimental=true} end,
 release=function(reason) calls[#calls+1]='release:'..reason end,
 guard_tick=function() calls[#calls+1]='guard' end,
 set_target=function(name) calls[#calls+1]='target:'..tostring(name) end,
 tick=function(e,c,armed) calls[#calls+1]='tick:'..tostring(armed) end,
 set_enabled=function(on,name) calls[#calls+1]='enabled:'..tostring(on)..':'..tostring(name)
   return {enabled=on,state=on and 'requested' or 'off'} end,
}
package.preload['RaceCam/native_spectate'] = function() return ns end
_G.RACECAM_NATIVE_SPECTATE = ns
FindAllOf = function() return {} end
FindFirstOf = function() return nil end
LoopInGameThreadAfterFrames = function() end
LoopInGameThreadWithDelay = function() end
LogOutput = function() end
'''


class NativeIntegrationTests(unittest.TestCase):
    def run_lua(self, body):
        tmp = Path(tempfile.mkdtemp(prefix='ns_integration_', dir=SCRATCH))
        try:
            script = tmp / 'harness.lua'
            script.write_text((PRELUDE + body).replace('__ROOT__', str(ROOT)).replace('__DATA__', str(tmp)))
            wrapper = tmp / f'run_{tmp.name}.sh'
            wrapper.write_text(f'#!/usr/bin/env bash\nset -eu\nnix shell nixpkgs#lua5_4 -c lua "{script}"\n')
            proc = subprocess.run(['/opt/data/scripts/hostrun.sh', str(wrapper)], capture_output=True, text=True, timeout=180)
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        finally:
            shutil.rmtree(tmp)

    def test_authenticated_http_command_unpacks_status_and_audits(self):
        self.run_lua(r'''
local mutations = 0
_G.RACECAM_INIT = {set_native_spectate=function(mode)
 mutations=mutations+1; return true,'requested',{enabled=true,state='requested'} end}
local H = require('RaceCam/http')
local function req(token,args)
 return H._make_response({method='POST',path='/api/command',
 headers=token and {['x-racecam-token']=token} or {},
 body='{"cmd":"native_spectate","args":"'..args..'"}'})
end
assert(req(nil,'on'):find('400',1,true) and mutations==0, 'missing token mutated')
assert(req('wrong','on'):find('400',1,true) and mutations==0, 'bad token mutated')
assert(req('offline-test','banana'):find('400',1,true) and mutations==0, 'invalid mode mutated')
local r = req('offline-test','on')
assert(r:find('200 OK',1,true) and r:find('"native_spectate_state":"requested"',1,true),r)
assert(mutations==1)
local audit=assert(io.open(D..'events.jsonl','r')); local text=audit:read('*a'); audit:close()
assert(text:find('native_spectate',1,true), 'missing audit')
_G.RACECAM_INIT.set_native_spectate=function() return false,'unavailable',nil end
assert(req('offline-test','off'):find('400',1,true))
''')

    def test_core_stop_releases_before_fresh_camera_restore(self):
        self.run_lua(r'''
local C = require('RaceCam/core')
local pawn={IsValid=function() return true end}
local pc={IsValid=function() return true end, K2_GetPawn=function() return pawn end,
 GetViewTarget=function() return {} end,
 SetViewTargetWithBlend=function(self,target) assert(target==pawn);calls[#calls+1]='restore' end}
FindFirstOf=function() return pc end
C.pc=setmetatable({}, {__index=function() error('stale cached PC touched') end})
C.pawn=setmetatable({}, {__index=function() error('stale cached pawn touched') end})
C.running=true
C.stop()
assert(calls[1]=='release:core_stop' and calls[2]=='restore',table.concat(calls,','))
assert(C.running==false)
''')

    def test_core_failure_stop_releases_session(self):
        self.run_lua(r'''
local C = require('RaceCam/core')
C.acquire=function() C.pc={SetViewTargetWithBlend=function() end}; C.cam={}; return nil end
C.rehearsal=true
assert(C.start({apply=function() error('deliberate') end})=='APPLYERR')
assert(calls[1]=='release:core_stop' and C.running==false)
''')

    def test_http_tick_guards_even_when_listener_closed(self):
        self.run_lua(r'''
local H=require('RaceCam/http')
H.tick()
assert(calls[1]=='guard','post-stop camera guard was not ticked')
''')

    def test_rehearsal_and_heartbeat_failsafe_release(self):
        self.run_lua(r'''
local t=100;os.time=function() return t end
local socket=require('socket');socket.bind=function() return {
 setoption=function() end,settimeout=function() end,accept=function() return nil end,close=function() end} end
local C=require('RaceCam/core'); C.running=true
_G.RACECAM_SHOTS={log=function() end,stop=function() end}
_G.RACECAM_INIT={}
local H=require('RaceCam/http')
assert(H.start():find('listening',1,true))
local r=H._make_response({method='POST',path='/api/command',headers={['x-racecam-token']='offline-test'},
 body='{"cmd":"rehearsal","args":"on"}'})
assert(r:find('200 OK',1,true) and C.rehearsal and calls[1]=='release:rehearsal',r)
C.rehearsal=false;t=300;H.tick()
assert(not C.running and calls[#calls]=='release:core_stop',table.concat(calls,','))
''')

    def test_armed_camera_recovers_native_late_view_target(self):
        self.run_lua(r'''
local C=require('RaceCam/core')
local view={};local writes=0
local cam={K2_SetActorLocation=function() end,K2_SetActorRotation=function() end}
C.cam=cam;C.pc={GetViewTarget=function() return view end,
 SetViewTargetWithBlend=function(self,v) view=v;writes=writes+1 end}
C.apply_pose({1,2,3},{Yaw=0},nil);assert(view==cam and writes==1)
C.apply_pose({1,2,3},{Yaw=0},nil);assert(writes==1,'duplicate view write')
view={};C.apply_pose({1,2,3},{Yaw=0},nil)
assert(view==cam and writes==2,'native callback stole cinematic view')
''')

    def test_late_native_stop_hook_reclaims_after_core_stop(self):
        """Real core + real adapter: a late ClientStopSpectatingPlayer restores
        the pawn camera after Core.stop(), and never in rehearsal / on a
        different controller."""
        self.run_lua(r'''
-- Load the REAL native spectate adapter instead of the stub preloaded above.
package.preload['RaceCam/native_spectate'] = nil
package.loaded['RaceCam/native_spectate'] = nil
local hooked = {}
_G.RegisterHook = function(path, pre, post)
  hooked[path] = {pre=pre, post=post}
  return 1, 2
end
_G.UnregisterHook = function(path) hooked[path] = nil end
local T = 0
os.time = function() return T end
local STOP_PATH = '/Script/MotorTown.MotorTownPlayerController:ClientStopSpectatingPlayer'

local pawn = {IsValid=function() return true end}
local cam = {IsValid=function() return true end,
  K2_SetActorLocation=function() end, K2_SetActorRotation=function() end}
local view = cam
local pc = {
  IsValid=function() return true end,
  GetFName=function() return {ToString=function() return 'MotorTownPlayerController_0' end} end,
  GetFullName=function() return '/Game/Maps/MotorTown.MotorTown:PersistentLevel.MotorTownPlayerController_0' end,
  K2_GetPawn=function() return pawn end,
  GetViewTarget=function() return view end,
  SetViewTargetWithBlend=function(self,v) view=v end,
  ServerStartSpectatingPlayer=function() end,
  ServerStopSpectatingPlayer=function() end,
}
FindFirstOf = function(cls)
  if cls=='MotorTownPlayerController' then return pc end
  return nil
end
GetMyPlayerController = function() return pc end
local alice = {IsValid=function() return true end,
  GetPlayerName=function() return {ToString=function() return 'Alice' end} end}
local engine = {
  player_states=function() return {alice} end,
  ps_name=function(self,ps) return 'Alice' end,
}
local NS = require('RaceCam/native_spectate')
_G.RACECAM_NATIVE_SPECTATE = NS
local C = require('RaceCam/core')
C.pc, C.cam, C.pawn = pc, cam, pawn
C.running = true
NS.set_enabled(true, 'Alice')
NS.tick(engine, C, true)
assert(NS.status().owned, 'integration: armed start must own a session')
local stop_hook = assert(hooked[STOP_PATH] and hooked[STOP_PATH].post)
-- Native Spectate goes OFF first; Core.stop() runs 2s later (past the guard).
NS.set_enabled(false)
T = 2.0
C.stop()
assert(view == pawn, 'Core.stop must restore the pawn camera')
-- A late server RPC snaps back to the parked CameraActor; the hook fixes it.
view = cam
stop_hook({get=function() return pc end})
assert(view == pawn, 'late ClientStopSpectatingPlayer must restore the pawn camera')
-- Rehearsal must never touch the camera.
C.rehearsal = true
view = cam
stop_hook({get=function() return pc end})
assert(view == cam, 'rehearsal must not reclaim the camera')
C.rehearsal = false
-- A different controller identity must not be reclaimed.
local other = {
  IsValid=function() return true end,
  GetFName=function() return {ToString=function() return 'MotorTownPlayerController_1' end} end,
  GetFullName=function() return '/Game/Maps/MotorTown.MotorTown:PersistentLevel.MotorTownPlayerController_1' end,
}
view = cam
stop_hook({get=function() return other end})
assert(view == cam, 'other controller must not reclaim the camera')
''')

    def test_init_target_wiring_preserves_return_values_and_disabled_status(self):
        self.run_lua(r'''
local I=require('RaceCam/init')
local e={target_name='Alice',set_target_by_name=function(self,n) self.target_name=n;return true,'cut',42 end,
 set_target_by_index=function(self,i) self.target_name='Bob';return true,'index',43 end}
I._wire_engine(e); I.engine=e
local ok,msg,n=e:set_target_by_name('Claire');assert(ok and msg=='cut' and n==42)
assert(calls[1]=='target:Claire')
local a,b,c=e:set_target_by_index(2);assert(a and b=='index' and c==43,'index return values dropped')
assert(calls[2]=='target:Bob')
local yes,state,st=I.set_native_spectate('on')
assert(yes and state=='requested' and st.enabled and calls[3]=='enabled:true:Bob')
I.panic_stop(); assert(calls[4]=='release:panic' and calls[5]=='release:core_stop')
''')


if __name__ == '__main__':
    unittest.main()
