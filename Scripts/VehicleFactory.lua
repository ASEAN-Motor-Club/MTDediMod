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
    schedule()
end

function M.Start()
    log("INFO", "VehicleFactory starting (poll %d ms)", POLL_MS)
    schedule()
end

M.Start()

return M
