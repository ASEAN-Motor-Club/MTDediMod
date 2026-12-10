local json = require("JsonParser")
local statics = require("Statics")

local dir = require("ModPath").game_root()
local modConfigFilePath = dir .. "/ue4ss/Mods/" .. statics.ModName .. "/config.json"

---@enum HotBarLocation
local hotbarLocation = {
    default = "default",
    center = "center",
}

---The mod config table
---@enum (key) ModConfigKey
local modConfig = {
    showMiniMap = true,
    showQuest = true,
    showDrivingHud = true,
    showControls = true,
    showHotbar = true,
    showPlayerList = true,
    -- egui overlay (Rust DLL) settings. All preserved in config.json.
    impulseStrength = 100000.0,
    impulseMode = "raw", ---@type string "raw" | "speed"
    impulseSpeedKmh = 20.0,
    impulseDirection = "angled", ---@type string "angled" | "ray" | "up"
    impulseOrigin = "impact", ---@type string "impact" | "com"
    rightClickAction = "despawn", ---@type string "despawn" | "trunk" | "engine"
    roadworksRadius = 300.0, -- metres; search radius for /roadworks spawn (admin)
    useEguiOverlay = true, -- false = keep the UMG teleport/emote widgets
    enableRaceCam = true,  -- admin-only: start RaceCam HTTP panel in standby (127.0.0.1:8767)
    hotbarLocation = "default", ---@type HotBarLocation
    uiScale = 1.0,
    modName = statics.ModName,
    modVersion = statics.ModVersion,
    modApiUrl = "http://127.0.0.1:5001",
    shortcuts = {
        arrest = {
            keyboard = { key = "A", modifiers = { "CONTROL", "SHIFT" } },
            gamepad = { buttons = { "Gamepad_RightShoulder", "Gamepad_FaceButton_Bottom" } }
        },
        raycast_despawn = {
            keyboard = { key = "X", modifiers = { "CONTROL", "SHIFT" } },
        }
    },
    teleportPoints = {
        -- Populate in config.json, e.g.:
        -- { name = "Airport", location = { X = 0, Y = 0, Z = 0 } }
    }
}

---Get current mod config
---@param key ModConfigKey? Return a specific mod config value
---@return unknown
local function GetModConfig(key)
    if key then
        if modConfig[key] ~= nil then
            return modConfig[key]
        else
            error(string.format("Mod config does not have %s key", key))
        end
    end
    return modConfig
end

---Save mod config to file
local function SaveModConfig()
    local file, err = io.open(modConfigFilePath, "wb")
    if file then
        local jsonContent = json.stringify(modConfig)
        file:write(jsonContent)
        file:close()
        LogOutput("DEBUG", "Mod config saved to \"%s\"", modConfigFilePath)
    else
        LogOutput("ERROR", "Failed to save mod config to \"%s\": %s", modConfigFilePath, err)
    end
end

---Set mod config key value
---@param key ModConfigKey
---@param value string|number|boolean
local function SetModConfig(key, value)
    if modConfig[key] ~= nil then
        modConfig[key] = value
        SaveModConfig()
    else
        error(string.format("Mod config does not have %s key", key))
    end
end

---Load mod config from disk
---@param force boolean? Force refresh mod configuration from disk
local function LoadModConfig(force)
    local file, err = io.open(modConfigFilePath, "rb")
    if file then
        local rawContent = file:read("a")
        file:close()

        local success, content = pcall(json.parse, rawContent)
        if success and type(content) == "table" then
            -- Deep merge loaded config with defaults to ensure all keys exist
            -- This handles nested tables (e.g. shortcuts) properly
            local function deepMerge(base, overlay)
                for k, v in pairs(overlay) do
                    if type(v) == "table" and type(base[k]) == "table" then
                        deepMerge(base[k], v)
                    else
                        base[k] = v
                    end
                end
            end
            -- Only merge keys that exist in our defaults
            for key, _ in pairs(modConfig) do
                if content[key] ~= nil then
                    if type(modConfig[key]) == "table" and type(content[key]) == "table" then
                        deepMerge(modConfig[key], content[key])
                    else
                        modConfig[key] = content[key]
                    end
                end
            end
            LogOutput("DEBUG", "Mod config loaded from \"%s\"", modConfigFilePath)
        else
            LogOutput("WARN", "Invalid JSON in \"%s\", creating new config", modConfigFilePath)
            SaveModConfig()
        end
    else
        LogOutput("WARN", "Failed to open \"%s\": %s - Creating new config", modConfigFilePath, err)
        SaveModConfig()
    end
end

-- Create the singleton module
local ModConfigInstance = {}

-- Only expose the public functions
ModConfigInstance.GetModConfig = GetModConfig
ModConfigInstance.SetModConfig = SetModConfig

-- Initialize the config on module load
LoadModConfig()

-- Make it a global singleton
if not _G.ModConfig then
    _G.ModConfig = ModConfigInstance
end

return _G.ModConfig
