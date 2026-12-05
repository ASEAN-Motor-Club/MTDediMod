-- MoneyTap — an authoritative, server-side record of every money movement the
-- game reports for a player.
--
-- Why this exists: AMC integrates with the game through a dozen separate
-- mechanisms (cargo arrived logs, tow requests, sign contracts, ...), each of
-- which reproduces a sliver of the game's own payment logic. Every one of those
-- payments already passes through a handful of RPCs on the player controller,
-- each carrying the amount AND the reason string the game itself attached
-- ("FireExtinguish", "FireFirstResponder", "Government Salary", ...). Recording
-- those calls gives one complete income ledger instead of a per-feature model.
--
-- Read-only by design: it observes RPC calls and appends them to a JSONL file.
-- It never writes a balance, never calls back into the game, and never fails a
-- game action — every hook body is wrapped so an error here cannot reach the
-- caller.
--
-- OFF unless the host sets MOD_MONEY_TAP=1. Nothing about a stock deployment
-- changes with this module present.

local json = require("JsonParser")

local function envOn(name)
  local value = os.getenv(name)
  if value == nil then
    return false
  end
  value = tostring(value):lower()
  return value == "1" or value == "true" or value == "on" or value == "yes"
end

local ENABLED = envOn("MOD_MONEY_TAP")
local LOG_PATH = os.getenv("MOD_MONEY_TAP_PATH") or "../../../money_tap.jsonl"
local MAX_FILE_BYTES = 8 * 1024 * 1024
local MAX_BUFFER = 2000

-- Everything kept in memory for the HTTP reader. The file is the durable copy;
-- this buffer is what a backend poll without SSH access can read.
local buffer = {}
local sequence = 0
local knownBytes = nil

local function logInfo(message, ...)
  local ok = pcall(LogOutput, "INFO", "[MoneyTap] " .. message, ...)
  return ok
end

--- Coerce a reflected value to something JSON can carry.
--- RemoteUnrealParam / LocalUnrealParam wrappers must be unwrapped: a wrapper
--- handed to a format string or a serialiser throws, and that throw would come
--- out inside the hook callback.
local function coerce(value)
  if value == nil then
    return nil
  end
  local ok, unwrapped = pcall(function()
    return value:get()
  end)
  if ok and unwrapped ~= nil then
    value = unwrapped
  end
  local kind = type(value)
  if kind == "number" then
    return value
  end
  if kind == "string" or kind == "boolean" then
    return value
  end
  local okString, text = pcall(function()
    return value:ToString()
  end)
  if okString and text ~= nil and type(text) ~= "userdata" then
    return tostring(text)
  end
  local okName, name = pcall(function()
    return value:GetFullName()
  end)
  if okName and name ~= nil then
    return tostring(name)
  end
  return tostring(value)
end

local function currentSize()
  if knownBytes then
    return knownBytes
  end
  local handle = io.open(LOG_PATH, "r")
  if handle == nil then
    knownBytes = 0
    return 0
  end
  local size = handle:seek("end") or 0
  handle:close()
  knownBytes = size
  return size
end

local function rotateIfNeeded()
  if currentSize() < MAX_FILE_BYTES then
    return
  end
  pcall(os.remove, LOG_PATH .. ".1")
  pcall(os.rename, LOG_PATH, LOG_PATH .. ".1")
  knownBytes = 0
  logInfo("rotated %s at %d bytes", LOG_PATH, MAX_FILE_BYTES)
end

local function unixTime()
  local ok, value = pcall(function()
    return os.time()
  end)
  if ok and type(value) == "number" then
    return value
  end
  return 0
end

local function record(fnName, ...)
  sequence = sequence + 1
  local args = {}
  for index = 1, select("#", ...) do
    local ok, value = pcall(coerce, select(index, ...))
    args[index] = ok and value or ("<error:" .. tostring(value) .. ">")
  end
  local entry = {
    seq = sequence,
    at = unixTime(),
    fn = fnName,
    args = args,
  }

  buffer[#buffer + 1] = entry
  if #buffer > MAX_BUFFER then
    table.remove(buffer, 1)
  end

  pcall(function()
    rotateIfNeeded()
    local handle = io.open(LOG_PATH, "a")
    if handle == nil then
      return
    end
    local ok, line = pcall(json.stringify, entry)
    if ok and line then
      handle:write(line, "\n")
      knownBytes = (knownBytes or 0) + #line + 1
    end
    handle:close()
  end)
end

--- RPCs that carry a player payment on the dedicated server.
--- Disassembly of the shipped server binary shows ServerAddMoneyAndExpToParty's
--- vtable slot resolves to `ret 0` (dead stub on dedi); ...2 is alive but only
--- mirrors a payment to OTHER party members and skips the earner. The Client*
--- family is the delivery path: every credit handed to a player leaves the server
--- as one of these, so they are the real observation points.
local TARGETS = {
  "/Script/MotorTown.MotorTownPlayerController:ServerAddMoneyAndExpToParty",
  "/Script/MotorTown.MotorTownPlayerController:ServerAddMoneyAndExpToParty2",
  "/Script/MotorTown.MotorTownPlayerController:ServerAddCompanyMoney",
  "/Script/MotorTown.MotorTownPlayerController:ClientAddMoney",
  "/Script/MotorTown.MotorTownPlayerController:ClientAddMoneyAndExp",
  "/Script/MotorTown.MotorTownPlayerController:ClientAddMoneyByProfitShare",
  "/Script/MotorTown.MotorTownPlayerController:ClientGiveReward",
  -- Catch-all: the wallet is client-authoritative, so every client reports its new
  -- absolute balance here after any change. No reason string, but it is the only
  -- path that sees client-computed jobs (cargo, bus, taxi) the server never sends.
  "/Script/MotorTown.MotorTownPlayerController:ServerSetMoney",
}

local hooked = 0
local failed = 0

if ENABLED then
  for _, path in ipairs(TARGETS) do
    local shortName = path:match(":([%w_]+)$") or path
    local ok, err = pcall(RegisterHook, path, function(...)
      pcall(record, shortName, ...)
    end)
    if ok then
      hooked = hooked + 1
    else
      failed = failed + 1
      logInfo("hook failed for %s: %s", shortName, tostring(err))
    end
  end
  logInfo("armed: %d hooks, %d failed, log=%s", hooked, failed, LOG_PATH)
else
  logInfo("disabled (set MOD_MONEY_TAP=1 to record payments)")
end

--- GET /money/events?after=<seq>&limit=<n>
--- Returns the recorded entries a client has not seen yet, newest last.
local function HandleGetMoneyEvents(session)
  if not ENABLED then
    return { status = "disabled", data = {}, seq = sequence }, nil, 200
  end
  local after = 0
  local limit = MAX_BUFFER
  if session and session.queryComponents then
    after = tonumber(session.queryComponents.after) or 0
    limit = tonumber(session.queryComponents.limit) or MAX_BUFFER
  end
  if limit > MAX_BUFFER then
    limit = MAX_BUFFER
  end

  local data = {}
  for _, entry in ipairs(buffer) do
    if entry.seq > after then
      data[#data + 1] = entry
      if #data >= limit then
        break
      end
    end
  end

  return { status = "ok", seq = sequence, count = #data, data = data }, nil, 200
end

return {
  enabled = ENABLED,
  HandleGetMoneyEvents = HandleGetMoneyEvents,
}
