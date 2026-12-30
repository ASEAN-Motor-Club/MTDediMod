-- Tests for ClientScripts/CareerProbe.lua — the Sanitize helper that keeps the probe
-- report JSON-encodable (probe values include UE userdata; json.stringify throws on those).

local CareerProbe = require("CareerProbe")
local json = require("JsonParser")

describe("CareerProbe.Sanitize", function()
  it("passes strings, booleans and numbers through", function()
    assert.are.equal("x", CareerProbe.Sanitize("x"))
    assert.is_true(CareerProbe.Sanitize(true))
    assert.are.equal(42, CareerProbe.Sanitize(42))
  end)

  it("turns non-finite numbers into strings", function()
    assert.are.equal("inf", CareerProbe.Sanitize(math.huge))
    assert.are.equal("-inf", CareerProbe.Sanitize(-math.huge))
    local nanText = CareerProbe.Sanitize(0 / 0)
    assert.is_string(nanText)
    assert.is_truthy(nanText:lower():match("nan"))
  end)

  it("describes userdata and functions instead of passing them through", function()
    local userdataDesc = CareerProbe.Sanitize(io.stdout)
    assert.is_truthy(userdataDesc:match("^<userdata"))
    local fnDesc = CareerProbe.Sanitize(function() end)
    assert.is_truthy(fnDesc:match("^<function"))
  end)

  it("copies nested tables and caps depth so cycles terminate", function()
    local cycle = {}
    cycle.self = cycle
    local clean = CareerProbe.Sanitize({ a = { b = cycle } })
    assert.are.equal("table", type(clean.a.b.self))
  end)

  it("produces a report that json.stringify can encode and parse back", function()
    local report = {
      at = 1700000000,
      fields = { ["pc.Money"] = io.stdout, ["ps.levels"] = { 1, 2, 3 }, ok = true },
      notes = { "pc.pawn: failed" },
    }
    local encoded = json.stringify(CareerProbe.Sanitize(report))
    assert.is_string(encoded)
    local parsed = json.parse(encoded)
    assert.are.equal(1700000000, parsed.at)
    assert.are.equal(3, #parsed.fields["ps.levels"])
    assert.is_true(parsed.fields.ok)
  end)
end)
