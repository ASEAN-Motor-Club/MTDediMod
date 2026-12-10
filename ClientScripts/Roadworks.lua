--- Roadworks — admin-only road-event spawning from the client.
---
--- Why this lives client-side: the game's spawn entry point is
--- `AMotorTownPlayerController::ServerCheat_RoadEventSpawn(SearchRadiusMeters)`,
--- a Server RPC. It only executes when a CLIENT calls it — calling it from
--- server-side Lua returns success and does nothing. There is no server→client
--- exec bridge in this build (no ClientExecCommand), so the admin's own client
--- has to send it.
---
--- The radius is a search radius in METRES around the caller. The game still
--- owns placement: it applies its own candidate checks (min distance from
--- crossroads and vehicles, detour ratio, closure length band), so this spawns
--- a real closure NEAR the admin, not at an exact coordinate.
---
--- NOTE: the candidate search runs on the game thread. Keep the radius small;
--- a 2000 m search wedged the mod's HTTP server in testing. Default is 300 m,
--- hard ceiling is MAX_RADIUS_M.

local config = require("ModConfig")

local DEFAULT_RADIUS_M = 300.0
local MIN_RADIUS_M = 25.0
local MAX_RADIUS_M = 1000.0
--- Server-side candidate search is expensive; one request per few seconds.
local DEBOUNCE_MS = 5000
local lastSpawnTime = 0

local M = {}

---Radius in metres from config, clamped to the safe range.
---@return number
function M.GetRadius()
    local v = config.GetModConfig("roadworksRadius")
    if type(v) ~= "number" or v ~= v then return DEFAULT_RADIUS_M end
    if v < MIN_RADIUS_M then return MIN_RADIUS_M end
    if v > MAX_RADIUS_M then return MAX_RADIUS_M end
    return v
end

---Persist a new radius. Returns the clamped value, or nil if the input is bad.
---@param n number
---@return number?
function M.SetRadius(n)
    if type(n) ~= "number" or n ~= n then return nil end
    n = math.floor(n + 0.5)
    if n < MIN_RADIUS_M then n = MIN_RADIUS_M end
    if n > MAX_RADIUS_M then n = MAX_RADIUS_M end
    config.SetModConfig("roadworksRadius", n)
    return n
end

---Local admin flag. Server remains the authority: it rejects the RPC from a
---non-admin regardless of what the client believes.
---@return boolean
local function IsAdmin()
    local ok, PC = pcall(GetMyPlayerController)
    if not ok or not PC or not PC:IsValid() then return false end
    local okPS, PS = pcall(function() return PC.PlayerState end)
    if not okPS or not PS or not PS:IsValid() then return false end
    return PS.bIsAdmin == true
end

---Ask the server to spawn a road event within `radius` metres of the caller.
---@param radius number? override; defaults to the configured radius
---@return boolean requested, string reason
function M.SpawnNear(radius)
    local r = radius or M.GetRadius()
    if type(r) ~= "number" or r ~= r then return false, "bad radius" end
    if r < MIN_RADIUS_M then r = MIN_RADIUS_M end
    if r > MAX_RADIUS_M then r = MAX_RADIUS_M end

    local now = os.clock() * 1000
    if now - lastSpawnTime < DEBOUNCE_MS then
        return false, string.format("debounced (%.0fs cooldown)", DEBOUNCE_MS / 1000)
    end
    lastSpawnTime = now

    if not IsAdmin() then
        --- Local bIsAdmin can read false when the server hides the flag; send
        --- anyway and let the server decide, matching the other admin shortcuts.
        LogOutput("WARN", "Roadworks: local bIsAdmin is false; sending anyway (server decides)")
    end

    local queued = false
    ExecuteInGameThread(function()
        local ok, PC = pcall(GetMyPlayerController)
        if not ok or not PC or not PC:IsValid() then
            LogOutput("WARN", "Roadworks: PlayerController not valid")
            return
        end
        local okCall, err = pcall(function() PC:ServerCheat_RoadEventSpawn(r) end)
        queued = okCall
        if okCall then
            LogOutput("INFO", "Roadworks: requested spawn within %.0f m", r)
        else
            LogOutput("WARN", "Roadworks: ServerCheat_RoadEventSpawn failed: %s", tostring(err))
        end
    end)

    return true, string.format("requested within %.0f m", r)
end

---Keybind entry: Ctrl+Shift+K spawns one closure near the admin.
RegisterKeyBind(Key.K, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
    M.SpawnNear()
end)

return M
