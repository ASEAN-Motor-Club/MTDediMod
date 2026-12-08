local vehicleManager = require("VehicleManager")
local character = require("CharacterManager")
local json = require("JsonParser")

---Convert company role to JSON serializable table
---@param role FMTCompanyPlayerRole
local function CompanyPlayerRoleToTable(role)
  return {
    Name = role.Name:ToString(),
    RoleGuid = GuidToString(role.RoleGuid),
    bIsDefaultRole = role.bIsDefaultRole,
    bIsManager = role.bIsManager,
    bIsOwner = role.bIsOwner
  }
end

---Convert company player to JSON serializable table
---@param player FMTCompanyPlayer
local function CompanyPlayerToTable(player)
  return {
    CharacterId = CharacterIdToTable(player.CharacterId),
    CharacterName = player.CharacterName:ToString(),
    RoleGuid = GuidToString(player.RoleGuid),
  }
end

---Converts company join request to JSON serializable table
---@param request FMTCompanyJoinRequest
local function CompanyJoinRequestToTable(request)
  return {
    CharacterId = CharacterIdToTable(request.CharacterId),
    CharacterName = request.CharacterName:ToString()
  }
end

---Converty company vehicle stat to JSON serializable table
---@param stat FMTCompanyVehicleStat
local function CompanyVehicleStatToTable(stat)
  local data = {}

  data.TotalCost = stat.TotalCost
  data.TotalIncome = stat.TotalIncome
  data.CargoStats = {}
  stat.CargoStats:ForEach(function(index, element)
    local cargo = element:get() ---@type FMTCompanyVehicleCargoStat
    table.insert(data.CargoStats, {
      CargoKey = cargo.CargoKey:ToString(),
      NumCargo = cargo.NumCargo,
      Payments = cargo.Payments,
      Weights = cargo.Weights
    })
  end)

  return data
end

---Convert company vehicle to JSON serializable table
---@param vehicle FMTCompanyVehicle
local function CompanyVehicleToTable(vehicle)
  local data = {}
  data.VehicleId = vehicle.VehicleId
  data.DonatorVehicleId = vehicle.DonatorVehicleId
  data.VehicleKey = vehicle.VehicleKey:ToString()

  data.Setting = {
    RouteGuid = GuidToString(vehicle.Setting.RouteGuid),
    VehicleName = vehicle.Setting.VehicleName:ToString()
  }

  data.RoutePointIndex = vehicle.RoutePointIndex
  data.TotalRunningCost = vehicle.TotalRunningCost
  data.TotalProfitShare = vehicle.TotalProfitShare

  data.DailyStats = {}
  vehicle.DailyStats:ForEach(function(index, element)
    table.insert(data.DailyStats, CompanyVehicleStatToTable(element:get()))
  end)

  data.VehicleState = vehicle.VehicleState
  data.ProblemText = vehicle.ProblemText:ToString()
  data.VehicleFlags = vehicle.VehicleFlags
  data.UserCharacterId = CharacterIdToTable(vehicle.UserCharacterId)
  data.LastUserCharacterId = CharacterIdToTable(vehicle.LastUserCharacterId)
  data.VehicleActor = vehicle.VehicleActor:IsValid() and vehicleManager.VehicleToTable(vehicle.VehicleActor) or json
      .null
  return data
end

---Convert vehicle owner setting to JSON serializable table
---@param setting FMTVehicleOwnerSetting
local function VehicleOwnerSettingToTable(setting)
  local data = {}

  data.bLocked = setting.bLocked
  data.DriveAllowedPlayers = setting.DriveAllowedPlayers

  data.LevelRequirementsToDrive = {}
  setting.LevelRequirementsToDrive:ForEach(function(index, element)
    table.insert(data.LevelRequirementsToDrive, element:get())
  end)

  data.VehicleOwnerProfitShare = setting.VehicleOwnerProfitShare
  return data
end

---Convert player data vehicle to JSON serializable table
---@param vehicleData FMTPlayerDataVehicle
local function PlayerDataVehicleToTable(vehicleData)
  local data = {}

  data.ID = vehicleData.ID
  data.Key = vehicleData.Key:ToString()
  data.VehicleName = vehicleData.VehicleName:ToString()
  data.Condition = vehicleData.Condition
  data.Fuel = vehicleData.Fuel
  data.Customization = vehicleManager.VehicleCustomizationToTable(vehicleData.Customization)
  data.Decal = vehicleManager.VehicleDecalToTable(vehicleData.Decal)
  data.TraveledDistanceKm = vehicleData.TraveledDistanceKm

  data.SeatPosition = {
    ForwardPosition = vehicleData.SeatPosition.ForwardPosition,
    Height = vehicleData.SeatPosition.Height,
    SteeringWheelDistance = vehicleData.SeatPosition.SteeringWheelDistance,
    SteeringWheelHeight = vehicleData.SeatPosition.SteeringWheelHeight
  }

  data.MirrorPositions = { MirrorPositions = {} }
  vehicleData.MirrorPositions.MirrorPositions:ForEach(function(index, element)
    table.insert(data.MirrorPositions.MirrorPositions, vehicleManager.VehicleMirrorPositionToTable(element:get()))
  end)

  data.OwnerSetting = VehicleOwnerSettingToTable(vehicleData.OwnerSetting)

  data.VehicleSettings = {}
  vehicleData.VehicleSettings:ForEach(function(index, element)
    table.insert(data.VehicleSettings, vehicleManager.VehicleSettingToTable(element:get()))
  end)

  data.bIsModded = vehicleData.bIsModded
  data.VehicleTags = {}
  vehicleData.VehicleTags:ForEach(function(index, element)
    table.insert(data.VehicleTags, element:get():ToString())
  end)

  return data
end

---COnvert company own vehicle world data to JSON serializable table
---@param worldData FMTCompanyOwnVehicleWorldData
local function CompanyOwnVehicleWorldDataToTable(worldData)
  local data = {}

  data.VehicleId = worldData.VehicleId
  data.CargoSpaces = {}
  worldData.CargoSpaces:ForEach(function(index, element)
    local space = element:get() ---@type FMTPlayerDataCargoSpace
    table.insert(data.CargoSpaces, {
      CargoSpaceIndex = space.CargoSpaceIndex,
      LoadedItemType = space.LoadedItemType,
      LoadedItemVolume = space.LoadedItemVolume
    })
  end)

  return data
end

---Convert player data vehicle part to table
---@param part FMTPlayerDataVehiclePart
local function PlayerDataVehiclePartToTable(part)
  local data = {}

  data.ID = part.ID
  data.Key = part.Key:ToString()
  data.Slot = part.Slot
  data.InstalledVehicleId = part.InstalledVehicleId
  data.Damage = part.Damage

  data.FloatValues = {}
  part.FloatValues:ForEach(function(index, element)
    table.insert(data.FloatValues, element:get())
  end)

  data.Int64Values = {}
  part.Int64Values:ForEach(function(index, element)
    table.insert(data.Int64Values, element:get())
  end)

  data.StringValues = {}
  part.StringValues:ForEach(function(index, element)
    table.insert(data.StringValues, element:get():ToString())
  end)

  data.VectorValues = {}
  part.VectorValues:ForEach(function(index, element)
    table.insert(data.VectorValues, VectorToTable(element:get()))
  end)

  data.ItemInventory = { Slots = {} }
  part.ItemInventory.Slots:ForEach(function(index, element)
    table.insert(data.ItemInventory.Slots, character.ItemInventorySlotToTable(element:get()))
  end)

  return data
end

---Convert company bus route to table
---@param route FMTCompanyBusRoute
local function CompanyBusRouteToTable(route)
  local data = {}

  data.Guid = GuidToString(route.Guid)
  data.RouteName = route.RouteName:ToString()

  data.Points = {}
  route.Points:ForEach(function(index, element)
    local point = element:get() ---@type FMTCompanyBusRoutePoint
    table.insert(data.Points, {
      PointGuid = GuidToString(point.PointGuid),
      RouteFlags = point.RouteFlags
    })
  end)

  return data
end

---Convert company truck route to table
---@param route FMTCompanyTruckRoute
local function CompanyTruckRouteToTable(route)
  local data = {}
  data.Guid = GuidToString(route.Guid)
  data.RouteName = route.RouteName:ToString()
  data.DeliveryPoints = {}
  route.DeliveryPoints:ForEach(function(index, element)
    local point = element:get() ---@type FMTCompanyTruckRoutePoint
    table.insert(data.DeliveryPoints, {
      PointGuid = GuidToString(point.PointGuid),
      RouteFlags = point.RouteFlags
    })
  end)
  return data
end

---Convert contract to JSON serializable table
---@param contract FMTContract
local function ContractToTable(contract)
  return {
    ContractType = contract.ContractType,
    Contractor = contract.Contractor:ToString(),
    Item = contract.Item:ToString(),
    Amount = contract.Amount,
    DurationSeconds = contract.DurationSeconds,
    Cost = RewardToTable(contract.Cost),
    BonusPaymentRate = contract.BonusPaymentRate,
    CompletionPayment = RewardToTable(contract.CompletionPayment),
  }
end

---Convert contract in progress to JSON serializable table
---@param contract FMTContractInProgress
local function ContractInProgressToTable(contract)
  return {
    Guid = GuidToString(contract.Guid),
    Contract = ContractToTable(contract.Contract),
    TimeLeftSeconds = contract.TimeLeftSeconds,
    FinishedAmount = contract.FinishedAmount,
  }
end

---Convert company to JSON serializable table
---@param company FMTCompany
local function CompanyToTable(company)
  local data = {}

  data.Guid = GuidToString(company.Guid)
  data.bDeactivated = company.bDeactivated
  data.bIsCorporation = company.bIsCorporation
  data.Money = RewardToTable(company.Money)

  data.Settings = {
    Name = company.Settings.Name:ToString(),
    ShortDesc = company.Settings.ShortDesc:ToString()
  }

  data.OwnerCharacterId = CharacterIdToTable(company.OwnerCharacterId)
  data.OwnerCharacterName = company.OwnerCharacterName:ToString()
  data.AddedVehicleSlots = company.AddedVehicleSlots

  data.Roles = {}
  company.Roles:ForEach(function(index, element)
    table.insert(data.Roles, CompanyPlayerRoleToTable(element:get()))
  end)

  data.Players = {}
  company.Players:ForEach(function(index, element)
    table.insert(data.Players, CompanyPlayerToTable(element:get()))
  end)

  data.JoinRequests = {}
  company.JoinRequests:ForEach(function(index, element)
    table.insert(data.JoinRequests, CompanyJoinRequestToTable(element:get()))
  end)

  data.Vehicles = {}
  company.Vehicles:ForEach(function(index, element)
    table.insert(data.Vehicles, CompanyVehicleToTable(element:get()))
  end)

  data.OwnVehicles = {}
  company.OwnVehicles:ForEach(function(index, element)
    table.insert(data.OwnVehicles, PlayerDataVehicleToTable(element:get()))
  end)

  data.OwnVehicleWorldData = {}
  company.OwnVehicleWorldData:ForEach(function(index, element)
    table.insert(data.OwnVehicleWorldData, CompanyOwnVehicleWorldDataToTable(element:get()))
  end)

  data.OwnVehicleParts = {}
  company.OwnVehicleParts:ForEach(function(index, element)
    table.insert(data.OwnVehicleParts, PlayerDataVehiclePartToTable(element:get()))
  end)

  data.BusRoutes = {}
  company.BusRoutes:ForEach(function(index, element)
    table.insert(data.BusRoutes, CompanyBusRouteToTable(element:get()))
  end)

  data.TruckRoutes = {}
  company.TruckRoutes:ForEach(function(index, element)
    table.insert(data.TruckRoutes, CompanyTruckRouteToTable(element:get()))
  end)

  data.MoneyTransactions = {}
  company.MoneyTransactions:ForEach(function(index, element)
    local transact = element:get() ---@type FMTCompanyMoneyTransaction
    table.insert(data.MoneyTransactions, {
      Money = transact.Money,
      TransactionType = transact.TransactionType,
      CharacterId = CharacterIdToTable(transact.CharacterId),
      PlayerName = transact.PlayerName:ToString(),
      VehicleId = transact.VehicleId
    })
  end)

  data.ContractsInProgress = {}
  company.ContractsInProgress:ForEach(function(index, element)
    table.insert(data.ContractsInProgress, ContractInProgressToTable(element:get()))
  end)

  data.OwnerPC = company.OwnerPC:IsValid() and GetPlayerUniqueId(company.OwnerPC) or json.null
  data.PendingRunningCost = company.PendingRunningCost
  data.BusProfitShareToApply = company.BusProfitShareToApply
  data.TruckProfitShareToApply = company.TruckProfitShareToApply
  data.IdleDurationSeconds = company.IdleDurationSeconds

  return data
end

---Get all companies or selected company by given GUID
---@param id string?
---@param filter string[]?
---@param limit integer?
local function GetCompanies(id, filter, limit)
  local data = {}

  local gameState = GetMotorTownGameState()
  if gameState:IsValid() then
    local comp = gameState.Net_CompanySystem
    if comp:IsValid() then
      for i = 1, #comp.Server_Companies, 1 do
        if limit and limit <= #data then
          break
        end

        if id and id:upper() ~= GuidToString(comp.Server_Companies[i].Guid) then
          goto continue
        end

        local company = CompanyToTable(comp.Server_Companies[i])

        if filter then
          for index, value in ipairs(filter) do
            if company[value] == nil then
              error(string.format("Company key %s is invalid", value))
            end

            local filtered = {}
            filtered[value] = company[value]
            filtered.Guid = company.Guid -- always return guid

            table.insert(data, filtered)
          end
        else
          table.insert(data, company)
        end

        :: continue ::
      end
    end
  end
  return data
end

-- Handle HTTP requests

---Handle request to get all or specific company
---@type RequestPathHandler
local function HandleGetCompanies(session)
  local companyGuid = session.pathComponents[2]
  local filters = SplitString(session.queryComponents.filters)
  local limit = tonumber(session.queryComponents.limit)

  local company = GetCompanies(companyGuid, filters, limit)

  if companyGuid and #company == 0 then
    return { message = string.format("Company with %s GUID not found", companyGuid) }, nil, 404
  end

  return { data = company }
end

local function GetSpawnerStatusTable()
  local fn = rawget(_G, "MTCompanySpawnerStatus")
  if type(fn) ~= "function" then
    return { ready = false, error = "MTCompanySpawnerStatus C++ binding not registered" }
  end
  local ok, res = pcall(fn)
  if not ok then
    return { ready = false, error = tostring(res) }
  end
  return res
end

---GET /companies/spawner_status
---@type RequestPathHandler
local function HandleGetSpawnerStatus(session)
  return { data = GetSpawnerStatusTable() }, nil, 200
end

---GET /companies/corporations[?include_non_corp=1]
---@type RequestPathHandler
local function HandleGetCorporations(session)
  local fn = rawget(_G, "MTListCorporations")
  if type(fn) ~= "function" then
    return { message = "MTListCorporations C++ binding not registered" }, nil, 503
  end
  local inc = false
  if session and session.queryComponents then
    local q = session.queryComponents.include_non_corp
    if q == "1" or q == "true" then
      inc = true
    end
  end
  local ok, corps = pcall(fn, inc)
  if not ok then
    return { message = "MTListCorporations failed: " .. tostring(corps) }, nil, 500
  end
  return { data = corps }, nil, 200
end

local function HasRouteGuid(routeGuid)
  return type(routeGuid) == "string"
    and #routeGuid == 32
    and routeGuid ~= "00000000000000000000000000000000"
end

local function BuildPendingSpawnQueue(companyGuid, vehicleIds, includeNonCorp, onlyRouted)
  local listFn = rawget(_G, "MTListCorporations")
  if type(listFn) ~= "function" then
    return nil, "MTListCorporations C++ binding not registered"
  end

  local wantIdSet = nil
  if type(vehicleIds) == "table" and #vehicleIds > 0 then
    wantIdSet = {}
    for _, id in ipairs(vehicleIds) do
      local n = tonumber(id)
      if n then wantIdSet[n] = true end
    end
  end

  local wantGuidUpper = nil
  if type(companyGuid) == "string" and #companyGuid > 0 then
    wantGuidUpper = companyGuid:gsub("-", ""):upper()
  end

  local ok, corps = pcall(listFn, includeNonCorp == true)
  if not ok or type(corps) ~= "table" then
    return nil, "MTListCorporations failed: " .. tostring(corps)
  end

  local queue = {}
  local matchedCompany = false
  for _, c in ipairs(corps) do
    local cGuid = type(c.guid) == "string" and c.guid:upper() or ""
    if (not wantGuidUpper) or (cGuid == wantGuidUpper) then
      matchedCompany = true
      if type(c.vehicles) == "table" then
        for _, v in ipairs(c.vehicles) do
          local vid = tonumber(v.vehicleId)
          local wantsThis = (not wantIdSet) or (vid and wantIdSet[vid])
          local routeOk = (onlyRouted == false) or HasRouteGuid(v.routeGuid)
          if wantsThis and routeOk and (not v.isSpawned) and v.hasOwnData then
            table.insert(queue, {
              guid = c.guid,
              companyName = c.name,
              vehicleId = vid,
              vehicleKey = v.vehicleKey,
              vehicleName = v.vehicleName,
              routeGuid = v.routeGuid,
              vehicleState = v.vehicleState,
            })
          end
        end
      end
    end
  end

  if wantGuidUpper and not matchedCompany then
    return nil, string.format("Company %s not found in active companies", wantGuidUpper)
  end

  return queue, nil
end

local function SpawnCompanyVehicles(opts)
  opts = opts or {}
  local st = GetSpawnerStatusTable()
  if not st.ready then
    return nil, "CompanyVehicleSpawner not ready: " .. tostring(st.error), 503
  end

  local spawnFn = rawget(_G, "MTSpawnCompanyVehicle")
  if type(spawnFn) ~= "function" then
    return nil, "MTSpawnCompanyVehicle C++ binding not registered", 503
  end

  local queue, qErr = BuildPendingSpawnQueue(opts.companyGuid, opts.vehicleIds, opts.includeNonCorp, opts.onlyRouted ~= false)
  if not queue then
    local statusCode = (opts.companyGuid and qErr and qErr:find("not found", 1, true)) and 404 or 500
    return nil, qErr, statusCode
  end

  if #queue == 0 then
    return {
      status = "noop",
      totalQueued = 0,
      message = "No unspawned vehicles with OwnVehicles data matched",
    }, nil, 200
  end

  local baseX = tonumber(opts.x) or tonumber(os.getenv("MOD_AUTO_SPAWN_X")) or -48329.0
  local baseY = tonumber(opts.y) or tonumber(os.getenv("MOD_AUTO_SPAWN_Y")) or 153460.0
  local baseZ = tonumber(opts.z) or tonumber(os.getenv("MOD_AUTO_SPAWN_Z")) or -20850.0
  local yaw = tonumber(opts.yaw) or tonumber(os.getenv("MOD_AUTO_SPAWN_YAW")) or 90.0
  local handover = (opts.handoverToAI ~= false)
  local delayMs = math.max(100, math.floor(tonumber(opts.delayMs) or 500))

  if opts.sync == true then
    local results = {}
    local okCount, errCount = 0, 0
    for i, item in ipairs(queue) do
      local offX = baseX + ((i - 1) % 5) * 600.0
      local offY = baseY + math.floor((i - 1) / 5) * 600.0
      local callOk, res = pcall(spawnFn, item.guid, item.vehicleId, offX, offY, baseZ, yaw, handover)
      if callOk and type(res) == "table" and res.ok then
        okCount = okCount + 1
      else
        errCount = errCount + 1
      end
      table.insert(results, {
        companyGuid = item.guid,
        vehicleId = item.vehicleId,
        vehicleKey = item.vehicleKey,
        result = callOk and res or { ok = false, error = tostring(res) },
      })
    end
    return {
      status = "completed",
      totalQueued = #queue,
      succeeded = okCount,
      failed = errCount,
      results = results,
    }, nil, 200
  end

  local idx = 1
  local done = false
  local spawnedCount = 0
  local skippedCount = 0
  local failedCount = 0
  local handle = nil

  handle = LoopInGameThreadWithDelay(delayMs, function()
    if done then return true end
    local item = queue[idx]
    if not item then
      done = true
      if handle then CancelDelayedAction(handle) end
      return true
    end

    local offX = baseX + ((idx - 1) % 5) * 600.0
    local offY = baseY + math.floor((idx - 1) / 5) * 600.0
    idx = idx + 1

    local callOk, res = pcall(spawnFn, item.guid, item.vehicleId, offX, offY, baseZ, yaw, handover)
    if callOk and type(res) == "table" and res.ok then
      if res.alreadySpawned then
        skippedCount = skippedCount + 1
      else
        spawnedCount = spawnedCount + 1
      end
      LogOutput("INFO", "[CorpAutoSpawn] vehicleId=%s (%s) corp=%s state=%s actor=%s",
        tostring(item.vehicleId), tostring(item.vehicleKey), tostring(item.companyName),
        tostring(res.vehicleState), tostring(res.actorName))
    else
      failedCount = failedCount + 1
      local errStr = (callOk and type(res) == "table") and tostring(res.error) or tostring(res)
      LogOutput("ERROR", "[CorpAutoSpawn] Failed vehicleId=%s (%s): %s",
        tostring(item.vehicleId), tostring(item.vehicleKey), errStr)
    end

    if idx > #queue then
      done = true
      if handle then CancelDelayedAction(handle) end
      LogOutput("INFO", "[CorpAutoSpawn] Batch finished: queued=%d spawned=%d skipped=%d failed=%d",
        #queue, spawnedCount, skippedCount, failedCount)
      return true
    end
    return false
  end)

  return {
    status = "scheduled",
    totalQueued = #queue,
    delayMs = delayMs,
    handoverToAI = handover,
    vehicles = queue,
  }, nil, 202
end

---POST /companies/spawn_vehicles or POST /companies/<GUID>/spawn_vehicles
---@type RequestPathHandler
local function HandleSpawnCompanyVehicles(session)
  local body = {}
  if session and session.content and #session.content > 0 then
    local ok, parsed = pcall(json.parse, session.content)
    if not ok or type(parsed) ~= "table" then
      return { message = "Invalid JSON request body" }, nil, 400
    end
    body = parsed
  end

  local pathGuid = nil
  if session and session.pathComponents and #session.pathComponents >= 3 then
    if session.pathComponents[3] == "spawn_vehicles" and session.pathComponents[2] ~= "spawn_vehicles" then
      pathGuid = session.pathComponents[2]
    end
  end

  local loc = body.location or body.Location or {}
  local data, errMsg, code = SpawnCompanyVehicles({
    companyGuid = pathGuid or body.companyGuid,
    vehicleIds = body.vehicleIds,
    includeNonCorp = body.includeNonCorp == true,
    onlyRouted = (body.onlyRouted ~= false),
    handoverToAI = body.handoverToAI ~= false,
    delayMs = body.delayMs,
    sync = body.sync == true,
    x = loc.x or loc.X or body.x,
    y = loc.y or loc.Y or body.y,
    z = loc.z or loc.Z or body.z,
    yaw = loc.yaw or loc.Yaw or body.yaw,
  })

  if not data then
    return { message = errMsg }, nil, code or 500
  end
  return { data = data }, nil, code or 200
end

local function ScheduleBootAutoSpawn()
  local bootDelayMs = math.max(1000, math.floor(tonumber(os.getenv("MOD_AUTO_SPAWN_DELAY_MS")) or 15000))
  local staggerMs = math.max(100, math.floor(tonumber(os.getenv("MOD_AUTO_SPAWN_STAGGER_MS")) or 500))
  local includeNonCorp = (os.getenv("MOD_AUTO_SPAWN_INCLUDE_NON_CORP") == "1")
  local onlyRouted = (os.getenv("MOD_AUTO_SPAWN_ONLY_ROUTED") ~= "0")

  LogOutput("INFO", "[CorpAutoSpawn] Boot auto-spawn armed (delayMs=%d staggerMs=%d onlyRouted=%s)", bootDelayMs, staggerMs, tostring(onlyRouted))
  ExecuteInGameThreadWithDelay(bootDelayMs, function()
    local data, errMsg = SpawnCompanyVehicles({
      includeNonCorp = includeNonCorp,
      onlyRouted = onlyRouted,
      handoverToAI = true,
      delayMs = staggerMs,
      sync = false,
    })
    if not data then
      LogOutput("ERROR", "[CorpAutoSpawn] Boot auto-spawn aborted: %s", tostring(errMsg))
    else
      LogOutput("INFO", "[CorpAutoSpawn] Boot auto-spawn status=%s totalQueued=%d",
        tostring(data.status), tonumber(data.totalQueued) or 0)
    end
  end)
end

return {
  HandleGetCompanies = HandleGetCompanies,
  HandleGetCorporations = HandleGetCorporations,
  HandleGetSpawnerStatus = HandleGetSpawnerStatus,
  HandleSpawnCompanyVehicles = HandleSpawnCompanyVehicles,
  ScheduleBootAutoSpawn = ScheduleBootAutoSpawn,
}
