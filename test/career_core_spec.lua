-- Tests for the client-side career core (Stage 0):
-- CareerSchema, CareerConfig, CareerProgression, CareerStore, CareerCore, CareerProbe.
-- Pure Lua modules; run with busted (helper test/ue4ss_stubs.lua is loaded by .busted).

local CareerSchema = require("CareerSchema")
local CareerConfig = require("CareerConfig")
local CareerProgression = require("CareerProgression")
local CareerStore = require("CareerStore")
local CareerCore = require("CareerCore")
local CareerProbe = require("CareerProbe")
local json = require("JsonParser")

-- In-memory fs stub matching the subset CareerStore uses.
local function memFs(initial)
  local files = {}
  for k, v in pairs(initial or {}) do files[k] = v end
  local fs = { files = files }
  fs.open = function(path, mode)
    if mode:sub(1, 1) == "r" then
      local data = files[path]
      if not data then return nil end
      local closed = false
      return {
        read = function(_, _fmt) if closed then return nil end; closed = true; return data end,
        close = function() end,
      }
    end
    local buffer = {}
    return {
      write = function(_, s) buffer[#buffer + 1] = s; return true end,
      close = function() files[path] = table.concat(buffer) end,
    }
  end
  fs.rename = function(from, to)
    if files[from] == nil then return nil end
    files[to] = files[from]
    files[from] = nil
    return true
  end
  fs.remove = function(path) files[path] = nil; return true end
  return fs
end

describe("CareerSchema", function()
  it("creates a fresh profile with every container", function()
    local profile = CareerSchema.NewProfile(1000)
    assert.are.equal(CareerSchema.SCHEMA_VERSION, profile.version)
    assert.are.equal(1000, profile.createdAt)
    for _, key in ipairs({ "character", "skills", "licences", "reputation", "contracts", "logbook" }) do
      assert.are.same({}, profile[key])
    end
  end)

  it("migrates a v0 profile and fills missing containers", function()
    local migrated, changed = CareerSchema.Migrate({ version = 0, skills = { logistics = { xp = 5 } } }, 42)
    assert.is_true(changed)
    assert.are.equal(CareerSchema.SCHEMA_VERSION, migrated.version)
    assert.are.equal(42, migrated.createdAt)
    assert.are.equal(5, migrated.skills.logistics.xp)
    assert.are.same({}, migrated.licences)
  end)

  it("refuses a profile from a newer client schema", function()
    local migrated, changed, err = CareerSchema.Migrate({ version = CareerSchema.SCHEMA_VERSION + 5 })
    assert.is_nil(migrated)
    assert.is_false(changed)
    assert.is_truthy(err:match("newer"))
  end)

  it("treats non-table input as a fresh profile", function()
    local migrated, changed = CareerSchema.Migrate("nope", 7)
    assert.is_true(changed)
    assert.are.equal(CareerSchema.SCHEMA_VERSION, migrated.version)
  end)

  it("creates skill entries on demand and checks licences", function()
    local profile = CareerSchema.NewProfile(0)
    local skill = CareerSchema.GetSkill(profile, "logistics")
    assert.are.equal(0, skill.xp)
    assert.are.equal(1, skill.level)
    assert.is_false(CareerSchema.HasLicence(profile, "hd"))
    profile.licences.hd = true
    assert.is_true(CareerSchema.HasLicence(profile, "hd"))
  end)
end)

describe("CareerConfig", function()
  it("returns independent default copies", function()
    local a = CareerConfig.Defaults()
    local b = CareerConfig.Defaults()
    a.xp.base = 999
    assert.are_not.equal(999, b.xp.base)
    assert.are_not.equal(999, CareerConfig.DEFAULTS.xp.base)
  end)

  it("merges known keys only and ignores wrong types", function()
    local config = CareerConfig.FromString(json.stringify({
      xp = { base = 500, bogus = 1 },
      pay = { moneyPercentPerLevel = 0.1 },
      unknownTop = true,
      logbookMax = "many",
    }))
    assert.are.equal(500, config.xp.base)
    assert.are.equal(0.1, config.pay.moneyPercentPerLevel)
    assert.are.equal(CareerConfig.DEFAULTS.xp.growth, config.xp.growth)
    assert.is_nil(config.xp.bogus)
    assert.is_nil(config.unknownTop)
    assert.are.equal(CareerConfig.DEFAULTS.logbookMax, config.logbookMax)
  end)

  it("falls back to defaults on invalid JSON with an error", function()
    local config, err = CareerConfig.FromString("{not json")
    assert.is_truthy(err)
    assert.are.equal(CareerConfig.DEFAULTS.xp.base, config.xp.base)
  end)

  it("loads from a file via injected fs", function()
    local fs = memFs({ ["/mod/career_config.json"] = '{"xp":{"base":300}}' })
    local config, err = CareerConfig.Load(fs, "/mod/career_config.json")
    assert.is_nil(err)
    assert.are.equal(300, config.xp.base)
  end)

  it("returns defaults when the file is missing", function()
    local config = CareerConfig.Load(memFs(), "/mod/career_config.json")
    assert.are.equal(CareerConfig.DEFAULTS.xp.base, config.xp.base)
  end)
end)

describe("CareerProgression", function()
  local cfg = CareerConfig.Defaults()

  it("level 1 needs 0 XP and level 2 needs base", function()
    assert.are.equal(0, CareerProgression.XPToReach(1, cfg.xp))
    assert.are.equal(cfg.xp.base, CareerProgression.XPToReach(2, cfg.xp))
  end)

  it("levels grow monotonically and stop at maxLevel", function()
    local prev = -1
    for level = 1, cfg.xp.maxLevel do
      local threshold = CareerProgression.XPToReach(level, cfg.xp)
      assert.is_true(threshold >= prev)
      prev = threshold
    end
    assert.are.equal(
      CareerProgression.XPToReach(cfg.xp.maxLevel, cfg.xp),
      CareerProgression.XPToReach(cfg.xp.maxLevel + 10, cfg.xp))
  end)

  it("resolves level from XP at the threshold boundaries", function()
    local need2 = CareerProgression.XPToReach(2, cfg.xp)
    assert.are.equal(1, CareerProgression.LevelFromXP(need2 - 1, cfg.xp))
    assert.are.equal(2, CareerProgression.LevelFromXP(need2, cfg.xp))
  end)

  it("multiplies pay by the configured percent per level", function()
    assert.are.equal(1.0, CareerProgression.MoneyMultiplier(1, cfg.pay))
    assert.are.equal(1.25, CareerProgression.MoneyMultiplier(6, cfg.pay))
  end)

  it("adds XP, recomputes level and reports levels gained", function()
    local profile = CareerSchema.NewProfile(0)
    local entry, gained = CareerProgression.AddXP(profile, "logistics", cfg.xp.base, cfg)
    assert.are.equal(2, entry.level)
    assert.are.equal(1, gained)
    local again, gainedAgain = CareerProgression.AddXP(profile, "logistics", 1, cfg)
    assert.are.equal(2, again.level)
    assert.are.equal(0, gainedAgain)
  end)

  it("clamps XP at zero", function()
    local profile = CareerSchema.NewProfile(0)
    local entry = CareerProgression.AddXP(profile, "recovery", -500, cfg)
    assert.are.equal(0, entry.xp)
    assert.are.equal(1, entry.level)
  end)
end)

describe("CareerStore", function()
  it("creates and persists a profile when the file is missing", function()
    local fs = memFs()
    local store = CareerStore.new({ path = "/mod/career_profile.json", fs = fs, now = function() return 10 end })
    local profile = store:Load()
    assert.are.equal(CareerSchema.SCHEMA_VERSION, profile.version)
    assert.is_truthy(fs.files["/mod/career_profile.json"])
  end)

  it("round-trips a saved profile through JSON", function()
    local fs = memFs()
    local now = 100
    local store = CareerStore.new({ path = "/mod/career_profile.json", fs = fs, now = function() return now end })
    local profile = store:Load()
    CareerProgression.AddXP(profile, "logistics", 250, CareerConfig.Defaults())
    store:Save()

    local store2 = CareerStore.new({ path = "/mod/career_profile.json", fs = fs, now = function() return now end })
    local reloaded = store2:Load()
    assert.are.equal(250, reloaded.skills.logistics.xp)
    assert.are.equal(2, reloaded.skills.logistics.level)
    assert.are.equal(100, reloaded.updatedAt)
    assert.is_nil(fs.files["/mod/career_profile.json.tmp"])
  end)

  it("rotates a corrupt profile to .corrupt and starts fresh", function()
    local fs = memFs({ ["/mod/career_profile.json"] = "{broken" })
    local store = CareerStore.new({ path = "/mod/career_profile.json", fs = fs, now = function() return 1 end })
    local profile = store:Load()
    assert.are.equal(CareerSchema.SCHEMA_VERSION, profile.version)
    assert.is_truthy(store.lastError)
    assert.are.equal("{broken", fs.files["/mod/career_profile.json.corrupt"])
    assert.is_truthy(fs.files["/mod/career_profile.json"])
  end)

  it("migrates an old profile on load and persists the upgrade", function()
    local old = json.stringify({ version = 0, skills = { logistics = { xp = 10, level = 1 } } })
    local fs = memFs({ ["/mod/career_profile.json"] = old })
    local store = CareerStore.new({ path = "/mod/career_profile.json", fs = fs, now = function() return 5 end })
    local profile = store:Load()
    assert.are.equal(CareerSchema.SCHEMA_VERSION, profile.version)
    assert.are.same({}, profile.logbook)
    assert.are.equal(10, profile.skills.logistics.xp)
  end)

  it("falls back to a direct write when rename fails", function()
    local writes = {}
    local fs = {
      open = function(path, mode)
        local buffer = {}
        return {
          read = function() return nil end,
          write = function(_, s) buffer[#buffer + 1] = s end,
          close = function() writes[path] = table.concat(buffer) end,
        }
      end,
      rename = function() return nil end,
      remove = function() return true end,
    }
    local store = CareerStore.new({ path = "/mod/career_profile.json", fs = fs, now = function() return 1 end })
    assert.is_true(store:Reset() ~= nil)
    assert.is_truthy(writes["/mod/career_profile.json"])
  end)
end)

describe("CareerCore", function()
  local function freshCore(files)
    local fs = memFs(files)
    local now = 1000
    CareerCore.Init({ modDir = "/mod", fs = fs, now = function() return now end })
    return fs, now
  end

  it("initialises a profile and reports a status line", function()
    freshCore()
    local status = CareerCore.StatusLine()
    assert.is_truthy(status:match("^Career v1"))
    assert.is_truthy(status:match("no progress yet"))
  end)

  it("adds XP, levels the branch and persists", function()
    local fs = freshCore()
    local entry, gained = CareerCore.AddXP("logistics", 200)
    assert.are.equal(2, entry.level)
    assert.are.equal(1, gained)
    local saved = json.parse(fs.files["/mod/career_profile.json"])
    assert.are.equal(2, saved.skills.logistics.level)
  end)

  it("records logbook entries and caps them at logbookMax", function()
    local files = { ["/mod/career_config.json"] = '{"logbookMax":3}' }
    freshCore(files)
    for i = 1, 5 do
      CareerCore.RecordLog("xp", "entry " .. i)
    end
    local profile = CareerCore.Profile()
    assert.are.equal(3, #profile.logbook)
    assert.are.equal("entry 3", profile.logbook[1].message)
    assert.are.equal("entry 5", profile.logbook[3].message)
  end)

  it("builds a view model with the trade branches", function()
    freshCore()
    CareerCore.AddXP("recovery", 200)
    local view = CareerCore.GetViewModel()
    assert.are.equal(#CareerSchema.SKILL_BRANCHES, #view.branches)
    local recovery
    for _, branch in ipairs(view.branches) do
      if branch.branch == "recovery" then recovery = branch end
    end
    assert.are.equal(2, recovery.level)
    assert.are.equal(CareerProgression.XPToReach(3, CareerConfig.Defaults().xp), recovery.nextXP)
  end)

  it("resets the profile", function()
    freshCore()
    CareerCore.AddXP("logistics", 500)
    CareerCore.Reset()
    assert.is_nil(CareerCore.Profile().skills.logistics)
  end)
end)

describe("CareerProbe", function()
  local function fakePC()
    local state = {
      IsValid = function() return true end,
      GetFullName = function() return "AMotorTownPlayerController /Game/Fake" end,
      PlayerState = {
        IsValid = function() return true end,
        GetFullName = function() return "AMotorTownPlayerState /Game/Fake" end,
        bIsHost = false,
        bIsAdmin = false,
        Levels = { 3, 1 },
      },
      K2_GetPawn = function() return nil end,
    }
    return state
  end

  it("collects readable fields and notes instead of throwing", function()
    local pc = fakePC()
    local report = assert(CareerProbe.Collect(pc))
    assert.are.equal("AMotorTownPlayerController /Game/Fake", report.fields["pc.class"])
    assert.are.equal(false, report.fields["ps.bIsHost"])
    assert.are.same({ 3, 1 }, report.fields["ps.levels"])
  end)

  it("returns an error for an invalid controller", function()
    local report, err = CareerProbe.Collect({ IsValid = function() return false end })
    assert.is_nil(report)
    assert.is_truthy(err)
  end)
end)
