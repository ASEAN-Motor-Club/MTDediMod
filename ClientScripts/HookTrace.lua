--- Last-callback trace for the client mod.
---
--- The client keeps crashing on disconnect inside UE4SS'
--- `Virtual UObject::ProcessEvent` shim (UE4SS.dll+0x456d6, reading
--- 0x1e3200ca8 every time): a Lua callback used a UObject that the disconnect
--- had already destroyed, so the object's vtable was read from freed memory.
--- Native access violations cannot be caught by `pcall`, and UE4SS logs
--- nothing, so the minidump names the module but never the callback.
---
--- This module closes that gap. It wraps every deferred/entry point before any
--- module registers anything - `RegisterHook` pre/post, `ExecuteWithDelay`,
--- `ExecuteInGameThread` and `LoopInGameThreadWithDelay` - and appends a
--- flushed line to `racecam/hook_trace.log` naming the callback plus the
--- `file:line` of the Lua closure, right before it runs. Rare callbacks also
--- log their exit, so the last entry without an exit names the culprit;
--- per-frame loops only log when the label changes, so the file stays small.
---
--- It also refuses deferred work once a world has existed and then
--- disappeared: that is the teardown window in which stale UObjects live.

local ModPath = require("ModPath")
local Statics = require("Statics")

local M = {}

local TRACE_FILE = "hook_trace.log"
local HOT_REPEAT_S = 15

M.SLOW_THRESHOLD_MS = 50
M.MAX_BYTES = 512 * 1024

local wall_clock
do
    local ok, sock = pcall(require, "socket")
    if ok and type(sock) == "table" and type(sock.gettime) == "function" then
        wall_clock = sock.gettime
    else
        wall_clock = os.clock
    end
end
local clock_fn = wall_clock

local function clock_s()
    local ok, t = pcall(clock_fn)
    local v = ok and tonumber(t) or 0
    if v ~= v then return 0 end
    return v
end

local path = nil
local fh = nil
local last_key_time = {}
local had_world = false
local world_gone = false
local installed = false
local messages_hooked = false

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

local function rotated_archive_path(p)
    local stem = p:gsub("%.log$", "")
    local base = string.format("%s.%s", stem, os.date("%Y%m%d-%H%M%S"))
    local cand = base .. ".log"
    for i = 1, 99 do
        local probe = io.open(cand, "r")
        if not probe then return cand end
        probe:close()
        cand = string.format("%s.%d.log", base, i)
    end
    return cand
end

local function maybe_rotate()
    if not fh then return end
    local max_bytes = tonumber(M.MAX_BYTES) or (512 * 1024)
    local ok_sz, pos = pcall(function() return fh:seek("end") end)
    if not ok_sz or type(pos) ~= "number" or pos < max_bytes then return end
    pcall(function() fh:close() end)
    fh = nil
    local p = trace_path()
    local archive = rotated_archive_path(p)
    pcall(os.rename, p, archive)
    if reopen("w") then
        pcall(function()
            fh:write("# trace rotated at " .. os.date("%Y-%m-%d %H:%M:%S") .. " -> " .. archive .. "\n")
            fh:flush()
        end)
    end
end

---Append one flushed line, so a hard process kill loses nothing.
---@param key string   dedupe key
---@param text string  line body
---@param hot boolean  true for throttled per-key repeats (e.g. SKIP lines)
local function emit(key, text, hot)
    local now = os.time()
    if hot then
        local prev = last_key_time[key]
        if prev and (now - prev) < HOT_REPEAT_S then return end
        last_key_time[key] = now
    end
    if not fh and not reopen("a") then return end
    maybe_rotate()
    if not fh then return end
    pcall(function()
        fh:write(string.format("%s %s\n", os.date("%H:%M:%S"), text))
        fh:flush()
    end)
end

---Low-volume phase note exported as `_G.RACECAM_TRACE_NOTE`.
---@param text any
function M.note(text)
    emit("NOTE", "NOTE " .. tostring(text or ""), false)
end

---@param fn function
---@return string
local function where(fn)
    local ok, info = pcall(debug.getinfo, fn, "S")
    if ok and info then
        return string.format("%s:%d", info.short_src or "?", info.linedefined or 0)
    end
    return "?"
end

local function is_callable(v)
    local t = type(v)
    return t == "function" or t == "userdata"
end

local function uobj_valid(o)
    if o == nil then return false end
    if is_callable(o.IsValid) then
        local ok, v = pcall(function() return o:IsValid() end)
        if not ok or v ~= true then return false end
    end
    local ok_d, destroying = pcall(function()
        return is_callable(o.IsActorBeingDestroyed) and o:IsActorBeingDestroyed() == true
    end)
    if ok_d and destroying == true then return false end
    return true
end

---True while a valid world (and PC, when GetMyPlayerController exists) exists.
---GetCachedWorld() returns CreateInvalidObject() (non-nil userdata) when no
---world is live, so we MUST check :IsValid() rather than `w ~= nil`.
local function world_ok()
    local w_ok = true
    if type(GetCachedWorld) == "function" then
        local ok, w = pcall(GetCachedWorld)
        w_ok = ok and uobj_valid(w)
    end
    local pc_ok = true
    if w_ok and type(GetMyPlayerController) == "function" then
        local ok, pc = pcall(GetMyPlayerController)
        pc_ok = ok and uobj_valid(pc)
    end
    if w_ok and pc_ok then
        had_world = true
        if world_gone then
            world_gone = false
            emit("WORLD", "WORLD back", false)
        end
        return true
    end
    if had_world and not world_gone then
        world_gone = true
        emit("WORLD", "WORLD gone - deferred work suspended", false)
    end
    return false
end

---@param kind string
---@param label string
---@param fn function|nil
---@param hot boolean|nil  per-frame/loop callback (log only SLOW/SKIP/ERR)
---@param skip_ret any     value returned when skipped during teardown
---@return function|nil
local function wrap(kind, label, fn, hot, skip_ret)
    if type(fn) ~= "function" then return fn end
    local full = label .. " (" .. where(fn) .. ")"
    local key = kind .. full
    return function(...)
        if not world_ok() and had_world then
            emit(key .. "skip", "SKIP " .. full .. " [world gone]", true)
            return skip_ret
        end
        if not hot then
            emit(key, kind .. " " .. full, false)
        end
        local t0 = clock_s()
        local res = table.pack(pcall(fn, ...))
        local elapsed_ms = (clock_s() - t0) * 1000.0
        local slow_thresh = tonumber(M.SLOW_THRESHOLD_MS) or 50
        if res[1] then
            if elapsed_ms >= slow_thresh then
                emit(key .. " slow", string.format("SLOW %.1fms %s %s", elapsed_ms, kind, full), false)
            elseif not hot then
                emit(key .. " ok", kind .. "-ok " .. label, false)
            end
        else
            emit(key .. " err", kind .. "-ERR " .. label .. " :: " .. tostring(res[2]), false)
        end
        return table.unpack(res, 2, res.n)
    end
end

---Wrap the deferred-work entry points, then forget about it.
function M.install()
    if installed then return true end
    installed = true

    if not reopen("a") then return false end
    _G.RACECAM_TRACE_NOTE = M.note
    emit("BOOT", "BOOT HookTrace v" .. tostring(Statics.ModVersion) .. " lua=" .. tostring(_VERSION) ..
        " slow_ms=" .. tostring(M.SLOW_THRESHOLD_MS), false)

    if type(RegisterHook) == "function" then
        local orig_hook = RegisterHook
        RegisterHook = function(hook_path, pre, post)
            local label = "hook:" .. tostring(hook_path)
            emit("REG", "REG " .. label, false)
            return orig_hook(hook_path,
                wrap("PRE", label, pre, false),
                wrap("POST", label, post, false))
        end
    end

    if type(ExecuteWithDelay) == "function" then
        local orig_delay = ExecuteWithDelay
        ExecuteWithDelay = function(delay, fn)
            return orig_delay(delay, wrap("DELAY", tostring(delay) .. "ms", fn, false))
        end
    end

    if type(ExecuteInGameThread) == "function" then
        local orig_thread = ExecuteInGameThread
        ExecuteInGameThread = function(fn)
            return orig_thread(wrap("THREAD", "ExecuteInGameThread", fn, false))
        end
    end

    if type(LoopInGameThreadWithDelay) == "function" then
        local orig_loop = LoopInGameThreadWithDelay
        LoopInGameThreadWithDelay = function(delay, fn)
            return orig_loop(delay, wrap("LOOP", tostring(delay) .. "ms", fn, true, false))
        end
    end

    if type(LoopInGameThreadAfterFrames) == "function" then
        local orig_frames = LoopInGameThreadAfterFrames
        LoopInGameThreadAfterFrames = function(frames, fn)
            return orig_frames(frames, wrap("FRAME", tostring(frames) .. "f", fn, true, false))
        end
    end

    return true
end

---@return string|nil
function M.path()
    if path then return path end
    return trace_path()
end

---Log every user-visible message the server or the game pushes at us.
---A kick reason arrives through one of these three UFUNCTIONs and nowhere
---else, so without this the disconnect has no recorded cause on the client.
---Params are scanned rather than named: the three functions take different
---signatures and UE4SS does not expose them.
function M.hook_messages()
    if messages_hooked then return true end
    messages_hooked = true
    if type(RegisterHook) ~= "function" then return false end

    local function text_of(...)
        local parts = {}
        for i = 1, select("#", ...) do
            local v = select(i, ...)
            local t = type(v)
            if t == "string" and v ~= "" then
                parts[#parts + 1] = v
            elseif t == "number" then
                parts[#parts + 1] = tostring(v)
            end
        end
        return table.concat(parts, " | ")
    end

    local function handler(kind)
        return function(_context, ...)
            local ok, text = pcall(text_of, ...)
            if ok and text and text ~= "" then
                M.note("MSG " .. kind .. ": " .. text)
            end
        end
    end

    for _, entry in ipairs({
        { "/Script/MotorTown.MotorTownPlayerController:ClientShowSystemMessage", "SYSTEM" },
        { "/Script/MotorTown.MotorTownPlayerController:ClientShowErrorMessage", "ERROR" },
        { "/Script/MotorTown.MotorTownPlayerController:ClientShowPopupMessage", "POPUP" },
    }) do
        pcall(RegisterHook, entry[1], handler(entry[2]))
    end
    return true
end

-- Test seams (harmless in production).
M._set_clock = function(fn) clock_fn = fn or wall_clock end
M._set_path = function(p)
    if fh then pcall(function() fh:close() end); fh = nil end
    path = p
end
M._world_ok = world_ok
M._reset = function()
    if fh then pcall(function() fh:close() end); fh = nil end
    last_key_time = {}
    had_world = false
    world_gone = false
    installed = false
    clock_fn = wall_clock
    M.SLOW_THRESHOLD_MS = 50
    M.MAX_BYTES = 512 * 1024
end

return M
