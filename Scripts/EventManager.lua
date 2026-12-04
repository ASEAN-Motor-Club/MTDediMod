local UEHelpers = require("UEHelpers")
local json = require("JsonParser")

---Convert FMTEventPlayer to JSON serializable table
---@param player FMTEventPlayer
local function EventPlayerToTable(player)
  local data = {}

  data.BestLapTime = player.BestLapTime
  data.CharacterId = CharacterIdToTable(player.CharacterId)
  data.PlayerName = player.PlayerName:ToString()
  data.Rank = player.Rank
  data.SectionIndex = player.SectionIndex
  data.Laps = player.Laps
  data.bDisqualified = player.bDisqualified
  data.bFinished = player.bFinished
  data.bWrongVehicle = player.bWrongVehicle
  data.bWrongEngine = player.bWrongEngine
  data.LastSectionTotalTimeSeconds = player.LastSectionTotalTimeSeconds

  data.LapTimes = {}
  player.LapTimes:ForEach(function(index, element)
    table.insert(data.LapTimes, element:get())
  end)

  data.BestLapTime = player.BestLapTime
  data.Reward_RacingExp = player.Reward_RacingExp
  data.Reward_Money = RewardToTable(player.Reward_Money)

  return data
end

---Convert FMTRaceEventSetup to JSON serializable table
---@param event FMTRaceEventSetup
local function RaceEventToTable(event)
  local data = {}
  data.EngineKeys = {}
  for i = 1, #event.EngineKeys do
    table.insert(data.EngineKeys, event.EngineKeys[i]:ToString())
  end

  data.VehicleKeys = {}
  for j = 1, #event.VehicleKeys do
    table.insert(data.VehicleKeys, event.VehicleKeys[j]:ToString())
  end

  data.NumLaps = event.NumLaps
  data.Route = RouteToTable(event.Route)

  return data
end

---Convert a FMTEvent to JSON serializable table
---@param event FMTEvent
local function EventToTable(event)
  local data = {}
  data.EventGuid = GuidToString(event.EventGuid)
  data.EventName = event.EventName:ToString()
  data.EventType = event.EventType
  data.OwnerCharacterId = CharacterIdToTable(event.OwnerCharacterId)

  data.Players = {}
  event.Players:ForEach(function(index, element)
    table.insert(data.Players, EventPlayerToTable(element:get()))
  end)

  data.RaceSetup = RaceEventToTable(event.RaceSetup)
  data.State = event.State
  data.bInCountdown = event.bInCountdown

  return data
end

local EventSystem = CreateInvalidObject()
---comment Get Motor Town event system
---@return AMTEventSystem
local function GetEventSystem()
  local gameState = GetMotorTownGameState()
  if gameState:IsValid() and gameState.Net_EventSystem:IsValid() then
    local gameStateClass = StaticFindObject("/Script/MotorTown.MTEventSystem")
    ---@cast gameStateClass UClass
    if gameState.Net_EventSystem:IsA(gameStateClass) then
      EventSystem = gameState.Net_EventSystem
    end
  end
  return EventSystem ---@type AMTEventSystem
end

---Get all active events in a JSON serializable table
---@param eventGuid string? Return specific event matching this GUID
---@return table[]
local function GetEvents(eventGuid)
  local eventSystem = GetEventSystem()
  local arr = {}

  if not eventSystem:IsValid() then return arr end

  eventSystem.Net_Events:ForEach(function(index, element)
    local event = element:get() ---@type FMTEvent

    if eventGuid and eventGuid ~= GuidToString(event.EventGuid) then goto continue end

    table.insert(arr, EventToTable(event))

    ::continue::
  end)
  return arr
end

---@class RouteTable
---@field RouteName string
---@field Waypoints FTransform[]
local RouteTable = {}

---@class EventTable
---@field EventName string
---@field EventGuid string?
---@field EventType number
---@field OwnerCharacterId { UniqueNetId: string, CharacterGuid: string }
---@field RaceSetup { Route: RouteTable, NumLaps: number, VehicleKeys: string[], EngineKeys: string[] }
local EventTable = {}

---Find an event's index in Net_Events by guid.
---Never derive the index from #Net_Events after an add: a deferred
---ServerAddEvent or a concurrent add/remove can leave that index pointing at
---a different event, or past the end (prod 2026-11-27: "TArray index out of
---range" from CreateNewEvent at EventManager.lua:177).
---@param eventSystem table
---@param guidString string original EventGuid from the request payload
---@return number? index
local function FindEventIndexByGuid(eventSystem, guidString)
  if not eventSystem or not eventSystem:IsValid() then return nil end
  -- StringToGuid() returns a PLAIN Lua table, and GuidToString() deliberately
  -- maps plain tables to "0000". The stored EventGuid, however, is converted
  -- to a native FGuid when assigned into Net_Events, so GuidToString on it
  -- yields the real 32-hex string. Compare against the original request
  -- string, never against the plain table from StringToGuid.
  local target = tostring(guidString or ""):upper()
  for i = 1, #eventSystem.Net_Events do
    if GuidToString(eventSystem.Net_Events[i].EventGuid) == target then
      return i
    end
  end
  return nil
end

---Create a new event
---@param event EventTable
---@return boolean status
---@return string? guid
local function CreateNewEvent(event)
  local eventSystem = GetEventSystem()
  local PC = GetPlayerControllerFromUniqueId(event.OwnerCharacterId.UniqueNetId)

  if eventSystem:IsValid() then
    local guid = StringToGuid(event.EventGuid)
    -- Payloads may omit EventGuid (schema marks it optional). StringToGuid(nil)
    -- still generates a guid, but it comes back as a PLAIN Lua table, and
    -- GuidToString deliberately maps plain tables to "0000" — using that as the
    -- lookup key would never match the native FGuid the engine stores after the
    -- append. Format the generated guid ourselves.
    local guidString = event.EventGuid
    if not guidString then
      local parts = {}
      for index, key in ipairs({ "A", "B", "C", "D" }) do
        local value = guid[key] or 0
        if value < 0 then value = value + 0x100000000 end
        parts[index] = string.format("%08X", value)
      end
      guidString = table.concat(parts)
    end
    local eventType = event.EventType or 1
    local Event = {
      EventName = event.EventName,
      EventGuid = guid,
      EventType = eventType,
      OwnerCharacterId = {
        CharacterGuid = StringToGuid(event.OwnerCharacterId.CharacterGuid),
        UniqueNetId = event.OwnerCharacterId.UniqueNetId
      },
      Players = {},
      bInCountdown = false,
      RaceSetup = {
        NumLaps = 0,
        EngineKeys = {},
        VehicleKeys = {},
        Route = {
          RouteName = "",
          Waypoints = {}
        }
      },
      CaptureTheFlagSetup = {
        ScoreToWin = 0,
        Route = {},
        Slowness = 0
      },
      State = 1
    }
    -- Append directly into Net_Events (matching CreateEventWithoutOwner):
    -- invoking PC:ServerAddEvent(Event) from Lua on a dedicated server does not
    -- populate Net_Events, leaving the event missing and breaking /setup_event.
    eventSystem.Net_Events[#eventSystem.Net_Events + 1] = Event

    -- Resolve by guid, NOT by #Net_Events: a concurrent add/remove can resize
    -- or reorder the array, making the last index wrong or out of range.
    local last = FindEventIndexByGuid(eventSystem, guidString)
    if not last then
      LogOutput("ERROR", "CreateNewEvent: event %s not found in Net_Events after add (count=%d)", guidString, #eventSystem.Net_Events)
      return false, nil
    end

    if eventType == 1 then
      event.RaceSetup = event.RaceSetup or {}
      eventSystem.Net_Events[last].RaceSetup.Route.RouteName = event.RaceSetup.Route and event.RaceSetup.Route.RouteName or ""

      eventSystem.Net_Events[last].RaceSetup.Route.Waypoints:Empty()
      for index, value in ipairs(event.RaceSetup.Route and event.RaceSetup.Route.Waypoints or {}) do
        eventSystem.Net_Events[last].RaceSetup.Route.Waypoints[index] = {
          Translation = value.Location or value.Translation,
          Rotation = value.Rotation,
          Scale3D = value.Scale3D,
        }
      end

      eventSystem.Net_Events[last].RaceSetup.EngineKeys:Empty()
      for index, value in ipairs(event.RaceSetup.EngineKeys or {}) do
        eventSystem.Net_Events[last].RaceSetup.EngineKeys[index] = FName(value)
      end

      eventSystem.Net_Events[last].RaceSetup.VehicleKeys:Empty()
      for index, value in ipairs(event.RaceSetup.VehicleKeys or {}) do
        eventSystem.Net_Events[last].RaceSetup.VehicleKeys[index] = FName(value)
      end

      eventSystem.Net_Events[last].RaceSetup.NumLaps = event.RaceSetup.NumLaps or 0
      ExecuteInGameThread(function()
        local idx = FindEventIndexByGuid(eventSystem, guidString)
        -- Re-check PC inside the callback: the player can log out between the
        -- HTTP request and the queued game-thread tick.
        if idx and PC:IsValid() then
          PC:ServerSetEventRaceSetup(guid, eventSystem.Net_Events[idx].RaceSetup)
        end
      end)
    elseif eventType == 2 then
      event.CaptureTheFlagSetup = event.CaptureTheFlagSetup or {}
      eventSystem.Net_Events[last].CaptureTheFlagSetup.ScoreToWin = event.CaptureTheFlagSetup.ScoreToWin or 0
      eventSystem.Net_Events[last].CaptureTheFlagSetup.Slowness = event.CaptureTheFlagSetup.Slowness or 0
      ExecuteInGameThread(function()
        local idx = FindEventIndexByGuid(eventSystem, guidString)
        if idx and PC:IsValid() then
          PC:ServerSetEventCaptureFlagSetup(guid, eventSystem.Net_Events[idx].CaptureTheFlagSetup)
        end
      end)
    end

    -- The native ServerAddEvent also auto-joined the host into Players; a direct
    -- append does not. Without that entry the owner has no GameEventCharacter
    -- row, so backend commands such as /auto_grid and /staggered_start answer
    -- "No active events" for the very player who created the event. Mirror the
    -- RPC's behaviour while the owner is online (their PlayerState carries the
    -- display name); an offline owner cannot race anyway.
    if PC:IsValid() then
      local ownerName = ""
      pcall(function() ownerName = PC.PlayerState:GetPlayerName():ToString() end)
      local players = eventSystem.Net_Events[last].Players
      players[#players + 1] = {
        CharacterId = {
          CharacterGuid = StringToGuid(event.OwnerCharacterId.CharacterGuid),
          UniqueNetId = event.OwnerCharacterId.UniqueNetId
        },
        PlayerName = ownerName,
        -- FMTEventPlayer carries the owning controller; leaving it null makes
        -- engine-side start/countdown checks see a player without a PC.
        PC = PC,
        bIsHoldingFlag = false,
        CaptureFlagScore = 0,
        Rank = 0,
        SectionIndex = 0,
        Laps = 0,
        bDisqualified = false,
        bFinished = false,
        bWrongVehicle = false,
        bWrongEngine = false,
        LastSectionTotalTimeSeconds = 0,
        BestLapTime = 0,
        LapTimes = {}
      }
    end

    -- Emit SSE webhook event manually (matching CreateEventWithoutOwner):
    -- PC:ServerAddEvent is not called, so the ServerAddEvent hook does not fire.
    EnqueueWebhookEvent("ServerAddEvent", {
      CharacterGuid = event.OwnerCharacterId and event.OwnerCharacterId.CharacterGuid or "",
      PlayerId = event.OwnerCharacterId and event.OwnerCharacterId.UniqueNetId or "",
      Event = EventToTable(eventSystem.Net_Events[last]),
    })

    return true, GuidToString(eventSystem.Net_Events[last].EventGuid)
  end
  return false, nil
end

---@param event table
---@return boolean status
---@return string? guid
local function CreateEventWithoutOwner(event)
  local eventSystem = GetEventSystem()

  if eventSystem:IsValid() then
    local guid = StringToGuid(event.EventGuid)
    local eventType = event.EventType or 1
    local Event = {
      EventName = event.EventName,
      EventGuid = guid,
      EventType = eventType,
      OwnerCharacterId = {
        CharacterGuid = StringToGuid(nil),
        UniqueNetId = ""
      },
      Players = {},
      bInCountdown = false,
      RaceSetup = {
        NumLaps = 0,
        EngineKeys = {},
        VehicleKeys = {},
        Route = { RouteName = "", Waypoints = {} }
      },
      CaptureTheFlagSetup = {
        ScoreToWin = 0,
        Route = {},
        Slowness = 0
      },
      State = 1
    }

    eventSystem.Net_Events[#eventSystem.Net_Events + 1] = Event

    local last = FindEventIndexByGuid(eventSystem, event.EventGuid)
    if not last then
      LogOutput("ERROR", "CreateEventWithoutOwner: event %s not found in Net_Events after add (count=%d)", event.EventGuid, #eventSystem.Net_Events)
      return false, nil
    end

    if eventType == 1 then
      event.RaceSetup = event.RaceSetup or {}
      eventSystem.Net_Events[last].RaceSetup.Route.RouteName = event.RaceSetup.Route and event.RaceSetup.Route.RouteName or ""

      eventSystem.Net_Events[last].RaceSetup.Route.Waypoints:Empty()
      for index, value in ipairs(event.RaceSetup.Route and event.RaceSetup.Route.Waypoints or {}) do
        eventSystem.Net_Events[last].RaceSetup.Route.Waypoints[index] = {
          Translation = value.Location or value.Translation,
          Rotation = value.Rotation,
          Scale3D = value.Scale3D
        }
      end

      eventSystem.Net_Events[last].RaceSetup.EngineKeys:Empty()
      for index, value in ipairs(event.RaceSetup.EngineKeys or {}) do
        eventSystem.Net_Events[last].RaceSetup.EngineKeys[index] = FName(value)
      end

      eventSystem.Net_Events[last].RaceSetup.VehicleKeys:Empty()
      for index, value in ipairs(event.RaceSetup.VehicleKeys or {}) do
        eventSystem.Net_Events[last].RaceSetup.VehicleKeys[index] = FName(value)
      end

      eventSystem.Net_Events[last].RaceSetup.NumLaps = event.RaceSetup.NumLaps or 0
    elseif eventType == 2 then
      event.CaptureTheFlagSetup = event.CaptureTheFlagSetup or {}
      eventSystem.Net_Events[last].CaptureTheFlagSetup.ScoreToWin = event.CaptureTheFlagSetup.ScoreToWin or 0
      eventSystem.Net_Events[last].CaptureTheFlagSetup.Slowness = event.CaptureTheFlagSetup.Slowness or 0
    end

    -- Emit SSE webhook event so the backend can track this ownerless event.
    -- PC:ServerAddEvent is not called (no owner), so the C++ hook never fires.
    EnqueueWebhookEvent("ServerAddEvent", {
      Event = EventToTable(eventSystem.Net_Events[last]),
    })

    return true, GuidToString(eventSystem.Net_Events[last].EventGuid)
  end
  return false, nil
end

---Update an event name
---@param eventGuid string
---@param eventName string
local function UpdateEventName(eventGuid, eventName)
  local eventSystem = GetEventSystem()

  if eventSystem:IsValid() then
    for i = 1, #eventSystem.Net_Events, 1 do
      if GuidToString(eventSystem.Net_Events[i].EventGuid) == eventGuid then
        eventSystem.Net_Events[i].EventName = eventName
        return true
      end
    end
    return false
  end
end

---Update an event race setup
---@param eventGuid string
---@param raceSetup { Route: Route, NumLaps: number, VehicleKeys: string[], EngineKeys: string[] }
---@return boolean
local function UpdateEventRaceSetup(eventGuid, raceSetup)
  local eventSystem = GetEventSystem()

  if eventSystem:IsValid() then
    for i = 1, #eventSystem.Net_Events, 1 do
      if GuidToString(eventSystem.Net_Events[i].EventGuid) == eventGuid then
        eventSystem.Net_Events[i].RaceSetup.NumLaps = raceSetup.NumLaps

        eventSystem.Net_Events[i].RaceSetup.EngineKeys:Empty()
        for index, value in ipairs(raceSetup.EngineKeys) do
          eventSystem.Net_Events[i].RaceSetup.EngineKeys[index] = FName(value)
        end

        eventSystem.Net_Events[i].RaceSetup.VehicleKeys:Empty()
        for index, value in ipairs(raceSetup.VehicleKeys) do
          eventSystem.Net_Events[i].RaceSetup.VehicleKeys[index] = FName(value)
        end

        eventSystem.Net_Events[i].RaceSetup.Route.RouteName = raceSetup.Route.RouteName

        eventSystem.Net_Events[i].RaceSetup.Route.Waypoints:Empty()
        for index, value in ipairs(raceSetup.Route.Waypoints) do
          eventSystem.Net_Events[i].RaceSetup.Route.Waypoints[index] = {
            Translation = value.Location or value.Translation,
            Rotation = value.Rotation,
            Scale3D = value.Scale3D,
          }
        end
        return true
      end
    end
  end

  return false
end

---Change an event status
---@param eventGuid string
---@param state number
local function ChangeEventState(eventGuid, state)
  local gameState = GetMotorTownGameState()

  if gameState:IsValid() then
    if gameState.Net_EventSystem:IsValid() and #gameState.PlayerArray > 0 then
      local PC = gameState.PlayerArray[1]:GetPlayerController()
      ---@cast PC AMotorTownPlayerController

      if not PC:IsValid() then return false end

      for i = 1, #gameState.Net_EventSystem.Net_Events, 1 do
        local event = gameState.Net_EventSystem.Net_Events[i]

        if GuidToString(event.EventGuid) == eventGuid then
          -- Race won't start if there are no players or waypoints
          if #event.Players == 0 or #event.RaceSetup.Route.Waypoints == 0 then
            return false
          end

          ExecuteInGameThread(function()
            -- RPC call doesn't support StructProperty, so were using table instead
            PC:ServerChangeEventState(
              {
                A = event.EventGuid.A,
                B = event.EventGuid.B,
                C = event.EventGuid.C,
                D = event.EventGuid.D
              },
              state
            )
          end)

          return true
        end
      end
    end
  end
  return false
end

---Remove an event
---@param eventGuid string
local function RemoveEvent(eventGuid)
  local gameState = GetMotorTownGameState()

  if gameState:IsValid() then
    if gameState.Net_EventSystem:IsValid() and #gameState.PlayerArray > 0 then
      local PC = gameState.PlayerArray[1]:GetPlayerController()
      ---@cast PC AMotorTownPlayerController

      if not PC:IsValid() then return false end

      for i = 1, #gameState.Net_EventSystem.Net_Events, 1 do
        local event = gameState.Net_EventSystem.Net_Events[i]

        if GuidToString(event.EventGuid) == eventGuid then
          ExecuteInGameThread(function()
            -- RPC call doesn't support StructProperty, so were using table instead
            PC:ServerRemoveEvent(
              {
                A = event.EventGuid.A,
                B = event.EventGuid.B,
                C = event.EventGuid.C,
                D = event.EventGuid.D
              }
            )
          end)
          return true
        end
      end
    end
  end
  return false
end

-- Console command registration

RegisterConsoleCommandHandler("getevents", function(Cmd, CommandParts, Ar)
  LogOutput("INFO", json.stringify(GetEvents()))
  return true
end)

RegisterConsoleCommandHandler("updateeventname", function(Cmd, CommandParts, Ar)
  local eventGuid = table.remove(CommandParts, 1)
  local eventName = table.concat(CommandParts, " ")
  if UpdateEventName(eventGuid, eventName) then
    LogOutput("INFO", "Updated event %s name to %s", eventGuid, eventName)
  end
  return true
end)

-- Register event hooks

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerAddEvent",
  function(PC, eventParam)
    local playerController = PC:get()
    if not playerController:IsValid() then return end
    local event = eventParam:get()

    LogOutput("DEBUG", "New event %s created", GuidToString(event.EventGuid))

    EnqueueWebhookEvent("ServerAddEvent", {
      CharacterGuid = GetPlayerGuid(playerController),
      PlayerId = GetPlayerUniqueId(playerController),
      Event = EventToTable(event),
    })
  end
)

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerChangeEventState",
  function() end, -- empty pre-hook
  function(PC, eventParam, stateParam)
    local playerController = PC:get()
    if not playerController:IsValid() then return end
    local guid = eventParam:get()
    local eventGuid = GuidToString(guid)
    local event = GetEvents(eventGuid)
    if #event == 0 then return end
    EnqueueWebhookEvent("ServerChangeEventState", {
      CharacterGuid = GetPlayerGuid(playerController),
      PlayerId = GetPlayerUniqueId(playerController),
      Event = event[1],
    })
  end
)

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerPassedRaceSection",
  function(PC, eventGuid, sectionIndex, totalTimeSeconds, laptimeSeconds)
    local playerController = PC:get()
    if not playerController:IsValid() then return end

    local data = {
      CharacterGuid = GetPlayerGuid(playerController),
      PlayerId = GetPlayerUniqueId(playerController),
      EventGuid = GuidToString(eventGuid:get()),
      SectionIndex = sectionIndex:get(),
      TotalTimeSeconds = totalTimeSeconds:get(),
      LaptimeSeconds = laptimeSeconds:get()
    }
    LogOutput("DEBUG", "ServerPassedRaceSection: %s", json.stringify(data))

    EnqueueWebhookEvent("ServerPassedRaceSection", data)
  end
)

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerJoinEvent",
  function(PC, eventGuid)
    local playerController = PC:get()
    if not playerController:IsValid() then return end

    local guid = GuidToString(eventGuid:get())

    local data = {
      CharacterGuid = GetPlayerGuid(playerController),
      PlayerId = GetPlayerUniqueId(playerController),
      EventGuid = guid
    }

    LogOutput("DEBUG", "serverJoinEvent: %s", json.stringify(data))

    EnqueueWebhookEvent("ServerJoinEvent", data)
  end,
  function(PC, eventGuid)
    local playerController = PC:get()
    if not playerController:IsValid() then return end
    local guid = GuidToString(eventGuid:get())
    local eventSystem = GetEventSystem()
    if not eventSystem:IsValid() then return end

    for i = 1, #eventSystem.Net_Events do
      local event = eventSystem.Net_Events[i]
      if GuidToString(event.EventGuid) == guid then
        if event.OwnerCharacterId.UniqueNetId:ToString() == "" then
          local uniqueId = GetPlayerUniqueId(playerController)
          local characterGuid = GetPlayerGuid(playerController)
          if uniqueId and characterGuid then
            event.OwnerCharacterId.UniqueNetId = uniqueId
            event.OwnerCharacterId.CharacterGuid = StringToGuid(characterGuid)
            LogOutput("INFO", "Event %s owner set to %s (first joiner)", guid, uniqueId)
          end
        end
        break
      end
    end
  end
)

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerLeaveEvent",
  function(PC, eventGuid)
    local playerController = PC:get()
    if not playerController:IsValid() then return end

    local guid = GuidToString(eventGuid:get())

    local data = {
      CharacterGuid = GetPlayerGuid(playerController),
      PlayerId = GetPlayerUniqueId(playerController),
      EventGuid = guid
    }

    LogOutput("DEBUG", "serverLeaveEvent: %s", json.stringify(data))
    EnqueueWebhookEvent("ServerLeaveEvent", data)
  end,
  function(PC, eventGuid)
    local guid = GuidToString(eventGuid:get())
    local eventSystem = GetEventSystem()
    if not eventSystem:IsValid() then return end

    for i = 1, #eventSystem.Net_Events do
      local event = eventSystem.Net_Events[i]
      if GuidToString(event.EventGuid) == guid then
        if #event.Players == 0 and event.OwnerCharacterId.UniqueNetId:ToString() ~= "" then
          event.OwnerCharacterId.UniqueNetId = ""
          event.OwnerCharacterId.CharacterGuid = StringToGuid(nil)
          LogOutput("INFO", "Event %s owner cleared (last player left)", guid)
        end
        break
      end
    end
  end
)

RegisterHook(
  "/Script/MotorTown.MotorTownPlayerController:ServerRemoveEvent",
  function(PC, eventParam)
    local playerController = PC:get()
    if not playerController:IsValid() then return end
    local event = eventParam:get()
    local eventGuid = GuidToString(event)

    LogOutput("DEBUG", "Event %s removed", eventGuid)

    EnqueueWebhookEvent("ServerRemoveEvent", {
      CharacterGuid = GetPlayerGuid(playerController),
      PlayerId = GetPlayerUniqueId(playerController),
      EventGuid = eventGuid
    })
  end
)

-- HTTP request handlers

---Handle request for all events
---@type RequestPathHandler
local function HandleGetEvents(session)
  local eventGuid = session.pathComponents[2]
  local res = GetEvents(eventGuid)
  if eventGuid and #res == 0 then
    return { message = string.format("Event %s not found", eventGuid) }, nil, 404
  end
  return { data = res }, nil, 200
end

---Handle request for a new event
---@type RequestPathHandler
local function HandleCreateNewEvent(session)
  local content = json.parse(session.content)

  if content then
    if not content.OwnerCharacterId or not content.OwnerCharacterId.UniqueNetId then
      local status, guid = CreateEventWithoutOwner(content)
      if status then
        LogOutput("DEBUG", "Created new event %s (no owner)", guid)
        return { data = GetEvents(guid) }, nil, 201
      end
      return nil, nil, 400
    end

    ---@cast content EventTable
    local status, guid = CreateNewEvent(content)
    if status then
      LogOutput("DEBUG", "Created new event %s", guid)
      return { data = GetEvents(guid) }, nil, 201
    end
  end

  return nil, nil, 400
end

---Handle request for changing an event state
---@type RequestPathHandler
local function HandleChangeEventState(session)
  local eventGuid = session.pathComponents[2]
  local content = json.parse(session.content)

  if type(content) == "table" and content.State then
    if ChangeEventState(eventGuid, content.State) then
      return nil, nil, 204
    end
  end

  return nil, nil, 400
end

---Handle request for all events
---@type RequestPathHandler
local function HandleUpdateEvent(session)
  local eventGuid = session.pathComponents[2]
  local content = json.parse(session.content)

  if content then
    local eventName = content.EventName or nil
    local eventSetup = content.EventSetup or nil

    if eventName then
      if not UpdateEventName(eventGuid, eventName) then
        return nil, nil, 400
      end
    end

    if eventSetup then
      if not UpdateEventRaceSetup(eventGuid, eventSetup) then
        return nil, nil, 400
      end
    end

    return { data = GetEvents(eventGuid) }
  end
  return nil, nil, 400
end

local function HandleJoinEvent(session)
  local eventGuid = session.pathComponents[2]
  local content = json.parse(session.content)

  if type(content) == "table" and content.PlayerId then
    local PC = GetPlayerControllerFromUniqueId(content.PlayerId)
    if PC:IsValid() then
      ExecuteInGameThread(function()
        PC:ServerJoinEvent(StringToGuid(eventGuid))
      end)
      return nil, nil, 204
    end
  end
  return nil, nil, 400
end

local function HandleLeaveEvent(session)
  local eventGuid = session.pathComponents[2]
  local content = json.parse(session.content)

  if type(content) == "table" and content.PlayerId then
    local PC = GetPlayerControllerFromUniqueId(content.PlayerId)
    if PC:IsValid() then
      ExecuteInGameThread(function()
        PC:ServerLeaveEvent(StringToGuid(eventGuid))
      end)
      return nil, nil, 204
    end
  end
  return nil, nil, 400
end

---Handle request for event removal
---@type RequestPathHandler
local function HandleRemoveEvent(session)
  local eventGuid = session.pathComponents[2]

  if RemoveEvent(eventGuid) then
    return nil, nil, 204
  end
  return nil, nil, 400
end

return {
  GetEvents = GetEvents,
  HandleGetEvents = HandleGetEvents,
  HandleUpdateEvent = HandleUpdateEvent,
  HandleCreateNewEvent = HandleCreateNewEvent,
  HandleChangeEventState = HandleChangeEventState,
  HandleRemoveEvent = HandleRemoveEvent,
  HandleJoinEvent = HandleJoinEvent,
  HandleLeaveEvent = HandleLeaveEvent,
}
