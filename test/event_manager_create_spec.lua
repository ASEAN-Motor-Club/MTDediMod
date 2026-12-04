-- Regression harness for the event-create path (prod 2026-11-27 TArray OOR).
-- Runs with plain Lua 5.4:  lua test/event_manager_create_spec.lua
-- Stubs the UE4SS globals, loads the real Scripts/EventManager.lua and drives
-- the exported HandleCreateNewEvent through the two race conditions that
-- produced "TArray index out of range" and silent wrong-event writes.

local scriptDir = (arg and arg[0] and arg[0]:match("^(.*)/[^/]+$")) or "."
local root = scriptDir .. "/.."
package.path = root .. "/Scripts/?.lua;" .. package.path

local validStub = {}
validStub.IsValid = function() return true end
validStub.IsA = function() return true end
setmetatable(validStub, { __index = function() return function() return validStub end end })

package.preload["UEHelpers"] = function()
  return {
    GetGameInstance = function() return validStub end,
    GetPlayerController = function() return validStub end,
    GetGameStateBase = function() return validStub end,
    GetKismetSystemLibrary = function() return validStub end,
    GetKismetMathLibrary = function() return validStub end,
  }
end
package.preload["socket"] = function()
  return {
    sleep = function() end,
    gettime = function() return os.clock() end,
    bind = function() return { getsockname = function() return "127.0.0.1", 0 end, settimeout = function() end, accept = function() return nil end } end,
    select = function() return nil, nil, "timeout" end,
  }
end
package.preload["mime"] = function() return { b64 = function(s) return s end } end

function RequireSafe(name)
  if name == "cjson" then return nil end -- JsonParser has a pure-Lua fallback
  return require(name)
end
function RegisterHook(...) end
function RegisterConsoleCommandHandler(...) end
function RegisterKeyBind(...) end
function LogOutput(...) end
-- Queue-aware stub: the mod schedules follow-up work on the game thread.
-- When gameThreadQueue is a table the callbacks are captured instead of run,
-- so a spec can simulate a concurrent Net_Events mutation (or a player logout)
-- between the request and the tick.
local gameThreadQueue = nil
function ExecuteInGameThread(fn)
  if gameThreadQueue then
    gameThreadQueue[#gameThreadQueue + 1] = fn
    return
  end
  fn()
end
local function flushGameThread()
  local q = gameThreadQueue
  gameThreadQueue = nil
  local n = 0
  for _, fn in ipairs(q or {}) do fn(); n = n + 1 end
  return n
end
local webhooks = {}
local serverAddEventCalls = 0
local serverSetRaceSetupCalls = 0
function EnqueueWebhookEvent(name, data)
  webhooks[#webhooks + 1] = { name = name, data = data }
end
function GetPlayerGuid(...) return "E603C74946EFF3F8834C9AAB3D0E3181" end
function GetPlayerUniqueId(...) return "76561198378447512" end
function CreateInvalidObject()
  return setmetatable({}, { __index = function() return function() end end })
end
function StaticFindObject(...) return {} end
Key = setmetatable({}, { __index = function(_, k) return k end })
ModifierKey = setmetatable({}, { __index = function(_, k) return k end })

local function newArray(init)
  return setmetatable(init or {}, {
    __index = {
      Empty = function(a) for i = #a, 1, -1 do a[i] = nil end end,
      ForEach = function(a, fn)
        for i, v in ipairs(a) do fn(i - 1, { get = function() return v end }) end
      end,
    },
  })
end

-- Matches the engine: a Players array element read back from the game exposes
-- PlayerName as an FString-like object with :ToString(), never a raw string.
local function playerArray()
  local a = newArray()
  setmetatable(a, {
    __index = getmetatable(a).__index,
    __newindex = function(t, k, v)
      if type(k) == "number" and type(v) == "table" then
        if type(v.PlayerName) == "string" then v.PlayerName = gstr(v.PlayerName) end
        if type(v.CharacterId) == "table" and type(v.CharacterId.UniqueNetId) == "string" then
          v.CharacterId.UniqueNetId = gstr(v.CharacterId.UniqueNetId)
        end
        -- TArray<FMTLapTime>: expose :ForEach like the engine does.
        if type(v.LapTimes) == "table" and not getmetatable(v.LapTimes) then
          v.LapTimes = newArray(v.LapTimes)
        end
        -- UE struct fields the payload does not set come back zero-initialised,
        -- never nil. Mirror that so a partial entry serialises like the engine's.
        v.Rank = v.Rank or 0
        v.SectionIndex = v.SectionIndex or 0
        v.Laps = v.Laps or 0
        v.BestLapTime = v.BestLapTime or 0
        v.LastSectionTotalTimeSeconds = v.LastSectionTotalTimeSeconds or 0
        v.Reward_RacingExp = v.Reward_RacingExp or 0
        v.Reward_Money = v.Reward_Money or { IsValid = function() return false end }
      end
      rawset(t, k, v)
    end,
  })
  return a
end

function gstr(s)
  return setmetatable({}, { __index = { ToString = function() return s end } })
end
function FName(s) return gstr(s) end

-- Real Helpers.lua semantics: StringToGuid returns a PLAIN Lua table, and
-- GuidToString maps plain tables to "0000". A native FGuid (produced when a
-- table is assigned into a UE TArray) renders the real 32-hex string.
local function guid(s) return { __nativeGuid = true, str = s } end
local function nativeGuid(t)
  if type(t) == "table" and t.A and not t.__nativeGuid then
    return { __nativeGuid = true, str = string.format("%08x%08x%08x%08x", t.A, t.B, t.C, t.D):upper() }
  end
  return t
end
local function guidString(t)
  if type(t) == "table" and t.A then
    return string.format("%08x%08x%08x%08x", t.A, t.B, t.C, t.D):upper()
  end
  if type(t) == "table" and t.str then return t.str end
  return "00000000000000000000000000000000"
end
function StringToGuid(s)
  local p = {}
  for i = 1, 32, 8 do p[#p+1] = tonumber((s or "00000000000000000000000000000000"):sub(i, i+7), 16) end
  return { A=p[1], B=p[2], C=p[3], D=p[4] }
end
function GuidToString(g)
  if type(g) == "table" and g.__nativeGuid then return g.str end
  return "0000"
end

-- Helpers.lua supplies CharacterIdToTable / RewardToTable / RouteToTable.
dofile(root .. "/Scripts/Helpers.lua")
-- Re-assert realistic stubs after Helpers.lua redefines GuidToString.
function StringToGuid(s)
  local p = {}
  for i = 1, 32, 8 do p[#p+1] = tonumber((s or "00000000000000000000000000000000"):sub(i, i+7), 16) end
  return { A=p[1], B=p[2], C=p[3], D=p[4] }
end
function GuidToString(g)
  if type(g) == "table" and g.__nativeGuid then return g.str end
  return "0000"
end
-- Skip FVector/FQuat ToString conversion; this harness tests index selection.
TransformToTable = function(t)
  return { Location = t.Translation, Rotation = t.Rotation, Scale3D = t.Scale3D }
end
RouteToTable = function(route)
  local name = route.RouteName
  if type(name) == "table" and name.ToString then name = name:ToString() end
  return { RouteName = name or "", Waypoints = {} }
end

local netEvents = newArray()
local addBehavior = "append" -- append | defer | insert-first

local noReward = { IsValid = function() return false end }
local function fullGameEvent(guidStr, name)
  return {
    EventGuid = guid(guidStr),
    EventName = gstr(name),
    EventType = 1,
    OwnerCharacterId = {
      CharacterGuid = guid("E603C74946EFF3F8834C9AAB3D0E3181"),
      UniqueNetId = gstr("76561198378447512"),
    },
    Players = playerArray(),
    bInCountdown = false,
    State = 1,
    Reward_Money = noReward,
    RaceSetup = {
      NumLaps = 0,
      EngineKeys = newArray(),
      VehicleKeys = newArray(),
      Route = { RouteName = gstr(""), Waypoints = newArray() },
    },
    CaptureTheFlagSetup = { ScoreToWin = 0, Route = {}, Slowness = 0 },
  }
end

-- Simulate UE TArray<FMTEvent> struct marshalling when assigning a plain Lua table
-- into Net_Events: FGuid becomes native FGuid, FStrings get :ToString(), TArrays
-- get :Empty()/:ForEach(). In "insert-first" mode, also simulate a concurrent
-- reorder placing the newly appended event at index 1.
local function marshalEvent(v)
  if type(v) ~= "table" then return v end
  if type(v.EventGuid) == "table" and v.EventGuid.__nativeGuid then
    return v
  end
  local shaped = fullGameEvent(guidString(v.EventGuid), type(v.EventName) == "string" and v.EventName or "")
  shaped.EventType = v.EventType or 1
  if v.OwnerCharacterId then
    shaped.OwnerCharacterId = {
      CharacterGuid = nativeGuid(v.OwnerCharacterId.CharacterGuid),
      UniqueNetId = type(v.OwnerCharacterId.UniqueNetId) == "string"
        and gstr(v.OwnerCharacterId.UniqueNetId)
        or v.OwnerCharacterId.UniqueNetId,
    }
  end
  shaped.bInCountdown = v.bInCountdown or false
  shaped.State = v.State or 1
  return shaped
end

setmetatable(netEvents, { __index = getmetatable(netEvents).__index, __newindex = function(t, k, v)
  if type(k) == "number" and v ~= nil then
    local shaped = marshalEvent(v)
    if addBehavior == "insert-first" and not (type(v.EventGuid) == "table" and v.EventGuid.__nativeGuid) then
      for i = #t, 1, -1 do
        rawset(t, i + 1, rawget(t, i))
      end
      rawset(t, 1, shaped)
      return
    end
    rawset(t, k, shaped)
    return
  end
  rawset(t, k, v)
end })

local EventSystem = {}
function EventSystem:IsValid() return true end
function EventSystem:IsA() return true end
EventSystem.Net_Events = netEvents
function GetMotorTownGameState()
  return { IsValid = function() return true end, Net_EventSystem = EventSystem }
end

local PC = {}
local pcValid = true
function PC:IsValid() return pcValid end
function PC:ServerAddEvent(evt)
  serverAddEventCalls = serverAddEventCalls + 1
  if addBehavior == "defer" then return end
  local shaped = fullGameEvent(guidString(evt.EventGuid), "AMC Test")
  shaped.RaceSetup.NumLaps = evt.RaceSetup.NumLaps
  if addBehavior == "insert-first" then
    table.insert(netEvents, 1, shaped)
  else
    netEvents[#netEvents + 1] = shaped
  end
end
local lastRaceSetupArg = nil
function PC:ServerSetEventRaceSetup(guid, setup)
  serverSetRaceSetupCalls = serverSetRaceSetupCalls + 1
  lastRaceSetupArg = setup
end
function GetPlayerControllerFromUniqueId(...) return PC end

local EM = dofile(root .. "/Scripts/EventManager.lua")
local json = require("JsonParser")

local GUID = "5B11926A45D1869C3AA6309F3F564829"
local payload = {
  EventGuid = GUID,
  EventName = "AMC Test",
  EventType = 1,
  OwnerCharacterId = {
    CharacterGuid = "E603C74946EFF3F8834C9AAB3D0E3181",
    UniqueNetId = "76561198378447512",
  },
  RaceSetup = {
    NumLaps = 2,
    VehicleKeys = { "Veh_01" },
    EngineKeys = { "Eng_01" },
    Route = {
      RouteName = "Test Route",
      Waypoints = {
        {
          Translation = { X = 1, Y = 2, Z = 3 },
          Rotation = { X = 0, Y = 0, Z = 0, W = 1 },
          Scale3D = { X = 1, Y = 1, Z = 10 },
        },
      },
    },
  },
}
local session = { content = json.stringify(payload), pathComponents = {} }

local function reset(count)
  addBehavior = "append"
  webhooks = {}
  serverAddEventCalls = 0
  serverSetRaceSetupCalls = 0
  lastRaceSetupArg = nil
  pcValid = true
  gameThreadQueue = nil
  for i = #netEvents, 1, -1 do rawset(netEvents, i, nil) end
  for i = 1, count do
    rawset(netEvents, i, fullGameEvent(string.format("%032X", i), "Existing " .. i))
  end
end

local function toStr(v)
  if type(v) == "string" then return v end
  if type(v) == "table" and v.ToString then return v:ToString() end
  return tostring(v)
end

local failures = 0
local function check(name, cond)
  print((cond and "PASS " or "FAIL ") .. name)
  if not cond then failures = failures + 1 end
end

-- 1. Empty server, direct append: setup and webhook must land on the created event.
reset(0)
addBehavior = "append"
local ok1, body1, _, code1 = pcall(function() return EM.HandleCreateNewEvent(session) end)
check("append create returns 201", ok1 and code1 == 201)
check("append created exactly 1 event", #netEvents == 1)
check("append setup on created event", toStr(netEvents[1].RaceSetup.Route.RouteName) == "Test Route")
check("append NumLaps applied", netEvents[1].RaceSetup.NumLaps == 2)
check("append VehicleKeys 1-based", toStr(netEvents[1].RaceSetup.VehicleKeys[1]) == "Veh_01" and netEvents[1].RaceSetup.VehicleKeys[0] == nil)
check("append EngineKeys 1-based", toStr(netEvents[1].RaceSetup.EngineKeys[1]) == "Eng_01" and netEvents[1].RaceSetup.EngineKeys[0] == nil)
check("append Waypoints 1-based", netEvents[1].RaceSetup.Route.Waypoints[1] ~= nil and netEvents[1].RaceSetup.Route.Waypoints[0] == nil)
check("append emits ServerAddEvent webhook with RaceSetup", #webhooks == 1 and webhooks[1].name == "ServerAddEvent" and webhooks[1].data.Event.RaceSetup.NumLaps == 2)
check("append calls ServerSetEventRaceSetup for valid PC", serverSetRaceSetupCalls == 1)
check("append response contains created event", ok1 and type(body1) == "table" and #body1.data == 1 and body1.data[1].EventGuid == GUID)
-- The guid tables differ between the engine and the stubs (Helpers.StringToGuid
-- is a plain table), so assert the identity the backend actually keys on plus
-- the presence of the guid field and the display name.
check("append auto-joins the owner", #netEvents[1].Players == 1
  and toStr(netEvents[1].Players[1].CharacterId.UniqueNetId) == payload.OwnerCharacterId.UniqueNetId
  and netEvents[1].Players[1].CharacterId.CharacterGuid ~= nil
  and netEvents[1].Players[1].PlayerName ~= nil)
check("append does not double-join the owner", #netEvents[1].Players == 1)

-- 2. Deferred PC:ServerAddEvent (the prod 2026-12-04 failure):
-- PC:ServerAddEvent does not append synchronously, but direct Net_Events append
-- succeeds with 201 and applies RaceSetup on the guid-matched event.
reset(0)
addBehavior = "defer"
local ok2, body2, _, code2 = pcall(function() return EM.HandleCreateNewEvent(session) end)
check("deferred add does not throw", ok2 == true)
check("deferred add returns 201", ok2 and code2 == 201)
check("deferred add creates event in Net_Events", #netEvents == 1 and GuidToString(netEvents[1].EventGuid) == GUID)
check("deferred add applies RaceSetup on guid-matched event", toStr(netEvents[1].RaceSetup.Route.RouteName) == "Test Route" and netEvents[1].RaceSetup.NumLaps == 2)
check("deferred add does not rely on PC:ServerAddEvent", serverAddEventCalls == 0)
check("deferred add emits ServerAddEvent webhook", #webhooks == 1 and webhooks[1].name == "ServerAddEvent")
check("deferred add response contains created event", ok2 and type(body2) == "table" and #body2.data == 1 and body2.data[1].EventGuid == GUID)

-- 3. Concurrent insert at index 1: setup must follow the GUID, not #Net_Events.
reset(2)
addBehavior = "insert-first"
local ok3, _, _, code3 = pcall(function() return EM.HandleCreateNewEvent(session) end)
check("insert-first create returns 201", ok3 and code3 == 201)
check("setup on guid-matched event[1]", toStr(netEvents[1].RaceSetup.Route.RouteName) == "Test Route" and netEvents[1].RaceSetup.NumLaps == 2)
check("existing event[2] untouched", toStr(netEvents[2].RaceSetup.Route.RouteName) == "")
check("existing event[3] untouched", toStr(netEvents[3].RaceSetup.Route.RouteName) == "")

-- 4. Waypoint Location -> Translation mapping on owner create path.
reset(0)
local locPayload = {
  EventGuid = GUID,
  EventName = "Location Mapping Test",
  EventType = 1,
  OwnerCharacterId = payload.OwnerCharacterId,
  RaceSetup = {
    NumLaps = 3,
    VehicleKeys = {},
    EngineKeys = {},
    Route = {
      RouteName = "Loc Route",
      Waypoints = {
        {
          Location = { X = 10, Y = 20, Z = 30 },
          Rotation = { X = 0, Y = 0, Z = 0, W = 1 },
          Scale3D = { X = 1, Y = 1, Z = 10 },
        },
      },
    },
  },
}
local ok4, _, _, code4 = pcall(function()
  return EM.HandleCreateNewEvent({ content = json.stringify(locPayload), pathComponents = {} })
end)
check("location waypoint create returns 201", ok4 and code4 == 201)
check("location mapped to Translation at index 1", netEvents[1].RaceSetup.Route.Waypoints[1].Translation.X == 10 and netEvents[1].RaceSetup.Route.Waypoints[0] == nil)

-- 5. Ownerless create path stays consistent.
reset(0)
local ownerlessPayload = {
  EventGuid = GUID,
  EventName = "Ownerless Test",
  EventType = 1,
  RaceSetup = payload.RaceSetup,
}
local ok5, _, _, code5 = pcall(function()
  return EM.HandleCreateNewEvent({ content = json.stringify(ownerlessPayload), pathComponents = {} })
end)
check("ownerless create returns 201", ok5 and code5 == 201)
check("ownerless setup applied", toStr(netEvents[1].RaceSetup.Route.RouteName) == "Test Route" and netEvents[1].RaceSetup.NumLaps == 2)
check("ownerless emits ServerAddEvent webhook", #webhooks == 1 and webhooks[1].name == "ServerAddEvent")
check("ownerless does not invent a Player row", #netEvents[1].Players == 0)

-- 6. Queued game-thread callback: the index must be re-resolved when the tick
--    finally runs (a concurrent insert reorders Net_Events in between), and a
--    PC that went invalid (owner logged out) must be skipped, not thrown at.
reset(0)
gameThreadQueue = {}
local ok6, _, _, code6 = pcall(function() return EM.HandleCreateNewEvent(session) end)
check("queued create returns 201", ok6 and code6 == 201)
check("queued callback not run synchronously", serverSetRaceSetupCalls == 0)
-- simulate a concurrent insert at index 1 before the queued tick
local concurrent = fullGameEvent("ABCDEF0123456789ABCDEF0123456789", "Concurrent")
for i = #netEvents, 1, -1 do rawset(netEvents, i + 1, rawget(netEvents, i)) end
rawset(netEvents, 1, concurrent)
pcValid = false
check("queued tick flushed", flushGameThread() == 1)
check("queued callback skips invalid PC", serverSetRaceSetupCalls == 0 and lastRaceSetupArg == nil)
-- Same callback with a live PC: it must target the guid-matched entry, which
-- is no longer at index 1 after the reorder.
pcValid = true
lastRaceSetupArg = nil
gameThreadQueue = {}
local ok7, _, _, code7 = pcall(function() return EM.HandleCreateNewEvent(session) end)
for i = #netEvents, 1, -1 do rawset(netEvents, i + 1, rawget(netEvents, i)) end
rawset(netEvents, 1, concurrent)
flushGameThread()
check("queued callback re-resolves index after reorder",
  ok7 and code7 == 201 and serverSetRaceSetupCalls == 1
  and lastRaceSetupArg ~= nil
  and toStr(lastRaceSetupArg.Route.RouteName) == "Test Route"
  and lastRaceSetupArg.NumLaps == 2)

print(failures == 0 and "RESULT: OK" or ("RESULT: FAIL (" .. failures .. ")"))
os.exit(failures == 0 and 0 or 1)
