--- CareerCore — client-side career runtime: profile store, economy dial and views.
--- Owns the local career profile (CareerStore) and the config dial (CareerConfig).
--- No game calls here so the whole module is testable under busted.

local CareerStore = require("CareerStore")
local CareerConfig = require("CareerConfig")
local CareerProgression = require("CareerProgression")
local CareerSchema = require("CareerSchema")
local ModPath = require("ModPath")

local M = {}

local state = {
  modDir = nil,
  store = nil,
  config = nil,
  configError = nil,
  loaded = false,
}

local function defaultModDir()
  local statics = require("Statics")
  return ModPath.game_root() .. "/ue4ss/Mods/" .. statics.ModName
end

--- Initialise the runtime. Idempotent; call once at load or let lazy init do it.
---@param opts table? { modDir=string?, fs=table?, now=function?, profilePath=string?, configPath=string? }
---@return table profile
function M.Init(opts)
  opts = opts or {}
  state.modDir = opts.modDir or defaultModDir()
  state.store = CareerStore.new({
    path = opts.profilePath or (state.modDir .. "/career_profile.json"),
    fs = opts.fs,
    now = opts.now,
  })
  local config, err = CareerConfig.Load(opts.fs, opts.configPath or (state.modDir .. "/career_config.json"))
  state.config = config
  state.configError = err
  state.loaded = true
  return state.store:Profile()
end

local function ensure()
  if not state.loaded then M.Init() end
  return state
end

---@return table store
function M.Store() return ensure().store end

---@return table profile
function M.Profile() return ensure().store:Profile() end

---@return table config
function M.Config() return ensure().config end

---@return string modDir
function M.ModDir() return ensure().modDir end

---@return string|nil error from loading the config dial, if any
function M.ConfigError() return ensure().configError end

--- Add XP to a trade branch, persist, and return the updated entry.
---@param branch string
---@param amount number
---@return table entry
---@return integer levelsGained
function M.AddXP(branch, amount)
  local s = ensure()
  local entry, gained = CareerProgression.AddXP(s.store:Profile(), branch, amount, s.config)
  s.store:Save()
  return entry, gained
end

--- Append an entry to the profile logbook (capped by config.logbookMax).
---@param kind string short event tag, e.g. "xp", "payout", "contract"
---@param message string human-readable one-liner
---@param data table? optional structured extras
---@return table entry
function M.RecordLog(kind, message, data)
  local s = ensure()
  local profile = s.store:Profile()
  local entry = {
    at = s.store.now(),
    kind = kind,
    message = message,
  }
  if data ~= nil then entry.data = data end
  profile.logbook[#profile.logbook + 1] = entry
  local max = tonumber(s.config.logbookMax) or 200
  while #profile.logbook > max do
    table.remove(profile.logbook, 1)
  end
  s.store:Save()
  return entry
end

local function countKeys(t)
  local n = 0
  for _ in pairs(t or {}) do n = n + 1 end
  return n
end

--- Snapshot shaped for the phone UI / probe output.
---@return table viewModel
function M.GetViewModel()
  local s = ensure()
  local profile = s.store:Profile()
  local branches = {}
  for _, branch in ipairs(CareerSchema.SKILL_BRANCHES) do
    local skill = profile.skills[branch]
    local level = (skill and tonumber(skill.level)) or 1
    local xp = (skill and tonumber(skill.xp)) or 0
    branches[#branches + 1] = {
      branch = branch,
      level = level,
      xp = xp,
      nextXP = CareerProgression.XPToReach(level + 1, s.config.xp),
      multiplier = CareerProgression.MoneyMultiplier(level, s.config.pay),
    }
  end
  local recent = {}
  local logbook = profile.logbook
  for i = math.max(1, #logbook - 9), #logbook do
    recent[#recent + 1] = logbook[i]
  end
  return {
    version = profile.version,
    createdAt = profile.createdAt,
    updatedAt = profile.updatedAt,
    branches = branches,
    licenceCount = countKeys(profile.licences),
    contractCount = countKeys(profile.contracts),
    recentLog = recent,
    configError = s.configError,
  }
end

--- One-line status for chat / logs.
---@return string
function M.StatusLine()
  local s = ensure()
  local profile = s.store:Profile()
  local parts = {}
  for _, branch in ipairs(CareerSchema.SKILL_BRANCHES) do
    local skill = profile.skills[branch]
    local level = (skill and tonumber(skill.level)) or 1
    if level > 1 or (skill and (tonumber(skill.xp) or 0) > 0) then
      parts[#parts + 1] = string.format("%s L%d", branch, level)
    end
  end
  local summary = #parts > 0 and table.concat(parts, ", ") or "no progress yet"
  return string.format("Career v%s | %s | %d log entries",
    tostring(profile.version), summary, #profile.logbook)
end

--- Wipe the local profile (fresh start).
---@return table profile
function M.Reset()
  local s = ensure()
  return s.store:Reset()
end

return M
