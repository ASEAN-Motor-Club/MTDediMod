--- CareerProbe — read-only reach probe for the client-side career spike.
--- Run from chat with /career_probe. Never writes game state: it only reports what
--- the client mod can actually see on this build (player controller, player state,
--- pawn, vehicle, candidate money fields, chat feedback channel).
--- Writes `career_probe.json` next to the career profile and logs one line per finding.

local json = require("JsonParser")
local CareerCore = require("CareerCore")

local M = {}

local function safe(fn)
  local ok, value, extra = pcall(fn)
  if ok then return value, nil end
  return nil, tostring(value)
end

local function add(report, key, value, err)
  if err then
    report.notes[#report.notes + 1] = key .. ": " .. err
  elseif value ~= nil then
    report.fields[key] = value
  end
end

local function describeObject(obj)
  if not obj then return nil end
  local valid, err = safe(function() return obj:IsValid() end)
  if err then return nil, err end
  if not valid then return nil, nil end
  local name = safe(function() return obj:GetFullName() end)
  return name or "<valid object>"
end

local function stringifyGuid(guid)
  if not guid then return nil end
  if type(GuidToString) == "function" then
    local ok, text = pcall(GuidToString, guid)
    if ok then return text end
  end
  return nil
end

--- Collect everything the client can see for the probe. `PC` is a player controller.
---@param PC table player controller
---@return table|nil report
---@return string|nil err
function M.Collect(PC)
  if not PC then return nil, "no player controller" end
  local is_valid, err = safe(function() return PC:IsValid() end)
  if err or not is_valid then
    return nil, "player controller invalid: " .. tostring(err or "IsValid false")
  end

  local report = { at = os.time(), fields = {}, notes = {} }

  add(report, "pc.class", safe(function() return PC:GetFullName() end))

  -- Chat/UI feedback channel: can a client command answer the player in-game?
  add(report, "pc.showSystemMessage", safe(function()
    return type(PC.ClientShowSystemMessage) == "function" or type(PC.ClientShowSystemMessage) == "userdata"
  end))

  -- Candidate money fields (names differ across builds; record whichever exist).
  for _, key in ipairs({ "Money", "PlayerMoney", "NetMoney", "Cash" }) do
    add(report, "pc." .. key, safe(function() return PC[key] end))
  end

  -- Player state: levels/character identity.
  local state = safe(function() return PC.PlayerState end)
  if state and state.IsValid and state:IsValid() then
    add(report, "ps.class", safe(function() return state:GetFullName() end))
    add(report, "ps.bIsHost", safe(function() return state.bIsHost end))
    add(report, "ps.bIsAdmin", safe(function() return state.bIsAdmin end))
    add(report, "ps.characterGuid", stringifyGuid(safe(function() return state.CharacterGuid end)))
    local levels = safe(function() return state.Levels end)
    if type(levels) == "table" then
      local copy = {}
      for i = 1, #levels do copy[i] = levels[i] end
      report.fields["ps.levels"] = copy
    end
    for _, key in ipairs({ "Money", "PlayerMoney", "NetMoney" }) do
      add(report, "ps." .. key, safe(function() return state[key] end))
    end
  end

  -- Pawn + current/most recent vehicle.
  local pawn, pawnErr = safe(function() return PC:K2_GetPawn() end)
  if pawnErr then
    report.notes[#report.notes + 1] = "pc.pawn: " .. pawnErr
  else
    local pawnClass, pawnClassErr = describeObject(pawn)
    add(report, "pawn.class", pawnClass, pawnClassErr)
  end

  local vehicle, vehicleErr = safe(function()
    local v = PC.LastVehicle
    if v == nil then v = PC:GetPawn() end
    return v
  end)
  if vehicleErr then
    report.notes[#report.notes + 1] = "vehicle: " .. vehicleErr
  elseif vehicle ~= nil then
    local vehicleClass, vehicleClassErr = describeObject(vehicle)
    add(report, "vehicle.class", vehicleClass, vehicleClassErr)
  end

  -- Game instance (subsystem access is the unknown for save/money state).
  if type(UEHelpers) == "table" and type(UEHelpers.GetGameInstance) == "function" then
    local gi = safe(function() return UEHelpers.GetGameInstance() end)
    add(report, "gameinstance.class", describeObject(gi))
  end

  return report, nil
end

--- Run the probe: collect, write the JSON report and log the summary lines.
---@param PC table|nil player controller (defaults to GetMyPlayerController())
---@return table|nil report
---@return string|nil pathOrErr
function M.Run(PC)
  if not PC and type(GetMyPlayerController) == "function" then
    local ok, result = pcall(GetMyPlayerController)
    if ok then PC = result end
  end

  local report, err = M.Collect(PC)
  if not report then
    LogOutput("WARN", "career_probe: %s", tostring(err))
    return nil, err
  end

  local path = CareerCore.ModDir() .. "/career_probe.json"
  local file, openErr = io.open(path, "wb")
  if file then
    file:write(json.stringify(report))
    file:close()
  else
    LogOutput("WARN", "career_probe: cannot write %s (%s)", path, tostring(openErr))
  end

  for key, value in pairs(report.fields) do
    if type(value) == "table" then
      LogOutput("INFO", "career_probe: %s = <table %d>", key, #value)
    else
      LogOutput("INFO", "career_probe: %s = %s", key, tostring(value))
    end
  end
  for _, note in ipairs(report.notes) do
    LogOutput("INFO", "career_probe: note %s", note)
  end
  LogOutput("INFO", "career_probe: wrote %s", path)
  return report, path
end

return M
