-- Standalone unit tests for CompanyManager boot whitelist config & target resolution.
-- Run: lua tests/test_company_autospawn.lua

package.path = "Scripts/?.lua;" .. package.path

_G.RequireSafe = function() return nil end
_G.LogOutput = function() end
_G.GuidToString = function() return "00000000000000000000000000000000" end
_G.CharacterIdToTable = function() return {} end
_G.RegisterHook = function() return true end
_G.FindAllOf = function() return {} end
_G.IsValid = function() return false end
_G.ExecuteInGameThreadWithDelay = function() end
_G.ExecuteInGameThreadSync = function(fn) fn() end

package.preload["VehicleManager"] = function() return {} end
package.preload["CharacterManager"] = function() return {} end

local CompanyManager = require("CompanyManager")
local BuildBootAutoSpawnConfig = assert(CompanyManager.BuildBootAutoSpawnConfig, "BuildBootAutoSpawnConfig missing")
local ResolveSpawnTargets = assert(CompanyManager.ResolveSpawnTargets, "ResolveSpawnTargets missing")

local function MakeEnv(tbl)
  return function(k) return tbl[k] end
end

local G1 = "0AAB7CEE4DF7C22C1C256287E80244E6"
local G1_DASHED = "0aab7cee-4df7-c22c-1c25-6287e80244e6"
local G2 = "11111111222222223333333344444444"
local ROUTE_OK = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
local ROUTE_ZERO = "00000000000000000000000000000000"

local mockCorps = {
  {
    guid = G1,
    name = "Corp One",
    vehicles = {
      { vehicleId = 3, vehicleKey = "K3", vehicleName = "V3", routeGuid = ROUTE_ZERO, isSpawned = false, hasOwnData = true, vehicleState = 1 },
      { vehicleId = 1, vehicleKey = "K1", vehicleName = "V1", routeGuid = ROUTE_OK,   isSpawned = false, hasOwnData = true, vehicleState = 1 },
      { vehicleId = 2, vehicleKey = "K2", vehicleName = "V2", routeGuid = ROUTE_OK,   isSpawned = false, hasOwnData = true, vehicleState = 1 },
    },
  },
  {
    guid = G2,
    name = "Corp Two",
    vehicles = {
      { vehicleId = 10, vehicleKey = "K10", vehicleName = "V10", routeGuid = ROUTE_OK,   isSpawned = false, hasOwnData = true, vehicleState = 1 },
      { vehicleId = 11, vehicleKey = "K11", vehicleName = "V11", routeGuid = ROUTE_ZERO, isSpawned = false, hasOwnData = true, vehicleState = 1 },
    },
  },
}

_G.MTListCorporations = function()
  return mockCorps
end

-- 1. Compact MOD_AUTO_SPAWN_TARGETS with dashed GUID + unsorted IDs + whole-company target
do
  local cfg, err = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = G1_DASHED .. ":3,1; " .. G2,
  }))
  assert(cfg and not err, "compact targets failed: " .. tostring(err))
  assert(not cfg.empty, "compact targets should not be empty")
  assert(#cfg.spawnOpts.targets == 2, "expected 2 targets")
  local resolved, rerr, code = ResolveSpawnTargets(cfg.spawnOpts)
  assert(resolved and code == 200, "ResolveSpawnTargets failed: " .. tostring(rerr))
  -- Expect Corp One vids [1, 3] (sorted, explicit unrouted 3 included) and Corp Two vid [10] (routed only)
  assert(#resolved.queue == 3, "expected 3 queued vehicles, got " .. tostring(#resolved.queue))
  assert(resolved.queue[1].guid == G1 and resolved.queue[1].vehicleId == 1, "expected G1 vid 1 first")
  assert(resolved.queue[2].guid == G1 and resolved.queue[2].vehicleId == 3, "expected G1 vid 3 second")
  assert(resolved.queue[3].guid == G2 and resolved.queue[3].vehicleId == 10, "expected G2 vid 10 third")
end

-- 2. MOD_AUTO_SPAWN_ONLY_ROUTED=1 enforces routed-only even when vehicleIds are explicit
do
  local cfg, err = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = G1 .. ":3,1",
    MOD_AUTO_SPAWN_ONLY_ROUTED = "1",
  }))
  assert(cfg and not err, tostring(err))
  local resolved = ResolveSpawnTargets(cfg.spawnOpts)
  assert(#resolved.queue == 1 and resolved.queue[1].vehicleId == 1, "expected only routed vid 1")
end

-- 3. MOD_AUTO_SPAWN_ONLY_ROUTED=0 allows unrouted vehicles everywhere
do
  local cfg, err = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_COMPANY_GUIDS = G2,
    MOD_AUTO_SPAWN_ONLY_ROUTED = "0",
  }))
  assert(cfg and not err, tostring(err))
  local resolved = ResolveSpawnTargets(cfg.spawnOpts)
  assert(#resolved.queue == 2, "expected both G2 vehicles when onlyRouted=0")
end

-- 4. JSON MOD_AUTO_SPAWN_TARGETS valid, empty [], and malformed fail-closed
do
  local cfg, err = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = string.format("[{\"companyGuid\":\"%s\",\"vehicleIds\":[2]}]", G1),
  }))
  assert(cfg and not cfg.empty, tostring(err))
  local resolved = ResolveSpawnTargets(cfg.spawnOpts)
  assert(#resolved.queue == 1 and resolved.queue[1].vehicleId == 2)

  local emptyCfg, emptyErr = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = "[]",
  }))
  assert(emptyCfg and emptyCfg.empty and not emptyErr, "[] should return empty=true")

  local skipCfg = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = string.format("[{\"companyGuid\":\"%s\",\"vehicleIds\":[]}]", G1),
  }))
  assert(skipCfg and skipCfg.empty, "empty vehicleIds=[] should result in empty=true rather than spawning whole company")

  local badCfg, badErr = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = "[{\"companyGuid\":\"NOT_A_GUID\"}]",
  }))
  assert(not badCfg and badErr, "malformed GUID in JSON targets must fail closed")

  local badCompact, badCompactErr = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_TARGETS = G1 .. ":",
  }))
  assert(not badCompact and badCompactErr, "trailing colon with no IDs must fail closed")
end

-- 5. MOD_AUTO_SPAWN_CONFIG_FILE: object, array, empty, missing, invalid JSON
do
  local files = {
    ["/tmp/good-obj.json"] = string.format("{\"targets\":[{\"companyGuid\":\"%s\",\"vehicleIds\":[1]}],\"delayMs\":20000}", G1),
    ["/tmp/good-arr.json"] = string.format("[{\"companyGuid\":\"%s\",\"vehicleIds\":[10,11],\"onlyRouted\":false}]", G2),
    ["/tmp/empty.json"] = "{\"targets\":[]}",
    ["/tmp/no-filter.json"] = "{\"delayMs\":20000}",
    ["/tmp/bad.json"] = "{not-json",
  }
  local function readMock(p)
    if not files[p] then return nil, "ENOENT" end
    return files[p], nil
  end

  local cfgObj, errObj = BuildBootAutoSpawnConfig(MakeEnv({ MOD_AUTO_SPAWN_CONFIG_FILE = "/tmp/good-obj.json" }), readMock)
  assert(cfgObj and not cfgObj.empty and cfgObj.bootDelayMs == 20000, tostring(errObj))
  assert(#ResolveSpawnTargets(cfgObj.spawnOpts).queue == 1)

  local cfgArr, errArr = BuildBootAutoSpawnConfig(MakeEnv({ MOD_AUTO_SPAWN_CONFIG_FILE = "/tmp/good-arr.json" }), readMock)
  assert(cfgArr and not cfgArr.empty, tostring(errArr))
  assert(#ResolveSpawnTargets(cfgArr.spawnOpts).queue == 2)

  local cfgEmpty = BuildBootAutoSpawnConfig(MakeEnv({ MOD_AUTO_SPAWN_CONFIG_FILE = "/tmp/empty.json" }), readMock)
  assert(cfgEmpty and cfgEmpty.empty)

  local cfgNoFilter, errNoFilter = BuildBootAutoSpawnConfig(MakeEnv({ MOD_AUTO_SPAWN_CONFIG_FILE = "/tmp/no-filter.json" }), readMock)
  assert(not cfgNoFilter and errNoFilter)

  local cfgMissing, errMissing = BuildBootAutoSpawnConfig(MakeEnv({ MOD_AUTO_SPAWN_CONFIG_FILE = "/tmp/missing.json" }), readMock)
  assert(not cfgMissing and errMissing)

  local cfgBad, errBad = BuildBootAutoSpawnConfig(MakeEnv({ MOD_AUTO_SPAWN_CONFIG_FILE = "/tmp/bad.json" }), readMock)
  assert(not cfgBad and errBad)
end

-- 6. MOD_AUTO_SPAWN_COMPANY_GUIDS + MOD_AUTO_SPAWN_VEHICLE_IDS strict validation
do
  local cfg, err = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_COMPANY_GUIDS = G1,
    MOD_AUTO_SPAWN_VEHICLE_IDS = "2, 1",
  }))
  assert(cfg and not cfg.empty, tostring(err))
  local resolved = ResolveSpawnTargets(cfg.spawnOpts)
  assert(#resolved.queue == 2 and resolved.queue[1].vehicleId == 1 and resolved.queue[2].vehicleId == 2)

  local badGuids, badGuidsErr = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_COMPANY_GUIDS = G1 .. ",BADGUID",
  }))
  assert(not badGuids and badGuidsErr)

  local badIds, badIdsErr = BuildBootAutoSpawnConfig(MakeEnv({
    MOD_AUTO_SPAWN_VEHICLE_IDS = "1,nope",
  }))
  assert(not badIds and badIdsErr)
end

print("test_company_autospawn: ALL PASSED")
