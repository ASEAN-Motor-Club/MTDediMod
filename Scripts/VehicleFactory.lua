-- Vehicle factory: give an AMC factory delivery point the dealer spawn point that
-- vanilla puts next to Factory_Raven / Factory_FormulaSCM.
--
-- The gating lives in the spawn point's InventoryRatioComponent (DeliveryPoint +
-- CargoKey + output inventory). That component cannot be configured from Lua --
-- the handle the Lua API hands back is not the live component and its property
-- writes land nowhere -- so the native half (MTVehSpawner_Attach, MotorTownMods.dll)
-- does the spawn + wiring and returns a status string with the read-back values.

local logging = require("Debugging/Logging")
local log = logging.logOutput

local M = {}

-- DeliveryPoint full-name substring -> { vehicle row (CargoKey), vehicle blueprint path }
local FACTORIES = {
    AMC_Brickworks_DP = { key = "Vulcan", class = "/Game/Cars/Models/Vulcan/Vulcan.Vulcan_C" },
}

local ATTACH_OFFSET_X = 900.0
local ATTACH_OFFSET_Y = 900.0
local ATTACH_OFFSET_Z = 30.0
local POLL_MS = 15000

local attached = {}
local warned_no_native = false

local ADOPT_RADIUS = 2500.0 -- cm; one spawn point per factory

local SPAWN_CLASS = "MTDealerVehicleSpawnPoint"

local function all_spawn_points()
    local ok, points = pcall(FindAllOf, SPAWN_CLASS)
    if ok and points and #points > 0 then return points end
    ok, points = pcall(FindAllOf, "/Script/MotorTown." .. SPAWN_CLASS)
    if ok and points then return points end
    return {}
end

local function find_spawn_point_near(x, y, z)
    local points = all_spawn_points()
    for _, sp in ipairs(points) do
        if sp and sp:IsValid() then
            local ok, loc = pcall(function() return sp:K2_GetActorLocation() end)
            if ok and loc then
                local dx, dy = loc.X - x, loc.Y - y
                if (dx * dx + dy * dy) <= (ADOPT_RADIUS * ADOPT_RADIUS) then
                    return sp
                end
            end
        end
    end
    return nil
end

local function attach_for(dp, full_name, spec)
    if attached[full_name] then
        return
    end
    if type(MTVehSpawner_Attach) ~= "function" then
        if not warned_no_native then
            log("WARN", "VehicleFactory: MTVehSpawner_Attach missing (old MotorTownMods.dll?)")
            warned_no_native = true
        end
        return
    end

    local ok, loc = pcall(function() return dp:K2_GetActorLocation() end)
    if not ok or not loc then
        return
    end
    local x = loc.X + ATTACH_OFFSET_X
    local y = loc.Y + ATTACH_OFFSET_Y
    local z = loc.Z + ATTACH_OFFSET_Z

    -- A spawn point may already stand there (e.g. from before a mod reload):
    -- adopt it instead of spawning a duplicate.
    local existing = find_spawn_point_near(x, y, z)
    if existing then
        local okw, wstatus = pcall(MTVehSpawner_Wire, existing, dp, spec.key)
        if okw then
            attached[full_name] = true
            log("INFO", "VehicleFactory: %s -> %s", full_name, tostring(wstatus))
            return
        end
    end

    local ok2, status = pcall(MTVehSpawner_Attach, dp, x, y, z, spec.class, spec.key)
    if not ok2 then
        log("ERROR", "VehicleFactory: attach failed for %s: %s", full_name, tostring(status))
        return
    end
    attached[full_name] = true
    log("INFO", "VehicleFactory: %s -> %s", full_name, tostring(status))
end

local tick

local function schedule()
    ExecuteInGameThreadWithDelay(POLL_MS, tick)
end

tick = function()
    local ok, err = pcall(function()
        local points = FindAllOf("MTDeliveryPoint") or {}
        for _, dp in ipairs(points) do
            if dp and dp:IsValid() then
                local ok_name, full_name = pcall(function() return dp:GetFullName() end)
                if ok_name and full_name then
                    for needle, spec in pairs(FACTORIES) do
                        if full_name:find(needle, 1, true) then
                            attach_for(dp, full_name, spec)
                        end
                    end
                end
            end
        end
    end)
    if not ok then
        log("ERROR", "VehicleFactory tick: %s", tostring(err))
    end

    -- Spawn points whose ratio component had not appeared yet at spawn time.
    if type(MTVehSpawner_Poll) == "function" then
        local okp, res = pcall(MTVehSpawner_Poll)
        if okp and res and res ~= "none" then
            log("INFO", "VehicleFactory wired: %s", tostring(res))
        elseif not okp then
            log("ERROR", "VehicleFactory poll: %s", tostring(res))
        end
    end

    schedule()
end

function M.Start()
    log("INFO", "VehicleFactory starting (poll %d ms)", POLL_MS)
    schedule()
end

M.Start()

return M
