local dir = os.getenv("PWD")
if not dir then
  local ok, h = pcall(io.popen, "cd")
  if ok and h then dir = h:read() end
end
dir = dir or "."
package.cpath = package.cpath .. ";" .. dir .. "/ue4ss/Mods/shared/?/core.dll"
package.cpath = package.cpath .. ";" .. dir .. "/ue4ss/Mods/shared/?.dll"

require("Helpers")
local json = require("JsonParser")
local logging = require("Debugging/Logging")
local statics = require("Statics")

---@deprecated Use LogOutput instead to avoid concat errors
LogMsg = logging.logMsg
LogOutput = logging.logOutput

local playerManager = require("PlayerManager")
local eventManager = require("EventManager")
local serverManager = require("ServerManager")
-- Settlement hooks must register BEFORE CargoManager's own ServerCargoArrived
-- hook: hook order follows require order, and that hook can abort the chain.
-- A failure here must not take the rest of the mod down.
pcall(function() require("DepotSettlement") end)
local cargoManager = require("CargoManager")
local chatManager = require("ChatManager")
local widgetManager = require("ViewportManager")
local companyManager = require("CompanyManager")
local characterManager = require("CharacterManager")
local Commands = require("Commands")
local rpManager = require("RPManager")
local criminalManager = require("CriminalManager")
local noTeleportManager = require("NoTeleportManager")
local balanceManager = require("BalanceManager")
local strapBlockManager = require("StrapBlockManager")

local function LoadWebserver()
  local status, err = pcall(function()
    local server = require("Webserver")

    -- Local imports are placed here due to socket dependency

    local propertyManager = require("PropertyManager")
    local vehicleManager = require("VehicleManager")
    local repairManager = require("RepairManager")
    local assetManager = require("AssetManager")
    local webclient = require("Webclient")

    -- Note that the ordering of the path registration matters.
    -- Put more specific paths before more general ones

    -- General server status
    server.registerHandler("/webhook", "GET", webclient.HandleGetWebhooks)
    server.registerHandler("/status", "GET", serverManager.HandleGetServerStatus, true)
    server.registerHandler("/version", "GET", serverManager.HandleGetModVersion, true)
    server.registerHandler("/status/general", "GET", function(...)
      if rpManager.EnsureAutopilotPoll then rpManager.EnsureAutopilotPoll("http:/status/general") end
      return serverManager.HandleGetServerState(...)
    end, true)
    server.registerHandler("/status/general/*", "GET", serverManager.HandleGetZoneState, true)
    server.registerHandler("/dump/lua_types", "POST", function(session)
        GenerateLuaTypes()
        return { status = "lua types generated" }, nil, 200
    end, true)
    server.registerHandler("/mods/reload", "POST", function(session)
        RestartCurrentMod()
        return { status = "received mods reload signal" }, nil, 202
    end, true)
    server.registerHandler("/status/traffic", "POST", serverManager.HandleUpdateNpcTraffic)
    server.registerHandler("/config", "POST", serverManager.HandleSetServerConfig)
    server.registerHandler("/police/patrol_areas", "GET", serverManager.HandleGetPolicePatrolAreas)
    server.registerHandler("/command", "POST", serverManager.HandleServerExecCommand)

    -- Balance management
    server.registerHandler("/balance", "GET", balanceManager.HandleGetBalance)
    server.registerHandler("/balance", "PATCH", balanceManager.HandlePatchBalance)

    -- Player management
    server.registerHandler("/players", "GET", playerManager.HandleGetPlayerStates, true)
    server.registerHandler("/players/*/teleport", "POST", playerManager.HandleTeleportPlayer)
    server.registerHandler("/players/*/money", "POST", playerManager.HandleTransferMoneyToPlayer)
    server.registerHandler("/players/*/exp", "POST", playerManager.HandleTransferExpToPlayer)
    server.registerHandler("/players/*/chat", "POST", playerManager.HandlePlayerSendChat)
    server.registerHandler("/players/*/mute", "POST", playerManager.HandleMutePlayer)
    server.registerHandler("/players/*/mute", "DELETE", playerManager.HandleUnmutePlayer)
    server.registerHandler("/players/muted", "GET", playerManager.HandleGetMutedPlayers)
    server.registerHandler("/players/*/name", "PUT", playerManager.HandleSetPlayerName)
    server.registerHandler("/players/*/destination", "POST", playerManager.HandleSetCustomDestination)
    server.registerHandler("/players/*/diag/navigation", "GET", playerManager.HandleDiagNavigation)
    server.registerHandler("/players/*/customization", "GET", playerManager.HandleGetPlayerCustomization)
    server.registerHandler("/players/*/suspect", "POST", playerManager.HandleMakePlayerSuspect)
    server.registerHandler("/players/*/suspect", "DELETE", playerManager.HandleClearPlayerSuspect)
    server.registerHandler("/players/*/no_teleport", "POST", noTeleportManager.HandleSetPlayerNoTeleport)
    server.registerHandler("/players/*/no_teleport", "DELETE", noTeleportManager.HandleClearPlayerNoTeleport)
    server.registerHandler("/players/no_teleport", "GET", noTeleportManager.HandleGetNoTeleportPlayers)
    
    -- Experimental
    server.registerHandler("/players/*/experimental/hide_actor", "POST", playerManager.HandleExperimentalHideActor)
    server.registerHandler("/players/*/experimental/hide_costume", "POST", playerManager.HandleExperimentalHideCostume)
    server.registerHandler("/players/*/experimental/ghost", "POST", playerManager.HandleExperimentalGhostFlag)
    server.registerHandler("/players/*/experimental/spectate", "POST", playerManager.HandleExperimentalSpectate)
    server.registerHandler("/players/*/despawn_cargo", "POST", cargoManager.HandleDespawnPlayerCargo)
    server.registerHandler("/players/*/vehicle_cargos", "GET", cargoManager.HandleGetVehicleCargos)
    server.registerHandler("/players/*/vehicle_cargos", "DELETE", cargoManager.HandleClearVehicleCargos)
    server.registerHandler("/police", "GET", playerManager.HandleGetPoliceState)
    server.registerHandler("/players/*", "GET", playerManager.HandleGetPlayerStates, true)
    server.registerHandler("/parties", "GET", playerManager.HandleGetParties)

    -- Event management
    server.registerHandler("/events", "GET", function(...)
      if rpManager.EnsureAutopilotPoll then rpManager.EnsureAutopilotPoll("http:/events") end
      return eventManager.HandleGetEvents(...)
    end)
    server.registerHandler("/events", "POST", eventManager.HandleCreateNewEvent)
    server.registerHandler("/events/*", "GET", eventManager.HandleGetEvents)
    server.registerHandler("/events/*/state", "POST", eventManager.HandleChangeEventState)
    server.registerHandler("/events/*/join", "POST", eventManager.HandleJoinEvent)
    server.registerHandler("/events/*/leave", "POST", eventManager.HandleLeaveEvent)
    server.registerHandler("/events/*", "POST", eventManager.HandleUpdateEvent)
    server.registerHandler("/events/*", "DELETE", eventManager.HandleRemoveEvent)

    -- Properties management
    server.registerHandler("/houses", "GET", propertyManager.HandleGetHouses)
    server.registerHandler("/houses/spawn", "POST", propertyManager.HandleSpawnHouse)
    server.registerHandler("/houses/*/buy", "POST", propertyManager.HandleBuyHouse)
    server.registerHandler("/houses/*/transfer/direct", "POST", propertyManager.HandleTransferHouseDirect)
    server.registerHandler("/houses/*/transfer/direct_extend", "POST", propertyManager.HandleTransferHouseDirectExtend)
    server.registerHandler("/houses/*/terminate", "POST", propertyManager.HandleTerminateHouseOwnership)
    server.registerHandler("/houses/*/rent/extend", "POST", propertyManager.HandleExtendRent)
    server.registerHandler("/houses/*/rent/set", "POST", propertyManager.HandleSetHouseRentExpiry)
    server.registerHandler("/houses/*/rent", "POST", propertyManager.HandleRentHouse)
    server.registerHandler("/houses/*/rentinfo", "GET", propertyManager.HandleGetRentInfo)

    -- Cargo management
    server.registerHandler("/delivery/points", "GET", cargoManager.HandleGetDeliveryPoints)
    server.registerHandler("/delivery/points/*", "GET", cargoManager.HandleGetDeliveryPoints)

    -- Cargo strap blocking (StrapBlockManager)
    server.registerHandler("/cargo/blocked_keys", "POST", strapBlockManager.HandleSetBlockedCargoKeys)
    server.registerHandler("/cargo/blocked_keys", "GET", strapBlockManager.HandleGetBlockedCargoKeys)
    server.registerHandler("/player_contracts/*", "GET", cargoManager.HandleGetPlayerContracts)


    -- Vehicle management
    server.registerHandler("/vehicles", "GET", vehicleManager.HandleGetVehicles)
    server.registerHandler("/vehicles/spawn", "POST", vehicleManager.HandleSpawnVehicle)
    -- Repair (parts + fuel); chat /repair is the player-facing entry point
    server.registerHandler("/repair", "GET", repairManager.HandleGetRepairStatus)
    server.registerHandler("/repair", "POST", repairManager.HandleRepairPlayer)
    server.registerHandler("/repair/fuel_probe", "POST", repairManager.HandleFuelProbe)
    server.registerHandler("/vehicle_parts_by_tag/*", "GET", vehicleManager.HandleGetVehiclePartsByTag)
    server.registerHandler("/vehicle_parts_by_tag/*", "POST", vehicleManager.HandleSetVehiclePartsByTag)
    server.registerHandler("/tagged_vehicles", "GET", vehicleManager.HandleGetVehiclesByTag)
    server.registerHandler("/vehicles", "PATCH", vehicleManager.HandleSetVehicleParameter)
    server.registerHandler("/player_vehicles/*/detach", "POST", vehicleManager.HandleDetachPlayerVehicle)
    server.registerHandler("/player_vehicles/*/decal", "GET", vehicleManager.HandleGetPlayerVehicleDecal)
    server.registerHandler("/player_vehicles/*/decal", "POST", vehicleManager.HandleSetPlayerVehicleDecal)
    server.registerHandler("/player_vehicles/*/last/decals", "GET", vehicleManager.HandleGetPlayerLastVehicleDecals)
    server.registerHandler("/player_vehicles/*/last/parts", "GET", vehicleManager.HandleGetPlayerLastVehicleParts)
    server.registerHandler("/player_vehicles/*/last/parts", "PUT", vehicleManager.HandleSetPlayerLastVehicleParts)
    server.registerHandler("/player_vehicles/*/last", "GET", vehicleManager.HandleGetPlayerLastVehicle)
    server.registerHandler("/player_vehicles/*/list", "GET", vehicleManager.HandleGetPlayerVehicles)
    server.registerHandler("/player_vehicles/*/counts", "GET", vehicleManager.HandleGetPlayerVehicleCounts)
    server.registerHandler("/vehicles/*", "GET", vehicleManager.HandleGetVehicles)
    server.registerHandler("/vehicles/*", "PATCH", vehicleManager.HandleSetVehicleParameter)
    server.registerHandler("/world_vehicles/*/decal", "POST", vehicleManager.HandleSetWorldVehicleDecal)
    server.registerHandler("/dealers/spawn", "POST", vehicleManager.HandleCreateVehicleDealerSpawnPoint)
    server.registerHandler("/garages", "GET", vehicleManager.HandleGetGarages)
    server.registerHandler("/garages/spawn", "POST", vehicleManager.HandleSpawnGarage)
    -- rename to POST /vehicles
    server.registerHandler("/player_vehicles/*/despawn", "POST", vehicleManager.HandleDespawnPlayerVehicle)
    server.registerHandler("/player_vehicles/*/despawn_spawned", "POST", vehicleManager.HandleDespawnSpawnedVehicles)
    server.registerHandler("/player_vehicles/*/despawn_spawned_vehicle", "POST", vehicleManager.HandleDespawnSpawnedVehicleById)
    server.registerHandler("/player_vehicles/*/exit", "GET", vehicleManager.HandlePlayerExitVehicle)
    server.registerHandler("/players/*/enter_last_vehicle", "POST", vehicleManager.HandlePlayerEnterLastVehicle)
    server.registerHandler("/player_vehicles/*/capture_vehicle", "POST", vehicleManager.HandleCaptureVehicle)
    server.registerHandler("/player_vehicles/*/apply_captured_vehicle", "POST", vehicleManager.HandleApplyCapturedVehicle)

    -- Asset management
    server.registerHandler("/assets/spawn", "POST", assetManager.HandleSpawnActor)
    server.registerHandler("/assets/despawn", "POST", assetManager.HandleDespawnActor)
    server.registerHandler("/assets/transform", "POST", assetManager.HandleTransformActor)

    -- UI management
    server.registerHandler("/messages/popup", "POST", widgetManager.HandleShowPopupMessage)
    server.registerHandler("/messages/system", "POST", widgetManager.HandleShowSystemMessage)
    server.registerHandler("/messages/announce", "POST", chatManager.HandleAnnounceMessage)

    -- Company management
    server.registerHandler("/companies/corporations", "GET", companyManager.HandleGetCorporations)
    server.registerHandler("/companies/spawner_status", "GET", companyManager.HandleGetSpawnerStatus)
    server.registerHandler("/companies/spawn_vehicles", "POST", companyManager.HandleSpawnCompanyVehicles)
    server.registerHandler("/companies/*/spawn_vehicles", "POST", companyManager.HandleSpawnCompanyVehicles)
    server.registerHandler("/companies", "GET", companyManager.HandleGetCompanies)

    -- Character management
    server.registerHandler("/characters", "GET", characterManager.HandleGetCharacters)

    server.run("*")
    return nil
  end)
  if not status then
    LogOutput("ERROR", "Webserver stopped unexpectedly due to error: %s", err)
  end
end

LoadWebserver()

if type(SyncAndAuditBuildingDPGuids) == "function" then
  ExecuteInGameThreadWithDelay(10000, function()
    local ok, stats = pcall(SyncAndAuditBuildingDPGuids)
    if ok and type(stats) == "table" then
      LogOutput("INFO", "[BuildingDPGuid] Startup audit: total=%d synced=%d zero=%d collisions=%d",
        stats.total or 0, stats.synced or 0, stats.zero_guids or 0, stats.collisions or 0)
    elseif not ok then
      LogOutput("ERROR", "[BuildingDPGuid] Startup audit failed: %s", tostring(stats))
    end
  end)
end

if os.getenv("MOD_AUTO_SPAWN_CORP_VEHICLES") == "1" and companyManager.ScheduleBootAutoSpawn then
  companyManager.ScheduleBootAutoSpawn()
end

LogOutput("INFO", "Mod loaded")
