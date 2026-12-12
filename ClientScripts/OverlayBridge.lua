--- OverlayBridge — drives the Rust egui overlay (overlay/mt_overlay.dll).
---
--- The DLL draws the admin panel from a DXGI Present hook and owns input
--- (it can *consume* clicks and the Ctrl+Shift+F10 toggle, which UE4SS
--- keybinds cannot). It never touches UObjects; this file does that.
---
--- Every POLL_INTERVAL_MS on the game thread:
---   write one JSON line (current settings) to \\.\pipe\mt_overlay_up
---   read one JSON line ({visible, commands}) from \\.\pipe\mt_overlay_down
---   apply the commands through the Shortcuts API
--- The DLL answers every line at once, so the read does not stall the frame.

local json = require("JsonParser")
local config = require("ModConfig")
local build = require("BuildConfig")

-- RaceCam ships only with the Admin build, and only runs when the config says
-- so (main.lua applies the same gate). The pipe is opened for RaceCam and for
-- nothing else once the host is attached, so this must match main.lua exactly:
-- an admin who disabled RaceCam should not pay for a poll of a camera that was
-- never started.
local RaceCam = nil
if build.admin and config.GetModConfig("enableRaceCam") ~= false then
    local ok_rc, rc = pcall(require, "RaceCam/init")
    if ok_rc and type(rc) == "table" then RaceCam = rc end
end

local SHORTCUTS ---@type table filled in by Init()

-- Declared here because BuildRequest calls it and a `local function` further
-- down would resolve to the (nil) global there: the pipe fallback would throw
-- "attempt to call a nil value" every tenth poll while a menu is open.
local SampleAimNow

-- ── Config ────────────────────────────────────────────────────────────────
local POLL_INTERVAL_MS = 50
local MASS_EVERY_N_POLLS = 10   -- the aim trace is not free; ~500 ms is plenty
local IDENTITY_EVERY_N_POLLS = 10  -- character guid + API base, same cadence
local RECONNECT_EVERY_N_POLLS = 20
local PIPE_UP = [[\\.\pipe\mt_overlay_up]]
local PIPE_DOWN = [[\\.\pipe\mt_overlay_down]]

-- ── State ─────────────────────────────────────────────────────────────────
local up = nil    ---@type file*?
local down = nil  ---@type file*?
local pollCounter = 0
local pendingEvents = {}
local overlayVisible = false

-- The overlay raises MT_WANT_VISIBLE while a panel is open, and the C++ tick can
-- report it, so a panel's own visibility no longer costs a pipe round trip.
local visibleCache, visibleCacheAge = nil, 100
local function HostVisible()
    if visibleCache ~= nil and visibleCacheAge < 5 then
        visibleCacheAge = visibleCacheAge + 1
        return visibleCache
    end
    visibleCacheAge = 0
    if type(MTClient) == "table" and type(MTClient.WantsVisible) == "function" then
        local ok, flag = pcall(MTClient.WantsVisible)
        if ok and flag ~= nil then
            visibleCache = flag == true
            return visibleCache
        end
    end
    visibleCache = overlayVisible
    return visibleCache
end
-- Set when MotorTownClientMods owns the overlay: the C++ tick then applies
-- bShowMouseCursor from the MT_WANT_VISIBLE flag, and a second writer here
-- makes the two disagree for a frame (cursor flicker). One owner only.
local nativeOwnsOverlay = false
local pointsSent = false  -- teleport fallback list goes up once per connection

local function Disconnect(reason)
    if up then pcall(function() up:close() end) end
    if down then pcall(function() down:close() end) end
    up, down = nil, nil
    if reason then
        LogOutput("WARN", "[OverlayBridge] disconnected: %s", reason)
    end
end

local function Connect()
    -- Order matters: the DLL connects the up pipe first.
    up = io.open(PIPE_UP, "wb")
    if not up then return false end
    down = io.open(PIPE_DOWN, "rb")
    if not down then
        Disconnect()
        return false
    end
    LogOutput("INFO", "[OverlayBridge] connected to overlay")
    pointsSent = false
    return true
end

-- ── Commands from the overlay ─────────────────────────────────────────────
local TRIGGERS = {
    impulse = function() SHORTCUTS.ImpulseAimed() end,
    despawn = function() SHORTCUTS.DespawnAimed() end,
    door = function() SHORTCUTS.DoorToggle() end,
    engine = function() SHORTCUTS.EngineAimed() end,
    racecam_open = function()
        if not RaceCam then return end
        local ok, url = pcall(RaceCam.panel_url, false)
        if ok and type(url) == "string" then
            -- The URL carries #token=: never log it, hand it straight to the DLL.
            table.insert(pendingEvents, { kind = "open_url", url = url })
        end
    end,
    racecam_load_event = function()
        if not RaceCam then return end
        local ok, url = pcall(RaceCam.panel_url, true)
        if ok and type(url) == "string" then
            table.insert(pendingEvents, { kind = "open_url", url = url })
        end
    end,
    racecam_stop = function()
        if not RaceCam then return end
        pcall(RaceCam.panic_stop)
    end,
}

---Send a chat line as the local player (/tp and emotes are chat commands).
local function SendChat(text)
    local PC = GetMyPlayerController()
    if not PC or not PC:IsValid() then
        LogOutput("WARN", "[OverlayBridge] PlayerController not valid")
        return
    end
    PC:ServerSendChat(text, 0)
end

---The local character's guid, for the report window's default target.
---@return string
---The local character's display name, for `/tpto <who> <me>`.
---@return string
local function SelfName()
    local PC = GetMyPlayerController()
    if not PC or not PC:IsValid() then return "" end
    local PS = PC.PlayerState
    if not PS or not PS:IsValid() then return "" end
    local ok, name = pcall(function() return PS:GetPlayerName():ToString() end)
    if ok and type(name) == "string" then return name end
    return ""
end

local function SelfGuid()
    local PC = GetMyPlayerController()
    if not PC or not PC:IsValid() then return "" end
    local PS = PC.PlayerState
    if not PS or not PS:IsValid() then return "" end
    local guid = GuidToString(PS.CharacterGuid)
    if not guid or guid == "0000" then return "" end
    return guid
end

local COMMANDS = {
    set_impulse_mode = function(v) SHORTCUTS.SetImpulseMode(v) end,
    set_impulse_strength = function(v) SHORTCUTS.SetImpulseStrength(v) end,
    set_speed_kmh = function(v) SHORTCUTS.SetSpeedKmh(v) end,
    set_direction = function(v) SHORTCUTS.SetImpulseDirectionMode(v) end,
    set_origin = function(v) SHORTCUTS.SetImpulseOriginMode(v) end,
    set_right_click = function(v) SHORTCUTS.SetRightClickAction(v) end,
    trigger = function(v)
        local fn = TRIGGERS[v]
        if fn then fn() end
    end,
    teleport = function(v) SendChat("/tp " .. v) end,
    emote = function(v) SendChat(v) end,
    -- Backend admin commands (bulk respawns). Their reply is a game popup, not
    -- something this overlay can draw — the report window covers the lookups.
    chat = function(v) SendChat(v) end,
}

local function ApplyCommand(cmd)
    local fn = COMMANDS[cmd.op]
    if not fn then
        LogOutput("WARN", "[OverlayBridge] unknown command %s", tostring(cmd.op))
        return
    end
    local ok, err = pcall(fn, cmd.value)
    if not ok then
        LogOutput("ERROR", "[OverlayBridge] %s failed: %s", tostring(cmd.op), tostring(err))
    else
        LogOutput("INFO", "[OverlayBridge] %s %s", tostring(cmd.op), tostring(cmd.value))
    end
end

---The game hides the cursor while driving; show it while the panel is open.
local function SetCursorVisible(visible)
    local PC = GetMyPlayerController()
    if PC and PC:IsValid() then
        pcall(function() PC.bShowMouseCursor = visible end)
    end
end

-- ── Poll ──────────────────────────────────────────────────────────────────
-- True when the C++ host publishes the push channels (teleport list, RaceCam
-- status, events). Without it every one of them still rides the reply, so the
-- Lua-only path keeps working unchanged.
local function HostPushAvailable()
    -- The table existing is not enough: on an API mismatch the host keeps the
    -- pipe path while the overlay is not attached, and pushing into a host
    -- nobody reads would empty the teleport list and the RaceCam status.
    if type(MTClient) ~= "table"
        or type(MTClient.PushEvent) ~= "function"
        or type(MTClient.SetTeleportPoints) ~= "function" then
        return false
    end
    if type(MTClient.OverlayActive) ~= "function" then return true end
    local ok, active = pcall(MTClient.OverlayActive)
    return ok and active == true
end

local function BuildRequest()
    -- With the host attached every one of these already reaches mt_state through
    -- MTClient.SetSetting, so sending them again on the pipe is dead weight; the
    -- copy stays for the fallback, where the pipe is the only writer.
    local state = {}
    if not HostPushAvailable() then
        state = {
            impulse_mode = SHORTCUTS.GetImpulseMode(),
            impulse_strength = SHORTCUTS.GetImpulseStrength(),
            speed_kmh = SHORTCUTS.GetSpeedKmh(),
            direction = SHORTCUTS.GetImpulseDirectionMode(),
            origin = SHORTCUTS.GetImpulseOriginMode(),
            right_click = SHORTCUTS.GetRightClickAction(),
        }
    end
    if RaceCam then
        local okStatus, status = pcall(RaceCam.status)
        if okStatus and type(status) == "table" then
            if HostPushAvailable() then
                local okJson, encoded = pcall(json.stringify, status)
                if okJson then pcall(MTClient.SetRaceCamStatus, encoded) end
            else
                state.racecam = status
            end
        end
    end
    -- The overlay tells us when it wants the meter: a menu is open *or* a
    -- pinned Impulse panel is on screen while the overlay is closed. Without the
    -- host, "a menu is open" is the best we can do.
    local wantsAim = HostVisible()
    local hostAim = false
    if type(MTClient) == "table" and type(MTClient.WantsAim) == "function" then
        local okWant, flag = pcall(MTClient.WantsAim)
        if okWant and flag ~= nil then
            wantsAim = flag == true
            -- Only an *attached* overlay publishes the snapshot the sample goes
            -- into, and only the attached host tick asks for one. A mapped but
            -- detached DLL would leave the meter permanently empty.
            hostAim = HostPushAvailable()
        end
    end

    -- With the host attached the trace is not run here at all: the tick asks for
    -- a sample every ~100 ms through MT_CMD_SAMPLE_AIM (see SampleAim), so the
    -- meter keeps working with the pipe idle. The pipe path below is the
    -- fallback for a client without the C++ mod.
    if (not hostAim) and wantsAim and pollCounter % MASS_EVERY_N_POLLS == 0 then
        local className, distance, massKg = SampleAimNow()
        state.aimed_mass_kg = (massKg > 0) and massKg or 0
        if className ~= "" then state.aimed_class = className end
        -- Leave the key out rather than send -1: the DLL shows no distance.
        if distance >= 0 then state.aimed_distance_m = distance end
    end
    -- The Static props panel needs the points themselves, not the meter. These
    -- are NOT host channels: the C++ tick carries only the mass sample, so they
    -- ride the pipe on the same ~500 ms cadence whatever the host is doing.
    -- Sending null (not omitting) is what clears them: an aim that misses must
    -- empty the panel's spawn button, not freeze the last good point.
    if wantsAim and pollCounter % MASS_EVERY_N_POLLS == 0 then
        local okPts, aimPt, feetPt, hitPt = pcall(SHORTCUTS.GetAimPoints)
        if okPts then
            -- json.null, not nil: a nil value drops the key, and a dropped key
            -- means "unchanged" to the DLL — the panel would keep offering a
            -- point the crosshair no longer hits.
            state.aim = aimPt or json.null
            state.feet = feetPt or json.null
            state.hit_actor = hitPt or json.null
        end
    end
    -- Identity stays Lua's to *read* (a C++ read of it crashed), but with the
    -- host attached it is pushed from PushIdentity on its own timer, so the
    -- request no longer carries it and no round trip is spent on it.
    if not HostPushAvailable() then
        if pollCounter % IDENTITY_EVERY_N_POLLS == 0 then
            state.self_guid = SelfGuid()
            state.self_name = SelfName()
            state.api_url = config.GetModConfig("modApiUrl") or ""
        end
    end
    local req = { state = state }
    -- The overlay fetches the server's teleport list itself; these names
    -- (TeleportManager defaults or config.json) are its fallback.
    if not pointsSent then
        pointsSent = true
        local okN, names = pcall(function() return require("TeleportManager").GetPointNames() end)
        if okN and type(names) == "table" and #names > 0 then
            if HostPushAvailable() then
                pcall(MTClient.SetTeleportPoints, names)
            else
                req.teleport_points = names
            end
        end
    end
    -- JsonParser encodes an empty table as {}, which is not a list; leave the
    -- key out instead (the DLL defaults it).
    if #pendingEvents > 0 then
        if HostPushAvailable() then
            -- The overlay drains these from the host snapshot; the reply no
            -- longer has to carry them.
            for _, ev in ipairs(pendingEvents) do
                if type(ev) == "string" then
                    pcall(MTClient.PushEvent, ev, "")
                elseif type(ev) == "table" and ev.kind == "open_url" then
                    pcall(MTClient.PushEvent, ev.kind, ev.url or "")
                end
            end
        else
            req.events = pendingEvents
        end
        pendingEvents = {}
    end
    return req
end

local function Poll()
    pollCounter = pollCounter + 1
    if not up then
        if pollCounter % RECONNECT_EVERY_N_POLLS ~= 0 or not Connect() then return end
    end

    local okW, errW = pcall(function()
        up:write(json.stringify(BuildRequest()), "\n")
        up:flush()
    end)
    if not okW then return Disconnect("write: " .. tostring(errW)) end

    local line = down:read("l")
    if not line then return Disconnect("overlay closed the pipe") end

    local okP, resp = pcall(json.parse, line)
    if not okP or type(resp) ~= "table" then
        LogOutput("WARN", "[OverlayBridge] bad response: %s", line)
        return
    end

    local visible = resp.visible == true
    if visible ~= overlayVisible then
        overlayVisible = visible
        if not nativeOwnsOverlay then SetCursorVisible(visible) end
    end
    if type(resp.commands) == "table" then
        for _, cmd in ipairs(resp.commands) do ApplyCommand(cmd) end
    end

    -- The Rust overlay scans racecam/inbox/ on its own thread and pushes the
    -- current sorted .json list down the bridge. Forward it to RaceCam's HTTP
    -- module so the panel can show the "Dropped Files" list. A missing or
    -- broken RaceCam/http must never stop the bridge.
    if type(resp.inbox_files) == "table" and RaceCam then
        pcall(function()
            local h = require("RaceCam/http")
            if h and h.set_inbox_files then h.set_inbox_files(resp.inbox_files) end
        end)
    end
end

-- ── Public API ────────────────────────────────────────────────────────────
local M = {}

---Load the overlay DLL. Returns false when it is missing or fails to load,
---so main.lua can fall back to the UMG AdminPanel.
---@param dir string game root from ModPath
---@return boolean
function M.Load(dir)
    local path = dir .. "/ue4ss/Mods/MotorTownClientMod/overlay/mt_overlay.dll"
    -- The C++ host mod (MotorTownClientMods) loads the overlay itself and hands
    -- it the direct command table. Loading it a second time from Lua would
    -- install a second DXGI hook and a second pair of pipe servers, so the
    -- native host always wins when it is present and the overlay attached.
    if type(MTClient) == "table" and type(MTClient.OverlayActive) == "function" then
        local okActive, active = pcall(MTClient.OverlayActive)
        if okActive and active == true then
            LogOutput("INFO", "[OverlayBridge] overlay owned by MotorTownClientMods (direct path)")
            return true
        end
        -- Attach can be refused (stale overlay DLL). The module is still mapped
        -- and its hooks are live, so loading it again would be a no-op at best;
        -- say so and let the pipe fallback carry this session.
        local okLoaded, loaded = pcall(MTClient.OverlayLoaded)
        if okLoaded and loaded == true then
            LogOutput("WARN", "[OverlayBridge] overlay mapped but not attached; pipe fallback")
            return true
        end
        LogOutput("WARN", "[OverlayBridge] host present but overlay reports detached; loading from Lua")
    else
        LogOutput("WARN", "[OverlayBridge] no MTClient table; loading %s from Lua", path)
    end
    if not package.loadlib then
        LogOutput("WARN", "[OverlayBridge] package.loadlib unavailable")
        return false
    end
    -- "*" only maps the library (no luaopen_ symbol needed); DllMain does the rest.
    local ok, err = package.loadlib(path, "*")
    if not ok then
        LogOutput("WARN", "[OverlayBridge] could not load %s: %s", path, tostring(err))
        return false
    end
    LogOutput("INFO", "[OverlayBridge] loaded %s", path)
    return true
end

-- The trace stays in Lua (FHitResult would have to be hand-coded in C++), but
-- who runs it and when moves to the host: the tick requests a sample through
-- MT_CMD_SAMPLE_AIM every ~100 ms while the overlay asks for one.
SampleAimNow = function()
    local okMass, mass = pcall(SHORTCUTS.GetAimedMassKg)
    local okInfo, cls, dist = pcall(SHORTCUTS.GetAimedInfo)
    local className = (okInfo and type(cls) == "string") and cls or ""
    -- Anything the trace cannot resolve is a miss: the host clears the meter
    -- rather than leaving the last sample frozen.
    local distance = (okInfo and type(dist) == "number" and dist >= 0) and dist or -1
    local massKg = (okMass and type(mass) == "number" and mass > 0) and mass or -1
    return className, distance, massKg
end

local function SampleAim()
    if not HostPushAvailable() then return end
    local className, distance, massKg = SampleAimNow()
    pcall(MTClient.SetAim, className, distance, massKg)
end

-- Name, guid and the API base are read here (both readers are proven Lua) and
-- handed to the host, which publishes them in the snapshot. This runs on its
-- own non-blocking timer instead of riding the pipe round trip.
local function PushIdentity()
    if type(MTClient) ~= "table" or type(MTClient.SetIdentity) ~= "function" then return false end
    local name, guid = SelfName(), SelfGuid()
    local ok = pcall(MTClient.SetIdentity, name or "", guid or "")
    local url = config.GetModConfig("modApiUrl") or ""
    if type(MTClient.SetApiUrl) == "function" then pcall(MTClient.SetApiUrl, url) end
    return ok
end

-- Command dispatch for the C++ host (phase 3).
--
-- The overlay queues every command on the host; kinds without a C++ body come
-- back here on the game thread from the tick, so the aimed actions and the
-- RaceCam triggers no longer wait for a pipe reply. The bodies stay in Lua:
-- they own the line trace, the class checks and the RPC parameter shapes, and
-- a mistake there is a logged pcall failure rather than a dead game.
-- Mirrors mt_cmd_kind in client-src/mt_client_api.h. Keep the two in step.
local KIND = {
    TELEPORT = 1,
    EMOTE = 2,
    CHAT = 3,
    IMPULSE_AIMED = 4,
    DESPAWN_AIMED = 5,
    DOOR_AIMED = 6,
    ENGINE_AIMED = 7,
    SET_IMPULSE_MODE = 8,
    SET_IMPULSE_STRENGTH = 9,
    SET_SPEED_KMH = 10,
    SET_DIRECTION = 11,
    SET_ORIGIN = 12,
    SET_RIGHT_CLICK = 13,
    LUA_EVENT = 14,
    SAMPLE_AIM = 15,
    MENU_CLOSED = 16,
}

local KIND_NAMES = {
    [KIND.TELEPORT] = "teleport",
    [KIND.EMOTE] = "emote",
    [KIND.CHAT] = "chat",
    [KIND.IMPULSE_AIMED] = "impulse",
    [KIND.DESPAWN_AIMED] = "despawn",
    [KIND.DOOR_AIMED] = "door",
    [KIND.ENGINE_AIMED] = "engine",
    [KIND.SET_IMPULSE_MODE] = "impulse_mode",
    [KIND.SET_IMPULSE_STRENGTH] = "impulse_strength",
    [KIND.SET_SPEED_KMH] = "speed_kmh",
    [KIND.SET_DIRECTION] = "direction",
    [KIND.SET_ORIGIN] = "origin",
    [KIND.SET_RIGHT_CLICK] = "right_click",
}

local function HostCommandDispatch(kind, text, num)
    local name = KIND_NAMES[kind]
    if name then
        if kind >= 4 and kind <= 7 then
            local fn = TRIGGERS[name]
            if fn then fn() end
            return 0
        end
        local handler = COMMANDS["set_" .. name] or COMMANDS[name]
        if handler then
            -- 9 and 10 carry the value in `num`; the rest are enum strings.
            if kind == KIND.SET_IMPULSE_STRENGTH or kind == KIND.SET_SPEED_KMH then
                handler(num)
            else
                handler(text)
            end
        end
        return 0
    end
    -- The panel just closed: write any debounced config change now.
    if kind == KIND.MENU_CLOSED then
        if SHORTCUTS and type(SHORTCUTS.FlushConfig) == "function" then
            pcall(SHORTCUTS.FlushConfig)
        end
        return 0
    end
    -- The host asks for an aim sample on its own ~100 ms cadence.
    if kind == KIND.SAMPLE_AIM then
        SampleAim()
        return 0
    end
    -- RaceCam events, addressed by name.
    if kind == KIND.LUA_EVENT then
        local fn = TRIGGERS[text]
        if fn then fn() end
        return 0
    end
    LogOutput("WARN", "[OverlayBridge] host dispatched unknown kind %s", tostring(kind))
    return 0
end

-- Idle polling: with no menu open, no pinned aim meter and no queued events
-- there is nothing to round trip for, so the pipe is touched every
-- (IDLE_SKIP+1) * POLL_INTERVAL_MS instead of every tick.
local IDENTITY_PUSH_MS = 5000  -- name/guid/api base refresh, no pipe involved
local IDLE_SKIP = 4          -- 5 * 50 ms = 250 ms
local idleSkips = IDLE_SKIP  -- start polling immediately

local function FastPollWanted()
    -- Fast polling exists only for latency the host cannot deliver. With the
    -- host attached, visibility and the aim sample reach the overlay through the
    -- snapshot, so a visible menu or a pinned meter must not raise the pipe rate
    -- to 20/s: only an event waiting for delivery needs that.
    if HostPushAvailable() then
        return #pendingEvents > 0
    end
    if HostVisible() then return true end
    if #pendingEvents > 0 then return true end
    if type(MTClient) == "table" and type(MTClient.WantsAim) == "function" then
        local okWant, want = pcall(MTClient.WantsAim)
        if okWant and want == true then return true end
    end
    return false
end

---@param shortcutsApi table from Shortcuts.lua
function M.Init(shortcutsApi)
    SHORTCUTS = shortcutsApi
    -- The C++ host owns the impulse settings at runtime (phase 2); push the
    -- persisted values once so its defaults cannot shadow config.json. Also
    -- covers a hot reload where Shortcuts loaded before MTClient existed.
    -- `pcall` success is not seeding: log the function's own result, and say
    -- so loudly when the table is missing, because a silent no-op here looked
    -- exactly like a working host for a whole test round.
    if type(MTClient) == "table" and type(SHORTCUTS.SeedHostSettings) == "function" then
        local okSeed, seeded = pcall(SHORTCUTS.SeedHostSettings)
        LogOutput(seeded and "INFO" or "WARN", "[OverlayBridge] settings seed -> %s",
            tostring(okSeed and seeded or false))
    else
        LogOutput("WARN", "[OverlayBridge] settings seed skipped: MTClient %s",
            type(MTClient) == "table" and "has no SetSetting" or "is not registered")
    end

    __MTCommandDispatch = function(kind, text, num)
        local ok, err = pcall(HostCommandDispatch, kind, text, num)
        if not ok then
            LogOutput("ERROR", "[OverlayBridge] dispatch: %s", tostring(err))
            return 0
        end
        return 0
    end

    -- Identity and the API base go over first: they are read here, published in
    -- the snapshot, and never polled again. A non-blocking timer keeps them
    -- fresh across a CharacterRestart or a config edit.
    -- pcall: SelfGuid reads PlayerState, which can be valid but not ready this
    -- early; an error here would abort the rest of Init (pipe, console commands).
    pcall(PushIdentity)
    LoopInGameThreadWithDelay(IDENTITY_PUSH_MS, function()
        pcall(PushIdentity)
        return true
    end)

    -- The teleport fallback list is a one-shot push too.
    if HostPushAvailable() then
        local okNames, names = pcall(function() return require("TeleportManager").GetPointNames() end)
        if okNames and type(names) == "table" and #names > 0 then
            pcall(MTClient.SetTeleportPoints, names)
            pointsSent = true
        end
    end

    -- With the host attached the pipe exists only for RaceCam, so it is opened
    -- only when RaceCam is actually loaded. A player build, or a client without
    -- the C++ mod, keeps the poll because there the pipe is the only transport.
    -- The rest of Init still runs: only the poll itself is gated.
    local pipeStillNeeded = (not HostPushAvailable()) or (RaceCam ~= nil)
    if not pipeStillNeeded then
        LogOutput("INFO", "[OverlayBridge] pipe idle: host carries commands, identity, aim and events")
    else
    LoopInGameThreadWithDelay(POLL_INTERVAL_MS, function()
        -- The timer keeps its 50 ms cadence (re-registering it per state change
        -- is worse than firing an empty callback), but an idle round trip — JSON
        -- encode plus a blocking pipe write and read — only happens every
        -- IDLE_SKIP+1 ticks. A -dev build makes that visible in the log; a
        -- release build pays one table lookup per skipped tick.
        if not FastPollWanted() then
            idleSkips = idleSkips + 1
            if idleSkips <= IDLE_SKIP then
                return true
            end
        end
        idleSkips = 0

        local ok, err = pcall(Poll)
        if not ok then Disconnect("poll: " .. tostring(err)) end
        -- return true on every path: UE4SS's callback GC frees callbacks that
        -- do not opt in, and calling a freed one is a native crash.
        return true
    end)
    end

    -- The overlay handles Ctrl+Shift+F10, Tab and Esc itself. The console
    -- commands go through the bridge.
    RegisterConsoleCommandHandler("adminpanel", function()
        -- With the host attached the event goes straight to the snapshot; only a
        -- client without the C++ mod has to wait for the next pipe poll.
        if HostPushAvailable() and type(MTClient.PushEvent) == "function" then
            pcall(MTClient.PushEvent, "toggle", "")
        else
            table.insert(pendingEvents, "toggle")
        end
        return true
    end)
    RegisterConsoleCommandHandler("tpmenu", function()
        if HostPushAvailable() and type(MTClient.PushEvent) == "function" then
            pcall(MTClient.PushEvent, "toggle_teleport", "")
        else
            table.insert(pendingEvents, "toggle_teleport")
        end
        return true
    end)

    local nativeActive = type(MTClient) == "table" and type(MTClient.OverlayActive) == "function"
    if nativeActive then
        local okActive, active = pcall(MTClient.OverlayActive)
        nativeActive = okActive and active == true
    end
    nativeOwnsOverlay = nativeActive
    if nativeOwnsOverlay then
        LogOutput("VERBOSE", "[OverlayBridge] cursor owned by MotorTownClientMods (MT_WANT_VISIBLE)")
    end
    LogOutput("INFO", "[OverlayBridge] ready - Ctrl+Shift+F10 admin panel, Tab teleport menu")
    LogOutput("VERBOSE", "[OverlayBridge] pipe poll %d ms, native direct path %s",
        POLL_INTERVAL_MS, nativeActive and "active (teleport/emote/chat)" or "inactive (pipe only)")
end

return M
