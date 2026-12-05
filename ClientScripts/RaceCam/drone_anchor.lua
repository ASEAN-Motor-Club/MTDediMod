---RaceCam/drone_anchor.lua — REMOVED.
---
---The anchor drone is gone. It could not be teleported (ServerSpawnDrone takes no
---location, ServerSetDroneMovement silently rejects any delta over 100 m), so a
---km-scale shot cost dozens of paced FUNC_NetReliable RPCs, and at 25 Hz that
---overflowed the channel's reliable buffer and silently dropped the client.
---
---RaceCam/selfplace.lua replaces it: the broadcaster's own character is
---teleported to the shot (one RPC, the same ServerTeleportCharacter call /tp
---uses) and held airborne with MOVE_Flying + GravityScale 0, which also puts the
---player where the shot is so nothing has to be dragged across the map.
---
---This module is kept only as an inert surface so older panel builds, the HTTP
---command and the teardown tests keep working: every entry point is a no-op and
---status() reports state "removed". Nothing here spawns, moves or destroys an
---actor, and no hooks are registered.
local M = {}

local function removed_status()
  return {
    enabled = false,
    owned = false,
    state = "removed",
    reason = "drone anchor removed - RaceCam teleports the broadcaster instead (selfplace)",
    move_calls = 0,
    spawn_calls = 0,
    destroy_calls = 0,
    rpc_errors = 0,
  }
end

function M.tick() return false end
function M.guard_tick() return false end
function M.on_arm() return false end
function M.update_target() return false end
function M.release() return false end
function M.set_enabled() return false, removed_status() end
function M.set_transit_hz() return false, "drone anchor removed" end
function M.status() return removed_status() end

return M
