-- Behaviour of POST /world_vehicles/:class/decal (HandleSetWorldVehicleDecal).
--
-- The route used to resolve vehicles with FindAllOf(className) — a full
-- GUObjectArray scan worth ~100–325 ms of GameThread per call — and re-converted
-- the decal payload once per vehicle. It now filters the runtime vehicle
-- registry (GameState.Vehicles) and converts the payload once.
--
-- The handler is extracted from Scripts/VehicleManager.lua and loaded with a
-- sandboxed environment so the assertions run against the real code without
-- pulling the whole module (and its game-runtime requires) into busted.

local source_path = "Scripts/VehicleManager.lua"
local handle = assert(io.open(source_path, "r"))
local src = handle:read("*a")
handle:close()

local start_at = assert(src:find("local function IsUsableUObject", 1, true))
local end_at = assert(src:find("local function HandleSetPlayerVehicleDecal", start_at, true))
local body = src:sub(start_at, end_at - 1)

-- ---------------------------------------------------------------- fakes
local function makeArray(items)
  local arr = items or {}
  function arr:IsValid() return true end
  function arr:Empty() for i = #arr, 1, -1 do arr[i] = nil end end
  return arr
end

local function makeClass(name)
  return {
    IsValid = function() return true end,
    GetFName = function() return { ToString = function() return name end } end,
  }
end

local function makeVehicle(class_name, opts)
  opts = opts or {}
  local vehicle = {
    bForSale = opts.forSale or false,
    setDecalCalls = 0,
    customCalls = 0,
  }
  function vehicle:IsValid() return opts.valid ~= false end
  function vehicle:IsActorBeingDestroyed() return opts.destroyed or false end
  function vehicle:GetClass() return makeClass(class_name) end
  function vehicle:GetFullName() return class_name .. ":PersistentLevel" end
  function vehicle:ServerSetDecal(_) self.setDecalCalls = self.setDecalCalls + 1 end
  vehicle.Net_Decal = {
    IsValid = function() return true end,
    DecalLayers = makeArray(),
  }
  vehicle.Customization = {
    IsValid = function() return true end,
    BodyMaterialIndex = 0,
    BodyColors = makeArray(),
  }
  return vehicle
end

local function makeEnv(vehicles_by_class, opts)
  opts = opts or {}
  local calls = { findAll = 0, toDecal = 0, logs = {} }

  local gameState = {
    IsValid = function() return opts.gameStateValid ~= false end,
    Vehicles = makeArray(opts.registry or {}),
  }

  local env = {
    json = {
      parse = function(text) return opts.payload end,
    },
    GetMotorTownGameState = function() return gameState end,
    IsUObjectSafe = function(obj) return obj ~= nil and obj.__unsafe ~= true end,
    FindAllOf = function(className)
      calls.findAll = calls.findAll + 1
      return vehicles_by_class[className] or {}
    end,
    TableToVehicleDecal = function(decal)
      calls.toDecal = calls.toDecal + 1
      return { DecalLayers = decal.DecalLayers or {} }
    end,
    ApplyPartsToVehicle = function(vehicle, parts)
      if opts.partsError then error(opts.partsError, 0) end
      vehicle.partsApplied = parts
      return true
    end,
    FName = function(s) return s end,
    LogOutput = function(level, fmt, ...) calls.logs[#calls.logs + 1] = { level = level, fmt = fmt } end,
    os = { clock = function() return 0 end },
  }
  setmetatable(env, { __index = _G })

  local chunk = assert(load(body .. "\nreturn HandleSetWorldVehicleDecal", "vm_decal", "t", env))
  return chunk(), calls
end

local function session(className, content)
  return { pathComponents = { "world_vehicles", className, "decal" }, content = content or "{}" }
end

local decal_payload = { decal = { DecalLayers = { { DecalKey = "stripes" } } } }

-- ---------------------------------------------------------------- specs
describe("HandleSetWorldVehicleDecal", function()
  it("applies the decal only to vehicles of the requested class", function()
    local target_a = makeVehicle("Vamos3_C")
    local target_b = makeVehicle("Vamos3_C")
    local other = makeVehicle("Hana_C")
    local handler = makeEnv({}, { payload = decal_payload, registry = { target_a, other, target_b } })

    local result, _, status = handler(session("Vamos3_C"))

    assert.are.equal(200, status)
    assert.are.equal(1, target_a.setDecalCalls)
    assert.are.equal(1, target_b.setDecalCalls)
    assert.are.equal(0, other.setDecalCalls)
    assert.are.equal(2, result.applied)
    assert.are.equal(2, result.matched)
  end)

  it("never scans the object array when the runtime registry has the class", function()
    local target = makeVehicle("Vamos3_C")
    local handler, calls = makeEnv({}, { payload = decal_payload, registry = { target } })

    handler(session("Vamos3_C"))

    assert.are.equal(0, calls.findAll)
    assert.are.equal(1, target.setDecalCalls)
  end)

  it("converts the decal payload once, not once per vehicle", function()
    local vehicles = { makeVehicle("Vamos3_C"), makeVehicle("Vamos3_C"), makeVehicle("Vamos3_C") }
    local handler, calls = makeEnv({}, { payload = decal_payload, registry = vehicles })

    handler(session("Vamos3_C"))

    for _, vehicle in ipairs(vehicles) do
      assert.are.equal(1, vehicle.setDecalCalls)
    end
    assert.are.equal(1, calls.toDecal)
  end)

  it("leaves for-sale (dealer display) vehicles alone", function()
    local display = makeVehicle("Vamos3_C", { forSale = true })
    local world = makeVehicle("Vamos3_C")
    local handler = makeEnv({}, { payload = decal_payload, registry = { display, world } })

    local result = handler(session("Vamos3_C"))

    assert.are.equal(0, display.setDecalCalls)
    assert.are.equal(1, world.setDecalCalls)
    assert.are.equal(1, result.applied)
    assert.are.equal(2, result.matched)
  end)

  it("skips invalid and mid-destruction vehicles", function()
    local pending_kill = makeVehicle("Vamos3_C", { destroyed = true })
    local invalid = makeVehicle("Vamos3_C", { valid = false })
    local good = makeVehicle("Vamos3_C")
    local handler = makeEnv({}, { payload = decal_payload, registry = { pending_kill, invalid, good } })

    handler(session("Vamos3_C"))

    assert.are.equal(0, pending_kill.setDecalCalls)
    assert.are.equal(0, invalid.setDecalCalls)
    assert.are.equal(1, good.setDecalCalls)
  end)

  it("falls back to one object-array scan when the class is not registered yet", function()
    local late = makeVehicle("Vamos3_C")
    local handler, calls = makeEnv({ Vamos3_C = { late } }, { payload = decal_payload, registry = {} })

    local result = handler(session("Vamos3_C"))

    assert.are.equal(1, calls.findAll)
    assert.are.equal(1, late.setDecalCalls)
    assert.are.equal(1, result.applied)
  end)

  it("still surfaces a parts failure as a non-2xx so the caller retries", function()
    local target = makeVehicle("Vamos3_C")
    local handler = makeEnv({}, {
      payload = { parts = { { Key = "bed" } } },
      registry = { target },
      partsError = "Net_Parts invalid",
    })

    local result, _, status = handler(session("Vamos3_C"))

    assert.are.equal(500, status)
    assert.is_not_nil(result.error)
  end)

  it("applies parts to every matched vehicle", function()
    local a, b = makeVehicle("Vamos3_C"), makeVehicle("Vamos3_C")
    local parts = { { Key = "bed" } }
    local handler = makeEnv({}, { payload = { parts = parts }, registry = { a, b } })

    local _, _, status = handler(session("Vamos3_C"))

    assert.are.equal(200, status)
    assert.are.same(parts, a.partsApplied)
    assert.are.same(parts, b.partsApplied)
  end)

  it("rejects a payload that carries nothing to apply", function()
    local handler = makeEnv({}, { payload = {}, registry = {} })

    local _, _, status = handler(session("Vamos3_C"))

    assert.are.equal(400, status)
  end)

  it("rejects a missing class name without touching the world", function()
    local handler, calls = makeEnv({}, { payload = decal_payload, registry = {} })

    local _, _, status = handler({ pathComponents = {}, content = "{}" })

    assert.are.equal(400, status)
    assert.are.equal(0, calls.findAll)
  end)
end)
