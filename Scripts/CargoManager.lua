local json = require("JsonParser")
local webhook = require("Webclient")

local _deliverySystem = CreateInvalidObject()
---Get Motor Town delivery system
local function GetDeliverySystem()
  local gameState = GetMotorTownGameState()
  if gameState:IsValid() and gameState.Net_DeliverySystem:IsValid() then
    local gameStateClass = StaticFindObject("/Script/MotorTown.MTDeliverySystem")
    ---@cast gameStateClass UClass
    if gameState.Net_DeliverySystem:IsA(gameStateClass) then
      _deliverySystem = gameState.Net_DeliverySystem
    end
  end
  return _deliverySystem ---@type AMTDeliverySystem
end

---Effective unit weight (kg) of a cargo actor. The game leaves the replicated
---Net_Weight at 0 for pallet/box-class cargo; the true mass lives on the
---actor's physics body (stored MassInKgOverride for most, engine-computed
---from the physical material for beds). Falls back to the root component's
---runtime GetMass() so the backend fraud model gets the weight the game
---prices from. Containers always carry a nonzero Net_Weight and never hit
---the fallback.
---@param cargo AMTCargo
---@return number
local massData = require("VehicleMassData")

local function VehicleSelfMass(vehicle)
  local ok, name = pcall(function() return vehicle:GetClass():GetName() end)
  if not ok or type(name) ~= "string" then return nil end
  local base = name:gsub("_C$", "")
  local entry = massData.vehicles[base]
  if not entry then return nil end
  return entry[1] + entry[2]
end

local function EffectiveCargoWeight(cargo)
  local w = cargo.Net_Weight
  if w ~= nil and w > 0 then return w end
  local ok, mass = pcall(function() return cargo.RootComponent:GetMass() end)
  if not (ok and mass ~= nil and mass > 0) then return 0 end

  -- Welded/strapped cargo merges into the carrier's physics body, so GetMass
  -- reports vehicle + parts + cargo. Subtract the carrier's estimated self
  -- mass; fall back to the raw mass when the carrier can't be identified.
  local parent_ok, attach_parent = pcall(function() return cargo.RootComponent:GetAttachParent() end)
  if not (parent_ok and attach_parent ~= nil and attach_parent ~= 0) then return mass end

  local owner_ok, vehicle = pcall(function() return attach_parent:GetOwner() end)
  if not (owner_ok and vehicle ~= nil and vehicle ~= 0) then return mass end

  local self_mass = VehicleSelfMass(vehicle)
  if not self_mass then
    LogOutput("WARN", "EffectiveCargoWeight: welded cargo on unknown vehicle %s, returning combined mass %s", tostring(vehicle:GetFullName()), tostring(mass))
    return mass
  end
  local cargo_mass = mass - self_mass
  if cargo_mass <= 0 then
    LogOutput("WARN", "EffectiveCargoWeight: welded cargo subtraction implausible (body=%s, self=%s), returning combined mass", tostring(mass), tostring(self_mass))
    return mass
  end
  return cargo_mass
end

---Convert FMTNameAndNumber to JSON serializable table
---@param nan FMTNameAndNumber
local function NameAndNumberToTable(nan)
  return {
    Name = nan.Name:ToString(),
    Number = nan.Number
  }
end

---Convert FMTDeliveryPointLimit to JSON serializable table
---@param limit FMTDeliveryPointLimit
local function DeliveryPointLimitToTable(limit)
  local data = {}

  data.CargoTagQuery = GameplayTagQueryToTable(limit.CargoTagQuery)
  data.DeliveryPointTagQuery = GameplayTagQueryToTable(limit.DeliveryPointTagQuery)
  data.LimitCount = limit.LimitCount

  return data
end

---Convert FMTProductionConfig to JSON serializable table
---@param config FMTProductionConfig
local function ProductionConfigToTable(config)
  local data = {}

  data.InputCargos = {}
  config.InputCargos:ForEach(function(key, value)
    data.InputCargos[key:get():ToString()] = value:get()
  end)

  data.InputCargoTypes = {}
  config.InputCargoTypes:ForEach(function(key, value)
    data.InputCargoTypes[key:get()] = value:get()
  end)

  data.InputCargoGameplayTagQuery = GameplayTagQueryToTable(config.InputCargoGameplayTagQuery)
  data.OutputCargos = {}
  config.OutputCargos:ForEach(function(key, value)
    data.OutputCargos[key:get():ToString()] = value:get()
  end)

  data.OutputCargoTypes = {}
  config.OutputCargoTypes:ForEach(function(key, value)
    data.OutputCargoTypes[key:get()] = value:get()
  end)

  data.OutputCargoRowGameplayTagQuery = GameplayTagQueryToTable(config.OutputCargoRowGameplayTagQuery)
  data.bStoreInputCargo = config.bStoreInputCargo
  data.ProductionTimeSeconds = config.ProductionTimeSeconds
  data.ProductionSpeedMultiplier = config.ProductionSpeedMultiplier
  data.LocalFoodSupply = config.LocalFoodSupply
  data.bHidden = config.bHidden

  return data
end

---@param status FMTProductionStatus
local function ProductionStatusToTable(status)
  return {
    Progress = status.Progress,
    ProductionSpeedMultiplier = status.ProductionSpeedMultiplier,
    ProductionFlags = status.ProductionFlags,
  }
end

---Convert FMTDeliveryPassiveSupply to JSON serializable table
---@param supply FMTDeliveryPassiveSupply
local function DeliveryPassiveSuplyToTable(supply)
  local data = {}

  data.CargoType = supply.CargoType
  data.CargoKey = supply.CargoKey:ToString()
  data.MinNumCargoPerDelivery = supply.MinNumCargoPerDelivery
  data.MaxNumCargoPerDelivery = supply.MaxNumCargoPerDelivery
  data.MaxDeliveries = supply.MaxDeliveries
  data.Priority = supply.Priority

  return data
end

---Convert FMTDeliveryDemand to JSON serializable table
---@param demand FMTDeliveryDemandConfig
local function DeliveryDemandToTable(demand)
  local data = {}

  data.CargoType = demand.CargoType
  data.CargoKey = demand.CargoKey:ToString()
  data.CargoGameplayTagQuery = GameplayTagQueryToTable(demand.CargoGameplayTagQuery)
  data.PaymentMultiplier = demand.PaymentMultiplier
  data.MaxStorage = demand.MaxStorage

  return data
end

---Convert FMTStorageConfig to JSON serializable table
---@param storage FMTDeliveryStorageConfig
local function StorageConfigToTable(storage)
  local data = {}

  data.CargoType = storage.CargoType
  data.CargoKey = storage.CargoKey:ToString()
  data.MaxStorage = storage.MaxStorage

  return data
end

---Convert FMTDelivery to JSON serializable table
---@param delivery FMTDelivery
local function DeliveryToTable(delivery)
  local data = {}

  data.ID = delivery.ID
  data.CargoType = delivery.CargoType
  data.CargoKey = delivery.CargoKey:ToString()
  data.NumCargos = delivery.NumCargos
  data.ColorIndex = delivery.ColorIndex
  data.Weight = delivery.Weight
  data.SenderPoint = GuidToString(delivery.SenderPoint.DeliveryPointGuid)
  data.ReceiverPoint = GuidToString(delivery.ReceiverPoint.DeliveryPointGuid)
  data.RegisteredTimeSeconds = delivery.RegisteredTimeSeconds
  data.PaymentMultiplierByDemand = delivery.PaymentMultiplierByDemand
  data.PaymentMultiplierBySupply = delivery.PaymentMultiplierBySupply
  data.PaymentMultiplierByBalanceConfig = delivery.PaymentMultiplierByBalanceConfig
  -- data.Server_Cargos = delivery.Server_Cargos
  data.DeliveryFlags = delivery.DeliveryFlags
  data.TimerSeconds = delivery.TimerSeconds
  data.PathDistance = delivery.PathDistance
  data.PathClimbHeight = delivery.PathClimbHeight
  data.PathSpeedKPH = delivery.PathSpeedKPH

  return data
end

---Convert UMTPassengerComponent to table
---@param passenger UMTPassengerComponent
local function PassengerToTable(passenger)
  local data = {}

  data.Net_PassengerType = passenger.Net_PassengerType --EMTPassengerType
  --data.Net_BusPassengerParams = passenger.Net_BusPassengerParams --FMTBusPassengerParams
  data.Net_StartLocation = VectorToTable(passenger.Net_StartLocation) --FVector
  data.Net_DestinationLocation = VectorToTable(passenger.Net_DestinationLocation) --FVector
  data.Net_Distance = passenger.Net_Distance --float
  data.Net_Payment = passenger.Net_Payment --int64
  data.Net_PaymentPer100m = passenger.Net_PaymentPer100m --int64
  data.Net_PassengerFlags = passenger.Net_PassengerFlags --int32
  data.Net_bArrived = passenger.Net_bArrived --boolean
  --data.Net_GroupCharacters = passenger.Net_GroupCharacters --TArray<AMTCharacter>
  --data.InteractionMeshComponent = passenger.InteractionMeshComponent --UMTInteractionMeshComponent
  --data.InteractionComponent = passenger.InteractionComponent --UMTInteractableComponent
  --data.DestinationActor = passenger.DestinationActor --AMTInteractionMeshActor
  --data.PassengerMarker = passenger.PassengerMarker --AMTARMarker
  --data.DialogueComponent = passenger.DialogueComponent --UMTDialogueComponent
  --data.DialogueInteractionComponent = passenger.DialogueInteractionComponent --UMTInteractableComponent
  --data.Net_ReservedPlayerState = passenger.Net_ReservedPlayerState --AMotorTownPlayerState
  data.Net_TimeLimitToDestinationFromStart = passenger.Net_TimeLimitToDestinationFromStart --float
  data.Net_TimeLimitToDestination = passenger.Net_TimeLimitToDestination --float
  data.Net_TimeLimitPoint = passenger.Net_TimeLimitPoint --int32
  data.Net_LCComfortSatisfaction = passenger.Net_LCComfortSatisfaction --int32

  return data
end

local function TowRequestToTable(towRequest)
  local data = {}

  --data.DestinationActor = towRequest.DestinationActor --AMTInteractionMeshActor
  --data.Marker = towRequest.Marker --AMTARMarker
  data.Net_StartLocation = VectorToTable(towRequest.Net_StartLocation) --FVector
  data.Net_DestinationAbsoluteLocation = VectorToTable(towRequest.Net_DestinationAbsoluteLocation) --FVector
  data.Net_Payment = towRequest.Net_Payment --int64
  data.Net_bArrived = towRequest.Net_bArrived --boolean
  data.Net_TowRequestFlags = towRequest.Net_TowRequestFlags --int32
  --data.Net_LastWreckerPC = towRequest.Net_LastWreckerPC --AMotorTownPlayerController
  --data.Net_PoliceTowingVehicleDriverCharacterGuid = towRequest.Net_PoliceTowingVehicleDriverCharacterGuid --FGuid
  -- data.LastWrecker = towRequest.LastWrecker --AMTVehicle

  return data
end

---Convert FMTInventoryEntry to JSON serializable table
---@param entry FMTInventoryEntry
local function InventoryEntryToTable(entry)
  return {
    Amount = entry.Amount,
    CargoKey = entry.CargoKey:ToString(),
  }
end

---Convert DeliveryPoint to JSON serializable table
---@param point AMTDeliveryPoint
---@param fieldSet table<string, boolean>? Optional set of requested fields (nil = all)
local function DeliveryPointToTable(point, fieldSet)
  if not point:IsValid() then
    return json.null
  end

  local want = function(k) return not fieldSet or fieldSet[k] end
  local data = {}

  data.DeliveryPointGuid = GuidToString(point.DeliveryPointGuid)
  if want("MissionPointName") then data.MissionPointName = point.MissionPointName:ToString() end
  if want("DeliveryPointName") then data.DeliveryPointName = NameAndNumberToTable(point.DeliveryPointName) end

  if want("PointName") then
    data.PointName = {}
    data.PointName.Texts = {} ---@type string[]
    point.PointName.Texts:ForEach(function(index, element)
      table.insert(data.PointName.Texts, element:get():ToString())
    end)
  end

  if want("PaymentMultiplier") then data.PaymentMultiplier = point.PaymentMultiplier end
  if want("BasePayment") then data.BasePayment = point.BasePayment end
  if want("MaxDeliveries") then data.MaxDeliveries = point.MaxDeliveries end
  if want("MaxPassiveDeliveries") then data.MaxPassiveDeliveries = point.MaxPassiveDeliveries end
  if want("MaxDeliveryDistance") then data.MaxDeliveryDistance = point.MaxDeliveryDistance end
  if want("MaxDeliveryReceiveDistance") then data.MaxDeliveryReceiveDistance = point.MaxDeliveryReceiveDistance end
  if want("MissionPointType") then data.MissionPointType = point.MissionPointType end
  if want("GameplayTags") then data.GameplayTags = GameplayTagContainerToString(point.GameplayTags) end

  if want("DestinationTypes") then data.DestinationTypes = {} end
  if want("DestinationExcludeTypes") then data.DestinationExcludeTypes = {} end

  if want("DestinationCargoLimits") then
    data.DestinationCargoLimits = {}
    point.DestinationCargoLimits:ForEach(function(index, element)
      table.insert(data.DestinationCargoLimits, DeliveryPointLimitToTable(element:get()))
    end)
  end

  if want("bUseAsDestinationInteraction") then data.bUseAsDestinationInteraction = point.bUseAsDestinationInteraction end

  if want("ProductionConfigs") then
    data.ProductionConfigs = {}
    point.ProductionConfigs:ForEach(function(index, element)
      table.insert(data.ProductionConfigs, ProductionConfigToTable(element:get()))
    end)
  end

  if want("Net_ProductionStatuses") then
    data.Net_ProductionStatuses = {}
    if point.Net_ProductionStatuses:IsValid() then
      point.Net_ProductionStatuses:ForEach(function(index, element)
        table.insert(data.Net_ProductionStatuses, ProductionStatusToTable(element:get()))
      end)
    end
  end

  if want("PassiveSupplies") then
    data.PassiveSupplies = {}
    point.PassiveSupplies:ForEach(function(index, element)
      table.insert(data.PassiveSupplies, DeliveryPassiveSuplyToTable(element:get()))
    end)
  end

  if want("DemandConfigs") then
    data.DemandConfigs = {}
    point.DemandConfigs:ForEach(function(index, element)
      table.insert(data.DemandConfigs, DeliveryDemandToTable(element:get()))
    end)
  end

  if want("Supplies") then
    data.Supplies = {}
    point.Supplies:ForEach(function(key, value)
      data.Supplies[key:get()] = value:get()
    end)
  end

  if want("Demands") then
    data.Demands = {}
    point.Demands:ForEach(function(key, value)
      data.Demands[key:get()] = value:get()
    end)
  end

  if want("DemandPriority") then data.DemandPriority = point.DemandPriority end

  if want("StorageConfigs") then
    data.StorageConfigs = {}
    point.StorageConfigs:ForEach(function(index, element)
      table.insert(data.StorageConfigs, StorageConfigToTable(element:get()))
    end)
  end

  if want("MaxStorage") then data.MaxStorage = point.MaxStorage end
  if want("bConsumeContainer") then data.bConsumeContainer = point.bConsumeContainer end

  if want("InputInventoryShare") then
    data.InputInventoryShare = {}
    point.InputInventoryShare:ForEach(function(index, element)
      table.insert(data.InputInventoryShare, GuidToString(element:get().DeliveryPointGuid))
    end)
  end

  if want("InputInventoryShareTarget") then
    data.InputInventoryShareTarget = {}
    point.InputInventoryShareTarget:ForEach(function(index, element)
      table.insert(data.InputInventoryShareTarget, GuidToString(element:get().DeliveryPointGuid))
    end)
  end

  if want("bIsSender") then data.bIsSender = point.bIsSender end
  if want("bIsReceiver") then data.bIsReceiver = point.bIsReceiver end
  if want("bRemoveUnusedInputCargo") then data.bRemoveUnusedInputCargo = point.bRemoveUnusedInputCargo end
  if want("bShowStorage") then data.bShowStorage = point.bShowStorage end
  if want("bLoadCargoBySpawnAtPoint") then data.bLoadCargoBySpawnAtPoint = point.bLoadCargoBySpawnAtPoint end

  if want("Net_Deliveries") then
    data.Net_Deliveries = {}
    if point.Net_Deliveries and point.Net_Deliveries:IsValid() then
      point.Net_Deliveries:ForEach(function(index, element)
        table.insert(data.Net_Deliveries, DeliveryToTable(element:get()))
      end)
    end
  end

  if want("Net_InputInventory") then
    data.Net_InputInventory = {}
    data.Net_InputInventory.Entries = {}
    point.Net_InputInventory.Entries:ForEach(function(index, element)
      table.insert(data.Net_InputInventory.Entries, InventoryEntryToTable(element:get()))
    end)
  end

  if want("Net_OutputInventory") then
    data.Net_OutputInventory = {}
    data.Net_OutputInventory.Entries = {}
    point.Net_OutputInventory.Entries:ForEach(function(index, element)
      table.insert(data.Net_OutputInventory.Entries, InventoryEntryToTable(element:get()))
    end)
  end

  if want("Net_RuntimeFlags") then data.Net_RuntimeFlags = point.Net_RuntimeFlags end
  if want("Net_ProductionBonusByProduction") then data.Net_ProductionBonusByProduction = point.Net_ProductionBonusByProduction end
  if want("Net_ProductionBonusByPopulation") then data.Net_ProductionBonusByPopulation = point.Net_ProductionBonusByPopulation end
  if want("Net_ProductionLocalFoodSupply") then data.Net_ProductionLocalFoodSupply = point.Net_ProductionLocalFoodSupply end

  return data
end

---Convert FMTCargoRepLocalMovement to JSON serializable table
---@param movement FMTCargoRepLocalMovement
local function CargoMovementToTable(movement)
  return {
    Location = VectorToTable(movement.Location),
    Quat = QuatToTable(movement.Quat),
    bIsValid = movement.bIsValid
  }
end

local function ContractToTable(contract)
  local data = {}
  data.Item = contract.Item:ToString()
  data.Amount = contract.Amount
  data.Cost = RewardToTable(contract.Cost)
  data.CompletionPayment = RewardToTable(contract.CompletionPayment)
  return data
end


---Convert AMTCargo to JSON serializable table
---@param cargo AMTCargo
local function CargoToTable(cargo)
  local data = {}

  data.bCanPickup = cargo.bCanPickup
  data.bCanAutoload = cargo.bCanAutoload
  data.Net_bIsAttachedDummy = cargo.Net_bIsAttachedDummy
  -- data.Mesh = cargo.Mesh
  -- data.CollisionResponse_NoSimulate = cargo.CollisionResponse_NoSimulate
  -- data.CollisionResponse_NoSimulateAttached = cargo.CollisionResponse_NoSimulateAttached
  -- data.DumpParticle = cargo.DumpParticle
  -- data.DumpSound = cargo.DumpSound
  data.EmptyContainerMass = cargo.EmptyContainerMass
  -- data.PickupSound = cargo.PickupSound
  -- data.HitSound = cargo.HitSound
  -- data.InteractableComponent = cargo.InteractableComponent
  -- data.Net_DroppedCargoSpace = cargo.Net_DroppedCargoSpace
  --data.Net_MovementOwnerPC = GetPlayerUniqueId(cargo.Net_MovementOwnerPC)
  --data.Server_ManualLoadingPaidPC = GetPlayerUniqueId(cargo.Server_ManualLoadingPaidPC)
  --data.Server_LastMovementOwnerPC = GetPlayerUniqueId(cargo.Server_LastMovementOwnerPC)

  data.Server_TempMovementOwnerPCs = {}
  --cargo.Server_TempMovementOwnerPCs:ForEach(function(key, value)
  --  data.Server_TempMovementOwnerPCs[GetPlayerUniqueId(key:get())] = value:get()
  --end)

  -- data.DestinationInteractionActor = cargo.DestinationInteractionActor
  data.Net_CargoKey = cargo.Net_CargoKey:ToString()
  data.Net_ColorIndex = cargo.Net_ColorIndex
  data.Net_Weight = EffectiveCargoWeight(cargo)
  data.Net_Damage = cargo.Net_Damage
  data.Net_CargoActorFlags = cargo.Net_CargoActorFlags
  -- data.Net_SenderActor = cargo.Net_SenderActor
  -- data.Net_DestinationActor = cargo.Net_DestinationActor
  data.Net_DeliveryId = cargo.Net_DeliveryId
  data.Net_bEnableSimulation = cargo.Net_bEnableSimulation
  data.Net_EnableCollision = cargo.Net_EnableCollision
  data.Net_DestinationLocation = VectorToTable(cargo.Net_DestinationLocation)
  data.Net_SenderAbsoluteLocation = VectorToTable(cargo.Net_SenderAbsoluteLocation)
  data.Net_SingleCargoPayment = RewardToTable(cargo.Net_SingleCargoPayment)
  data.Net_Payment = RewardToTable(cargo.Net_Payment)
  data.Net_SavedLifeTimeSeconds = cargo.Net_SavedLifeTimeSeconds
  data.Net_TimeLeftSeconds = cargo.Net_TimeLeftSeconds
  -- data.Net_CarrierComponent = cargo.Net_CarrierComponent
  -- data.Server_LastValidCarrierComponent = cargo.Server_LastValidCarrierComponent
  data.Net_LocalRepMovement = CargoMovementToTable(cargo.Net_LocalRepMovement)
  data.Net_bIsEmptyContainer = cargo.Net_bIsEmptyContainer
  data.Net_OwnerName = cargo.Net_OwnerName:ToString()
  -- data.Net_LastValidCarrierVehicle = cargo.Net_LastValidCarrierVehicle
  --data.DroppedMarker = VectorToTable(cargo.DroppedMarker:K2_GetActorLocation())
  --data.Marker = VectorToTable(cargo.Marker:K2_GetActorLocation())
  -- data.Net_Strap = cargo.Net_Strap
  data.Net_PickupTimeSeconds = cargo.Net_PickupTimeSeconds

  return data
end

---@param cargo AMTCargo
local function CargoToTableSummary(cargo)
  local data = {}

  data.EmptyContainerMass = cargo.EmptyContainerMass
  data.Net_CargoKey = cargo.Net_CargoKey:ToString()
  data.Net_Weight = EffectiveCargoWeight(cargo)
  data.Net_Damage = cargo.Net_Damage
  data.Net_CargoActorFlags = cargo.Net_CargoActorFlags
  data.Net_DeliveryId = cargo.Net_DeliveryId
  data.Net_DestinationLocation = VectorToTable(cargo.Net_DestinationLocation)
  data.Net_SenderAbsoluteLocation = VectorToTable(cargo.Net_SenderAbsoluteLocation)
  data.Net_Payment = RewardToTable(cargo.Net_Payment)
  data.Net_SavedLifeTimeSeconds = cargo.Net_SavedLifeTimeSeconds
  data.Net_TimeLeftSeconds = cargo.Net_TimeLeftSeconds
  data.Net_bIsEmptyContainer = cargo.Net_bIsEmptyContainer
  data.Net_PickupTimeSeconds = cargo.Net_PickupTimeSeconds

  return data
end

---Get delivery points
---@param guid string? Filter by delivery guid
---@param fields string[]? Filter by fields
---@param limit number? Limit the number of results
local function GetDeliveryPoints(guid, fields, limit)
  local deliverySystem = GetDeliverySystem()
  local arr = {} ---@type table[]
  local fieldSet = nil
  if fields then
    fieldSet = {}
    for j = 1, #fields, 1 do
      fieldSet[fields[j]] = true
    end
  end

  if deliverySystem:IsValid() then
    for i = 1, #deliverySystem.DeliveryPoints, 1 do
      local deliveryPoint = deliverySystem.DeliveryPoints[i]
      if deliveryPoint:IsValid() then
        -- Filter by guid
        if guid and guid:upper() ~= GuidToString(deliveryPoint.DeliveryPointGuid) then
          goto continue
        end

        local point = DeliveryPointToTable(deliverySystem.DeliveryPoints[i], fieldSet)
        local filtered = {}

        if fields then
          for j = 1, #fields, 1 do
            if point[fields[j]] == nil then
              error("Field " .. fields[j] .. " does not exist")
            end

            filtered[fields[j]] = point[fields[j]]
          end
          -- Always returns the delivery point guid
          filtered.DeliveryPointGuid = point.DeliveryPointGuid

          table.insert(arr, filtered)
        else
          table.insert(arr, point)
        end

        -- Limit result if set
        if limit and #arr >= limit then
          return arr
        end

        ::continue::
      end
    end
  end
  return arr
end

-- Register event hooks

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerAcceptDelivery",
  function(PC, DeliveryId)
    ---@cast PC APlayerController
    -- Emit on the C++ EventManager stream. The deprecated
    -- webhook.RegisterEventHook path is gated by MOD_WEBHOOK_ENABLE_EVENTS and
    -- its Lua dispatch loop was removed, so accepts never reached the backend
    -- (queued into a table nothing drains). EnqueueWebhookEvent is the same
    -- path ServerCargoArrived uses.
    local playerController = PC:get()
    if not playerController:IsValid() then
      return
    end

    local deliveryId = DeliveryId:get()
    local data = {
      PlayerId = GetPlayerUniqueId(playerController),
      DeliveryId = deliveryId,
    }

    -- RegisterHook is a pre-hook, so the accepted delivery should still be in
    -- the delivery system's Deliveries array here. Look it up defensively and
    -- add its route context, but keep the original two-field payload if the
    -- lookup or any field read fails: a webhook callback must never throw, and
    -- a miss is normal (the delivery may already be gone), so no log spam.
    local ok, route = pcall(function()
      local ds = GetDeliverySystem()
      if not ds:IsValid() then
        return nil
      end
      for i = 1, #ds.Deliveries do
        local delivery = ds.Deliveries[i]
        if delivery and delivery.ID == deliveryId then
          return {
            CargoKey = delivery.CargoKey:ToString(),
            SenderPoint = GuidToString(delivery.SenderPoint.DeliveryPointGuid),
            ReceiverPoint = GuidToString(delivery.ReceiverPoint.DeliveryPointGuid),
          }
        end
      end
      return nil
    end)
    -- Merge only a complete set of string fields; a partial/failed extraction
    -- leaves the original two-field payload untouched.
    if ok and route and type(route.CargoKey) == "string"
        and type(route.SenderPoint) == "string"
        and type(route.ReceiverPoint) == "string" then
      data.CargoKey = route.CargoKey
      data.SenderPoint = route.SenderPoint
      data.ReceiverPoint = route.ReceiverPoint
    end

    EnqueueWebhookEvent("ServerAcceptDelivery", data)
  end
)

webhook.RegisterEventHook2(
  "ServerCargoArrived",
  function (self, Cargos)
    local cargos = Cargos:get()
    if not cargos:IsValid() then
      return
    end

    local characterGuid = nil --GetPlayerGuid(PC)
    local data = {}
    cargos:ForEach(function(key, value)
      local cargo = value:get()
      if cargo ~= nil and cargo:IsValid() then
        table.insert(data, CargoToTableSummary(cargo))
        if characterGuid == nil and cargo.Server_LastMovementOwnerPC:IsValid() then
          characterGuid = GetPlayerGuid(cargo.Server_LastMovementOwnerPC)
        end
      end
    end)

    webhook.CreateEventWebhook("ServerCargoArrived", {
      CharacterGuid = characterGuid,
      Cargos = data
    })
  end
)

-- ServerLoadCargo: DISABLED — hook registers but callback never fires (neither
-- pre-hook nor post-hook).  The C++ post-hook on production also silently drops
-- all events (null cargo / data extraction failure).  Needs investigation — the
-- Unreal function may not be called in the current game version, or UE4SS hook
-- dispatch is broken for this specific UFunction.
-- RegisterHook(
--   "/Script/MotorTown.MotorTownPlayerController:ServerLoadCargo",
--   function() end,
--   function(PC, cargoParam, cargoSpaceParam, bRepositionParam)
--     LogOutput("INFO", "ServerLoadCargo POST-hook CALLBACK INVOKED")
--
--     local playerController = PC:get()
--     if not playerController or not playerController:IsValid() then
--       LogOutput("WARN", "ServerLoadCargo: playerController invalid")
--       return
--     end
--
--     local cargo = cargoParam:get()
--     if cargo == nil or not cargo:IsValid() then
--       LogOutput("WARN", "ServerLoadCargo: cargo invalid, cargoParam type=%s", type(cargoParam))
--       return
--     end
--
--     local characterGuid = GetPlayerGuid(playerController)
--     local playerId = GetPlayerUniqueId(playerController)
--     local cargoKey = cargo.Net_CargoKey:ToString()
--
--     LogOutput("INFO", "ServerLoadCargo: player=%s cargo=%s guid=%s", playerId, cargoKey, characterGuid)
--
--     EnqueueWebhookEvent("ServerLoadCargo", {
--       PlayerId = playerId,
--       CharacterGuid = characterGuid,
--       Cargo = CargoToTableSummary(cargo),
--     })
--   end
-- )

webhook.RegisterEventHook(
  "ServerCargoDumped",
  function (PC, cargo)
    ---@cast PC APlayerController
    local playerId = GetPlayerUniqueId(PC)
    return {
      PlayerId = playerId,
      Cargo = CargoToTableSummary(cargo)
    }
  end
)

webhook.RegisterEventHook(
  "ServerSignContract",
  function (PC, contract, companyGuid)
    ---@cast PC AMotorTownPlayerController
    local characterGuid = GetPlayerGuid(PC)
    if not PC.Companies:IsValid() then
      return
    end

    local contractGuid = nil

    PC.Companies:ForEach(function(key, value)
      local company = value:get()
      if company ~= nil and company:IsValid() and company.ContractsInProgress:IsValid() then
        company.ContractsInProgress:ForEach(function(key, value)
          local cip = value:get()
          if cip ~= nil and cip:IsValid() and cip.Contract:IsValid() then
            contractGuid = GuidToString(cip.Guid)
          end
        end)
      end
    end)

    return {
      CharacterGuid = characterGuid,
      Contract = ContractToTable(contract),
      contractGuid = contractGuid,
    }
  end
)

webhook.RegisterEventHook(
  "ServerContractCargoDelivered",
  function (PC, contractGuid)
    ---@cast PC AMotorTownPlayerController
    local characterGuid = GetPlayerGuid(PC)
    --local contract = nil
    --local finishedAmount = 0

    --if not PC.Companies:IsValid() then
    --  return
    --end

    --PC.Companies:ForEach(function(key, value)
    --  local company = value:get()
    --  if company ~= nil and company:IsValid() and company.ContractsInProgress:IsValid() then
    --    company.ContractsInProgress:ForEach(function(key, value)
    --      local cip = value:get()
    --      if cip ~= nil and cip:IsValid() and cip.Guid:IsValid() and GuidToString(cip.Guid) == GuidToString(contractGuid) and cip.Contract:IsValid() then
    --        contract = ContractToTable(cip.Contract)
    --        finishedAmount = cip.FinishedAmount
    --      end
    --    end)
    --  end
    --end)
    --if contract == nil then
    --  return {}
    --end

    return {
      CharacterGuid = characterGuid,
      ContractGuid = GuidToString(contractGuid),
      --Contract = contract,
      --FinishedAmount = finishedAmount,
    }
  end
)

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerAcceptPassenger",
  function(PC, Vehicle, PassengerCharacter)
    local playerController = PC:get()
    if not playerController:IsValid() then return end

    local vehicle = Vehicle:get()
    local passengerChar = PassengerCharacter:get()

    local vehicleId = nil
    if vehicle ~= nil and vehicle:IsValid() then
      vehicleId = vehicle.Net_VehicleId
    end

    local passengerCharGuid = nil
    if passengerChar ~= nil and passengerChar:IsValid() and passengerChar.Net_MTPlayerState:IsValid() then
      passengerCharGuid = GuidToString(passengerChar.Net_MTPlayerState.CharacterGuid)
    end

    local passengerData = nil
    if passengerChar ~= nil and passengerChar:IsValid() then
      local passengerComp = passengerChar.Passenger
      if passengerComp ~= nil and passengerComp:IsValid() then
        passengerData = PassengerToTable(passengerComp)
      end
    end

    EnqueueWebhookEvent("ServerAcceptPassenger", {
      PlayerId = GetPlayerUniqueId(playerController),
      CharacterGuid = GetPlayerGuid(playerController),
      VehicleId = vehicleId,
      PassengerCharacterGuid = passengerCharGuid,
      Passenger = passengerData,
    })
  end
)

webhook.RegisterEventHook(
  "ServerPassengerArrived",
  function (PC, passenger)
    ---@cast PC AMotorTownPlayerController
    local characterGuid = GetPlayerGuid(PC)
    local data = PassengerToTable(passenger)
    return {
      CharacterGuid = characterGuid,
      Passenger = data
    }
  end
)

webhook.RegisterEventHook(
  "ServerTowRequestArrived",
  function (PC, towRequest)
    ---@cast PC AMotorTownPlayerController
    local characterGuid = GetPlayerGuid(PC)
    local data = TowRequestToTable(towRequest)
    return {
      CharacterGuid = characterGuid,
      TowRequest = data
    }
  end
)

-- HTTP request handlers

---Handle GetDeliveryPoints request
---@type RequestPathHandler
local function HandleGetDeliveryPoints(session)
  local guid = session.pathComponents[3]
  local limit = nil ---@type number?

  if session.queryComponents.limit then
    limit = tonumber(session.queryComponents.limit)
  end

  local rawFilters = session.queryComponents.filters
  local filters = SplitString(rawFilters, ",")

  local data = GetDeliveryPoints(guid, filters, limit)
  if guid and #data == 0 then
    return { message = string.format("Delivery point %s not found", guid) }, nil, 404
  end
  return {
    data = data
  }
end

local function HandleGetPlayerContracts(session)
  local characterGuid = session.pathComponents[2]

  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() or not PC.Companies:IsValid() then
    return
  end

  local data = {}
  PC.Companies:ForEach(function(key, value)
    local company = value:get()
    if company ~= nil and company:IsValid() and company.ContractsInProgress:IsValid() then
      company.ContractsInProgress:ForEach(function(key, value)
        local cip = value:get()
        if cip ~= nil and cip:IsValid() and cip.Contract:IsValid() then
          table.insert(data, {
            contractGuid = GuidToString(cip.Guid),
            contract = ContractToTable(cip.Contract),
          })
        end
      end)
    end
  end)

  return {
    data = data
  }
end

---Despawn the cargo a player is currently holding
---@param PC AMotorTownPlayerController
---@return string? cargoKey The cargo key that was despawned, or nil if no cargo
local function DespawnPlayerCargo(PC)
  local pawn = PC:K2_GetPawn()
  if not pawn:IsValid() then
    return nil
  end

  local characterClass = StaticFindObject("/Script/MotorTown.MTCharacter")
  ---@cast characterClass UClass
  if not pawn:IsA(characterClass) then
    return nil
  end

  ---@cast pawn AMTCharacter
  local cargo = pawn.Net_Cargo
  if not cargo:IsValid() then
    return nil
  end

  local cargoKey = cargo.Net_CargoKey:ToString()
  if cargo:IsValid() then
    PC:ServerDespawnCargo(cargo)
  end
  return cargoKey
end

---Handle despawning a player's currently held cargo
---@type RequestPathHandler
local function HandleDespawnPlayerCargo(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local cargoKey = DespawnPlayerCargo(PC)
  if cargoKey then
    return { despawned = cargoKey }, nil, 200
  else
    return { error = "Player is not holding any cargo" }, nil, 404
  end
end

---Get the vehicle chain (vehicle + trailers) starting from the given vehicle
---@param vehicle AMTVehicle
---@return AMTVehicle[]
local function GetVehicleChain(vehicle)
  local chain = {}
  local curr = vehicle ---@type AMTVehicle?
  local seen = {} ---@type table<number, boolean>

  while curr ~= nil and curr:IsValid() and not curr:IsActorBeingDestroyed() do
    if seen[curr.Net_VehicleId] then break end
    seen[curr.Net_VehicleId] = true
    table.insert(chain, curr)

    local next = nil ---@type AMTVehicle?
    if curr.Net_Hooks:IsValid() then
      curr.Net_Hooks:ForEach(function(i, val)
        local hook = val:get()
        if hook:IsValid() and hook.Trailer:IsValid() and not hook.Trailer:IsActorBeingDestroyed() then
          next = hook.Trailer
        end
      end)
    end
    curr = next
  end

  return chain
end

---Get cargos loaded on a player's last vehicle (and trailers)
---Iterates CargoSpaces[i].Net_Cargos on each vehicle in the chain
---@type RequestPathHandler
local function HandleGetVehicleCargos(session)
  local characterGuid = session.pathComponents[2]

  local result = nil
  local errMsg = nil
  local errCode = 400
  local ok = true
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then errMsg = "Invalid player controller"; return end

  if not PC.LastVehicle or not PC.LastVehicle:IsValid() then
    errMsg = "Player has no LastVehicle"; errCode = 404; return
  end

  local chain = GetVehicleChain(PC.LastVehicle)
  local resultData = {}

  for _, vehicle in ipairs(chain) do
    local vehicleData = {
      vehicleId = vehicle.Net_VehicleId,
      fullName = vehicle:GetFullName(),
      cargoSpaces = {},
    }

    if vehicle.CargoSpaces:IsValid() then
      for i = 1, #vehicle.CargoSpaces do
        local space = vehicle.CargoSpaces[i]
        local spaceData = {
          index = i,
          isValid = space:IsValid(),
          cargos = {},
          droppedCargos = {},
        }

        if space:IsValid() then
          spaceData.cargoSpaceType = space.CargoSpaceType
          spaceData.bCanLoadCargo = space.bCanLoadCargo

          if space.Net_Cargos:IsValid() then
            spaceData.netCargosLen = #space.Net_Cargos
            space.Net_Cargos:ForEach(function(index, element)
              local cargo = element:get()
              if cargo ~= nil and cargo:IsValid() then
                table.insert(spaceData.cargos, CargoToTableSummary(cargo))
              end
            end)
          else
            spaceData.netCargosLen = -1
          end

          if space.Net_DroppedCargos:IsValid() then
            spaceData.netDroppedCargosLen = #space.Net_DroppedCargos
            space.Net_DroppedCargos:ForEach(function(index, element)
              local cargo = element:get()
              if cargo ~= nil and cargo:IsValid() then
                table.insert(spaceData.droppedCargos, CargoToTableSummary(cargo))
              end
            end)
          else
            spaceData.netDroppedCargosLen = -1
          end
        end

        table.insert(vehicleData.cargoSpaces, spaceData)
      end
    end

    table.insert(resultData, vehicleData)
  end
  result = resultData

  if not ok then return { error = "Game thread timeout" }, nil, 503 end
  if errMsg then return { error = errMsg }, nil, errCode end
  return { data = result }, nil, 200
end


---Clear all cargo from a player's last vehicle (and trailer chain)
---@param PC AMotorTownPlayerController
---@return number count Number of cargo spaces cleared
local function ClearVehicleCargos(PC)
  if not PC.LastVehicle or not PC.LastVehicle:IsValid() then
    return 0
  end

  local chain = GetVehicleChain(PC.LastVehicle)
  local spacesToClear = {}

  for _, vehicle in ipairs(chain) do
    if vehicle.CargoSpaces:IsValid() then
      for i = 1, #vehicle.CargoSpaces do
        local space = vehicle.CargoSpaces[i]
        if space:IsValid() and space.Net_Cargos:IsValid() and #space.Net_Cargos > 0 then
          table.insert(spacesToClear, space)
        end
      end
    end
  end

  if #spacesToClear > 0 then
    for _, space in ipairs(spacesToClear) do
      if space:IsValid() then
        PC:ServerRemoveAllCargo(space)
      end
    end
  end

  return #spacesToClear
end

---Handle clearing all cargo from a player's last vehicle chain
---@type RequestPathHandler
local function HandleClearVehicleCargos(session)
  local characterGuid = session.pathComponents[2]
  local PC = GetPlayerControllerFromGuid(characterGuid)
  if not PC:IsValid() then
    return { error = "Invalid player controller" }, nil, 400
  end

  local count = ClearVehicleCargos(PC)
  return { cleared = count }, nil, 200
end

return {
  HandleGetDeliveryPoints = HandleGetDeliveryPoints,
  HandleGetPlayerContracts = HandleGetPlayerContracts,
  HandleDespawnPlayerCargo = HandleDespawnPlayerCargo,
  HandleGetVehicleCargos = HandleGetVehicleCargos,
  HandleClearVehicleCargos = HandleClearVehicleCargos,
  CargoToTable = CargoToTable
}
