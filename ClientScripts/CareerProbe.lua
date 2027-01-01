--- CareerProbe — read-only reach probe for the client-side career spike.
--- Run from chat with /career_probe. Never writes game state: it only reports what
--- the client mod can actually see on this build (player controller, player state,
--- pawn, vehicle, candidate money fields, chat feedback channel).
--- Writes `career_probe.json` next to the career profile and logs one line per finding.

local json = require("JsonParser")
local CareerCore = require("CareerCore")

local M = {}

local MAX_DEPTH = 4

--- Convert an arbitrary probe value into something json.stringify can encode.
--- userdata/functions become a short descriptor string; tables are copied with a
--- depth cap so cycles cannot hang.
---@param value any
---@param depth integer?
---@return any
function M.Sanitize(value, depth)
  depth = depth or 0
  local valueType = type(value)
  if valueType == "string" or valueType == "boolean" then return value end
  if valueType == "number" then
    if value ~= value or value == math.huge or value == -math.huge then
      return tostring(value)
    end
    return value
  end
  if valueType == "nil" then return nil end
  if valueType == "table" then
    if depth >= MAX_DEPTH then return "<table>" end
    local out = {}
    local count, isSequence = 0, true
    for key in pairs(value) do
      count = count + 1
      if type(key) ~= "number" or key < 1 or math.floor(key) ~= key or key > #value then
        isSequence = false
      end
    end
    for key, item in pairs(value) do
      local clean = M.Sanitize(item, depth + 1)
      if clean ~= nil then
        if isSequence and count == #value then
          out[#out + 1] = clean
        else
          out[tostring(key)] = clean
        end
      end
    end
    return out
  end
  local ok, text = pcall(tostring, value)
  if ok and type(text) == "string" and #text > 0 and #text <= 200 then
    return "<" .. valueType .. ": " .. text .. ">"
  end
  return "<" .. valueType .. ">"
end

local function describeValue(value)
  if type(value) == "table" then return string.format("<table %d>", #value) end
  local ok, text = pcall(tostring, value)
  if ok then return tostring(text) end
  return "<" .. type(value) .. ">"
end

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

  local modDir = tostring(CareerCore.ModDir())
  local path = modDir .. "/career_probe.json"
  LogOutput("INFO", "career_probe: modDir=%s", modDir)
  local safeReport = M.Sanitize(report)
  local okEncode, encoded = pcall(json.stringify, safeReport)
  if not okEncode or type(encoded) ~= "string" then
    local msg = tostring(encoded)
    LogOutput("WARN", "career_probe: encode failed: %s", msg)
    local okFallback, fallback = pcall(json.stringify, {
      at = report.at,
      encodeError = msg,
      notes = M.Sanitize(report.notes),
    })
    encoded = okFallback and type(fallback) == "string" and fallback or "{}"
  end
  -- Log the report itself so the findings are recoverable from UE4SS.log even if
  -- the file write fails on a given machine.
  LogOutput("INFO", "career_probe: json %s", tostring(encoded):gsub("[\r\n]+", " "):sub(1, 4000))

  local file, openErr = io.open(path, "wb")
  if file then
    local okWrite, writeErr = pcall(function()
      file:write(encoded)
      file:close()
    end)
    if okWrite then
      LogOutput("INFO", "career_probe: wrote %d bytes to %s", #encoded, path)
    else
      pcall(function() file:close() end)
      LogOutput("WARN", "career_probe: write failed: %s", tostring(writeErr))
    end
  else
    LogOutput("WARN", "career_probe: cannot write %s (%s)", path, tostring(openErr))
  end

  for key, value in pairs(report.fields) do
    LogOutput("INFO", "career_probe: %s = %s", key, describeValue(value))
  end
  for _, note in ipairs(report.notes) do
    LogOutput("INFO", "career_probe: note %s", note)
  end
  return report, path
end

return M
