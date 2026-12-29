---Dealer-spawn probe — diagnostics for the dealer-pad vehicle spawn path.
---
---BACKGROUND (2026-12-29, Overseas Import / Toyota_Fortuner investigation)
---  POST /dealers/spawn returned 201 for every dealer row, but a vehicle only
---  appeared for some keys: `Toyota_Fortuner` never produced a car from the pad
---  while the other 16 dealer keys did. The HTTP status is NOT evidence — the
---  handler answers 201 as soon as the pad actor exists, whether or not a
---  vehicle comes out of it. These probes were the only way to tell the two
---  apart; kept because "did the car actually appear" is otherwise unanswerable
---  from the API.
---
---  What the probes showed on staging (0.7.21 B1193, full-client Overseas pak):
---    * `actor:SpawnVehicle()` for `Toyota_Fortuner` never adds a vehicle, on any
---      pak (stripped, +textures, old-BP, full client) or location; other keys
---      spawn on the same tick/endpoint/payload.
---    * With the full client pak the game itself creates the Fortuner at the
---      Slot17 `DealerComponent` point (~65496.7, 641674.1, -8390.4 on Jeju) at
---      world load — even with no /dealers/spawn call for that row.
---    * The stripped server pak (DealerComponent files dropped) has no Fortuner.
---  The investigation was closed as superseded by pinning the full client pak;
---  this instrumentation is kept for future dealer-spawn debugging.
---
---USAGE (in VehicleManager.SpawnVehicleDealer)
---  local before = dealerSpawnProbe.BeginProbe()
---  local ok, err = pcall(function() actor:SpawnVehicle() end)
---  dealerSpawnProbe.EndProbe(actor, before, ok, err)
---
---OUTPUT (all LogOutput INFO, prefix "DealerSpawnProbe")
---  DealerSpawnProbe: spawn key=<VehicleKey> before=<n> after=<n> ok=<bool> err=<err?>
---      #gs.Vehicles before/after the SpawnVehicle() call plus the pcall result.
---      CAVEAT: the vehicle array lags — a car spawned by one call shows up in the
---      NEXT line's "before", so compare consecutive lines, not one before/after
---      pair. That was the original trap: every line read before==after while the
---      cars were in fact arriving one call later.
---  DealerSpawnProbe: hist total=<n> nonvanilla=<k> <Class>=<count> | ...
---      Class histogram of the dealer-relevant vehicles (vanilla /Script/MotorTown
---      classes and /Game/Cars/ traffic excluded). Logged for PROBE_KEY only, to
---      keep the log quiet. This is the authoritative "did it appear" check.
---  DealerSpawnProbe: actor <FullName> at <x>,<y>,<z>
---      Every probe-key vehicle in gs.Vehicles with its world position — shows
---      whether the car exists and where (slot dealer point vs a test pad).
---  DealerSpawnProbe: near <label> <d>m <Class>@<x>,<y> | ...
---      Six nearest vehicles to a reference point (used to rule out spawn-point
---      overlap; both dealer points were empty around the car).

local M = {}

---The row key whose spawns are being diagnosed (histogram/actor/near output
---only fires for this key).
local PROBE_KEY = "Toyota_Fortuner"

---Substring matched against the vehicle class full name for the actor lines.
---The class path is /Game/ToyotaFortuner/BP_ToyotaFortuner.ToyotaFortuner_C —
---no underscore in the directory name.
local PROBE_CLASS_HINT = "ToyotaFortuner"

---Reference points for the proximity probe: the Jeju slot dealer points the
---dealer rows spawn at (Slot17 Fortuner, Slot02 NSX).
local PROBE_POINTS = {
  { label = "Fortuner", x = 65496.7, y = 641674.1 },
  { label = "NSX", x = -219150.0, y = 339300.0 },
}

---Cap for the histogram line (the UE4SS log line gets unreadable long).
local HIST_MAX = 1400

---@return integer
local function vehicleCount()
  local gs = GetMotorTownGameState()
  if gs and gs:IsValid() then
    return #gs.Vehicles
  end
  return -1
end

---Six nearest vehicles to a point, by horizontal distance.
---@param label string
---@param x number
---@param y number
local function logNearestPoint(label, x, y)
  local gs = GetMotorTownGameState()
  if not (gs and gs:IsValid()) then
    return
  end
  local arr = {}
  for i = 1, #gs.Vehicles, 1 do
    local v = gs.Vehicles[i]
    if v and v:IsValid() then
      local loc = v:K2_GetActorLocation()
      local dx, dy = loc.X - x, loc.Y - y
      local cname = "?"
      pcall(function()
        cname = tostring(v:GetClass():GetName())
      end)
      arr[#arr + 1] = {
        d = math.sqrt(dx * dx + dy * dy),
        n = cname .. "@" .. string.format("%.0f,%.0f", loc.X, loc.Y),
      }
    end
  end
  table.sort(arr, function(a, b)
    return a.d < b.d
  end)
  local out = {}
  for i = 1, math.min(6, #arr) do
    out[#out + 1] = string.format("%.1fm %s", arr[i].d, arr[i].n)
  end
  LogOutput("INFO", "DealerSpawnProbe: near %s %s", label, table.concat(out, " | "))
end

---Snapshot the vehicle count before the SpawnVehicle() call.
---@return integer
function M.BeginProbe()
  return vehicleCount()
end

---Log the SpawnVehicle() outcome and, for the probe key, the vehicle census.
---@param actor AMTDealerVehicleSpawnPoint
---@param before integer result of BeginProbe()
---@param ok boolean pcall success
---@param err any pcall error
function M.EndProbe(actor, before, ok, err)
  local after = vehicleCount()
  local vk = "?"
  pcall(function()
    vk = tostring(actor.VehicleParams[1].VehicleKey:ToString())
  end)
  LogOutput(
    "INFO",
    "DealerSpawnProbe: spawn key=%s before=%s after=%s ok=%s err=%s",
    tostring(vk),
    tostring(before),
    tostring(after),
    tostring(ok),
    tostring(err)
  )

  if vk ~= PROBE_KEY then
    return
  end

  local gs = GetMotorTownGameState()
  local hist = {}
  local total = 0
  if gs and gs:IsValid() then
    pcall(function()
      for i = 1, #gs.Vehicles, 1 do
        local v = gs.Vehicles[i]
        if v and v:IsValid() then
          total = total + 1
          local cn = v:GetClass():GetFullName()
          hist[cn] = (hist[cn] or 0) + 1
          if string.find(cn, PROBE_CLASS_HINT, 1, true) then
            local fl = v:K2_GetActorLocation()
            LogOutput(
              "INFO",
              "DealerSpawnProbe: actor %s at %.1f,%.1f,%.1f",
              tostring(v:GetFullName()),
              fl.X,
              fl.Y,
              fl.Z
            )
          end
        end
      end
    end)
  end

  local out = {}
  for k, n in pairs(hist) do
    if
      (not string.find(k, "/Script/MotorTown", 1, true))
      and (not string.find(k, "/Game/Cars/", 1, true))
    then
      out[#out + 1] = tostring(k) .. "=" .. tostring(n)
    end
  end
  table.sort(out)
  LogOutput(
    "INFO",
    "DealerSpawnProbe: hist total=%s nonvanilla=%s %s",
    tostring(total),
    tostring(#out),
    table.concat(out, " | "):sub(1, HIST_MAX)
  )

  for _, p in ipairs(PROBE_POINTS) do
    logNearestPoint(p.label, p.x, p.y)
  end
end

return M
