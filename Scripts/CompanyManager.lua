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

local function NormalizeGuid(g)
  if type(g) ~= "string" then return nil end
  local cleaned = g:gsub("%s+", ""):gsub("-", ""):upper()
  if #cleaned == 0 then return nil end
  return cleaned
end

local function ParseGuidListCsv(csv)
  local out = {}
  if type(csv) ~= "string" or #csv == 0 then return out end
  for part in csv:gmatch("[^,]+") do
    local n = NormalizeGuid(part)
    if n then table.insert(out, n) end
  end
  return out
end

---GET /companies/corporations[?include_non_corp=1&company_guid=...&company_guids=...]
---@type RequestPathHandler
local function HandleGetCorporations(session)
  local fn = rawget(_G, "MTListCorporations")
  if type(fn) ~= "function" then
    return { message = "MTListCorporations C++ binding not registered" }, nil, 503
  end
  local inc = false
  local wantGuids = nil
  if session and session.queryComponents then
    local q = session.queryComponents.include_non_corp
    if q == "1" or q == "true" then
      inc = true
    end
    local gSingle = NormalizeGuid(session.queryComponents.company_guid)
    local gList = ParseGuidListCsv(session.queryComponents.company_guids)
    if gSingle or #gList > 0 then
      wantGuids = {}
      if gSingle then wantGuids[gSingle] = true end
      for _, g in ipairs(gList) do wantGuids[g] = true end
    end
  end
  local ok, corps = pcall(fn, inc)
  if not ok then
    return { message = "MTListCorporations failed: " .. tostring(corps) }, nil, 500
  end
  if wantGuids and type(corps) == "table" then
    local filtered = {}
    for _, c in ipairs(corps) do
      local cg = NormalizeGuid(c.guid)
      if cg and wantGuids[cg] then
        table.insert(filtered, c)
      end
    end
    corps = filtered
  end
  return { data = corps }, nil, 200
end

local function HasRouteGuid(routeGuid)
  return type(routeGuid) == "string"
    and #routeGuid == 32
    and routeGuid ~= "00000000000000000000000000000000"
end

local function ParseVehicleIdSet(vehicleIds)
  if type(vehicleIds) ~= "table" then return nil, 0 end
  local set = {}
  local count = 0
  for _, id in ipairs(vehicleIds) do
    local n = tonumber(id)
    if n and not set[n] then
      set[n] = true
      count = count + 1
    end
  end
  return set, count
end

local function ResolveSpawnTargets(opts)
  local listFn = rawget(_G, "MTListCorporations")
  if type(listFn) ~= "function" then
    return nil, "MTListCorporations C++ binding not registered", 503
  end

  local ok, corps = pcall(listFn, opts.includeNonCorp == true)
  if not ok or type(corps) ~= "table" then
    return nil, "MTListCorporations failed: " .. tostring(corps), 500
  end

  local compByGuid = {}
  for _, c in ipairs(corps) do
    local cg = NormalizeGuid(c.guid)
    if cg then compByGuid[cg] = c end
  end

  local defaultX = tonumber(opts.x) or tonumber(os.getenv("MOD_AUTO_SPAWN_X")) or -48329.0
  local defaultY = tonumber(opts.y) or tonumber(os.getenv("MOD_AUTO_SPAWN_Y")) or 153460.0
  local defaultZ = tonumber(opts.z) or tonumber(os.getenv("MOD_AUTO_SPAWN_Z")) or -20850.0
  local defaultYaw = tonumber(opts.yaw) or tonumber(os.getenv("MOD_AUTO_SPAWN_YAW")) or 90.0
  local defaultHandover = (opts.handoverToAI ~= false)

  local targetSpecs = {}
  local isSingleCompanyRequest = false

  if type(opts.targets) == "table" and #opts.targets > 0 then
    for ti, t in ipairs(opts.targets) do
      if type(t) ~= "table" then
        return nil, string.format("targets[%d] must be an object", ti), 400
      end
      local ng = NormalizeGuid(t.companyGuid or t.guid)
      if not ng or #ng ~= 32 then
        return nil, string.format("targets[%d].companyGuid is missing or invalid", ti), 400
      end
      table.insert(targetSpecs, {
        guid = ng,
        vehicleIds = t.vehicleIds,
        onlyRouted = t.onlyRouted,
        handoverToAI = t.handoverToAI,
        location = t.location or t.Location,
        x = t.x or t.X,
        y = t.y or t.Y,
        z = t.z or t.Z,
        yaw = t.yaw or t.Yaw,
      })
    end
  elseif type(opts.companyGuids) == "table" and #opts.companyGuids > 0 then
    for ci, cg in ipairs(opts.companyGuids) do
      local ng = NormalizeGuid(cg)
      if not ng or #ng ~= 32 then
        return nil, string.format("companyGuids[%d] is invalid", ci), 400
      end
      table.insert(targetSpecs, {
        guid = ng,
        vehicleIds = opts.vehicleIds,
      })
    end
  elseif opts.companyGuid ~= nil and #tostring(opts.companyGuid) > 0 then
    local ng = NormalizeGuid(opts.companyGuid)
    if not ng or #ng ~= 32 then
      return nil, "Invalid companyGuid", 400
    end
    isSingleCompanyRequest = true
    table.insert(targetSpecs, {
      guid = ng,
      vehicleIds = opts.vehicleIds,
    })
  else
    for _, c in ipairs(corps) do
      local ng = NormalizeGuid(c.guid)
      if ng then
        table.insert(targetSpecs, {
          guid = ng,
          vehicleIds = opts.vehicleIds,
        })
      end
    end
  end

  local queue = {}
  local alreadySpawned = {}
  local notFoundCompanies = {}
  local notFoundVehicles = {}
  local seenQueued = {}
  local seenNotFoundComp = {}

  for _, spec in ipairs(targetSpecs) do
    local c = compByGuid[spec.guid]
    if not c then
      if not seenNotFoundComp[spec.guid] then
        seenNotFoundComp[spec.guid] = true
        table.insert(notFoundCompanies, spec.guid)
      end
    else
      local idSet, idCount = ParseVehicleIdSet(spec.vehicleIds)
      local useOnlyRouted
      if spec.onlyRouted ~= nil then
        useOnlyRouted = (spec.onlyRouted == true)
      elseif opts.onlyRouted ~= nil then
        useOnlyRouted = (opts.onlyRouted == true)
      else
        useOnlyRouted = (idCount == 0)
      end

      local tLoc = spec.location or {}
      local tx = tonumber(tLoc.x or tLoc.X or spec.x) or defaultX
      local ty = tonumber(tLoc.y or tLoc.Y or spec.y) or defaultY
      local tz = tonumber(tLoc.z or tLoc.Z or spec.z) or defaultZ
      local tyaw = tonumber(tLoc.yaw or tLoc.Yaw or spec.yaw) or defaultYaw
      local tHandover
      if spec.handoverToAI ~= nil then
        tHandover = (spec.handoverToAI ~= false)
      else
        tHandover = defaultHandover
      end

      local vehById = {}
      local vehs = type(c.vehicles) == "table" and c.vehicles or {}
      for _, v in ipairs(vehs) do
        local vid = tonumber(v.vehicleId)
        if vid then vehById[vid] = v end
      end

      if idSet and idCount > 0 then
        local sortedIds = {}
        for vid, _ in pairs(idSet) do
          table.insert(sortedIds, vid)
        end
        table.sort(sortedIds)
        for _, vid in ipairs(sortedIds) do
          local v = vehById[vid]
          if not v or not v.hasOwnData then
            table.insert(notFoundVehicles, { companyGuid = c.guid, vehicleId = vid })
          elseif v.isSpawned then
            table.insert(alreadySpawned, { companyGuid = c.guid, vehicleId = vid, vehicleKey = v.vehicleKey })
          elseif (not useOnlyRouted) or HasRouteGuid(v.routeGuid) then
            local dedupKey = c.guid .. ":" .. tostring(vid)
            if not seenQueued[dedupKey] then
              seenQueued[dedupKey] = true
              table.insert(queue, {
                guid = c.guid,
                companyName = c.name,
                vehicleId = vid,
                vehicleKey = v.vehicleKey,
                vehicleName = v.vehicleName,
                routeGuid = v.routeGuid,
                vehicleState = v.vehicleState,
                handoverToAI = tHandover,
                x = tx,
                y = ty,
                z = tz,
                yaw = tyaw,
              })
            end
          end
        end
      else
        for _, v in ipairs(vehs) do
          local vid = tonumber(v.vehicleId)
          if vid and v.hasOwnData then
            if v.isSpawned then
              table.insert(alreadySpawned, { companyGuid = c.guid, vehicleId = vid, vehicleKey = v.vehicleKey })
            elseif (not useOnlyRouted) or HasRouteGuid(v.routeGuid) then
              local dedupKey = c.guid .. ":" .. tostring(vid)
              if not seenQueued[dedupKey] then
                seenQueued[dedupKey] = true
                table.insert(queue, {
                  guid = c.guid,
                  companyName = c.name,
                  vehicleId = vid,
                  vehicleKey = v.vehicleKey,
                  vehicleName = v.vehicleName,
                  routeGuid = v.routeGuid,
                  vehicleState = v.vehicleState,
                  handoverToAI = tHandover,
                  x = tx,
                  y = ty,
                  z = tz,
                  yaw = tyaw,
                })
              end
            end
          end
        end
      end
    end
  end

  if isSingleCompanyRequest and #notFoundCompanies == 1 and #queue == 0 and #alreadySpawned == 0 then
    return nil, string.format("Company %s not found in active companies", notFoundCompanies[1]), 404
  end

  return {
    queue = queue,
    alreadySpawned = alreadySpawned,
    notFoundCompanies = notFoundCompanies,
    notFoundVehicles = notFoundVehicles,
  }, nil, 200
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

  local resolved, rErr, rCode = ResolveSpawnTargets(opts)
  if not resolved then
    return nil, rErr, rCode or 500
  end

  local queue = resolved.queue
  if opts.dryRun == true then
    return {
      status = "dry_run",
      totalQueued = #queue,
      vehicles = queue,
      alreadySpawned = resolved.alreadySpawned,
      notFoundCompanies = resolved.notFoundCompanies,
      notFoundVehicles = resolved.notFoundVehicles,
    }, nil, 200
  end

  if #queue == 0 then
    return {
      status = "noop",
      totalQueued = 0,
      message = "No unspawned vehicles with OwnVehicles data matched",
      alreadySpawned = resolved.alreadySpawned,
      notFoundCompanies = resolved.notFoundCompanies,
      notFoundVehicles = resolved.notFoundVehicles,
    }, nil, 200
  end

  local posCounts = {}
  for _, item in ipairs(queue) do
    local pkey = string.format("%.1f,%.1f,%.1f", item.x, item.y, item.z)
    local slot = posCounts[pkey] or 0
    posCounts[pkey] = slot + 1
    item.spawnX = item.x + (slot % 5) * 600.0
    item.spawnY = item.y + math.floor(slot / 5) * 600.0
    item.spawnZ = item.z
    item.spawnYaw = item.yaw
  end

  local delayMs = math.max(100, math.floor(tonumber(opts.delayMs) or 500))

  if opts.sync == true then
    local results = {}
    local okCount, errCount = 0, 0
    for _, item in ipairs(queue) do
      local callOk, res = pcall(
        spawnFn,
        item.guid,
        item.vehicleId,
        item.spawnX,
        item.spawnY,
        item.spawnZ,
        item.spawnYaw,
        item.handoverToAI
      )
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
      alreadySpawned = resolved.alreadySpawned,
      notFoundCompanies = resolved.notFoundCompanies,
      notFoundVehicles = resolved.notFoundVehicles,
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
    idx = idx + 1

    local callOk, res = pcall(
      spawnFn,
      item.guid,
      item.vehicleId,
      item.spawnX,
      item.spawnY,
      item.spawnZ,
      item.spawnYaw,
      item.handoverToAI
    )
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
    vehicles = queue,
    alreadySpawned = resolved.alreadySpawned,
    notFoundCompanies = resolved.notFoundCompanies,
    notFoundVehicles = resolved.notFoundVehicles,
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
    targets = body.targets,
    companyGuids = body.companyGuids,
    companyGuid = pathGuid or body.companyGuid,
    vehicleIds = body.vehicleIds,
    includeNonCorp = body.includeNonCorp == true,
    onlyRouted = body.onlyRouted,
    dryRun = body.dryRun == true,
    handoverToAI = body.handoverToAI,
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

local function TrimString(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function IsValidHexGuid(ng)
  return type(ng) == "string" and #ng == 32 and ng:match("^[0-9A-F]+$") ~= nil
end

local function ParseEnvBool(val)
  if val == nil or val == json.null then return nil, nil end
  if type(val) == "boolean" then return val, nil end
  local s = TrimString(tostring(val)):lower()
  if #s == 0 then return nil, nil end
  if s == "1" or s == "true" or s == "yes" then return true, nil end
  if s == "0" or s == "false" or s == "no" then return false, nil end
  return nil, "invalid boolean value: " .. tostring(val)
end

local function ParseVehicleIdCsv(csv)
  local ids = {}
  local seen = {}
  if type(csv) ~= "string" then return nil, "vehicle ID list must be a string" end
  local trimmed = TrimString(csv)
  if #trimmed == 0 then return nil, "empty vehicle ID list" end
  for part in trimmed:gmatch("[^,%s]+") do
    local n = tonumber(part)
    if not n or math.floor(n) ~= n or n < 0 then
      return nil, "invalid vehicle ID: " .. tostring(part)
    end
    if not seen[n] then
      seen[n] = true
      table.insert(ids, n)
    end
  end
  if #ids == 0 then return nil, "empty vehicle ID list" end
  return ids, nil
end

local function ParseCompanyGuidCsvStrict(csv)
  local guids = {}
  local seen = {}
  if type(csv) ~= "string" then return nil, "company GUID list must be a string" end
  local trimmed = TrimString(csv)
  if #trimmed == 0 then return nil, "empty company GUID list" end
  for part in trimmed:gmatch("[^,]+") do
    local tok = TrimString(part)
    if #tok > 0 then
      local ng = NormalizeGuid(tok)
      if not IsValidHexGuid(ng) then
        return nil, "invalid company GUID: " .. tostring(tok)
      end
      if not seen[ng] then
        seen[ng] = true
        table.insert(guids, ng)
      end
    end
  end
  if #guids == 0 then return nil, "empty company GUID list" end
  return guids, nil
end

local function ParseCompactTargets(specStr)
  local targets = {}
  for rawEntry in tostring(specStr):gmatch("[^;\r\n]+") do
    local entry = TrimString(rawEntry)
    if #entry > 0 then
      local colon = entry:find(":", 1, true)
      local guidPart, idsPart
      if colon then
        guidPart = TrimString(entry:sub(1, colon - 1))
        idsPart = TrimString(entry:sub(colon + 1))
      else
        guidPart = entry
        idsPart = nil
      end
      local ng = NormalizeGuid(guidPart)
      if not IsValidHexGuid(ng) then
        return nil, "invalid target company GUID: " .. tostring(guidPart)
      end
      local target = { companyGuid = ng }
      if colon then
        if not idsPart or #idsPart == 0 then
          return nil, "missing vehicle IDs after : for company " .. ng
        end
        local ids, err = ParseVehicleIdCsv(idsPart)
        if not ids then
          return nil, err
        end
        target.vehicleIds = ids
      end
      table.insert(targets, target)
    end
  end
  return targets, nil
end

local function ValidateWhitelistTargets(rawTargets)
  if type(rawTargets) ~= "table" or rawTargets == json.null then
    return nil, "targets must be a JSON array"
  end
  if rawTargets[1] == nil and next(rawTargets) ~= nil then
    return nil, "targets must be a JSON array"
  end
  local validated = {}
  for ti, t in ipairs(rawTargets) do
    if type(t) ~= "table" or t == json.null then
      return nil, string.format("targets[%d] must be an object", ti)
    end
    local ng = NormalizeGuid(t.companyGuid or t.guid)
    if not IsValidHexGuid(ng) then
      return nil, string.format("targets[%d].companyGuid is missing or invalid", ti)
    end
    local entry = { companyGuid = ng }
    if t.onlyRouted ~= nil and t.onlyRouted ~= json.null then
      local b, err = ParseEnvBool(t.onlyRouted)
      if err then return nil, string.format("targets[%d].onlyRouted: %s", ti, err) end
      entry.onlyRouted = b
    end
    if t.handoverToAI ~= nil and t.handoverToAI ~= json.null then
      local b, err = ParseEnvBool(t.handoverToAI)
      if err then return nil, string.format("targets[%d].handoverToAI: %s", ti, err) end
      entry.handoverToAI = b
    end
    local loc = (type(t.location) == "table" and t.location ~= json.null) and t.location or t
    if loc.x ~= nil and loc.x ~= json.null then entry.x = tonumber(loc.x) end
    if loc.y ~= nil and loc.y ~= json.null then entry.y = tonumber(loc.y) end
    if loc.z ~= nil and loc.z ~= json.null then entry.z = tonumber(loc.z) end
    if loc.yaw ~= nil and loc.yaw ~= json.null then entry.yaw = tonumber(loc.yaw) end

    if t.vehicleIds ~= nil and t.vehicleIds ~= json.null then
      if type(t.vehicleIds) ~= "table" then
        return nil, string.format("targets[%d].vehicleIds must be an array", ti)
      end
      if t.vehicleIds[1] == nil and next(t.vehicleIds) ~= nil then
        return nil, string.format("targets[%d].vehicleIds must be an array", ti)
      end
      if #t.vehicleIds > 0 then
        local ids = {}
        local seen = {}
        for vi, rawId in ipairs(t.vehicleIds) do
          local n = tonumber(rawId)
          if not n or math.floor(n) ~= n or n < 0 then
            return nil, string.format("targets[%d].vehicleIds[%d] is invalid: %s", ti, vi, tostring(rawId))
          end
          if not seen[n] then
            seen[n] = true
            table.insert(ids, n)
          end
        end
        entry.vehicleIds = ids
        table.insert(validated, entry)
      end
      -- Empty vehicleIds = [] skips this target rather than spawning whole company
    else
      table.insert(validated, entry)
    end
  end
  return validated, nil
end

local function DefaultReadFile(path)
  local f, err = io.open(path, "r")
  if not f then return nil, err or ("cannot open " .. tostring(path)) end
  local content = f:read("*a")
  f:close()
  return content, nil
end

local function BuildBootAutoSpawnConfig(getenvFn, readFileFn)
  getenvFn = getenvFn or os.getenv
  readFileFn = readFileFn or DefaultReadFile

  local bootDelayMs = math.max(1000, math.floor(tonumber(getenvFn("MOD_AUTO_SPAWN_DELAY_MS")) or 15000))
  local staggerMs = math.max(100, math.floor(tonumber(getenvFn("MOD_AUTO_SPAWN_STAGGER_MS")) or 500))
  local includeNonCorpVal, incErr = ParseEnvBool(getenvFn("MOD_AUTO_SPAWN_INCLUDE_NON_CORP"))
  if incErr then return nil, "MOD_AUTO_SPAWN_INCLUDE_NON_CORP: " .. incErr end
  local includeNonCorp = (includeNonCorpVal == true)

  local onlyRouted, onlyErr = ParseEnvBool(getenvFn("MOD_AUTO_SPAWN_ONLY_ROUTED"))
  if onlyErr then return nil, "MOD_AUTO_SPAWN_ONLY_ROUTED: " .. onlyErr end

  local spawnOpts = {
    includeNonCorp = includeNonCorp,
    onlyRouted = onlyRouted,
    handoverToAI = true,
    delayMs = staggerMs,
    sync = false,
    x = tonumber(getenvFn("MOD_AUTO_SPAWN_X")),
    y = tonumber(getenvFn("MOD_AUTO_SPAWN_Y")),
    z = tonumber(getenvFn("MOD_AUTO_SPAWN_Z")),
    yaw = tonumber(getenvFn("MOD_AUTO_SPAWN_YAW")),
  }

  local configFile = TrimString(getenvFn("MOD_AUTO_SPAWN_CONFIG_FILE") or "")
  local rawTargetsEnv = TrimString(getenvFn("MOD_AUTO_SPAWN_TARGETS") or "")
  local rawCompanyGuidsEnv = TrimString(getenvFn("MOD_AUTO_SPAWN_COMPANY_GUIDS") or "")
  local rawVehicleIdsEnv = TrimString(getenvFn("MOD_AUTO_SPAWN_VEHICLE_IDS") or "")

  if #configFile > 0 then
    local content, readErr = readFileFn(configFile)
    if not content then
      return nil, string.format("failed to read MOD_AUTO_SPAWN_CONFIG_FILE (%s): %s", configFile, tostring(readErr))
    end
    local parseOk, parsed = pcall(json.parse, content)
    if not parseOk or type(parsed) ~= "table" or parsed == json.null then
      return nil, string.format("invalid JSON in MOD_AUTO_SPAWN_CONFIG_FILE (%s)", configFile)
    end
    local src = "config_file:" .. configFile
    if next(parsed) == nil then
      return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
    elseif parsed[1] ~= nil then
      local validated, err = ValidateWhitelistTargets(parsed)
      if not validated then return nil, err end
      if #validated == 0 then
        return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
      end
      spawnOpts.targets = validated
      return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = false, spawnOpts = spawnOpts }, nil
    else
      if parsed.delayMs ~= nil and parsed.delayMs ~= json.null then
        bootDelayMs = math.max(1000, math.floor(tonumber(parsed.delayMs) or bootDelayMs))
      end
      if parsed.staggerMs ~= nil and parsed.staggerMs ~= json.null then
        staggerMs = math.max(100, math.floor(tonumber(parsed.staggerMs) or staggerMs))
        spawnOpts.delayMs = staggerMs
      end
      if parsed.includeNonCorp ~= nil and parsed.includeNonCorp ~= json.null then
        local b, err = ParseEnvBool(parsed.includeNonCorp)
        if err then return nil, "config_file.includeNonCorp: " .. err end
        spawnOpts.includeNonCorp = (b == true)
      end
      if parsed.onlyRouted ~= nil and parsed.onlyRouted ~= json.null then
        local b, err = ParseEnvBool(parsed.onlyRouted)
        if err then return nil, "config_file.onlyRouted: " .. err end
        spawnOpts.onlyRouted = b
      end
      if parsed.handoverToAI ~= nil and parsed.handoverToAI ~= json.null then
        local b, err = ParseEnvBool(parsed.handoverToAI)
        if err then return nil, "config_file.handoverToAI: " .. err end
        spawnOpts.handoverToAI = (b ~= false)
      end
      if parsed.x ~= nil and parsed.x ~= json.null then spawnOpts.x = tonumber(parsed.x) end
      if parsed.y ~= nil and parsed.y ~= json.null then spawnOpts.y = tonumber(parsed.y) end
      if parsed.z ~= nil and parsed.z ~= json.null then spawnOpts.z = tonumber(parsed.z) end
      if parsed.yaw ~= nil and parsed.yaw ~= json.null then spawnOpts.yaw = tonumber(parsed.yaw) end

      local hasExplicitFilter = false
      if parsed.targets ~= nil and parsed.targets ~= json.null then
        hasExplicitFilter = true
        local validated, err = ValidateWhitelistTargets(parsed.targets)
        if not validated then return nil, err end
        if #validated == 0 then
          return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
        end
        spawnOpts.targets = validated
      end
      if not spawnOpts.targets and parsed.companyGuids ~= nil and parsed.companyGuids ~= json.null then
        hasExplicitFilter = true
        if type(parsed.companyGuids) ~= "table" then
          return nil, "config_file.companyGuids must be a JSON array"
        end
        if #parsed.companyGuids == 0 then
          return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
        end
        local guids = {}
        local seen = {}
        for gi, rawG in ipairs(parsed.companyGuids) do
          local ng = NormalizeGuid(rawG)
          if not IsValidHexGuid(ng) then
            return nil, string.format("config_file.companyGuids[%d] is invalid: %s", gi, tostring(rawG))
          end
          if not seen[ng] then
            seen[ng] = true
            table.insert(guids, ng)
          end
        end
        spawnOpts.companyGuids = guids
      end
      if not spawnOpts.targets and parsed.vehicleIds ~= nil and parsed.vehicleIds ~= json.null then
        hasExplicitFilter = true
        if type(parsed.vehicleIds) ~= "table" then
          return nil, "config_file.vehicleIds must be a JSON array"
        end
        if #parsed.vehicleIds == 0 then
          return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
        end
        local ids = {}
        local seen = {}
        for vi, rawId in ipairs(parsed.vehicleIds) do
          local n = tonumber(rawId)
          if not n or math.floor(n) ~= n or n < 0 then
            return nil, string.format("config_file.vehicleIds[%d] is invalid: %s", vi, tostring(rawId))
          end
          if not seen[n] then
            seen[n] = true
            table.insert(ids, n)
          end
        end
        spawnOpts.vehicleIds = ids
      end
      if not hasExplicitFilter then
        return nil, string.format("MOD_AUTO_SPAWN_CONFIG_FILE (%s) must contain targets or companyGuids/vehicleIds", configFile)
      end
      return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = false, spawnOpts = spawnOpts }, nil
    end
  elseif #rawTargetsEnv > 0 then
    local src = "env:MOD_AUTO_SPAWN_TARGETS"
    if rawTargetsEnv:sub(1, 1) == "[" then
      local parseOk, parsed = pcall(json.parse, rawTargetsEnv)
      if not parseOk or type(parsed) ~= "table" or parsed == json.null then
        return nil, "invalid JSON array in MOD_AUTO_SPAWN_TARGETS"
      end
      local validated, err = ValidateWhitelistTargets(parsed)
      if not validated then return nil, err end
      if #validated == 0 then
        return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
      end
      spawnOpts.targets = validated
      return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = false, spawnOpts = spawnOpts }, nil
    else
      local parsedTargets, err = ParseCompactTargets(rawTargetsEnv)
      if not parsedTargets then
        return nil, "MOD_AUTO_SPAWN_TARGETS: " .. tostring(err)
      end
      if #parsedTargets == 0 then
        return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = true, spawnOpts = spawnOpts }, nil
      end
      spawnOpts.targets = parsedTargets
      return { bootDelayMs = bootDelayMs, staggerMs = staggerMs, source = src, empty = false, spawnOpts = spawnOpts }, nil
    end
  elseif #rawCompanyGuidsEnv > 0 or #rawVehicleIdsEnv > 0 then
    local parts = {}
    if #rawCompanyGuidsEnv > 0 then
      local guids, err = ParseCompanyGuidCsvStrict(rawCompanyGuidsEnv)
      if not guids then return nil, "MOD_AUTO_SPAWN_COMPANY_GUIDS: " .. tostring(err) end
      spawnOpts.companyGuids = guids
      table.insert(parts, "MOD_AUTO_SPAWN_COMPANY_GUIDS")
    end
    if #rawVehicleIdsEnv > 0 then
      local ids, err = ParseVehicleIdCsv(rawVehicleIdsEnv)
      if not ids then return nil, "MOD_AUTO_SPAWN_VEHICLE_IDS: " .. tostring(err) end
      spawnOpts.vehicleIds = ids
      table.insert(parts, "MOD_AUTO_SPAWN_VEHICLE_IDS")
    end
    return {
      bootDelayMs = bootDelayMs,
      staggerMs = staggerMs,
      source = "env:" .. table.concat(parts, "+"),
      empty = false,
      spawnOpts = spawnOpts,
    }, nil
  end

  return {
    bootDelayMs = bootDelayMs,
    staggerMs = staggerMs,
    source = "all_corporations",
    empty = false,
    spawnOpts = spawnOpts,
  }, nil
end

local function ScheduleBootAutoSpawn()
  local cfg, cfgErr = BuildBootAutoSpawnConfig(os.getenv)
  if not cfg then
    LogOutput("ERROR", "[CorpAutoSpawn] Boot auto-spawn aborted (invalid config): %s", tostring(cfgErr))
    return
  end
  if cfg.empty then
    LogOutput("INFO", "[CorpAutoSpawn] Boot auto-spawn skipped (empty whitelist from %s)", tostring(cfg.source))
    return
  end

  local opts = cfg.spawnOpts
  local targetCount = opts.targets and #opts.targets or 0
  local companyCount = opts.companyGuids and #opts.companyGuids or 0
  local vehicleCount = opts.vehicleIds and #opts.vehicleIds or 0
  LogOutput("INFO", "[CorpAutoSpawn] Boot auto-spawn armed (source=%s delayMs=%d staggerMs=%d onlyRouted=%s targets=%d companies=%d vehicles=%d)",
    tostring(cfg.source), cfg.bootDelayMs, cfg.staggerMs, tostring(opts.onlyRouted), targetCount, companyCount, vehicleCount)
  ExecuteInGameThreadWithDelay(cfg.bootDelayMs, function()
    local data, errMsg = SpawnCompanyVehicles(opts)
    if not data then
      LogOutput("ERROR", "[CorpAutoSpawn] Boot auto-spawn aborted: %s", tostring(errMsg))
    else
      LogOutput("INFO", "[CorpAutoSpawn] Boot auto-spawn status=%s totalQueued=%d",
        tostring(data.status), tonumber(data.totalQueued) or 0)
    end
  end)
end

---Convert a company depot to a JSON serializable table.
---Fields are read individually: converting the whole FMTCompanyDepot (DailyStats,
---Server_Building) is the known UE4SS struct-to-table GC-corruption crash path.
---@param depot FMTCompanyDepot
local function DepotToTable(depot)
  local data = {}
  data.BuildingGuid = GuidToString(depot.BuildingGuid)
  data.HouseGuid = GuidToString(depot.HouseGuid)
  data.Name = depot.Name:ToString()
  data.OwnerCharacterId = CharacterIdToTable(depot.OwnerCharacterId)
  data.CompanyGuid = GuidToString(depot.CompanyGuid)
  data.bIsUnderConstruction = depot.bIsUnderConstruction
  data.Storage = depot.Storage
  data.StorageMultiplier = depot.StorageMultiplier
  data.NumActiveVehicles = depot.NumActiveVehicles
  data.RunningCostPer10Mins = depot.RunningCostPer10Mins
  return data
end

---Get every depot, or only one company's depots.
---Storage is the depot fill as a fraction: 0.0 empty, 1.0 full.
---@param companyGuid string?
---@param limit integer?
local function GetDepots(companyGuid, limit)
  local data = {}
  local gameState = GetMotorTownGameState()
  if not gameState:IsValid() then
    return data
  end
  local system = gameState.Net_CompanySystem
  if not system:IsValid() then
    return data
  end
  local depots = system.Net_Depots
  for i = 1, #depots, 1 do
    if limit and limit <= #data then
      break
    end
    local ok, row = pcall(DepotToTable, depots[i])
    if ok and row then
      if companyGuid and companyGuid ~= row.CompanyGuid then
        goto continue
      end
      table.insert(data, row)
    end
    ::continue::
  end
  return data
end

---GET /depots and GET /companies/*/depots
---@type RequestPathHandler
local function HandleGetDepots(session)
  local companyGuid = session.pathComponents[2]
  if companyGuid then
    companyGuid = companyGuid:upper()
  end
  local limit = nil
  if session.queryComponents then
    limit = tonumber(session.queryComponents.limit)
  end

  local depots = GetDepots(companyGuid, limit)
  if companyGuid and #depots == 0 then
    return { message = string.format("Depots for company %s not found", companyGuid) }, nil, 404
  end
  return { data = depots }
end

return {
  HandleGetCompanies = HandleGetCompanies,
  HandleGetDepots = HandleGetDepots,
  HandleGetCorporations = HandleGetCorporations,
  HandleGetSpawnerStatus = HandleGetSpawnerStatus,
  HandleSpawnCompanyVehicles = HandleSpawnCompanyVehicles,
  ScheduleBootAutoSpawn = ScheduleBootAutoSpawn,
  BuildBootAutoSpawnConfig = BuildBootAutoSpawnConfig,
  ResolveSpawnTargets = ResolveSpawnTargets,
}
