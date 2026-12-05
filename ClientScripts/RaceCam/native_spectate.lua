--- AMC RaceCam — opt-in NATIVE SPECTATE tracking (EXPERIMENTAL / UNVERIFIED).
---
--- This module deliberately wraps only reflected MotorTownPlayerController
--- spectate RPCs. It does NOT move the operator character, does not change
--- possession, does not reposition the world, does not call the generic
--- RGWatch RPCs and does not call the Client* spectate RPCs to impersonate
--- server behaviour. The native RPC bodies were never reversed: camera,
--- possession, cleanup and replication-rate effects are UNVERIFIED. A
--- successful Lua pcall means only "the RPC call was accepted by UE4SS", not
--- that the server acted on it. We CANNOT guarantee the native game code will
--- not move or possess the operator pawn — check this live. See status()/warning.
---
--- Lifetime discipline (binding):
---  * Every UObject lookup, field read and RPC happens in the caller's existing
---    game-thread tick. No LoopAsync / ExecuteWithDelay / ExecuteInGameThread
---    closure is created here.
---  * Across ticks we keep ONLY plain booleans, numbers and strings (plus flat
---    plain tables of them). No PC, pawn, PlayerState, FVector, FGuid or other
---    userdata is ever cached on S.
---  * The controller is re-resolved fresh and reduced to a plain identity
---    string. A native stop is sent ONLY when we previously sent a start on
---    that same identity; a replacement controller never receives our stop.
---
--- Verified limits (offline/mocked only — NOT live-tested):
---  * RPC pcall acceptance != server confirmation. "Observed" is a best-effort
---    identity match on SpectatingTargetActor, not a replication-rate claim;
---    it is rechecked each tick and invalidated when the actor no longer
---    matches (fail once, never a per-frame error stream).
---  * Actor-only fallback was REMOVED: seated_vehicle is a plain local function
---    in shot_engine.lua, not a public engine method. Only a freshly resolved
---    PlayerState is ever passed to ServerStartSpectatingPlayer. A distant
---    racer is still reachable because PlayerStates are listed server-wide.
---  * Controller identity prefers GetFullName, but a reconnect producing an
---    identical name cannot be distinguished from the old controller. We
---    mitigate by failing closed on identity/read errors and by never sending
---    a delayed stop to a changed controller identity.
---  * Native stop is asynchronous and may fail. Ownership is KEPT until a stop
---    is actually accepted; a failed stop sets an explicit stop_pending failure
---    with bounded retries (3 attempts total) and BLOCKS all new starts. The
---    bounded camera guard is armed ONLY on a successfully requested stop and
---    is bound to that controller's plain identity; it is cancelled when the
---    controller is missing or replaced.
---  * Single accepted-start policy: at most ONE accepted start RPC per session.
---    A pending timeout retains ownership for OFF/Stop cleanup and fails; it
---    never triggers a second start. Dispatch retries apply only to failures
---    that happened BEFORE an RPC was accepted (no resolvable target / RPC
---    error). "pending" means awaiting LOCAL native observation, never a
---    server acknowledgement.

local M = {}

local STATE = {
    OFF = "off", IDLE = "idle", REQUESTED = "requested",
    PENDING = "pending", OBSERVED = "observed", FAILED = "failed",
}
M.STATE = STATE

-- Bounded retry / timeout policy. No per-frame RPC spam: dispatch happens
-- only on explicit enable, target change or a throttled retry after a PRE-RPC
-- failure. Stop cleanup has its own bounded retry budget.
local RETRY_INTERVAL_S = 1.0
local MAX_ATTEMPTS = 3          -- used for BOTH dispatch and stop cleanup
local PENDING_TIMEOUT_S = 5.0
local POST_RELEASE_GUARD_S = 1.5
-- A native ClientStopSpectatingPlayer RPC can arrive well after the short
-- guard_tick window (Core.stop() may itself run seconds after the release).
-- Keep a second, still bounded, identity-bound window so a late stop can be
-- reclaimed synchronously in the hook instead of snapping back to the parked
-- CameraActor. It never arms on a controller we did not own.
local POST_STOP_RECLAIM_S = 5.0
local CALL_LOG_MAX = 32

-- Wall time, never CPU os.clock (which does not advance while the process is
-- idle). LuaSocket is already a RaceCam dependency; fall back to os.time.
local wall_clock
do
    local ok, sock = pcall(require, "socket")
    if ok and type(sock) == "table" and type(sock.gettime) == "function" then
        wall_clock = sock.gettime
    elseif type(os.time) == "function" then
        wall_clock = os.time
    else
        wall_clock = os.clock
    end
end
local clock_fn = wall_clock

local function clock()
    local ok, t = pcall(clock_fn)
    local v = ok and tonumber(t) or 0
    if v ~= v then return 0 end             -- NaN guard
    return v
end

-- Plain state. Never store a UObject here. All fields are boolean/number/
-- string/nil or flat plain tables of those types.
local S = {
    enabled = false,
    state = STATE.OFF,
    reason = "disabled",
    target_name = nil,        -- plain string
    target_kind = nil,        -- "player_state" | nil (actor fallback removed)
    target_identity = nil,    -- plain player-name string used for observation
    owner_key = nil,          -- plain controller identity that received our start
    attempts = 0,
    last_error = nil,
    pending_since = 0,
    next_attempt_at = 0,
    needs_dispatch = false,
    suppressed = false,       -- active session suppressed by rehearsal/disarm
    guard_until = 0,          -- bounded camera reclaim window (successful stop only)
    guard_identity = nil,     -- plain controller identity the guard is bound to
    stop_pending = false,     -- a native stop must still be delivered/verified
    stop_attempts = 0,        -- bounded stop retry budget
    stop_next_at = 0,
    stop_identity = nil,      -- plain identity the stop must go to
    stop_reason = nil,
    stop_last_error = nil,
    transition_identity = nil,-- plain identity of the session we just released
    transition_until = 0,     -- bounded window for our own async native stop
    last_owned_identity = nil,-- plain controller identity we last released a session on
    last_owned_until = 0,     -- bounded window for a late native stop RPC reclaim
    view_hooks_registered = false,
    rpc = { start_ps = 0, start_actor = 0, stop = 0, errors = 0 },
    calls = {},               -- bounded plain-string call log (test/diagnostic)
}

local view_hooks = {}
local CLIENT_START_HOOK = "/Script/MotorTown.MotorTownPlayerController:ClientStartSpectatingActor"
local CLIENT_STOP_HOOK = "/Script/MotorTown.MotorTownPlayerController:ClientStopSpectatingPlayer"

local function log_call(s)
    S.calls[#S.calls + 1] = tostring(s)
    if #S.calls > CALL_LOG_MAX then table.remove(S.calls, 1) end
end

local function is_callable(v)
    local t = type(v)
    return t == "function" or t == "userdata"
end

local function valid(obj)
    if not obj then return false end
    local ok, v = pcall(function() return obj:IsValid() end)
    return ok and v and true or false
end

--- Plain name for a freshly-resolved UObject. Never stored.
local function name_of(obj)
    if not obj then return nil end
    local ok, n = pcall(function()
        if obj.IsValid ~= nil and obj:IsValid() == false then return nil end
        if obj.GetFName then
            local fn = obj:GetFName()
            if fn and fn.ToString then return fn:ToString() end
        end
        if obj.GetName then return obj:GetName() end
        return nil
    end)
    if ok and type(n) == "string" and n ~= "" then return n end
    return nil
end

--- Compare a freshly resolved actor against a plain identity. The native
--- SpectatingTargetActor is often the driven PawnPrivate, whose UObject name
--- (e.g. "Duro_C_1") does NOT equal the player name we passed as the target.
--- Check BOTH the UObject name and the actor's PlayerState player name.
local function actor_matches(actor, identity)
    if not actor or not identity then return false end
    if name_of(actor) == identity then return true end
    local ok, pn = pcall(function()
        local ps = actor.PlayerState
        if not ps then return nil end
        if ps.IsValid ~= nil and ps:IsValid() == false then return nil end
        if not ps.GetPlayerName then return nil end
        local v = ps:GetPlayerName()
        if type(v) == "string" then return v end
        if v and v.ToString then return v:ToString() end
        return nil
    end)
    return ok and pn == identity
end

--- Fresh controller lookup. The returned userdata is used only inside the
--- current call and discarded before returning to the caller's tick.
local function get_pc()
    -- O(1) first: GetMyPlayerController resolves through GameInstance.LocalPlayers
    -- without a GUObjectArray scan. FindFirstOf is the slow (16-22 ms) fallback.
    if type(GetMyPlayerController) == "function" then
        local ok, pc = pcall(GetMyPlayerController)
        if ok and valid(pc) then return pc end
    end
    if type(FindFirstOf) == "function" then
        local ok, pc = pcall(FindFirstOf, "MotorTownPlayerController")
        if ok and valid(pc) then return pc end
    end
    return nil
end

--- A plain, stable string for the controller we are talking to. Respawn of
--- the local pawn does not replace the controller; a new controller (map
--- change / reconnect) normally does. GetFullName reduces FName collisions.
--- Returning nil fails closed.
local function controller_identity(pc)
    local n = name_of(pc)
    if not n then return nil end
    local ok, full = pcall(function()
        if pc.GetFullName then
            local v = pc:GetFullName()
            if type(v) == "string" then return v end
            if v and v.ToString then return v:ToString() end
        end
        return nil
    end)
    if ok and type(full) == "string" and full ~= "" and full ~= n then
        return n .. "|" .. full
    end
    return n
end

--- Tri-state preexisting-session read. nil means the READ FAILED and the
--- caller MUST fail closed (never infer "no session" from a thrown read).
local function preexisting_state(pc)
    local ok, res = pcall(function()
        local st = pc.SpectatingTargetActor
        if st and (st.IsValid == nil or st:IsValid() ~= false) then return true end
        local sp = pc.Server_SpectatingPC
        if sp and (sp.IsValid == nil or sp:IsValid() ~= false) then return true end
        return false
    end)
    if not ok then return nil end
    return res == true
end

--- Tri-state observation: true = actor matches our target, false = a clean
--- read that does NOT match (stale/gone), nil = the READ FAILED. Callers fail
--- closed on nil and invalidate once on false (no per-frame error spam).
local function observed_state(pc, identity)
    if not identity then return false end
    local ok, res = pcall(function()
        local st = pc.SpectatingTargetActor
        if not st or (st.IsValid ~= nil and st:IsValid() == false) then return false end
        return actor_matches(st, identity)
    end)
    if not ok then return nil end
    return res == true
end

local function observed_target_matches(pc, identity)
    return observed_state(pc, identity) == true
end

--- Fresh PlayerState lookup by name. The userdata is handed straight to the
--- RPC in the same call and is never stored on S. e:player_states() is the
--- server-wide list, so a distant racer with no local pawn is still found.
local function find_player_state(e, name)
    if not e or type(name) ~= "string" or name == "" then return nil, nil end
    local ok, list = pcall(function() return e:player_states() end)
    if ok and type(list) == "table" then
        for _, ps in ipairs(list) do
            local okname, pn = pcall(function() return e:ps_name(ps) end)
            if okname and pn == name and valid(ps) then return ps, pn end
        end
    end
    return nil, nil
end

--- Retryable failure BEFORE an RPC was accepted. Once a start is accepted the
--- session owns S.owner_key and never re-dispatches automatically.
local function failure(reason, err)
    S.state = STATE.FAILED
    S.reason = reason
    if err then
        S.last_error = tostring(err)
        S.rpc.errors = S.rpc.errors + 1
    end
    S.attempts = S.attempts + 1
    if S.attempts >= MAX_ATTEMPTS then
        S.needs_dispatch = false
        S.next_attempt_at = 0
    else
        S.needs_dispatch = true
        S.next_attempt_at = clock() + RETRY_INTERVAL_S
    end
end

--- Resolve the controller carried by a native spectate hook context. The
--- userdata is used only inside this call; only the plain identity string may
--- escape (lifetime discipline: never cache UObjects across ticks/callbacks).
local function hook_controller(ctx)
    local pc = nil
    if ctx and type(ctx.get) == "function" then
        local ok, v = pcall(function() return ctx:get() end)
        if ok and valid(v) then pc = v end
    end
    if not pc then pc = get_pc() end
    if not valid(pc) then return nil, nil end
    return pc, controller_identity(pc)
end

--- True ONLY when THIS controller identity is one this adapter currently owns
--- or has recently released/guarded. Never matches a replacement controller or
--- an unrelated manual spectate session. Every input is a plain value.
local function owns_or_recently_released(identity, now)
    if not identity then return false end
    if S.owner_key == identity then return true end
    if S.guard_identity == identity and now < (S.guard_until or 0) then return true end
    if S.last_owned_identity == identity and now < (S.last_owned_until or 0) then return true end
    if S.stop_pending and S.stop_identity == identity then return true end
    return false
end

--- Post-hook for ClientStartSpectatingActor / ClientStopSpectatingPlayer.
--- The server re-sends ClientStartSpectatingActor (~9 Hz) while spectating,
--- and native ClientStartSpectatingActor calls SetViewTargetWithBlend(Target).
--- Re-pinning RaceCam's CameraActor synchronously in the post-hook prevents
--- single-frame flickers back to the native spectate camera without altering
--- SpectatingTargetActor or interfering when RaceCam is disarmed/rehearsing.
local function repin_camera_on_native_callback(ctx)
    local core = _G.RACECAM_CORE
    if not core or core.running ~= true or core.rehearsal == true then return end
    local active = S.enabled or S.owner_key ~= nil
        or (S.transition_until and clock() < S.transition_until)
    if not active then return end
    local pc, identity = hook_controller(ctx)
    if not pc then return end
    if S.owner_key then
        if not identity or identity ~= S.owner_key then return end
    end
    if type(core.pin_camera) ~= "function" then return end
    pcall(function() core.pin_camera(pc) end)
end

--- ClientStopSpectatingPlayer post-hook. While armed this is the unchanged
--- re-pin path. While disarmed, the native stop restores
--- LC_SpectatingOldViewTarget (our parked CameraActor) asynchronously — even
--- after Core.stop() already reclaimed once — so reclaim it synchronously here
--- too, but ONLY for a controller identity we own or recently released/guarded.
--- Rehearsal never touches the camera; unrelated manual spectate stops and
--- replacement controllers are left completely alone.
local function reclaim_camera_on_native_stop(ctx)
    local core = _G.RACECAM_CORE
    if not core or core.rehearsal == true then return end
    if core.running == true then
        repin_camera_on_native_callback(ctx)
        return
    end
    if type(core.reclaim_view) ~= "function" then return end
    local _, identity = hook_controller(ctx)
    if not owns_or_recently_released(identity, clock()) then return end
    pcall(function() core.reclaim_view() end)
end

local function noop_pre() end

--- Lazily register post-hooks once Native Spectate is explicitly enabled.
--- Never registers hooks while Native Spectate remains OFF.
local function ensure_view_hooks()
    if S.view_hooks_registered then return end
    if type(RegisterHook) ~= "function" then return end
    local posts = {
        { CLIENT_START_HOOK, repin_camera_on_native_callback },
        { CLIENT_STOP_HOOK, reclaim_camera_on_native_stop },
    }
    local installed = 0
    for _, entry in ipairs(posts) do
        local ok, pre, post = pcall(RegisterHook, entry[1], noop_pre, entry[2])
        if ok and pre ~= nil then
            view_hooks[#view_hooks + 1] = { path = entry[1], pre = pre, post = post }
            installed = installed + 1
        end
    end
    if installed > 0 then S.view_hooks_registered = true end
end

local function dispatch_start(pc, e, now)
    ensure_view_hooks()
    -- Cleanup gate: never start a new session while we still own (or owe a
    -- stop for) an old one. This blocks re-arm after a failed stop and after a
    -- pending timeout, until OFF/Stop cleanup actually succeeds.
    if S.owner_key or S.stop_pending then
        S.state = STATE.FAILED
        S.reason = "native stop pending / ownership retained; new starts blocked until cleanup"
        S.needs_dispatch = false
        return
    end

    local pre = preexisting_state(pc)
    if pre == nil then
        S.state = STATE.FAILED
        S.reason = "preexisting session read failed (refused; fail closed)"
        S.attempts = MAX_ATTEMPTS
        S.needs_dispatch = false
        return
    end
    if pre then
        -- A bounded transition from OUR OWN recent native stop is safe: the
        -- actor still visible is our old target winding down asynchronously.
        -- Any other actor is an external session we must not take over.
        local in_transition = now < (S.transition_until or 0)
            and S.transition_identity ~= nil
            and observed_target_matches(pc, S.transition_identity)
        if not in_transition then
            S.state = STATE.FAILED
            S.reason = "preexisting native spectate; ownership unverifiable (refused)"
            S.attempts = MAX_ATTEMPTS
            S.needs_dispatch = false
            return
        end
    end

    local ps, ident = find_player_state(e, S.target_name)
    if ps and is_callable(pc.ServerStartSpectatingPlayer) then
        local called, err = pcall(function() return pc:ServerStartSpectatingPlayer(ps) end)
        if called then
            S.rpc.start_ps = S.rpc.start_ps + 1
            S.owner_key = controller_identity(pc)
            S.target_kind = "player_state"
            S.target_identity = ident
            S.state = STATE.PENDING
            S.reason = "start requested (Lua accepted; awaiting local native observation)"
            S.pending_since = now
            S.attempts = S.attempts + 1
            S.last_error = nil
            S.needs_dispatch = false
            S.suppressed = false
            S.transition_identity = nil
            S.transition_until = 0
            -- A new accepted session supersedes any late-stop reclaim for the
            -- previous one; a fresh release will re-arm this window.
            S.last_owned_identity = nil
            S.last_owned_until = 0
            log_call("start_ps:" .. tostring(S.target_name))
            return
        end
        failure("ServerStartSpectatingPlayer RPC error", err)
        return
    end

    failure("no resolvable player state for target")
end

local function trace_note(text)
    if type(_G.RACECAM_TRACE_NOTE) == "function" then
        pcall(_G.RACECAM_TRACE_NOTE, text)
    end
end

--- Attempt one bounded native stop on the owning controller. A failed RPC
--- KEEPS ownership and records an explicit stop_pending failure; the camera
--- guard is NOT armed unless the stop was actually requested successfully.
---@param why string
---@param now number
---@return boolean sent
local function stop_attempt(why, now)
    if not S.owner_key or not S.stop_pending then return false end
    if S.stop_attempts >= MAX_ATTEMPTS then
        S.stop_next_at = 0
        S.state = STATE.FAILED
        S.reason = why .. "; native stop cleanup exhausted (new starts blocked; manual intervention required)"
        S.needs_dispatch = false
        return false
    end
    if now < (S.stop_next_at or 0) then return false end
    trace_note("NS stop_attempt")

    local pc = get_pc()
    local identity = pc and controller_identity(pc) or nil
    local cannot = not pc or not identity or identity ~= S.owner_key
    if not cannot and not is_callable(pc.ServerStopSpectatingPlayer) then cannot = true end
    if cannot then
        -- Never send a stop to a replacement/unknown controller. Keep the old
        -- identity as owner so no new start can be sent; throttle the check.
        S.stop_identity = S.owner_key
        S.stop_next_at = now + RETRY_INTERVAL_S
        S.state = STATE.FAILED
        S.reason = (pc and identity and identity ~= S.owner_key)
            and (why .. "; controller replaced; native stop not sent (new starts blocked)")
            or (why .. "; controller unavailable; native stop not sent (new starts blocked)")
        S.needs_dispatch = false
        S.guard_until = 0
        S.guard_identity = nil
        return false
    end

    local ok, err = pcall(function() return pc:ServerStopSpectatingPlayer() end)
    if ok then
        S.rpc.stop = S.rpc.stop + 1
        log_call("stop")
        S.owner_key = nil
        S.stop_pending = false
        S.stop_attempts = 0
        S.stop_next_at = 0
        S.stop_identity = nil
        S.stop_reason = nil
        S.stop_last_error = nil
        S.last_error = nil
        S.reason = why .. "; native stop requested (server unconfirmed)"
        S.needs_dispatch = false
        S.state = S.enabled and STATE.IDLE or STATE.OFF
        -- Remember what we just released so a rapid switch can tolerate the
        -- asynchronous native stop (see dispatch_start's bounded transition).
        if S.target_identity then
            S.transition_identity = S.target_identity
            S.transition_until = now + POST_RELEASE_GUARD_S
        end
        -- Guard only arms on a SUCCESSFUL stop, bound to THIS controller.
        S.guard_until = now + POST_RELEASE_GUARD_S
        S.guard_identity = identity
        -- Remember the controller we just released for a longer, still bounded
        -- window: a late ClientStopSpectatingPlayer RPC may arrive after the
        -- short guard expired (or after Core.stop() has already reclaimed).
        S.last_owned_identity = identity
        S.last_owned_until = now + POST_STOP_RECLAIM_S
        -- Stop cancels the frame loop, so no disarmed tick is guaranteed.
        -- Also resume a target switch once deferred cleanup finally succeeds.
        S.suppressed = S.enabled
        return true
    end

    -- Stop RPC threw: keep ownership, surface the failure, bounded retry.
    S.rpc.errors = S.rpc.errors + 1
    S.stop_attempts = S.stop_attempts + 1
    S.stop_identity = S.owner_key
    S.stop_last_error = tostring(err)
    S.last_error = S.stop_last_error
    S.state = STATE.FAILED
    S.needs_dispatch = false
    S.guard_until = 0
    S.guard_identity = nil
    if S.stop_attempts >= MAX_ATTEMPTS then
        S.stop_next_at = 0
        S.reason = why .. "; native stop RPC failed " .. tostring(MAX_ATTEMPTS) ..
            "x (cleanup exhausted; new starts blocked; manual intervention required)"
    else
        S.stop_next_at = now + RETRY_INTERVAL_S
        S.reason = why .. "; native stop RPC failed (retry " ..
            tostring(S.stop_attempts) .. "/" .. tostring(MAX_ATTEMPTS) ..
            "; new starts blocked)"
    end
    return false
end

--- Bounded stop retry, called from both the enabled tick and H.tick's guard
--- tick (which runs while disarmed/OFF). Never exceeds the retry budget.
local function maybe_retry_stop(now)
    if not S.stop_pending or not S.owner_key then return false end
    if S.stop_attempts >= MAX_ATTEMPTS then return false end
    if now < (S.stop_next_at or 0) then return false end
    return stop_attempt("stop_retry", now)
end

--- Send a native stop ONLY for a session this module requested on this exact
--- controller identity. Idempotent on success: once ownership is cleared a
--- second call sends nothing. A failed stop keeps ownership for bounded retry.
---@param reason string
---@return boolean sent
function M.release(reason)
    if not S.owner_key then
        S.stop_pending = false
        return false
    end
    local why = reason or "release"
    S.stop_pending = true
    S.stop_reason = why
    S.stop_next_at = 0             -- explicit release attempts now (budget still caps)
    return stop_attempt(why, clock())
end

local function suppress(reason, newstate)
    local had_owner = S.owner_key ~= nil
    local sent = true
    if had_owner then sent = M.release(reason) end
    S.needs_dispatch = false
    S.suppressed = true
    if had_owner and not sent then
        -- Cleanup failed: keep FAILED and release's explicit error; do not
        -- present a clean "suppressed" state while we still owe a stop.
        return
    end
    S.state = newstate
    S.reason = reason .. " (native spectate suppressed)"
end

--- Requeue a suppressed session once the camera is ours again. Never while
--- ownership or a stop cleanup is outstanding (that would start a second
--- native session on top of an unconfirmed one).
local function requeue_after_suppression()
    S.suppressed = false
    if S.owner_key or S.stop_pending then return end
    if S.target_name then
        S.attempts = 0
        S.last_error = nil
        S.needs_dispatch = true
        S.next_attempt_at = 0
        S.state = STATE.REQUESTED
        S.reason = "re-armed (experimental; native effects unverified)"
    end
end

--- Called from the existing per-frame init tick. All UE4SS work is synchronous
--- on that game thread; nothing is queued or deferred.
---@param e table? shot engine
---@param core table? RaceCam core
---@param armed boolean|nil
function M.tick(e, core, armed)
    local now = clock()
    if not S.enabled then
        if S.state ~= STATE.OFF and not S.stop_pending then
            S.state = STATE.OFF
            S.reason = "disabled"
        end
        maybe_retry_stop(now)       -- OFF still drains a failed stop, bounded
        S.suppressed = false
        return
    end

    maybe_retry_stop(now)           -- bounded cleanup while enabled too

    local pc = get_pc()
    if not pc then
        -- Keep ownership: we cannot stop a controller we cannot see, and no
        -- new start may be sent until the old session is cleaned up.
        S.stop_pending = S.owner_key ~= nil or S.stop_pending
        S.state = STATE.FAILED
        S.reason = "controller unavailable (native stop not sent; new starts blocked)"
        S.needs_dispatch = false
        S.guard_until = 0
        S.guard_identity = nil
        S.suppressed = false
        return
    end
    local identity = controller_identity(pc)
    if not identity then
        S.stop_pending = S.owner_key ~= nil or S.stop_pending
        S.state = STATE.FAILED
        S.reason = "controller identity unavailable (refused; new starts blocked)"
        S.needs_dispatch = false
        S.guard_until = 0
        S.guard_identity = nil
        S.suppressed = false
        return
    end
    if S.owner_key and S.owner_key ~= identity then
        -- Replacement controller: do NOT send a delayed stop and do NOT arm
        -- the camera guard on the new controller. Keep the old owner so no
        -- new start goes out on this identity either.
        S.stop_pending = true
        S.state = STATE.FAILED
        S.reason = "controller replaced; native stop not sent (new starts blocked)"
        S.needs_dispatch = false
        S.guard_until = 0
        S.guard_identity = nil
        S.suppressed = false
        return
    end
    if S.stop_pending then
        S.state = STATE.FAILED
        S.needs_dispatch = false
        return
    end

    if core and core.rehearsal then
        suppress("rehearsal", STATE.IDLE)
        return
    end

    local is_armed = armed == true or (core and core.running == true)
    if not is_armed then
        suppress("disarmed", STATE.IDLE)
        return
    end

    if S.suppressed then requeue_after_suppression() end

    if e and e.target_lost then
        suppress("target_lost", STATE.FAILED)
        return
    end

    if type(S.target_name) ~= "string" or S.target_name == "" then
        S.state = STATE.IDLE
        S.reason = "no target"
        S.needs_dispatch = false
        return
    end

    if S.needs_dispatch and now >= (S.next_attempt_at or 0) then
        dispatch_start(pc, e, now)
    end

    if S.state == STATE.PENDING then
        local obs = observed_state(pc, S.target_identity)
        if obs == true then
            S.state = STATE.OBSERVED
            S.reason = "native target observed (best-effort; not a rate guarantee)"
        elseif now - S.pending_since > PENDING_TIMEOUT_S then
            -- Single accepted-start timeout: ownership is retained ONLY so
            -- OFF/Stop can clean up the accepted native session. No repeat
            -- start is ever issued for this session after a timeout.
            S.state = STATE.FAILED
            S.reason = "unconfirmed: no local native observation before timeout (ownership retained for OFF/Stop cleanup; no repeat start)"
            S.needs_dispatch = false
        end
    elseif S.state == STATE.OBSERVED and S.owner_key then
        -- Previously observed sessions are rechecked: a stale actor that no
        -- longer matches our target invalidates the state once (no spam).
        local obs = observed_state(pc, S.target_identity)
        if obs == false then
            S.state = STATE.FAILED
            S.reason = "native target no longer observed (stale session; ownership retained for OFF/Stop cleanup)"
            S.needs_dispatch = false
        elseif obs == nil then
            S.state = STATE.FAILED
            S.reason = "native target read failed (fail closed; ownership retained for cleanup)"
            S.needs_dispatch = false
        end
    end
end

--- Explicit enable / disable. Enabling alone never issues an RPC; the armed
--- tick does. Disabling always releases only our own owned session and never
--- overwrites an explicit stop failure with a clean "disabled" reason.
---@param on boolean
---@param target_name string?
---@return table status (plain)
function M.set_enabled(on, target_name)
    if on then
        ensure_view_hooks()
        if target_name ~= nil and (type(target_name) ~= "string" or target_name == "") then
            target_name = nil
        end
        if target_name and target_name ~= S.target_name then
            if S.owner_key then M.release("target_changed") end
            S.target_name = target_name
            S.attempts = 0
            S.last_error = nil
            S.needs_dispatch = true
            S.next_attempt_at = 0
            S.state = STATE.REQUESTED
            S.reason = "enabled (experimental; native effects unverified)"
        elseif S.target_name and not S.owner_key and not S.stop_pending then
            -- Same-name OFF->ON, or target set while OFF then enabled: queue.
            -- A core.stop()/panic release (enabled=true) reaches this branch.
            S.attempts = 0
            S.last_error = nil
            S.needs_dispatch = true
            S.next_attempt_at = 0
            S.state = STATE.REQUESTED
            S.reason = "enabled (experimental; native effects unverified)"
        elseif S.state == STATE.OFF or S.state == STATE.IDLE then
            S.state = S.target_name and STATE.REQUESTED or STATE.IDLE
            S.reason = "enabled (experimental; native effects unverified)"
        end
        S.enabled = true
        S.suppressed = false
    else
        local had_owner = S.owner_key ~= nil
        S.enabled = false
        S.suppressed = false
        local sent = M.release("disabled")
        S.needs_dispatch = false
        if had_owner and not sent then
            -- Keep failed state + release's explicit stop error. Do NOT
            -- silently overwrite the stop error with "disabled".
            S.state = STATE.FAILED
        else
            S.state = STATE.OFF
            S.reason = "disabled"
        end
    end
    return M.status()
end

--- Called by every target-cut path (HTTP /api/target, Follow Leader, Auto
--- Director, numeric index) through init.lua's wire_engine wrapper.
---@param name string?
---@return boolean ok
---@return string message
function M.set_target(name)
    if type(name) ~= "string" or name == "" then name = nil end
    if name == S.target_name then
        -- Re-arm only after a genuine OFF/idle/clean-failure state and only
        -- inside the retry budget. Repeated same-target notifications from a
        -- per-tick director must NOT reset exhaustion or spam new starts.
        local now = clock()
        if S.enabled and not S.owner_key and not S.stop_pending
            and S.attempts < MAX_ATTEMPTS and now >= (S.next_attempt_at or 0)
            and (S.state == STATE.OFF or S.state == STATE.IDLE) then
            S.attempts = 0
            S.last_error = nil
            S.needs_dispatch = true
            S.next_attempt_at = 0
            S.state = STATE.REQUESTED
        end
        return true, "unchanged"
    end
    if S.owner_key then M.release("target_changed") end
    S.target_name = name
    S.attempts = 0
    S.last_error = nil
    S.suppressed = false
    S.needs_dispatch = name ~= nil and S.enabled
    S.next_attempt_at = 0
    S.state = name and STATE.REQUESTED or STATE.IDLE
    S.reason = name and "target queued (unverified)" or "no target"
    return true, S.reason
end

--- Bounded, best-effort camera guard after a SUCCESSFUL native stop. Runs
--- from http.lua's existing 100 ms game-thread tick, only while disarmed and
--- only for POST_RELEASE_GUARD_S, and only on the controller identity the
--- stop went to. It never writes the camera while armed: Core.apply_pose
--- remains the single cinematic camera writer.
---@return boolean reclaimed
function M.guard_tick()
    local now = clock()
    maybe_retry_stop(now)       -- bounded stop retry also runs while OFF/disarmed
    if not S.guard_until or now >= S.guard_until then return false end
    local pc = get_pc()
    local identity = pc and controller_identity(pc) or nil
    if not pc or not identity or identity ~= S.guard_identity then
        -- Missing/replaced controller: cancel the guard, never write a new one.
        S.guard_until = 0
        S.guard_identity = nil
        return false
    end
    local core = _G.RACECAM_CORE
    if not core or core.running == true then return false end
    if type(core.reclaim_view) ~= "function" then return false end
    trace_note("NS reclaim_view")
    local ok, res = pcall(function() return core:reclaim_view() end)
    return ok and res == true
end

local WARNING = "EXPERIMENTAL: native spectate effects are unverified; no guaranteed " ..
    "replication rate; the native game may still move or possess the pawn — check live."

--- Plain status for /api/state and the operator panel. No UObject escapes.
---@return table
function M.status()
    local age = 0
    if S.state == STATE.PENDING then age = math.max(0, clock() - S.pending_since) end
    return {
        enabled = S.enabled and true or false,
        state = S.state,
        reason = S.reason or "",
        target_name = S.target_name,
        target_kind = S.target_kind,
        owned = S.owner_key ~= nil,
        attempts = S.attempts or 0,
        suppressed = S.suppressed and true or false,
        stop_pending = S.stop_pending and true or false,
        stop_attempts = S.stop_attempts or 0,
        pending_age_s = age,
        start_player_calls = S.rpc.start_ps,
        start_actor_calls = S.rpc.start_actor,
        stop_calls = S.rpc.stop,
        rpc_errors = S.rpc.errors,
        experimental = true,
        warning = WARNING,
    }
end

-- Test seams. Harmless in production; they expose only plain values.
M._state = S
M._calls = function() local out = {} for _, v in ipairs(S.calls) do out[#out + 1] = v end return out end
M._set_clock = function(fn) clock_fn = fn end
M._reset = function()
    S.enabled = false S.state = STATE.OFF S.reason = "disabled"
    S.target_name = nil S.target_kind = nil S.target_identity = nil
    S.owner_key = nil S.attempts = 0 S.last_error = nil
    S.pending_since = 0 S.next_attempt_at = 0 S.needs_dispatch = false
    S.suppressed = false S.guard_until = 0 S.guard_identity = nil
    S.stop_pending = false S.stop_attempts = 0 S.stop_next_at = 0
    S.stop_identity = nil S.stop_reason = nil S.stop_last_error = nil
    S.transition_identity = nil S.transition_until = 0 S.calls = {}
    S.last_owned_identity = nil S.last_owned_until = 0
    if type(UnregisterHook) == "function" then
        for _, h in ipairs(view_hooks) do
            pcall(UnregisterHook, h.path, h.pre, h.post)
        end
    end
    view_hooks = {}
    S.view_hooks_registered = false
    S.rpc.start_ps, S.rpc.start_actor, S.rpc.stop, S.rpc.errors = 0, 0, 0, 0
end

_G.RACECAM_NATIVE_SPECTATE = M

return M
