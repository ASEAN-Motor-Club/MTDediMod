--- CareerStore — local JSON persistence for the client-side career profile.
--- One flat file in the mod folder (no directory creation: shelling out to mkdir
--- pops a console window on the player's desktop).
--- Pure Lua with injectable fs / clock so it runs under busted.

local json = require("JsonParser")
local CareerSchema = require("CareerSchema")

local Store = {}
Store.__index = Store

local defaultFs = {
  open = function(path, mode) return io.open(path, mode) end,
  rename = function(from, to) return os.rename(from, to) end,
  remove = function(path) return os.remove(path) end,
}

local M = {}

--- Create a store bound to one profile file.
---@param opts table { path=string, fs=table?, now=function? }
---@return table store
function M.new(opts)
  opts = opts or {}
  if type(opts.path) ~= "string" or opts.path == "" then
    error("CareerStore.new: opts.path is required")
  end
  return setmetatable({
    path = opts.path,
    fs = opts.fs or defaultFs,
    now = opts.now or os.time,
    profile = nil,
    lastError = nil,
  }, Store)
end

--- Load the profile from disk, migrating it if needed. Creates a fresh profile
--- when the file is missing, and rotates an unreadable one to `<path>.corrupt`.
---@return table profile
function Store:Load()
  local file = self.fs.open(self.path, "rb")
  if not file then
    self.profile = CareerSchema.NewProfile(self.now())
    self:Save()
    return self.profile
  end

  local raw = file:read("*a")
  file:close()

  local ok, parsed = pcall(json.parse, raw)
  if not ok or type(parsed) ~= "table" then
    self.lastError = "corrupt career profile JSON; rotated and reset"
    self.fs.rename(self.path, self.path .. ".corrupt")
    self.profile = CareerSchema.NewProfile(self.now())
    self:Save()
    return self.profile
  end

  local profile, changed, err = CareerSchema.Migrate(parsed, self.now())
  if err then
    self.lastError = err
    self.profile = CareerSchema.NewProfile(self.now())
    self:Save()
    return self.profile
  end

  self.profile = profile
  if changed then self:Save() end
  return self.profile
end

--- Write the profile back: temp file + replace, falling back to a direct write
--- (Windows os.rename will not overwrite an existing target).
---@return boolean ok
function Store:Save()
  if not self.profile then return false end
  self.profile.updatedAt = self.now()
  local raw = json.stringify(self.profile)
  local tmp = self.path .. ".tmp"

  local file = self.fs.open(tmp, "wb")
  if file then
    file:write(raw)
    file:close()
    self.fs.remove(self.path)
    if self.fs.rename(tmp, self.path) then
      return true
    end
  end

  local direct = self.fs.open(self.path, "wb")
  if not direct then
    self.lastError = "cannot write career profile: " .. tostring(self.path)
    return false
  end
  direct:write(raw)
  direct:close()
  return true
end

--- Lazy accessor: loads on first use.
---@return table profile
function Store:Profile()
  if not self.profile then return self:Load() end
  return self.profile
end

--- Discard progress and start a fresh profile.
---@return table profile
function Store:Reset()
  self.profile = CareerSchema.NewProfile(self.now())
  self:Save()
  return self.profile
end

return M
