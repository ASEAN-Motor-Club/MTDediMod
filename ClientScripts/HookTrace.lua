--- Last-callback trace for the client mod.
---
--- The client has crashed on disconnect more than once inside UE4SS'
--- `Virtual UObject::ProcessEvent` shim (UE4SS.dll+0x456d6): a Lua callback
--- dereferenced a UObject that the disconnect had already destroyed, so the
--- object's vtable read came from freed memory. Lua errors there are not
--- catchable - `pcall` cannot see a native access violation - and UE4SS logs
--- nothing, so the dump names the module but never the callback.
---
--- This module closes that gap: it wraps every deferred/entry callback
--- (`RegisterHook` pre/post, `ExecuteWithDelay`, `ExecuteInGameThread`) and
--- appends one line naming the callback *before* it runs, flushed
--- immediately. If the client dies inside a callback, the last line of
--- `racecam/hook_trace.log` is the culprit. When the label stops repeating,
--- playback resumes at the next line.
---
--- It also refuses to run deferred work once a world has been seen and then
--- disappeared: that is the teardown window in which stale UObjects live.

local ModPath = require("ModPath")
local Statics = require("Statics")

local M = {}

local TRACE_FILE = "hook_trace.log"
local MAX_LINES = 4000

local path = nil
local fh = nil
local lines = 0
local last_label = nil
local had_world = false
local installed = false

local function trace_path()
    if path then return path end
    local ok, P = pcall(require, "RaceCam/paths")
    local dir
    if ok and P and type(P.data_dir) == "function" then
        dir = P.data_dir()
    else
        dir = ModPath.game_root() .. "/ue4ss/Mods/" .. Statics.ModName .. "/racecam/"
    end
    path = dir .. TRACE_FILE
    return path
end

local function reopen(mode)
    if fh then
        pcall(function() fh:close() end)
        fh = nil
    end
    local ok, f = pcall(io.open, trace_path(), mode or "a")
    if ok and f then
        fh = f
        return true
    end
    return false
end

---Append one line and flush it, so a hard process kill loses nothing.
---@param kind string
---@param label string
local function note(kind, label)
    if not fh and not reopen("a") then return end
    if lines >= MAX_LINES then
        if not reopen("w") then return end
        lines = 0
        pcall(function()
            fh:write("# trace rotated at " .. os.date("%Y-%m-%d %H:%M:%S") .. "\n")
            fh:flush()
        end)
    end
    local ok = pcall(function()
        fh:write(string.format("%s %-6s %s\n", os.date("%H:%M:%S"), kind, label))
        fh:flush()
    end)
    if ok then lines = lines + 1 end
end

---@param fn function
---@return string
local function where(fn)
    local ok, info = pcall(debug.getinfo, fn, "S")
    if ok and info then
        local src = info.short_src or "?"
        return string.format("%s:%d", src, info.linedefined or 0)
    end
    return "?"
end

---True while a world exists. Once one has existed, a nil world means the
---client is tearing down - exactly when stale UObjects are dangerous.
local function world_alive()
    if type(GetCachedWorld) ~= "function" then return true end
    local ok, w = pcall(GetCachedWorld)
    if ok and w ~= nil then
        had_world = true
        return true
    end
    return false
end

---@param kind string
---@param label string
---@param fn function|nil
---@return function|nil
local function wrap(kind, label, fn)
    if type(fn) ~= "function" then return fn end
    local call_site = where(fn)
    local full = label .. " (" .. call_site .. ")"
    return function(...)
        if had_world and not world_alive() then
            note(kind, "SKIP " .. full .. " world gone")
            return
        end
        note(kind, full)
        return fn(...)
    end
end

---Wrap the deferred-work entry points, then forget about it.
function M.install()
    if installed then return true end
    installed = true

    if not reopen("a") then return false end
    note("BOOT", "HookTrace on " .. tostring(Statics.ModVersion) .. " " .. tostring(package.config))

    if type(RegisterHook) == "function" then
        local orig_hook = RegisterHook
        RegisterHook = function(hook_path, pre, post)
            local label = "hook:" .. tostring(hook_path)
            note("REG", label)
            return orig_hook(hook_path,
                wrap("PRE", label, pre),
                wrap("POST", label, post))
        end
    end

    if type(ExecuteWithDelay) == "function" then
        local orig_delay = ExecuteWithDelay
        ExecuteWithDelay = function(delay, fn)
            return orig_delay(delay, wrap("DELAY", tostring(delay) .. "ms", fn))
        end
    end

    if type(ExecuteInGameThread) == "function" then
        local orig_thread = ExecuteInGameThread
        ExecuteInGameThread = function(fn)
            return orig_thread(wrap("THREAD", "ExecuteInGameThread", fn))
        end
    end

    return true
end

---@return string|nil
function M.path()
    if path then return path end
    return trace_path()
end

return M
