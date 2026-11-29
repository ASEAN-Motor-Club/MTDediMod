-- Guards the wire shape of GET /delivery/points DemandConfigs entries.
-- The backend (delivery_telemetry.py) consumes only CargoKey and
-- PaymentMultiplier; CargoGameplayTagQuery costs ~89% of the payload bytes
-- and is never read.
local source_path = "Scripts/CargoManager.lua"
local handle = assert(io.open(source_path, "r"))
local src = handle:read("*a")
handle:close()

local start_at = assert(src:find("local function DeliveryDemandToTable", 1, true))
local end_at = assert(src:find("local function StorageConfigToTable", start_at, true))
local body = src:sub(start_at, end_at)

describe("DeliveryDemandToTable wire shape", function()
  it("does not serialize CargoGameplayTagQuery", function()
    assert.is_nil(body:find("CargoGameplayTagQuery", 1, true))
  end)

  it("keeps the fields the backend reads", function()
    assert.is_not_nil(body:find("data.CargoKey = demand.CargoKey:ToString()", 1, true))
    assert.is_not_nil(body:find("data.PaymentMultiplier = demand.PaymentMultiplier", 1, true))
  end)
end)
