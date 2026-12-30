--- CareerApi — backend bridge stub for the client career core (Stage 0).
--- Reads are wired through the existing `fetch` cdylib (HTTPS GET + JSON parse);
--- writes are not part of Stage 0. Disabled unless config.api.enabled = true, so
--- the client behaves identically with no backend running.

local M = {}

--- True when the config enables the backend bridge.
---@param config table CareerConfig-shaped
---@return boolean
function M.IsEnabled(config)
  return config ~= nil and config.api ~= nil and config.api.enabled == true
    and type(config.api.baseUrl) == "string" and config.api.baseUrl ~= ""
end

--- Join the configured base URL with an endpoint path.
---@param config table
---@param path string
---@return string|nil
function M.Url(config, path)
  if not M.IsEnabled(config) then return nil end
  local base = config.api.baseUrl:gsub("/+$", "")
  path = tostring(path or ""):gsub("^/+", "")
  if path == "" then return base end
  return base .. "/" .. path
end

--- GET a career endpoint and return parsed JSON. Never raises.
---@param config table
---@param path string
---@return table|nil data
---@return string|nil err
function M.Get(config, path)
  if not M.IsEnabled(config) then return nil, "career api disabled" end
  local okFetch, fetch = pcall(require, "fetch")
  if not okFetch or type(fetch) ~= "table" then
    return nil, "fetch module unavailable"
  end
  local url = M.Url(config, path)
  if not url then return nil, "career api url invalid" end
  local ok, data, err = pcall(fetch.get, url)
  if not ok then return nil, tostring(data) end
  if data == nil then return nil, tostring(err or "request failed") end
  return data, nil
end

return M
