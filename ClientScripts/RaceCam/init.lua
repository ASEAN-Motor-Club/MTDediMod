--- AMC RaceCam admin-only module entry point for MotorTownClientMod.
---
--- Starts the local HTTP operator panel (127.0.0.1:8767, fail-closed on
--- racecam_token.txt) in STANDBY mode without taking over the camera.
--- Camera takeover only occurs when the operator clicks Arm (A) in the panel,
--- and Panic Stop (X) or the 120s heartbeat fail-safe restores the player view.
---
--- Plans may be legacy .lua files or .json files (parsed with JsonParser.lua).
--- Both live side by side; active_plan.txt selects one.

local Paths = require("RaceCam/paths")
local Core = require("RaceCam/core")
local Presets = require("RaceCam/presets")
local Engine = require("RaceCam/shot_engine")
local Http = require("RaceCam/http")
local LiveEvents = require("RaceCam/live_events")

-- Auto Director is optional: the panel and the rest of RaceCam must keep
-- working when director.lua is not installed (e.g. in isolated unit tests).
local okdir, DirectorLib = pcall(require, "RaceCam/director")
local Director = (okdir and type(DirectorLib) == "table" and DirectorLib) or nil

-- Opt-in native spectate adapter is optional: the rest of RaceCam keeps
-- working when the file is not installed. It is OFF by default and never
-- issues an RPC until the operator explicitly enables it while armed.
local okns, NativeSpectateLib = pcall(require, "RaceCam/native_spectate")
local NativeSpectate = (okns and type(NativeSpectateLib) == "table" and NativeSpectateLib) or nil
if NativeSpectate then _G.RACECAM_NATIVE_SPECTATE = NativeSpectate end

-- Opt-in client-only MTDrone ViewTarget Anchor (OFF by default). Moves server
-- relevancy and World Partition streaming with the active RaceCam pose while
-- keeping the broadcaster's character parked.
local okda, DroneAnchorLib = pcall(require, "RaceCam/drone_anchor")
local DroneAnchor = (okda and type(DroneAnchorLib) == "table" and DroneAnchorLib) or nil

-- Self place: moves the broadcaster to the followed player instead of dragging
-- the anchor drone across the map. Optional so isolated tests still load.
local oksp, SelfPlaceLib = pcall(require, "RaceCam/selfplace")
local SelfPlace = (oksp and type(SelfPlaceLib) == "table" and SelfPlaceLib) or nil

local okj, JsonLib = pcall(require, "JsonParser")
local Json = (okj and type(JsonLib) == "table" and JsonLib) or nil

local M = {
    name = "shot_engine",
    log_every = 5,
    auto_start = false,
    follow_leader = false,
    -- Operator camera-smoothing preset. Persisted on M (not just the engine)
    -- so a plan reload or a re-arm keeps the producer's chosen feel.
    smoothing_mode = "normal",
    -- Auto Director state. Persisted on M so /api/state can report it and a
    -- re-arm never silently drops the producer's chosen mode.
    director_mode = "off",
    director_reason = "",
    director_override_s = 0,
    director_next_cut_in = 0,
    director = nil,          -- created lazily via Director.new()
    armed = false,           -- M.tick() also observes Core.running
    -- Native Spectate is strictly opt-in and OFF by default. It is an
    -- experimental adapter; no replication-rate effect is claimed.
    native_spectate = NativeSpectate,
    -- Client-only MTDrone ViewTarget Anchor (opt-in, OFF by default).
    drone_anchor = DroneAnchor,
    -- Broadcast HUD visibility: "full" (default), "tags_only" (hides HUDWidget,
    -- keeps sibling NameTagWidgets visible), or "clean" (hides both).
    hud_mode = "full",
}
_G.RACECAM_INIT = M

local PLAN_ID_PATTERN = "^[A-Za-z0-9_%-]+$"
local SMOOTHING_MODES = { tight = true, normal = true, cinematic = true }

--- Apply the remembered smoothing preset to an engine. Safe before arming:
--- when no engine exists yet the mode simply stays on M and is applied by
--- wire_engine() as soon as one is created.
local function apply_smoothing_mode(e)
    if not e then return end
    local mode = SMOOTHING_MODES[M.smoothing_mode] and M.smoothing_mode or "normal"
    M.smoothing_mode = mode
    e.smoothing_mode = mode
    if type(e.set_smoothing_mode) == "function" then
        local ok, err = pcall(function() e:set_smoothing_mode(mode) end)
        if not ok and LogOutput then
            LogOutput("ERROR", "RaceCam smoothing apply failed: %s", tostring(err))
        end
    end
end

--- Wrap the engine's target selector so every caller (HTTP /api/target,
--- dispatch("select"), live-event auto-follow) gets a clean smoothing reset
--- when the producer cuts to a DIFFERENT driver. Engine-side reset is
--- idempotent, so this is harmless if shot_engine already resets on a cut.
local function wire_engine(e)
    if not e then return e end
    if type(e.set_target_by_name) == "function" and not e._racecam_target_wired then
        local original = e.set_target_by_name
        e.set_target_by_name = function(self, name, ...)
            local prev = self.target_name
            local ok, msg, extra = original(self, name, ...)
            if ok and self.target_name ~= prev then
                if type(self.reset_smoothing) == "function" then
                    pcall(function() self:reset_smoothing() end)
                end
                -- Every named target cut (HTTP /api/target, Follow Leader,
                -- Auto Director, panel buttons) goes through here. Notify the
                -- native adapter so it releases its old owned session and
                -- re-resolves the new racer exactly once.
                if NativeSpectate and type(NativeSpectate.set_target) == "function" then
                    pcall(function() NativeSpectate.set_target(self.target_name) end)
                end
                -- A new subject is a new place to stand: queue the placement now
                -- and let it fire once the new pawn has streamed in.
                if SelfPlace and type(SelfPlace.request_auto) == "function" then
                    pcall(function() SelfPlace.request_auto(self.target_name) end)
                end
            end
            return ok, msg, extra
        end
        e._racecam_target_wired = true
    end
    if type(e.set_target_by_index) == "function" and not e._racecam_index_wired then
        local original_index = e.set_target_by_index
        e.set_target_by_index = function(self, idx, ...)
            local prev = self.target_name
            local result = table.pack(original_index(self, idx, ...))
            if self.target_name ~= prev and NativeSpectate and type(NativeSpectate.set_target) == "function" then
                pcall(function() NativeSpectate.set_target(self.target_name) end)
            end
            if self.target_name ~= prev and SelfPlace and type(SelfPlace.request_auto) == "function" then
                pcall(function() SelfPlace.request_auto(self.target_name) end)
            end
            return table.unpack(result, 1, result.n)
        end
        e._racecam_index_wired = true
    end
    apply_smoothing_mode(e)
    if M.smoothing_cfg and type(e.set_smoothing_config) == "function" then
        pcall(function() e:set_smoothing_config(M.smoothing_cfg) end)
    end
    return e
end

-- Test seam for the Lua harness; production never calls it directly.
M._wire_engine = wire_engine

--- Operator API used by the panel via POST /api/smoothing.
function M.set_smoothing_config(cfg)
    if type(cfg) ~= "table" then return false, "invalid config" end
    if cfg.reset then
        M.smoothing_cfg = nil
    else
        M.smoothing_cfg = M.smoothing_cfg or {}
        for _, k in ipairs({ "tau_pos", "tau_look", "tau_hdg", "tau_fov" }) do
            local v = tonumber(cfg[k])
            if v and v > 0.0 then M.smoothing_cfg[k] = v end
        end
        if cfg.use_vel_predict ~= nil then
            M.smoothing_cfg.use_vel_predict = (cfg.use_vel_predict == true)
        end
    end
    local e = M.engine or _G.RACECAM_SHOTS
    if e and type(e.set_smoothing_config) == "function" then
        return e:set_smoothing_config(cfg)
    end
    return true, M.smoothing_cfg or {}
end

--- Operator API used by the panel via POST /api/command {"cmd":"smoothing"}.
---@param mode string "tight"|"normal"|"cinematic"
---@return boolean ok
---@return string mode_or_error
function M.set_smoothing_mode(mode)
    if type(mode) ~= "string" or not SMOOTHING_MODES[mode] then
        return false, "invalid smoothing mode"
    end
    M.smoothing_mode = mode
    apply_smoothing_mode(M.engine)
    return true, mode
end

--- Valid Auto Director modes. Off = hands on the operator; Shots = camera
--- angles only; Full = contestant AND angle selection; Heli = free-roam
--- interestingness target rotation with the Heli shot locked.
local DIRECTOR_MODES = { off = true, shots = true, full = true, heli = true }

local function clock_s()
    local ok, t = pcall(os.clock)
    local v = ok and tonumber(t) or 0
    return v == v and v or 0   -- NaN guard
end

--- Lazy constructor: never created until the operator enables the director,
--- and never fatal when director.lua is missing from the client mod.
local function director_instance()
    if M.director then return M.director end
    if not Director or type(Director.new) ~= "function" then return nil end
    local ok, d = pcall(function() return Director.new({}) end)
    if ok and type(d) == "table" then M.director = d end
    return M.director
end

--- Operator API used by POST /api/command {"cmd":"director","args":"..."}.
--- Case-insensitive; returns the normalized mode or nil plus an error string.
---@param mode string
---@return string? mode
---@return string? error
function M.set_director_mode(mode)
    if type(mode) ~= "string" then return nil, "invalid mode" end
    local normalized = string.lower(mode)
    if not DIRECTOR_MODES[normalized] then return nil, "invalid mode" end
    -- Idempotent: re-sending the mode the director is already in must not touch
    -- any state. The panel re-posts on every click, and re-entering a mode
    -- resets the director, which zeroes the shot hold and forces a cut on the
    -- very next frame -- i.e. clicking "Auto Full" twice cut the picture twice.
    if M.director_mode == normalized then return normalized end
    M.director_mode = normalized
    if normalized == "full" or normalized == "heli" then
        -- Both auto modes own target selection; disengage Follow Leader so
        -- automation_tick() does not fight the director for P1.
        M.follow_leader = false
        -- Reset on entry to EVERY autonomous mode (not just off): inheriting
        -- the previous mode's target_since/EMA state makes the first decision
        -- depend on a mode the operator already left.
        if M.director and type(M.director.reset) == "function" then
            pcall(function() M.director:reset() end)
        end
    elseif normalized == "off" then
        M.director_reason = ""
        M.director_override_s = 0
        M.director_next_cut_in = 0          -- step_director stops running when off
        if M.director and type(M.director.reset) == "function" then
            pcall(function() M.director:reset() end)
        end
    end
    return normalized
end

--- Manual operator actions pause the corresponding director decisions.
--- Safe no-ops when the director has not been instantiated yet.
function M.note_manual_shot()
    if M.director and type(M.director.note_manual_shot) == "function" then
        pcall(function() M.director:note_manual_shot(clock_s()) end)
    end
end

function M.note_manual_target()
    if M.director and type(M.director.note_manual_target) == "function" then
        pcall(function() M.director:note_manual_target(clock_s()) end)
    end
end

local automation = {
    last_check = 0.0,
    last_cd = nil,
    last_state = nil,
    last_leader = nil,
    started = {},
}

local function log(fmt, ...)
    if LogOutput then pcall(LogOutput, "INFO", fmt, ...) end
end

local function try_loadlua(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local c = f:read("*a")
    f:close()
    local fn, err = load(c, path)
    if not fn then
        if LogOutput then LogOutput("ERROR", "RaceCam syntax error in %s: %s", path, tostring(err)) end
        return nil
    end
    local ok, res = pcall(fn)
    if not ok then
        if LogOutput then LogOutput("ERROR", "RaceCam load error in %s: %s", path, tostring(res)) end
        return nil
    end
    return res
end

local function active_plan_id(dir)
    local f = io.open(dir .. "active_plan.txt", "r")
    if not f then return nil end
    local id = (f:read("*a") or ""):match("^%s*([A-Za-z0-9_%-]+)")
    f:close()
    return id
end

local function read_json(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local c = f:read("*a")
    f:close()
    if not c or c == "" or not Json or type(Json.parse) ~= "function" then return nil end
    local ok, v = pcall(Json.parse, c)
    if ok and type(v) == "table" then return v end
    return nil
end

local function write_raw(path, content)
    local f = io.open(path, "wb")
    if not f then return false end
    local ok = pcall(function() f:write(tostring(content)) f:close() end)
    return ok == true
end

--- Minimal JSON encoder used only if JsonParser.lua cannot be loaded.
local function simple_json(v, depth)
    depth = depth or 0
    if depth > 16 then return "null" end
    local t = type(v)
    if t == "nil" then return "null" end
    if t == "boolean" then return v and "true" or "false" end
    if t == "number" then return tostring(v) end
    if t == "string" then
        return '"' .. v:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t") .. '"'
    end
    if t ~= "table" then return '"' .. tostring(v):gsub('"', '\\"') .. '"' end
    local is_array = #v > 0
    local parts = {}
    if is_array then
        for i = 1, #v do parts[#parts + 1] = simple_json(v[i], depth + 1) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    for k, val in pairs(v) do
        if type(k) == "string" or type(k) == "number" then
            parts[#parts + 1] = '"' .. tostring(k) .. '":' .. simple_json(val, depth + 1)
        end
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function json_encode(v)
    if Json and type(Json.stringify) == "function" then
        local ok, s = pcall(Json.stringify, v)
        if ok and s then return s end
    end
    return simple_json(v)
end

local function add_plan_index(plan_id)
    if type(plan_id) ~= "string" or not plan_id:match(PLAN_ID_PATTERN) then return end
    local path = Paths.data_dir() .. "plans_index.json"
    local idx = read_json(path) or {}
    local seen = {}
    if type(idx.plans) == "table" then
        for _, id in ipairs(idx.plans) do
            if type(id) == "string" and id:match(PLAN_ID_PATTERN) then seen[id] = true end
        end
    end
    seen[plan_id] = true
    local list = {}
    for id in pairs(seen) do list[#list + 1] = id end
    table.sort(list)
    write_raw(path, json_encode({ plans = list }))
end

--- Built-in track-independent fallback plan so follow/orbit angles work
--- immediately on any server even before a track plan is generated.
local function default_plan()
    return {
        source = { name = "Default (No Track Plan)", plan_id = "default" },
        shots = {
            { id = "follow_focus", kind = "follow", trigger = { type = "boot" }, target = "focus", preset = "chase_close", fov = 72.0 },
            { id = "heli_follow", kind = "follow", trigger = { type = "manual" }, target = "focus", preset = "heli_follow", fov = 56.0 },
            { id = "front_chase", kind = "follow", trigger = { type = "manual" }, target = "focus", preset = "front_chase", fov = 66.0 },
            { id = "side_tracking", kind = "follow", trigger = { type = "manual" }, target = "focus", preset = "side_tracking", fov = 68.0 },
            { id = "orbit_hero", kind = "orbit", trigger = { type = "manual" }, target = "focus", preset = "orbit_hero", fov = 60.0 },
            { id = "onboard_tcam", kind = "follow", trigger = { type = "manual" }, target = "focus", preset = "onboard_tcam", fov = 78.0 },
            { id = "rear_battle", kind = "follow", trigger = { type = "manual" }, target = "focus", preset = "rear_battle", fov = 68.0 },
            { id = "pack_battle", kind = "pack_battle", trigger = { type = "manual" }, target = "focus", preset = "pack_battle", fov = 68.0 },
        },
    }
end

--- Load .json first, then legacy .lua for both plan and route.
local function load_plan_and_route()
    local dir = Paths.data_dir()
    local pid = active_plan_id(dir)
    if pid then
        local plan = read_json(dir .. "plan_" .. pid .. ".json")
            or try_loadlua(dir .. "plan_" .. pid .. ".lua")
        if plan then
            local route = read_json(dir .. "route_" .. pid .. ".json")
                or try_loadlua(dir .. "route_" .. pid .. ".lua")
            return plan, route, pid
        end
    end
    return default_plan(), nil, "default"
end

M.init = function(core)
    local plan, route, pid = load_plan_and_route()
    local e = wire_engine(Engine.new(core, Presets, plan, route))
    _G.RACECAM_SHOTS = e
    M.engine = e
    core.shots = e
    core.last_mode = M
    -- O(1) local controller first; FindAllOf("PlayerController") scans the
    -- whole GUObjectArray and is only a fallback when both O(1) seams fail.
    local pc = nil
    if core.pc and (type(core.pc.IsValid) ~= "function" or core.pc:IsValid()) then pc = core.pc end
    if not pc and type(GetMyPlayerController) == "function" then
        local ok_pc, p = pcall(GetMyPlayerController)
        if ok_pc and p and (type(p.IsValid) ~= "function" or p:IsValid()) then pc = p end
    end
    if not pc then
        local ok_all, pcs = pcall(function() return FindAllOf("PlayerController") or {} end)
        if ok_all and type(pcs) == "table" and pcs[1] then pc = pcs[1] end
    end
    if pc then
        local ok, pawn = pcall(function() return pc:K2_GetPawn() end)
        if ok and pawn then e.target = pawn end
    end
    add_plan_index(pid)
    e:log("init plan=" .. tostring(pid) .. " shots=" .. tostring(#(plan.shots or {})))
end

--- Optional live-event automation, throttled to one scan every 0.5 s.
local function automation_tick()
    if not M.auto_start and not M.follow_leader then return end
    local now = os.clock()
    if now - automation.last_check < 0.5 then return end
    automation.last_check = now
    local ok, ev = pcall(function() return LiveEvents.current_event() end)
    if not ok or not ev then
        automation.last_cd, automation.last_state, automation.last_leader = nil, nil, nil
        return
    end

    if M.auto_start then
        local key = ev.guid or ev.name or "event"
        if ev.in_countdown then
            automation.started[key] = nil
        elseif not automation.started[key] then
            local cd_finished = automation.last_cd == true
            local entered_racing = automation.last_state ~= nil
                and ev.state ~= automation.last_state and ev.state > 1
            if cd_finished or entered_racing then
                if pcall(function() M.engine:signal("start") end) then
                    automation.started[key] = true
                    log("RaceCam auto-start on %s", tostring(ev.name))
                end
            end
        end
    end

    if M.follow_leader then
        local leader = ev.leader_name
        if leader and leader ~= automation.last_leader then
            automation.last_leader = leader
            if M.engine and type(M.engine.set_target_by_name) == "function" then
                pcall(function() M.engine:set_target_by_name(leader) end)
            end
        elseif not leader then
            automation.last_leader = nil
        end
    end

    automation.last_cd, automation.last_state = ev.in_countdown, ev.state
end

-- Auto Director snapshot helpers. Every UE4SS read is pcall-guarded: a stale
-- pawn or a missing field must never break the HTTP/operator tick.
-- Note: UE4SS returns FVector as userdata (not table), so accept both.
local function vec_xyz(v)
    if not v then return nil end
    local tv = type(v)
    if tv ~= "table" and tv ~= "userdata" then return nil end
    local ok, x, y, z = pcall(function()
        return tonumber(v.X or v.x or v[1]),
               tonumber(v.Y or v.y or v[2]),
               tonumber(v.Z or v.z or v[3])
    end)
    if not ok or not x or not y or not z then return nil end
    return { x = x, y = y, z = z }
end

local function is_callable(v)
    -- UE4SS exposes bound UFunctions as callable *userdata*, not functions;
    -- a `type(v) == "function"` guard is false on a real client and silently
    -- skips the call, which is how drive-by position reads come back nil.
    local t = type(v)
    return t == "function" or t == "userdata"
end

local function actor_pos(obj)
    if not obj then return nil end
    local ok, v = pcall(function()
        if is_callable(obj.K2_GetActorLocation) then return obj:K2_GetActorLocation() end
        if is_callable(obj.GetActorLocation) then return obj:GetActorLocation() end
        if obj.RootComponent and obj.RootComponent.RelativeLocation ~= nil then
            return obj.RootComponent.RelativeLocation
        end
        if obj.Location ~= nil then return obj.Location end
        return nil
    end)
    if ok then return vec_xyz(v) end
    return nil
end

local function actor_speed(obj)
    if not obj then return 0 end
    local ok, v = pcall(function()
        if is_callable(obj.GetVelocity) then return obj:GetVelocity() end
        return obj.Velocity
    end)
    local vel = ok and vec_xyz(v) or nil
    if not vel then return 0 end
    return math.sqrt(vel.x * vel.x + vel.y * vel.y + vel.z * vel.z)
end

local prev_car_pos = {}

local function sample_cars(e, now)
    -- ONE fresh PlayerState lookup per tick. The roster loop below reuses this
    -- `pss`; a second e:player_states() call would double the FindFirstOf
    -- fallback cost (13-31 ms per scan) on every tick.
    local afk_by_name, self_name = {}, nil
    local ok_ps_all, pss = pcall(function() return e:player_states() end)
    if not ok_ps_all or type(pss) ~= "table" then pss = {} end
    for _, ps in ipairs(pss) do
        local ok_n, n = pcall(function()
            if type(e.ps_name) == "function" then return e:ps_name(ps) end
        end)
        if ok_n and type(n) == "string" and n ~= "" then
            local ok_a, a = pcall(function() return ps.Net_bAFK end)
            afk_by_name[n] = (ok_a and a == true)
        end
    end
    -- Read pc.PlayerState fresh; keep only the name string, never the UObject.
    local pc = Core and Core.pc
    if pc then
        local ok_v, valid = pcall(function()
            if pc.IsValid then return pc:IsValid() ~= false end
            return true
        end)
        if not ok_v or valid ~= true then pc = nil end
    end
    if pc then
        local ok_self, sn = pcall(function()
            if not pc.PlayerState then return nil end
            if type(e.ps_name) == "function" then return e:ps_name(pc.PlayerState) end
        end)
        if ok_self and type(sn) == "string" then self_name = sn end
    end
    local cars, seen = {}, {}
    local function add(obj, streamed_in)
        if not obj then return end
        local name = nil
        local ok, n = pcall(function()
            if streamed_in and type(e.pawn_name) == "function" then return e:pawn_name(obj) end
            if type(e.ps_name) == "function" then return e:ps_name(obj) end
            return nil
        end)
        if ok and type(n) == "string" and n ~= "" then name = n end
        if not name or seen[name] then return end
        -- Prefer the seated vehicle actor so both position and velocity reflect
        -- the moving car rather than an attached driver capsule.
        local pose_obj, in_vehicle = obj, false
        if streamed_in then
            if type(e.seated_vehicle) == "function" then
                -- seated_vehicle(p) is a PLAIN function. A colon call passes
                -- the engine table as the pawn, returns nil forever, and
                -- silently kills in_vehicle for every seated driver.
                local okv, veh = pcall(function() return e.seated_vehicle(obj) end)
                if okv and veh then pose_obj, in_vehicle = veh, true end
            end
            -- A driving player's PawnPrivate IS the AMTVehicle, so
            -- seated_vehicle() has nothing to unwrap. Detect that directly or
            -- every driving player scores as on foot.
            if not in_vehicle and type(e.is_vehicle_actor) == "function" then
                local okd, isveh = pcall(function() return e.is_vehicle_actor(obj) end)
                if okd and isveh == true then in_vehicle = true end
            end
        end
        local pos = actor_pos(pose_obj) or actor_pos(obj)
        if not pos then
            -- Do NOT claim the name: the PlayerState pass below still carries a
            -- coarse PlayerState.Location for this player, and a row without a
            -- position is dropped by the director anyway.
            return
        end
        seen[name] = true
        local spd = actor_speed(pose_obj)
        if spd < 1.0 and now then
            local prev = prev_car_pos[name]
            if prev and prev.pos and now > prev.t then
                local dt = now - prev.t
                if dt >= 0.05 and dt <= 5.0 then
                    local dx = pos.x - prev.pos.x
                    local dy = pos.y - prev.pos.y
                    local dz = pos.z - prev.pos.z
                    spd = math.sqrt(dx * dx + dy * dy + dz * dz) / dt
                end
            end
        end
        if pos and now then prev_car_pos[name] = { pos = pos, t = now } end
        cars[name] = {
            pos = pos,
            streamed_in = streamed_in and true or false,
            spd_cm_s = spd,
            speed = spd,   -- alias: both spellings are consumed by the director
            in_vehicle = in_vehicle == true,
            afk = afk_by_name[name] == true,
        }
    end
    local ok_p, pawns = pcall(function() return e:pawns() end)
    if ok_p and type(pawns) == "table" then
        for _, p in ipairs(pawns) do add(p, true) end
    end
    for _, ps in ipairs(pss) do add(ps, false) end
    return cars, self_name
end

local function director_phase(ev, sd)
    if (sd and sd.in_countdown) or (ev and ev.in_countdown) then return "COUNTDOWN" end
    local st = (sd and tonumber(sd.state)) or (ev and tonumber(ev.state)) or 0
    if st >= 3 then return "FINISHED" end
    if st >= 2 then return "RACING" end
    if st >= 1 then return "COUNTDOWN" end
    return "LOBBY"
end

local function director_standings(sd)
    local rows = {}
    if not sd or type(sd.standings) ~= "table" then return rows end
    local prev = nil
    for _, r in ipairs(sd.standings) do
        if type(r) == "table" and r.name then
            local laps = tonumber(r.laps) or 0
            local section = tonumber(r.section) or 0
            local sec_t = tonumber(r.last_sec_s) or 0
            -- Compute real inter-car gap only when adjacent rows share lap &
            -- section with valid positive split timestamps; otherwise nil so
            -- missing/zero timing never fabricates fake close battles.
            local gap = tonumber(r.gap_s)
            if not gap and prev and prev.laps == laps and prev.section == section
               and prev.sec_t > 0 and sec_t > 0 then
                gap = math.abs(sec_t - prev.sec_t)
            end
            if gap and gap <= 0 then gap = nil end
            rows[#rows + 1] = {
                name = tostring(r.name),
                rank = tonumber(r.rank) or 0,
                laps = laps,
                section = section,
                split_s = gap,
                finished = r.finished and true or false,
                dq = (r.dq or r.disqualified) and true or false,
            }
            prev = { laps = laps, section = section, sec_t = sec_t }
        end
    end
    return rows
end

local function available_shots(e)
    local set = {}
    if not e or type(e.plan) ~= "table" or type(e.plan.shots) ~= "table" then return set end
    for _, s in ipairs(e.plan.shots) do
        local id = (type(s) == "table" and s.id) or s
        if type(id) == "string" and id ~= "" then set[id] = true end
    end
    return set
end

local function finish_pos(e)
    if not e or type(e.route) ~= "table" then return nil end
    local route = e.route
    local wp = (type(route.waypoints) == "table" and route.waypoints[1])
        or (type(route.samples) == "table" and route.samples[1])
        or route[1]
    return vec_xyz(wp)
end

local function current_shot_id(e)
    if not e then return nil end
    if e.active_id then return e.active_id end
    if type(e.active) == "table" then return e.active.id end
    return nil
end

--- One director decision. Builds a compact snapshot from live standings and
--- engine state, then applies the returned target/shot if they changed.
function M.step_director()
    local e = M.engine
    if not e then return nil end
    local d = director_instance()
    if not d or type(d.step) ~= "function" then return nil end

    local ok_sd, sd = pcall(function() return LiveEvents.active_standings() end)
    if not ok_sd then sd = nil end
    local ok_ev, ev = pcall(function() return LiveEvents.current_event() end)
    if not ok_ev then ev = nil end

    local now = clock_s()
    local cars, cars_self_name = sample_cars(e, now)
    local snap = {
        now = now,
        mode = M.director_mode,
        event_state = director_phase(ev, sd),
        num_laps = tonumber((sd and sd.num_laps) or (ev and ev.num_laps)) or 0,
        standings = director_standings(sd),
        cars = cars,
        self_name = cars_self_name,
        available_shots = available_shots(e),
        finish_pos = finish_pos(e),
        current_target = e.target_name,
        current_shot = current_shot_id(e),
        -- When the auto_trackside switcher last changed its own camera. The
        -- director counts this as a visual cut too, so it cannot cut 1 s after
        -- an inner switch.
        auto_cam_since = tonumber(e.auto_cam_since),
    }
    local ok, res = pcall(function() return d:step(snap) end)
    if not ok or type(res) ~= "table" then
        if LogOutput then LogOutput("WARN", "RaceCam director step failed: %s", tostring(res)) end
        return nil
    end
    M.director_reason = res.reason or ""
    M.director_override_s = tonumber(res.override_s) or 0
    M.director_next_cut_in = tonumber(res.next_cut_in) or 0

    if res.target and res.target ~= e.target_name and type(e.set_target_by_name) == "function" then
        pcall(function() e:set_target_by_name(res.target) end)
    end
    if res.shot and res.shot ~= current_shot_id(e) and type(e.activate) == "function" then
        local spec = res.shot
        -- Real shot_engine.activate expects a plan shot spec; mocks that do not
        -- expose find_shot receive the raw id exactly as requested.
        if type(spec) == "string" and type(e.find_shot) == "function" then
            local ok_f, found = pcall(function() return e:find_shot(spec) end)
            if ok_f and found then spec = found end
        end
        pcall(function() return e:activate(spec, "director") end)
    end
    return res
end

local HUD_MODES = { full = true, tags_only = true, clean = true }
local hud_minimap_orig_vis = nil

local function is_nametag_widget(w)
    local ok, cls = pcall(function() return w:GetClass():GetFName():ToString() end)
    return ok and type(cls) == "string" and cls:find("NameTag", 1, true) ~= nil
end

local function apply_hud_mode(mode)
    pcall(function()
        -- Never cache a raw PlayerController UObject across ticks (UAF risk on reconnect/map change).
        local pc = (Core and Core.pc) or nil
        if pc and pc.IsValid and not pc:IsValid() then pc = nil end
        -- O(1) local controller before the slow FindFirstOf GUObjectArray scan.
        if not pc and type(GetMyPlayerController) == "function" then
            local ok_pc, p = pcall(GetMyPlayerController)
            if ok_pc and p and (p.IsValid == nil or p:IsValid()) then pc = p end
        end
        if not pc and type(FindFirstOf) == "function" then
            local ok_f, p = pcall(FindFirstOf, "MotorTownPlayerController")
            if ok_f and p then pc = p end
        end
        if not pc or not pc:IsValid() then return end
        local hud = pc:GetHUD()
        if not hud or not hud:IsValid() then return end
        local hide_hud = (mode == "tags_only" or mode == "clean")
        local hide_tags = (mode == "clean")
        local hw = hud.HUDWidget
        if hw and hw:IsValid() then
            -- Keep HUDWidget itself visible so NameTagWidgets (which live inside
            -- RootCanvasPanel!) are never masked out by their parent.
            if hw.SetRenderOpacity then hw:SetRenderOpacity(1.0) end
            if hw.SetVisibility then
                local okv, curv = pcall(function() return hw:GetVisibility() end)
                if okv and curv == 1 then hw:SetVisibility(4) end
            end
            local root = hw.RootCanvasPanel
            if root and root:IsValid() and root.GetChildrenCount then
                local n = root:GetChildrenCount()
                for i = 0, n - 1 do
                    local c = root:GetChildAt(i)
                    if c and c:IsValid() then
                        local is_tag = is_nametag_widget(c)
                        local want_hide = is_tag and hide_tags or (not is_tag and hide_hud)
                        if c.SetRenderOpacity then
                            c:SetRenderOpacity(want_hide and 0.0 or 1.0)
                        end
                        -- Minimap render-target ignores parent opacity; toggle visibility too.
                        if not is_tag then
                            local okn, nm = pcall(function() return c:GetFName():ToString() end)
                            if okn and type(nm) == "string" and nm:find("Minimap", 1, true) then
                                if want_hide then
                                    if hud_minimap_orig_vis == nil and c.GetVisibility then
                                        local okv, v = pcall(function() return c:GetVisibility() end)
                                        if okv and type(v) == "number" and v ~= 1 then hud_minimap_orig_vis = v end
                                    end
                                    if c.SetVisibility then c:SetVisibility(1) end
                                else
                                    if c.SetVisibility then c:SetVisibility(hud_minimap_orig_vis or 4) end
                                end
                            end
                        end
                    end
                end
            end
        end
        -- Also touch hud.NameTagWidgets directly in case any tag is parented outside RootCanvasPanel.
        local nts = hud.NameTagWidgets
        if nts and nts.ForEach then
            local tag_op = hide_tags and 0.0 or 1.0
            nts:ForEach(function(_, elem)
                pcall(function()
                    local w = elem:get()
                    if w and w:IsValid() and w.SetRenderOpacity then
                        w:SetRenderOpacity(tag_op)
                    end
                end)
            end)
        end
    end)
end

--- Toggle in-game HUD visibility independently of player name tags.
--- Must be called on the UE game thread (dispatched via http.lua queue).
---@param mode string "full" | "tags_only" | "clean"
---@return string? mode
---@return string? error
function M.set_hud_mode(mode)
    if type(mode) ~= "string" then return nil, "invalid mode" end
    local normalized = string.lower(mode)
    if not HUD_MODES[normalized] then return nil, "invalid mode" end
    M.hud_mode = normalized
    apply_hud_mode(normalized)
    return normalized
end

local function is_valid_obj(obj)
    if not obj then return false end
    local ok, v = pcall(function()
        if is_callable(obj.IsValid) then return obj:IsValid() ~= false end
        return true
    end)
    if not ok or v ~= true then return false end
    local ok_d, destroying = pcall(function()
        return is_callable(obj.IsActorBeingDestroyed) and obj:IsActorBeingDestroyed() == true
    end)
    if ok_d and destroying == true then return false end
    return true
end

local function session_alive()
    if type(GetMyPlayerController) == "function" then
        local ok_pc, pc = pcall(GetMyPlayerController)
        return ok_pc and is_valid_obj(pc)
    end
    if type(GetCachedWorld) == "function" then
        local ok_w, w = pcall(GetCachedWorld)
        return ok_w and is_valid_obj(w)
    end
    return true
end

local director_tick = { last = -math.huge }

--- Per-frame entry point. Engine-only director decisions are throttled to
--- 0.5 s; the pure-Lua director itself stays deterministic for unit tests.
function M.tick()
    if not session_alive() then return nil end
    automation_tick()
    local armed = (M.armed == true) or (Core and Core.running == true)
    -- Native Spectate lives on this existing game-thread tick. It is cheap
    -- while OFF (an immediate return) and throttled internally while ON.
    if NativeSpectate and type(NativeSpectate.tick) == "function" then
        pcall(function() NativeSpectate.tick(M.engine, Core, armed) end)
    end
    if DroneAnchor and type(DroneAnchor.tick) == "function" then
        pcall(function() DroneAnchor.tick(Core, armed) end)
    end
    local now = clock_s()
    if now - director_tick.last < 0.5 then return nil end
    director_tick.last = now
    -- Re-apply NameTagWidgets opacity periodically in clean mode so newly
    -- streamed-in players' name tags also stay hidden.
    if M.hud_mode == "clean" then
        apply_hud_mode(M.hud_mode)
    end
    if not armed or not M.engine or M.director_mode == "off" then return nil end
    return M.step_director()
end

M.apply = function(core)
    if not session_alive() then return end
    M.tick()
    if not M.engine then M.init(core) end
    local ok, err = pcall(function() M.engine:update() end)
    if not ok then
        M.engine:log("ERR " .. tostring(err))
        M.engine:apply_last()
    end
end

local STATUS_TTL_S = 1.0
local status_cache = { t = -math.huge, plan_id = nil, current_event = nil }

local function invalidate_status_cache()
    status_cache.t = -math.huge
end

--- Reload the active plan from disk (e.g. after changing active_plan.txt)
--- without restarting Motor Town.
function M.ReloadPlan()
    local plan, route, pid = load_plan_and_route()
    local e = wire_engine(Engine.new(Core, Presets, plan, route))
    if M.engine then
        e.target_name, e.target_idx, e.target_index = M.engine.target_name, M.engine.target_idx, M.engine.target_index
        e.target = M.engine.target
        e.rehearsal = M.engine.rehearsal
    end
    _G.RACECAM_SHOTS = e
    M.engine = e
    Core.shots = e
    if LogOutput then
        LogOutput("INFO", "RaceCam reloaded plan '%s' (%d shots)", tostring(pid), #(plan.shots or {}))
    end
    invalidate_status_cache()
    return pid
end

--- Persist and hot-swap a plan supplied by the browser panel. The live engine
--- object is updated in place so an armed broadcast keeps its target and
--- rehearsal state; no restart and no re-arm are required.
---@param plan_id string
---@param plan_tbl table
---@param route_tbl table?
---@return string? plan_id
---@return string? error
function M.reload_plan(plan_id, plan_tbl, route_tbl)
    if type(plan_id) ~= "string" or not plan_id:match(PLAN_ID_PATTERN) then
        return nil, "invalid plan_id"
    end
    if type(plan_tbl) ~= "table" then return nil, "invalid plan" end

    local dir = Paths.data_dir()
    Paths.ensure_dir(dir)
    if not write_raw(dir .. "plan_" .. plan_id .. ".json", json_encode(plan_tbl)) then
        return nil, "plan write failed"
    end
    if route_tbl ~= nil then
        if type(route_tbl) ~= "table" then return nil, "invalid route" end
        if not write_raw(dir .. "route_" .. plan_id .. ".json", json_encode(route_tbl)) then
            return nil, "route write failed"
        end
    end
    if not write_raw(dir .. "active_plan.txt", plan_id) then
        return nil, "active_plan write failed"
    end
    add_plan_index(plan_id)

    plan_tbl.source = type(plan_tbl.source) == "table" and plan_tbl.source or {}
    plan_tbl.source.plan_id = plan_id

    local e = M.engine
    if not e then
        e = wire_engine(Engine.new(Core, Presets, plan_tbl, route_tbl))
        M.engine = e
        _G.RACECAM_SHOTS = e
        Core.shots = e
        Core.last_mode = M
    else
        local target_name = e.target_name
        local target_idx = e.target_idx or e.target_index
        local target = e.target
        local rehearsal = Core.rehearsal
        e.plan, e.route = plan_tbl, route_tbl
        e.active, e.transition = nil, nil
        e.wp_index, e.gate_hits = 0, {}
        e.queue_entries, e.queue_spec = {}, nil
        e.target_name = target_name
        e.target_idx, e.target_index = target_idx, target_idx
        e.target = target
        Core.rehearsal = rehearsal
        apply_smoothing_mode(e)
        if e.log then e:log("HOT-RELOAD plan=" .. plan_id .. " shots=" .. tostring(#(plan_tbl.shots or {}))) end
    end
    log("RaceCam hot-reloaded plan '%s' (%d shots)", plan_id, #(plan_tbl.shots or {}))
    invalidate_status_cache()
    return plan_id
end

--- Saved + loaded plan IDs and the active plan (tracked in an index file, no
--- shell directory listing needed).
---@return table { active = string, plans = string[] }
function M.list_plans()
    local dir = Paths.data_dir()
    local active = active_plan_id(dir)
    local idx = read_json(dir .. "plans_index.json") or {}
    local seen, plans = {}, {}
    local function add(id)
        if type(id) ~= "string" or id == "" or seen[id] then return end
        seen[id] = true
        plans[#plans + 1] = id
    end
    if type(idx.plans) == "table" then
        for _, id in ipairs(idx.plans) do add(id) end
    end
    add(active)
    add("default")
    table.sort(plans)
    return { active = active or "default", plans = plans }
end

--- Compact snapshot used by the panel and by the overlay bridge.
--- OverlayBridge polls this every 50 ms (20 Hz) on the game thread: cache
--- the disk/UE lookup for STATUS_TTL_S (plain strings only, zero UObjects)
--- while keeping `armed` live on every call.
---@return table
function M.status()
    local now = clock_s()
    if status_cache.plan_id == nil or now < status_cache.t or (now - status_cache.t) >= STATUS_TTL_S then
        local active = (M.engine and M.engine.plan and type(M.engine.plan.source) == "table"
            and M.engine.plan.source.plan_id) or nil
        if not active then
            active = active_plan_id(Paths.data_dir())
        end
        local ev_name = nil
        if session_alive() then
            local ok, ev = pcall(function() return LiveEvents.current_event() end)
            if ok and ev and ev.name ~= "" then ev_name = ev.name end
        end
        status_cache.t = now
        status_cache.plan_id = active or "default"
        status_cache.current_event = ev_name
    end
    return {
        armed = Core.running == true,
        plan_id = status_cache.plan_id or "default",
        current_event = status_cache.current_event,
        port = 8767,
    }
end

--- Browser deep link with the localhost token in the URL fragment (never sent
--- over HTTP). Returns nil when no token file exists, keeping auth fail-closed.
function M.panel_url(autoload_current)
    local tok = Paths.read_token()
    if not tok then return nil end
    return "http://127.0.0.1:8767/#token=" .. tok .. (autoload_current and "&autoload=current" or "")
end

--- Immediate camera release, callable from the admin overlay hotkey.
function M.panic_stop()
    -- Release an owned native session before Core.stop() restores the camera.
    -- Core.stop() also releases (idempotent), so either path is safe.
    if NativeSpectate and type(NativeSpectate.release) == "function" then
        pcall(function() NativeSpectate.release("panic") end)
    end
    if DroneAnchor and type(DroneAnchor.release) == "function" then
        pcall(function() DroneAnchor.release("panic") end)
    end
    -- Never leave the broadcaster flying: restore() is unconditional (walking
    -- mode + gravity 1) so a panic stop from a placed state cannot strand the
    -- pawn in MOVE_Flying after the panel is gone.
    if SelfPlace and type(SelfPlace.restore) == "function" then
        pcall(function() SelfPlace.restore() end)
    end
    return pcall(function() return Core.stop() end) == true
end

--- Token-gated operator switch used by POST /api/command.
---@param args string "on" | "off" | "toggle"
---@return boolean ok
---@return string state_or_error
---@return table? plain status
function M.set_native_spectate(args)
    if not NativeSpectate then return false, "native spectate unavailable", nil end
    local mode = tostring(args or ""):lower()
    if mode == "toggle" then
        mode = NativeSpectate.status().enabled and "off" or "on"
    end
    if mode ~= "on" and mode ~= "off" then
        return false, "invalid mode (on|off|toggle)", nil
    end
    if mode == "on" and DroneAnchor and type(DroneAnchor.set_enabled) == "function" then
        pcall(function() DroneAnchor.set_enabled(false) end)
    end
    local st = NativeSpectate.set_enabled(mode == "on", M.engine and M.engine.target_name or nil)
    return true, st.state, st
end

--- Token-gated operator switch for the client-only MTDrone ViewTarget Anchor.
---@param args string "on" | "off" | "toggle"
---@return boolean ok
---@return string state_or_error
---@return table? plain status
function M.set_drone_anchor(args)
    if not DroneAnchor then return false, "drone anchor unavailable", nil end
    local mode = tostring(args or ""):lower()
    if mode == "toggle" then
        mode = DroneAnchor.status().enabled and "off" or "on"
    end
    if mode ~= "on" and mode ~= "off" then
        return false, "invalid mode (on|off|toggle)", nil
    end
    if mode == "on" and NativeSpectate and type(NativeSpectate.set_enabled) == "function" then
        pcall(function() NativeSpectate.set_enabled(false, nil) end)
    end
    local st = DroneAnchor.set_enabled(mode == "on")
    return true, st.state, st
end

--- Plain status snapshot for /api/state.
---@return table
function M.drone_anchor_status()
    if DroneAnchor and type(DroneAnchor.status) == "function" then
        local ok, st = pcall(function() return DroneAnchor.status() end)
        if ok and type(st) == "table" then return st end
    end
    return {
        enabled = false, state = "off", reason = "module unavailable",
        owned = false, spawn_attempts = 0, spawn_calls = 0,
        move_calls = 0, destroy_calls = 0, rpc_errors = 0,
    }
end

--- Plain status snapshot for /api/state.
---@return table
function M.native_spectate_status()
    if NativeSpectate and type(NativeSpectate.status) == "function" then
        local ok, st = pcall(function() return NativeSpectate.status() end)
        if ok and type(st) == "table" then return st end
    end
    return {
        enabled = false, state = "off", reason = "module unavailable",
        target_name = nil, owned = false, attempts = 0,
        experimental = true, warning = "Native spectate unavailable",
    }
end

--- Stop Follow Race Leader after the producer manually selects a driver.
--- No-op when follow mode is already off.
function M.disengage_follow_leader()
    if not M.follow_leader then return end
    M.follow_leader = false
    automation.last_leader = nil
end

--- Opt-in live-event automation flags.
function M.set_auto_flags(opts)
    if type(opts) == "table" then
        if opts.auto_start ~= nil then M.auto_start = opts.auto_start and true or false end
        if opts.follow_leader ~= nil then M.follow_leader = opts.follow_leader and true or false end
    end
    if M.auto_start then
        automation.last_cd, automation.last_state, automation.started = nil, nil, {}
    end
    if M.follow_leader then automation.last_leader = nil end
    return { auto_start = M.auto_start, follow_leader = M.follow_leader }
end

--- Start RaceCam in standby mode (HTTP panel up, camera NOT taken over until Arm).
function M.Start()
    -- Zero-config auth: create the localhost token before the server binds.
    Paths.ensure_token()
    local errors = Presets.validate()
    if #errors > 0 then
        if LogOutput then LogOutput("ERROR", "RaceCam preset validation failed: %s", table.concat(errors, "; ")) end
        return false
    end
    local plan, route, pid = load_plan_and_route()
    local e = wire_engine(Engine.new(Core, Presets, plan, route))
    _G.RACECAM_SHOTS = e
    M.engine = e
    Core.shots = e
    Core.last_mode = M
    add_plan_index(pid)
    local hok, herr = pcall(function() return Http.start() end)
    log("RaceCam standby (plan=%s, shots=%d, http=%s %s, dir=%s)",
        tostring(pid), #(plan.shots or {}), tostring(hok), tostring(herr), Paths.data_dir())
    return hok
end

--- Test/diagnostic seam: the roster sampler and the UE4SS callable guard are
--- local functions, and the integration bugs that matter (colon vs dot calls,
--- userdata UFunctions, a position-less pawn shadowing its PlayerState) only
--- show up through the real sampler. Exposed read-only for the Lua harness.
M._test_sample_cars = sample_cars
M._test_actor_pos = actor_pos
M._test_actor_speed = actor_speed
M._test_is_callable = is_callable

return M
