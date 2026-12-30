--- CareerCommands — chat commands for the client-side career core.
--- Merged into whichever Commands.lua the build ships (admin or player variant).

local CareerCore = require("CareerCore")
local CareerProbe = require("CareerProbe")
local CareerApi = require("CareerApi")

local Commands = {}

local function notify(PC, message)
  LogOutput("INFO", "%s", message)
  if PC and type(PC.ClientShowSystemMessage) == "function" then
    pcall(function() PC:ClientShowSystemMessage(message) end)
  end
end

Commands["/career"] = function(PC, args)
  notify(PC, CareerCore.StatusLine())
end

Commands["/career_probe"] = function(PC, args)
  local report, pathOrErr = CareerProbe.Run(PC)
  if report then
    notify(PC, "career probe written: " .. tostring(pathOrErr))
  else
    notify(PC, "career probe failed: " .. tostring(pathOrErr))
  end
end

Commands["/career_phone"] = function(PC, args)
  local ok, phone = pcall(require, "CareerPhone")
  if not ok or type(phone) ~= "table" then
    notify(PC, "career phone unavailable: " .. tostring(phone))
    return
  end
  local toggled, err = pcall(phone.Toggle)
  if not toggled then
    notify(PC, "career phone error: " .. tostring(err))
  end
end

Commands["/career_api"] = function(PC, args)
  local data, err = CareerApi.Get(CareerCore.Config(), args[1] or "")
  if data then
    notify(PC, "career api ok")
  else
    notify(PC, "career api: " .. tostring(err))
  end
end

Commands["/career_reset"] = function(PC, args)
  CareerCore.Reset()
  notify(PC, "career profile reset")
end

Commands["/career_xp"] = function(PC, args)
  local branch = args[1]
  local amount = tonumber(args[2])
  if not branch or not amount then
    notify(PC, "usage: /career_xp <branch> <amount>")
    return
  end
  local entry, gained = CareerCore.AddXP(branch, amount)
  CareerCore.RecordLog("xp", string.format("%s +%d xp -> L%d", branch, amount, entry.level))
  notify(PC, string.format("%s: %d xp, level %d (+%d)", branch, entry.xp, entry.level, gained))
end

return Commands
