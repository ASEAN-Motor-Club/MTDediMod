-- Tests for the pure text logic in ClientScripts/CareerPhone.lua (Stage 0 phone shell).

local CareerPhone = require("CareerPhone")

describe("CareerPhone.FormatBranch", function()
  it("formats a branch row with level, xp and multiplier", function()
    local line = CareerPhone.FormatBranch({ branch = "logistics", level = 2, xp = 250, nextXP = 450, multiplier = 1.05 })
    assert.are.equal("logistics  L2  250/450 XP  x1.05", line)
  end)

  it("falls back to defaults for missing fields", function()
    local line = CareerPhone.FormatBranch({ branch = "recovery" })
    assert.are.equal("recovery  L1  0/0 XP  x1.00", line)
  end)
end)

describe("CareerPhone.BuildTexts", function()
  it("builds title, summary and branch rows", function()
    local texts = CareerPhone.BuildTexts({
      licenceCount = 2,
      contractCount = 1,
      branches = {
        { branch = "logistics", level = 3, xp = 700, nextXP = 800, multiplier = 1.1 },
        { branch = "passenger", level = 1, xp = 0, nextXP = 200, multiplier = 1.0 },
      },
      recentLog = {},
    })
    assert.are.equal("AMC Career", texts.title)
    assert.are.equal("Licences 2  |  Contracts 1  |  Logbook 0", texts.summary)
    assert.are.equal(2, #texts.branches)
    assert.are.equal(0, #texts.log)
    assert.is_truthy(texts.footer:match("Ctrl%+Shift%+P"))
  end)

  it("keeps the five most recent logbook entries", function()
    local log = {}
    for i = 1, 8 do log[i] = { kind = "xp", message = "entry " .. i } end
    local texts = CareerPhone.BuildTexts({ branches = {}, recentLog = log })
    assert.are.equal(5, #texts.log)
    assert.are.equal("[xp] entry 4", texts.log[1])
    assert.are.equal("[xp] entry 8", texts.log[5])
  end)

  it("treats a nil view model as empty", function()
    local texts = CareerPhone.BuildTexts(nil)
    assert.are.equal(0, #texts.branches)
    assert.are.equal("Licences 0  |  Contracts 0  |  Logbook 0", texts.summary)
  end)
end)
