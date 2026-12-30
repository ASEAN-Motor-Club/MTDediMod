-- Tests for ClientScripts/CareerApi.lua (Stage 0 backend bridge stub).

local CareerApi = require("CareerApi")

describe("CareerApi", function()
  local disabled = { api = { enabled = false, baseUrl = "https://x" } }
  local enabled = { api = { enabled = true, baseUrl = "https://api.example.com/career/" } }

  it("stays off when disabled", function()
    assert.is_false(CareerApi.IsEnabled(disabled))
    assert.is_nil(CareerApi.Url(disabled, "ping"))
    local data, err = CareerApi.Get(disabled, "ping")
    assert.is_nil(data)
    assert.is_truthy(err:match("disabled"))
  end)

  it("requires a non-empty base URL", function()
    assert.is_false(CareerApi.IsEnabled({ api = { enabled = true, baseUrl = "" } }))
  end)

  it("joins the base URL and path without double slashes", function()
    assert.are.equal("https://api.example.com/career/ping", CareerApi.Url(enabled, "/ping"))
    assert.are.equal("https://api.example.com/career/ping", CareerApi.Url(enabled, "ping"))
    assert.are.equal("https://api.example.com/career", CareerApi.Url(enabled, ""))
  end)

  it("returns the fetch error without raising", function()
    package.loaded["fetch"] = nil
    local saved = package.loaded["fetch"]
    -- Stub fetch module in package.loaded for this test.
    package.loaded["fetch"] = {
      get = function() return nil, "network down" end,
    }
    local data, err = CareerApi.Get(enabled, "ping")
    package.loaded["fetch"] = saved
    assert.is_nil(data)
    assert.are.equal("network down", err)
  end)

  it("returns parsed data when fetch succeeds", function()
    local saved = package.loaded["fetch"]
    local seenUrl
    package.loaded["fetch"] = {
      get = function(url) seenUrl = url; return { ok = true } end,
    }
    local data, err = CareerApi.Get(enabled, "ping")
    package.loaded["fetch"] = saved
    assert.is_nil(err)
    assert.is_true(data.ok)
    assert.are.equal("https://api.example.com/career/ping", seenUrl)
  end)
end)
