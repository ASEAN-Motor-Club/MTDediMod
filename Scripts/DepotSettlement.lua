----- DepotSettlement -----
--- Depot resupply settlement for haulers (trigger: cargo handover).
---
--- Why not ServerRestockDepot: only a depot's *owner* can press Restock, so that RPC can
--- never represent a player supplying a depot. Players haul pallets and hand them over.
---
--- Attribution, in order of reliability:
---   1. the delivery's receiver point, resolved live from the delivery system (exact)
---   2. the cargo's destination location matched to a depot delivery point (fallback)
--- The accept-time cache is only a hint: it was observed empty in practice (the accept
--- hook is not reached), so nothing may depend on it.
---
--- Plot, not building: the building dies with demolition, the plot survives it.

local TAG = "[DepotResupply]"

---deliveryId -> route captured at accept time (hint only)
local routes = {}
local ROUTE_CAP = 512
local routeCount = 0

---Only vanilla depot buildings earn the resupply subsidy. Custom AMC buildings
---(AMC_MissileFactory_01, AMC_Centrifuge_01) also register depots but are stocked
---through their own chains, not by haulers.
local VANILLA_DEPOT_KEYS = { Depot_01 = true, Depot_02 = true }

---deliveryPointGuid -> { BuildingGuid, PlotGuid, Name, BuildingKey, Loc = {X,Y,Z} }
local depotByPoint = {}
local mapBuiltAt = 0
local MAP_TTL_SECONDS = 30
---destination must be this close to a depot delivery point to count (cm)
local MATCH_RADIUS_CM = 2500

local function nowSeconds()
  local ok, t = pcall(os.time)
  return ok and t or 0
end

local function CountKeys(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

local function RefreshDepotMap()
  local stamp = nowSeconds()
  if stamp - mapBuiltAt < MAP_TTL_SECONDS and next(depotByPoint) ~= nil then
    return true
  end
  mapBuiltAt = stamp
  local ok, err = pcall(function()
    local gs = GetMotorTownGameState()
    if not gs or not gs:IsValid() then return end
    local system = gs.Net_CompanySystem
    if not system or not system:IsValid() then return end
    local rebuilt = {}
    local skipped = 0
    local depots = system.Net_Depots
    for i = 1, #depots, 1 do
      local d = depots[i]
      local b = d.Server_Building
      if b and b:IsValid() then
        local dp = b.Net_DepotDeliveryPoint
        if dp and dp:IsValid() then
          local pointGuid = GuidToString(dp.DeliveryPointGuid)
          if pointGuid and pointGuid ~= "" then
            local loc = nil
            pcall(function()
              local l = dp:K2_GetActorLocation()
              loc = { X = l.X, Y = l.Y, Z = l.Z }
            end)
            local buildingKey
            pcall(function() buildingKey = b.Net_BuildingKey:ToString() end)
            if not (buildingKey and VANILLA_DEPOT_KEYS[buildingKey]) then
              skipped = skipped + 1
            else
              rebuilt[pointGuid] = {
                BuildingGuid = GuidToString(d.BuildingGuid),
                PlotGuid = GuidToString(d.HouseGuid),
                Name = d.Name:ToString(),
                BuildingKey = buildingKey,
                Loc = loc,
              }
            end
          end
        end
      end
    end
    depotByPoint = rebuilt
    if skipped > 0 then
      LogOutput("INFO", "%s skipped %d non-vanilla depot(s)", TAG, skipped)
    end
  end)
  if not ok then
    LogOutput("ERROR", "%s depot map refresh failed: %s", TAG, tostring(err))
    return false
  end
  return true
end

---Nearest depot delivery point to a world position, within MATCH_RADIUS_CM.
local function DepotNear(x, y)
  if x == nil or y == nil then return nil end
  local best, bestDist = nil, MATCH_RADIUS_CM
  for _, dep in pairs(depotByPoint) do
    local l = dep.Loc
    if l then
      local dx, dy = x - l.X, y - l.Y
      local dist = math.sqrt(dx * dx + dy * dy)
      if dist <= bestDist then
        best, bestDist = dep, dist
      end
    end
  end
  return best
end

---Resolve a delivery's route directly from the delivery system (authoritative).
local function ResolveDelivery(deliveryId)
  local route
  pcall(function()
    local ds = GetDeliverySystem()
    if not ds or not ds:IsValid() then return end
    local deliveries = ds.Deliveries
    for i = 1, #deliveries, 1 do
      local d = deliveries[i]
      if d.ID == deliveryId then
        route = {
          CargoKey = d.CargoKey:ToString(),
          SenderPoint = GuidToString(d.SenderPoint.DeliveryPointGuid),
          ReceiverPoint = GuidToString(d.ReceiverPoint.DeliveryPointGuid),
        }
        return
      end
    end
  end)
  return route
end

local function OnAcceptDelivery(PC, DeliveryId)
  LogOutput("INFO", "%s accept hook ENTERED", TAG)
  local ok, err = pcall(function()
    local pc = PC:get()
    if not pc or not pc:IsValid() then
      LogOutput("INFO", "%s accept: no player controller", TAG)
      return
    end
    local id = DeliveryId:get()
    if id == nil then
      LogOutput("INFO", "%s accept: no delivery id", TAG)
      return
    end
    local route = ResolveDelivery(id)
    LogOutput("INFO", "%s accept id=%s route=%s", TAG, tostring(id), tostring(route ~= nil))
    if route then
      route.PlayerId = GetPlayerUniqueId(pc)
      route.AcceptedAt = nowSeconds()
      if routeCount >= ROUTE_CAP then
        routes = {}
        routeCount = 0
      end
      routes[id] = route
      routeCount = routeCount + 1
    end
  end)
  if not ok then
    LogOutput("ERROR", "%s accept hook failed: %s", TAG, tostring(err))
  end
end

---Cargo handover. Group by depot so several pallets in one drop settle as one event.
local function OnCargoArrived(PC, Cargos)
  local ok, err = pcall(function()
    RefreshDepotMap()
    local cargos = Cargos:get()
    if not cargos or not cargos:IsValid() then return end

    local playerId
    pcall(function()
      local pc = PC:get()
      if pc and pc:IsValid() then playerId = GetPlayerUniqueId(pc) end
    end)

    local byDepot = {}
    cargos:ForEach(function(_, value)
      local cargo = value:get()
      if cargo and cargo:IsValid() then
        local deliveryId = cargo.Net_DeliveryId
        local route = (deliveryId and routes[deliveryId]) or (deliveryId and ResolveDelivery(deliveryId))
        local depot, how
        if route and route.ReceiverPoint then
          depot = depotByPoint[route.ReceiverPoint]
          how = "receiverPoint"
        end
        if not depot then
          local okDest, dest = pcall(function() return cargo.Net_DestinationLocation end)
          if okDest and dest then
            depot = DepotNear(dest.X, dest.Y)
            how = depot and "destination" or nil
          end
        end
        if depot then
          LogOutput("DEBUG", "%s MATCH via=%s id=%s depot=%s plot=%s", TAG, tostring(how),
            tostring(deliveryId), depot.Name, depot.PlotGuid)
          local entry = byDepot[depot.BuildingGuid]
          if not entry then
            entry = {
              BuildingGuid = depot.BuildingGuid,
              PlotGuid = depot.PlotGuid,
              DepotName = depot.Name,
              BuildingKey = depot.BuildingKey,
              Pallets = 0,
              CargoKeys = {},
              Payment = 0,
              PlayerId = (route and route.PlayerId) or playerId,
              MatchedBy = how,
            }
            byDepot[depot.BuildingGuid] = entry
          end
          entry.Pallets = entry.Pallets + 1
          local okKey, cargoKey = pcall(function() return cargo.Net_CargoKey:ToString() end)
          table.insert(entry.CargoKeys, (route and route.CargoKey) or (okKey and cargoKey) or "?")
          local okPay, pay = pcall(function() return cargo.Net_Payment.Total end)
          if okPay and type(pay) == "number" then entry.Payment = entry.Payment + pay end
        end
      end
    end)

    for buildingGuid, entry in pairs(byDepot) do
      -- Storage level of the depot AT the moment the cargo is handed over, i.e. what
      -- the player found on arrival: the handover is applied to Storage later in the
      -- same function, so this is the pre-handover level the subsidy scales on.
      local storage
      pcall(function()
        local gs = GetMotorTownGameState()
        local system = gs.Net_CompanySystem
        for i = 1, #system.Net_Depots, 1 do
          local d = system.Net_Depots[i]
          if GuidToString(d.BuildingGuid) == buildingGuid then
            storage = d.Storage
            return
          end
        end
      end)
      if storage ~= nil then
        storage = tonumber(storage)
        if storage == nil then
          storage = nil
        elseif storage < 0 then
          storage = 0
        elseif storage > 1 then
          storage = 1
        end
      end
      entry.StorageLevel = storage
      LogOutput("INFO",
        "%s resupply depot=%s plot=%s name=%s pallets=%s cargos=%s payment=%s storage=%s player=%s via=%s",
        TAG, entry.BuildingGuid, entry.PlotGuid, entry.DepotName, tostring(entry.Pallets),
        table.concat(entry.CargoKeys, ","), tostring(entry.Payment), tostring(storage),
        tostring(entry.PlayerId), tostring(entry.MatchedBy))
      EnqueueWebhookEvent("DepotResupply", entry)
    end
  end)
  if not ok then
    LogOutput("ERROR", "%s arrival hook failed: %s", TAG, tostring(err))
  end
end

local function RegisterSettlementHooks()
  if _G.__AMC_DEPOT_ACCEPT_HOOK then
    pcall(UnregisterHook, _G.__AMC_DEPOT_ACCEPT_HOOK)
    _G.__AMC_DEPOT_ACCEPT_HOOK = nil
  end
  if _G.__AMC_DEPOT_ARRIVAL_HOOK then
    pcall(UnregisterHook, _G.__AMC_DEPOT_ARRIVAL_HOOK)
    _G.__AMC_DEPOT_ARRIVAL_HOOK = nil
  end

  local okA, idA = pcall(RegisterHook,
    "/Script/MotorTown.MotorTownPlayerController:ServerAcceptDelivery", OnAcceptDelivery)
  if not okA then
    LogOutput("ERROR", "%s accept hook register failed: %s", TAG, tostring(idA))
  else
    _G.__AMC_DEPOT_ACCEPT_HOOK = idA
  end

  local okB, idB = pcall(RegisterHook,
    "/Script/MotorTown.MotorTownPlayerController:ServerCargoArrived", OnCargoArrived)
  if not okB then
    LogOutput("ERROR", "%s arrival hook register failed: %s", TAG, tostring(idB))
  else
    _G.__AMC_DEPOT_ARRIVAL_HOOK = idB
  end

  RefreshDepotMap()
  LogOutput("INFO", "%s hooks: accept=%s arrival=%s depots=%d",
    TAG, tostring(_G.__AMC_DEPOT_ACCEPT_HOOK), tostring(_G.__AMC_DEPOT_ARRIVAL_HOOK),
    CountKeys(depotByPoint))
end

RegisterSettlementHooks()

return {
  RefreshDepotMap = RefreshDepotMap,
}