--- CareerSchema — versioned local career profile schema and migrations.
--- Pure Lua (no UE4SS globals) so it runs under busted.

local M = {}

M.SCHEMA_VERSION = 1

--- Trade branches the client career starts with. Stage 2 may extend the list;
--- unknown branches are still accepted by AddXP (schema is open-ended).
M.SKILL_BRANCHES = {
  "logistics",
  "passenger",
  "recovery",
  "operator",
  "emergency",
  "police",
  "racing",
}

local function ensureTable(parent, key)
  if type(parent[key]) ~= "table" then
    parent[key] = {}
    return true
  end
  return false
end

--- A fresh profile. `now` is injected so tests are deterministic.
function M.NewProfile(now)
  return {
    version = M.SCHEMA_VERSION,
    createdAt = now or 0,
    updatedAt = now or 0,
    character = {},
    skills = {},
    licences = {},
    reputation = {},
    contracts = {},
    logbook = {},
  }
end

--- Bring a parsed profile up to the current schema version.
---@param data table|nil parsed JSON object (untrusted)
---@param now number|nil current unix time for a freshly created profile
---@return table|nil profile
---@return boolean changed
---@return string|nil err set only when the profile cannot be used
function M.Migrate(data, now)
  if type(data) ~= "table" then
    return M.NewProfile(now), true, nil
  end

  local version = tonumber(data.version) or 0
  if version > M.SCHEMA_VERSION then
    return nil, false, string.format(
      "profile schema v%s is newer than this client (v%s)",
      tostring(data.version), tostring(M.SCHEMA_VERSION))
  end

  local changed = false

  -- v0 -> v1: fill in every required container (hand-edited / older saves).
  if version < 1 then
    data.version = M.SCHEMA_VERSION
    data.createdAt = tonumber(data.createdAt) or now or 0
    data.updatedAt = tonumber(data.updatedAt) or data.createdAt
    for _, key in ipairs({ "character", "skills", "licences", "reputation", "contracts", "logbook" }) do
      if ensureTable(data, key) then changed = true end
    end
    changed = true
  end

  -- Guarantee containers even when a v1 file lost one to a manual edit.
  for _, key in ipairs({ "character", "skills", "licences", "reputation", "contracts", "logbook" }) do
    if ensureTable(data, key) then changed = true end
  end

  return data, changed, nil
end

--- Skill entry for a branch, created on demand.
---@param profile table
---@param branch string
---@return table entry {xp=number, level=number}
function M.GetSkill(profile, branch)
  local entry = profile.skills[branch]
  if type(entry) ~= "table" then
    entry = { xp = 0, level = 1 }
    profile.skills[branch] = entry
  end
  entry.xp = tonumber(entry.xp) or 0
  entry.level = tonumber(entry.level) or 1
  return entry
end

--- True when a licence id has been granted.
---@param profile table
---@param licenceId string
---@return boolean
function M.HasLicence(profile, licenceId)
  return profile.licences[licenceId] == true
end

return M
