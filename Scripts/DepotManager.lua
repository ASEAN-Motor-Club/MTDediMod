----- DepotManager -----
--- Restock settlement data.
---
--- The chat line ("<name> has restocked depot <label>") carries neither the depot's
--- identity nor the number of pallets, and 10 of the ~17 live depots are literally
--- named "Depot", so it cannot be priced on. The ServerRestockDepot RPC carries the
--- GUID and the amount; the depot's fill lives on AMTCompanySystem.Net_Depots
--- (FMTCompanyDepot.Storage, 0.0 .. 1.0).
---
--- The depot's building and its land plot are different identities. `DepotGuid` is
--- the building (`AMTBuilding.Net_BuildingGuid`) and dies with it; `PlotGuid` is the
--- plot (`AMTHouse.HouseGuid`) and survives demolition, rebuild and rent reset. Key
--- history and stats on the plot, not the building.
---
--- Both fill readings are captured: the fill when the player arrived (the need being
--- satisfied) and the fill after the restock lands (what was actually added). A depot
--- drains because company vehicles repair/resupply from it, so consecutive events on
--- the same depot also give the drain rate between them, with no polling.

local TAG = "[Depot]"

---Read a depot's fill and fleet load by building GUID.
---One pcall around the whole scan: a per-element pcall allocates a closure for every
---depot on every restock, and the loop body cannot throw anything we need to isolate.
---@param depotGuid string
---@return number? storage 0.0 .. 1.0
---@return integer? activeVehicles
---@return string? houseGuid  the land plot this building stands on
local function ReadDepot(depotGuid)
  local ok, storage, activeVehicles, houseGuid = pcall(function()
    local gameState = GetMotorTownGameState()
    if not gameState or not gameState:IsValid() then
      return nil, nil
    end
    local system = gameState.Net_CompanySystem
    if not system or not system:IsValid() then
      return nil, nil
    end
    local depots = system.Net_Depots
    for i = 1, #depots, 1 do
      local depot = depots[i]
      if GuidToString(depot.BuildingGuid) == depotGuid then
        return depot.Storage, depot.NumActiveVehicles, GuidToString(depot.HouseGuid)
      end
    end
    return nil, nil, nil
  end)
  if ok then
    return storage, activeVehicles, houseGuid
  end
  return nil, nil, nil
end

---Restocks in flight, keyed by player: filled by the pre-callback, drained by the
---post-callback. The pre-read is the only chance to see the fill the player arrived at.
local pendingRestocks = {}

---@param PC UObject
---@param DepotGuid FGuid
---@param Amount integer
---@param Cost integer
local function OnPreRestock(PC, DepotGuid, Amount, Cost)
  local ok, err = pcall(function()
    local playerController = PC:get()
    if not playerController:IsValid() then
      return
    end
    local playerState = playerController.PlayerState
    if not playerState:IsValid() then
      return
    end

    local uniqueId = GetUniqueNetIdAsString(playerState)
    local depotGuid = GuidToString(DepotGuid:get())
    local storage, activeVehicles, houseGuid = ReadDepot(depotGuid)
    local amount = tonumber(Amount:get()) or 0
    local cost = tonumber(Cost:get()) or 0

    pendingRestocks[uniqueId] = {
      DepotGuid = depotGuid,
      PlotGuid = houseGuid,
      CharacterGuid = GuidToString(playerState.CharacterGuid),
      FillBefore = tonumber(storage),
      VehiclesBefore = tonumber(activeVehicles),
      Amount = amount,
      Cost = cost,
    }
  end)
  if not ok then
    LogOutput("ERROR", "%s pre-restock hook failed: %s", TAG, tostring(err))
  end
end

---Post-callback: the restock has been applied, so this is the fill the depot is left at.
local function OnPostRestock(PC, DepotGuid, Amount, Cost)
  local ok, err = pcall(function()
    local playerController = PC:get()
    if not playerController:IsValid() then
      return
    end
    local playerState = playerController.PlayerState
    if not playerState:IsValid() then
      return
    end

    local uniqueId = GetUniqueNetIdAsString(playerState)
    local depotGuid = GuidToString(DepotGuid:get())
    local storageAfter, activeVehiclesAfter, houseGuidAfter = ReadDepot(depotGuid)

    local before = pendingRestocks[uniqueId] or {}
    pendingRestocks[uniqueId] = nil

    local fillBefore = before.FillBefore
    if before.DepotGuid and before.DepotGuid ~= depotGuid then
      -- The pre-read was for a different depot; never pair the two.
      fillBefore = nil
    end

    local amount = tonumber(Amount:get()) or 0
    local cost = tonumber(Cost:get()) or 0

    LogOutput("INFO",
      "%s restock depot=%s plot=%s amount=%s cost=%s fill_before=%s fill_after=%s vehicles=%s",
      TAG, depotGuid, tostring(houseGuidAfter), tostring(amount), tostring(cost),
      tostring(fillBefore), tostring(storageAfter), tostring(activeVehiclesAfter))

    EnqueueWebhookEvent("ServerRestockDepot", {
      UniqueID = uniqueId,
      CharacterGuid = before.CharacterGuid or GuidToString(playerState.CharacterGuid),
      DepotGuid = depotGuid,
      PlotGuid = before.PlotGuid or houseGuidAfter,
      Amount = amount,
      Cost = cost,
      FillBefore = tonumber(fillBefore),
      FillAfter = tonumber(storageAfter),
      ActiveVehicles = tonumber(activeVehiclesAfter),
    })
  end)
  if not ok then
    LogOutput("ERROR", "%s post-restock hook failed: %s", TAG, tostring(err))
  end
end

---Register both callbacks on the restock RPC.
---Deduped through a global: `/mods/reload` re-runs this module, and a second live
---callback would emit the restock twice and double-pay once the backend prices events.
local function RegisterRestockHook()
  if _G.__AMC_DEPOT_RESTOCK_HOOK then
    pcall(UnregisterHook, _G.__AMC_DEPOT_RESTOCK_HOOK)
    _G.__AMC_DEPOT_RESTOCK_HOOK = nil
  end

  local ok, hookId = pcall(
    RegisterHook,
    "/Script/MotorTown.MotorTownPlayerController:ServerRestockDepot",
    OnPreRestock,
    OnPostRestock
  )
  if not ok then
    LogOutput("ERROR", "%s RegisterHook ServerRestockDepot failed: %s", TAG, tostring(hookId))
    return false
  end
  _G.__AMC_DEPOT_RESTOCK_HOOK = type(hookId) == "number" and hookId or true
  LogOutput("INFO", "%s restock hook registered (id=%s)", TAG,
    tostring(_G.__AMC_DEPOT_RESTOCK_HOOK))
  return true
end

RegisterRestockHook()

return {
  ReadDepot = ReadDepot,
}
