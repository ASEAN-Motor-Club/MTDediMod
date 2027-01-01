--- CareerProgression — XP curve, level resolution and payout multipliers.
--- Pure Lua, driven by the CareerConfig dial.

local CareerSchema = require("CareerSchema")

local M = {}

--- Cumulative XP required to reach `level` (level 1 = 0 XP, level 2 = base).
---@param level integer
---@param xpCfg table {base, growth, maxLevel}
---@return integer
function M.XPToReach(level, xpCfg)
  level = math.floor(tonumber(level) or 1)
  if level <= 1 then return 0 end
  local maxLevel = math.floor(tonumber(xpCfg.maxLevel) or 50)
  if level > maxLevel then level = maxLevel end
  local base = tonumber(xpCfg.base) or 200
  local growth = tonumber(xpCfg.growth) or 1.25
  local total, step = 0, base
  for _ = 2, level do
    total = total + math.floor(step + 0.5)
    step = step * growth
  end
  return total
end

--- Highest level a given XP total buys, capped at maxLevel.
---@param xp number
---@param xpCfg table
---@return integer level
function M.LevelFromXP(xp, xpCfg)
  xp = tonumber(xp) or 0
  local maxLevel = math.floor(tonumber(xpCfg.maxLevel) or 50)
  local level = 1
  while level < maxLevel and xp >= M.XPToReach(level + 1, xpCfg) do
    level = level + 1
  end
  return level
end

--- Payout multiplier for a skill level: 1 + moneyPercentPerLevel * (level-1).
---@param level integer
---@param payCfg table {moneyPercentPerLevel, multiplier}
---@return number
function M.MoneyMultiplier(level, payCfg)
  local perLevel = tonumber(payCfg and payCfg.moneyPercentPerLevel) or 0
  local global = tonumber(payCfg and payCfg.multiplier) or 1
  return global * (1 + perLevel * (math.max(tonumber(level) or 1, 1) - 1))
end

--- Add XP to a branch on the profile, recomputing its level.
---@param profile table career profile (mutated)
---@param branch string
---@param amount number XP to add (negative is clamped to 0)
---@param config table CareerConfig-shaped {xp=..., pay=...}
---@return table skill entry {xp, level}
---@return integer levelsGained
function M.AddXP(profile, branch, amount, config)
  local entry = CareerSchema.GetSkill(profile, branch)
  local before = entry.level
  local delta = tonumber(amount) or 0
  entry.xp = math.max(0, entry.xp + delta)
  entry.level = M.LevelFromXP(entry.xp, config.xp)
  local gained = math.max(0, entry.level - before)
  entry.multiplier = M.MoneyMultiplier(entry.level, config.pay)
  return entry, gained
end

return M
