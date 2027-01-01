--- CareerConfig — the client-side economy/progression dial.
--- One table rescales XP and payouts without touching code (RLS-style policy layer).
--- Pure Lua except the optional file load; unit-testable with busted.

local json = require("JsonParser")

local M = {}

M.DEFAULTS = {
  version = 1,
  xp = {
    base = 200,         -- XP needed for level 2
    growth = 1.25,      -- each further level costs growth x the previous step
    maxLevel = 50,
  },
  pay = {
    moneyPercentPerLevel = 0.05, -- +5% per level, same dial RLS ships
    multiplier = 1.0,            -- global payout multiplier
  },
  api = {
    enabled = false, -- backend bridge stays off until a real endpoint exists
    baseUrl = "",
  },
  logbookMax = 200,
}

local function deepCopy(value)
  if type(value) ~= "table" then return value end
  local copy = {}
  for key, inner in pairs(value) do
    copy[key] = deepCopy(inner)
  end
  return copy
end

--- A fresh copy of the default dial.
---@return table
function M.Defaults()
  return deepCopy(M.DEFAULTS)
end

--- Deep-merge `overlay` into `base`, but only along keys that already exist in
--- `base`. Unknown keys in the file are ignored so a typo or a newer config
--- cannot corrupt the dial.
---@param base table
---@param overlay table
---@return table merged
function M.Merge(base, overlay)
  if type(overlay) ~= "table" then return base end
  for key, value in pairs(overlay) do
    local target = base[key]
    if target ~= nil then
      if type(target) == "table" and type(value) == "table" then
        M.Merge(target, value)
      elseif type(target) ~= "table" and type(value) ~= "table" then
        if type(target) == type(value) then
          base[key] = value
        end
      end
    end
  end
  return base
end

--- Parse config JSON text on top of the defaults.
---@param raw string|nil
---@return table config
---@return string|nil err
function M.FromString(raw)
  local config = deepCopy(M.DEFAULTS)
  if not raw or raw == "" then return config, nil end
  local ok, parsed = pcall(json.parse, raw)
  if not ok or type(parsed) ~= "table" then
    return config, "invalid career config JSON; using defaults"
  end
  return M.Merge(config, parsed), nil
end

--- Load config via an injected file opener (io.open in production, a stub in tests).
---@param fs table|nil { open = function(path, mode) -> file|nil }
---@param path string|nil
---@return table config
---@return string|nil err
function M.Load(fs, path)
  if not path then return deepCopy(M.DEFAULTS), nil end
  local open = (fs and fs.open) or io.open
  local file = open(path, "rb")
  if not file then
    return deepCopy(M.DEFAULTS), nil
  end
  local raw = file:read("*a")
  file:close()
  return M.FromString(raw)
end

return M
