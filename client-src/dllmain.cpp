// MotorTownClientMods — the client-side game-thread host for mt_overlay.dll.
//
// Why this exists: the overlay (Rust, egui) used to talk to the game through
// Lua — two named pipes, one JSON line each way, a 50 ms blocking round trip on
// the game thread, 20 times a second even when nothing was on screen. This mod
// replaces that path: the overlay calls a C function, the call lands in a
// queue, and an engine-tick callback runs the action on the game thread. The
// idle cost is one atomic load per frame.
//
// Layering (see client-src/mt_client_api.h):
//   overlay → enqueue/read_state/set_flags   (any thread, no UObjects)
//   tick    → drain → ProcessEvent           (game thread only)
//
// Deliberately NOT the server mod: this target has its own translation units
// and never imports src/. The server's dllmain.cpp starts LuaHttpServer and
// registers server gameplay hooks; none of that may reach a player machine.
//
// Every step logs at Verbose. The client package ships with
// MT_CLIENT_VERBOSE_LOG defined (CMakeLists) so a test run produces a full
// trace; flip it off for a release build once the path is proven.

#define NOMINMAX
#include <windows.h>
// UEPseudo/UE4SS use qualified names that the Windows SDK defines as macros;
// include <windows.h> first, then drop the collisions before any UE4SS header
// is parsed or Hooks.hpp → UObjectArray.hpp fails to compile.
#ifdef InterlockedCompareExchangePointer
#undef InterlockedCompareExchangePointer
#endif
#ifdef MemoryBarrier
#undef MemoryBarrier
#endif
#ifdef max
#undef max
#endif
#ifdef min
#undef min
#endif

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cctype>
#include <cmath>
#include <initializer_list>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

#include <DynamicOutput/DynamicOutput.hpp>
#include <Helpers/String.hpp>
#include <LuaMadeSimple/LuaMadeSimple.hpp>
extern "C"
{
#include <lauxlib.h>
#include <lua.h>
}
#include <Mod/CppUserModBase.hpp>
#include <UE4SSProgram.hpp>
#include <Unreal/FField.hpp>
#include <Unreal/FProperty.hpp>
#include <Unreal/Property/FStructProperty.hpp>
#include <Unreal/FString.hpp>
#include <Unreal/Hooks.hpp>
#include <Unreal/UEngine.hpp>
#include <Unreal/UFunction.hpp>
#include <Unreal/Core/Containers/Array.hpp>
#include <Unreal/UObject.hpp>
#include <Unreal/UObjectGlobals.hpp>

#include "mt_client_api.h"

using namespace RC;
using namespace RC::Unreal;

namespace
{
    constexpr auto kModName = STR("MotorTownClientMods");
    constexpr auto kModVersion = STR("0.9.0");
    constexpr uint64_t kMaxQueueDepth = 512;

    // ── logging ──────────────────────────────────────────────────────────────
    // One prefix for every line so a grep on the player's UE4SS.log finds the
    // whole story: `grep MTClient UE4SS.log`.
    // Verbose tracing is opt-in (CMake option MT_CLIENT_VERBOSE_LOG, OFF by
    // default) and always compiled out of a release build: it is the only thing
    // that would otherwise add per-command formatting to the game thread.
#if defined(MT_CLIENT_VERBOSE_LOG) && MT_CLIENT_VERBOSE_LOG
#define MTC_V(fmt, ...) Output::send<LogLevel::Verbose>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)
#else
#define MTC_V(...) ((void)0)
#endif
#define MTC_N(fmt, ...) Output::send<LogLevel::Normal>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)
#define MTC_W(fmt, ...) Output::send<LogLevel::Warning>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)
#define MTC_E(fmt, ...) Output::send<LogLevel::Error>(STR("[MTClient] " fmt "\n") __VA_OPT__(, ) __VA_ARGS__)

    // ── shared state (all of it guarded; see the threading rules below) ──────
    //
    //  queue      : producer = overlay UI thread(s) via HostEnqueue
    //               consumer = game thread inside the tick callback
    //  snapshot   : producer = game thread after each drain
    //               consumer = overlay UI thread(s) via HostReadState
    //  want flags : producer = overlay UI thread(s) via HostSetFlags
    //               consumer = game thread (applied once per change)
    //
    // No lock is ever held while calling into the engine: the drain swaps the
    // vector out, releases the mutex, and only then runs the commands.
    std::mutex g_queue_mutex;
    std::vector<mt_cmd> g_queue;
    std::atomic<bool> g_has_work{false};

    std::mutex g_state_mutex;
    mt_state g_state{};
    // Set by any setter, cleared by the tick that publishes the new snapshot.
    std::atomic<bool> g_state_dirty{false};
    // Cleared until Lua pushes the identity (MTClient.SetIdentity owns it), so the snapshot carries
    // the name and guid within a frame of the player state existing.
    // Lua state that owns __MTCommandDispatch (phase 3). Cleared in on_lua_stop
    // so a hot reload cannot leave the tick calling into a dead state.
    std::atomic<lua_State*> g_lua_state{nullptr};

    std::atomic<uint32_t> g_want_flags{0};
    // Phase 5: the aim trace is driven by the tick, not by the pipe poll.
    constexpr auto kAimSampleInterval = std::chrono::milliseconds(100);
    std::chrono::steady_clock::time_point g_last_aim_sample{};
    std::atomic<uint32_t> g_sample_seq{0};
    // Last settings values that were logged, so publish_state does not repeat
    // itself for every aim sample.
    char g_logged_settings[32]{};
    double g_logged_strength{-1.0};
    double g_logged_speed{-1.0};
    std::string g_logged_aim_class;
    double g_logged_aim_distance{1e9};
    double g_logged_aim_mass{1e9};
    std::atomic<uint32_t> g_applied_flags{0};

    std::atomic<uint32_t> g_cmd_seq{0};
    std::atomic<uint64_t> g_ticks{0};
    std::atomic<uint64_t> g_commands_run{0};
    std::atomic<uint64_t> g_commands_failed{0};
    std::atomic<bool> g_overlay_attached{false};
    std::atomic<bool> g_tick_registered{false};

    Hook::GlobalCallbackId g_tick_callback_id = Hook::ERROR_ID;
    HMODULE g_overlay_module = nullptr;
    mt_overlay_open_url_fn g_overlay_open_url = nullptr;

    // Defined next to the state snapshot, declared here so run_command and the
    // tick can use them without depending on definition order.
    auto set_setting(std::string_view name, bool numeric, std::string_view string_value, double number_value) -> bool;
    auto publish_state() -> void;
    auto dispatch_to_lua(const mt_cmd& cmd) -> bool;

    // ── small helpers ────────────────────────────────────────────────────────
    // fmt cannot print a void* directly and fmt::ptr drags in a header this TU
    // does not otherwise need; a hex cast reads the same in a log.
    auto ptr_of(const void* p) -> uintptr_t { return reinterpret_cast<uintptr_t>(p); }

    auto copy_into(char* dst, size_t cap, const char* src) -> void
    {
        if (!dst || cap == 0) return;
        if (!src)
        {
            dst[0] = '\0';
            return;
        }
        std::strncpy(dst, src, cap - 1);
        dst[cap - 1] = '\0';
    }

    [[maybe_unused]] auto read_string_prop(UObject* obj, const TCHAR* name) -> std::wstring
    {
        if (!obj) return {};
        auto* prop = obj->GetPropertyByNameInChain(name);
        if (!prop) return {};
        auto* value = prop->ContainerPtrToValuePtr<FString>(obj);
        if (!value) return {};
        const auto& chars = value->GetCharArray();
        if (!chars.GetData() || chars.Num() <= 0) return {};
        return std::wstring(chars.GetData(), static_cast<size_t>(chars.Num() - 1));
    }

    auto read_object_prop(UObject* obj, const TCHAR* name) -> UObject*
    {
        if (!obj) return nullptr;
        auto* prop = static_cast<FObjectProperty*>(obj->GetPropertyByNameInChain(name));
        if (!prop) return nullptr;
        auto* slot = prop->ContainerPtrToValuePtr<UObject*>(obj);
        return slot ? *slot : nullptr;
    }

    auto class_name_of(UObject* obj) -> std::wstring
    {
        if (!obj) return {};
        auto* cls = obj->GetClassPrivate();
        return cls ? cls->GetFullName() : std::wstring{};
    }

    auto class_is(UObject* obj, const wchar_t* needle) -> bool
    {
        return obj && class_name_of(obj).find(needle) != std::wstring::npos;
    }

    // The local player's controller, reached by walking engine-owned pointers:
    //
    //   engine -> GameViewport -> World -> OwningGameInstance
    //          -> LocalPlayers[0] -> PlayerController
    //
    // Never by object search: UObjectGlobals::FindFirstOf walks the whole
    // GUObjectArray (~110 ms over 1.16M objects once a match is late in the
    // array) and this runs on the game thread for every command and every
    // cursor change. Five property reads, no scan, no caching: a reconnect or
    // map change invalidates the pointers and keeping one is how a mod crashes.
    auto resolve_local_pc(UEngine* engine) -> UObject*
    {
        if (!engine)
        {
            MTC_W("resolve_local_pc: no engine pointer on this tick");
            return nullptr;
        }

        UObject* viewport = read_object_prop(engine, STR("GameViewport"));
        if (!viewport)
        {
            MTC_W("resolve_local_pc: engine has no GameViewport yet");
            return nullptr;
        }

        UObject* world = read_object_prop(viewport, STR("World"));
        if (!world)
        {
            MTC_V("resolve_local_pc: viewport has no World yet");
            return nullptr;
        }

        UObject* game_instance = read_object_prop(world, STR("OwningGameInstance"));
        if (!game_instance)
        {
            MTC_V("resolve_local_pc: world has no OwningGameInstance yet");
            return nullptr;
        }

        auto* players_prop =
            static_cast<FArrayProperty*>(game_instance->GetPropertyByNameInChain(STR("LocalPlayers")));
        if (!players_prop)
        {
            MTC_W("resolve_local_pc: GameInstance has no LocalPlayers property");
            return nullptr;
        }
        auto* players = players_prop->ContainerPtrToValuePtr<TArray<UObject*>>(game_instance);
        if (!players || players->Num() <= 0)
        {
            MTC_V("resolve_local_pc: LocalPlayers is empty");
            return nullptr;
        }

        UObject* local_player = (*players)[0];
        if (!local_player)
        {
            MTC_V("resolve_local_pc: LocalPlayers[0] is null");
            return nullptr;
        }

        UObject* pc = read_object_prop(local_player, STR("PlayerController"));
        if (!pc)
        {
            MTC_V("resolve_local_pc: LocalPlayer has no PlayerController yet");
            return nullptr;
        }
        if (!class_is(pc, STR("MotorTownPlayerController")))
        {
            MTC_W("resolve_local_pc: controller is not a MotorTownPlayerController ({})",
                  class_name_of(pc));
            return nullptr;
        }

        MTC_V("resolve_local_pc: -> 0x{:x}", ptr_of(pc));
        return pc;
    }

    // ── game actions (game thread only) ──────────────────────────────────────
    //
    // /tp and emotes are chat commands, exactly as the Lua bridge sent them:
    // PC:ServerSendChat(text, 0). One RPC, no reflection beyond the lookup.
    auto send_chat_line(const std::string& text, UEngine* engine) -> bool
    {
        MTC_V("send_chat_line: '{}'", to_wstring(text));

        UObject* pc = resolve_local_pc(engine);
        if (!pc)
        {
            MTC_W("send_chat_line: no local player controller, dropping '{}'", to_wstring(text));
            return false;
        }

        UFunction* fn = pc->GetFunctionByNameInChain(STR("ServerSendChat"));
        if (!fn)
        {
            MTC_W("send_chat_line: ServerSendChat not found on {}", class_name_of(pc));
            return false;
        }

        // (FString Message, EMTChatCategory Category) — Category is 0 = normal
        // chat, the same value the Lua bridge passed. The struct keeps the
        // 8-byte alignment of FString and leaves the enum byte zeroed.
        struct ServerSendChatParams
        {
            FString Message;
            uint8_t Category;
            uint8_t pad[7];
        };

        alignas(16) ServerSendChatParams params{};
        params.Message = FString(to_wstring(text));
        params.Category = 0;

        MTC_V("send_chat_line: ProcessEvent ServerSendChat fn=0x{:x} len={}", ptr_of(fn), text.size());
        pc->ProcessEvent(fn, &params);
        MTC_V("send_chat_line: returned");
        return true;
    }

    // The game hides the cursor while driving; a menu needs it back.
    auto apply_cursor_visible(bool visible, UEngine* engine) -> void
    {
        UObject* pc = resolve_local_pc(engine);
        if (!pc)
        {
            MTC_V("apply_cursor_visible({}): no PC", visible);
            return;
        }
        auto* prop = static_cast<FBoolProperty*>(pc->GetPropertyByNameInChain(STR("bShowMouseCursor")));
        if (!prop)
        {
            MTC_W("apply_cursor_visible: bShowMouseCursor not found on {}", class_name_of(pc));
            return;
        }
        const bool before = prop->GetPropertyValueInContainer(pc);
        prop->SetPropertyValueInContainer(pc, visible);
        MTC_V("apply_cursor_visible: {} -> {} (was {})", visible, visible, before);
    }

    auto run_command(const mt_cmd& cmd, UEngine* engine) -> bool
    {
        switch (cmd.kind)
        {
        case MT_CMD_TELEPORT:
        {
            const std::string line = std::string("/tp ") + cmd.str;
            MTC_V("cmd #{} TELEPORT '{}'", cmd.seq, to_wstring(cmd.str));
            return send_chat_line(line, engine);
        }
        case MT_CMD_EMOTE:
            MTC_V("cmd #{} EMOTE '{}'", cmd.seq, to_wstring(cmd.str));
            return send_chat_line(cmd.str, engine);
        case MT_CMD_CHAT:
#ifdef MT_CLIENT_ADMIN
            MTC_V("cmd #{} CHAT '{}'", cmd.seq, to_wstring(cmd.str));
            return send_chat_line(cmd.str, engine);
#else
            MTC_W("cmd #{} CHAT rejected: player build", cmd.seq);
            return false;
#endif
        // The six settings are applied here and then handed to Lua as well:
        // the host owns the runtime value, and only Lua writes config.json, so
        // the same command has to reach both or the value stops persisting.
        case MT_CMD_SET_IMPULSE_MODE:
            MTC_V("cmd #{} SET_IMPULSE_MODE '{}'", cmd.seq, to_wstring(cmd.str));
            return set_setting("impulse_mode", false, cmd.str, 0.0) && dispatch_to_lua(cmd);
        case MT_CMD_SET_IMPULSE_STRENGTH:
            MTC_V("cmd #{} SET_IMPULSE_STRENGTH {}", cmd.seq, cmd.num);
            return set_setting("impulse_strength", true, {}, cmd.num) && dispatch_to_lua(cmd);
        case MT_CMD_SET_SPEED_KMH:
            MTC_V("cmd #{} SET_SPEED_KMH {}", cmd.seq, cmd.num);
            return set_setting("speed_kmh", true, {}, cmd.num) && dispatch_to_lua(cmd);
        case MT_CMD_SET_DIRECTION:
            MTC_V("cmd #{} SET_DIRECTION '{}'", cmd.seq, to_wstring(cmd.str));
            return set_setting("direction", false, cmd.str, 0.0) && dispatch_to_lua(cmd);
        case MT_CMD_SET_ORIGIN:
            MTC_V("cmd #{} SET_ORIGIN '{}'", cmd.seq, to_wstring(cmd.str));
            return set_setting("origin", false, cmd.str, 0.0) && dispatch_to_lua(cmd);
        case MT_CMD_SET_RIGHT_CLICK:
            MTC_V("cmd #{} SET_RIGHT_CLICK '{}'", cmd.seq, to_wstring(cmd.str));
            return set_setting("right_click", false, cmd.str, 0.0) && dispatch_to_lua(cmd);
        default:
        {
            // No C++ body: run it in Lua on this tick. Kinds that neither side
            // implements are logged rather than silently dropped.
            if (dispatch_to_lua(cmd))
            {
                MTC_V("cmd #{} kind {} dispatched to Lua", cmd.seq, cmd.kind);
                return true;
            }
            MTC_W("cmd #{} kind {} has no C++ or Lua handler", cmd.seq, cmd.kind);
            return false;
        }
        }
    }

    // ── host API (any thread) ────────────────────────────────────────────────
    auto host_enqueue(const mt_cmd* cmd) -> int
    {
        if (!cmd) return -1;
        if (cmd->kind == 0 || cmd->kind > MT_CMD_LUA_EVENT) return -1;

        mt_cmd copy = *cmd;
        copy.str[sizeof(copy.str) - 1] = '\0';
        copy.seq = ++g_cmd_seq;

        {
            std::lock_guard<std::mutex> lock(g_queue_mutex);
            if (g_queue.size() >= kMaxQueueDepth)
            {
                MTC_W("host_enqueue: queue full ({}), dropping kind {}", g_queue.size(), copy.kind);
                return -1;
            }
            g_queue.push_back(copy);
        }
        g_has_work.store(true, std::memory_order_release);

        // Never log the payload of MT_CMD_LUA_EVENT: its URL carries #token=.
        if (copy.kind == MT_CMD_LUA_EVENT)
        {
            MTC_V("host_enqueue: #{} kind {} (payload suppressed)", copy.seq, copy.kind);
        }
        else if (copy.kind == MT_CMD_TELEPORT || copy.kind == MT_CMD_EMOTE || copy.kind == MT_CMD_CHAT)
        {
            MTC_V("host_enqueue: #{} kind {} '{}'", copy.seq, copy.kind, to_wstring(copy.str));
        }
        else
        {
            MTC_V("host_enqueue: #{} kind {} num {}", copy.seq, copy.kind, copy.num);
        }
        return 0;
    }

    auto host_read_state(mt_state* out) -> void
    {
        if (!out) return;
        std::lock_guard<std::mutex> lock(g_state_mutex);
        *out = g_state;
    }

    auto host_set_flags(uint32_t flags) -> void
    {
        const uint32_t before = g_want_flags.exchange(flags, std::memory_order_acq_rel);
        if (before != flags)
        {
            MTC_V("host_set_flags: 0x{:x} -> 0x{:x}", before, flags);
        }
    }

    MtHostApi g_host_api{
        MT_API_VERSION,
        static_cast<uint32_t>(sizeof(mt_state)),
        static_cast<uint32_t>(sizeof(mt_cmd)),
        0,
        &host_enqueue,
        &host_read_state,
        &host_set_flags,
    };

    // ── game thread ──────────────────────────────────────────────────────────
    auto drain_once(UEngine* engine) -> void
    {
        std::vector<mt_cmd> batch;
        {
            std::lock_guard<std::mutex> lock(g_queue_mutex);
            batch.swap(g_queue);
            // A producer may have pushed while we held the lock only after the
            // swap; the flag is re-set by that producer, so clearing here is safe.
            g_has_work.store(false, std::memory_order_release);
        }
        if (batch.empty()) return;

        MTC_V("drain: {} command(s) on tick {}", batch.size(), g_ticks.load());

        for (const auto& cmd : batch)
        {
            try
            {
                if (run_command(cmd, engine))
                {
                    g_commands_run.fetch_add(1);
                }
                else
                {
                    g_commands_failed.fetch_add(1);
                }
            }
            catch (const std::exception& e)
            {
                g_commands_failed.fetch_add(1);
                MTC_E("drain: cmd #{} kind {} threw: {}", cmd.seq, cmd.kind, to_wstring(e.what()));
            }
            catch (...)
            {
                g_commands_failed.fetch_add(1);
                MTC_E("drain: cmd #{} kind {} threw a non-std exception", cmd.seq, cmd.kind);
            }
        }
    }

    auto apply_want_flags(UEngine* engine) -> void
    {
        const uint32_t want = g_want_flags.load(std::memory_order_acquire);
        const uint32_t prev = g_applied_flags.load(std::memory_order_relaxed);
        if (want == prev) return;

        g_applied_flags.store(want, std::memory_order_relaxed);
        MTC_V("apply_want_flags: 0x{:x} (visible={} aim={})", want, (want & MT_WANT_VISIBLE) != 0, (want & MT_WANT_AIM) != 0);

        // bShowMouseCursor only when the visible bit actually changed, so a
        // panel that stays open does not re-resolve the controller every frame.
        if ((want & MT_WANT_VISIBLE) != 0)
        {
            apply_cursor_visible(true, engine);
        }
        else
        {
            apply_cursor_visible(false, engine);
            // Falling edge of the visible bit only: this function also runs when
            // the aim bit changes with the overlay hidden, and that is not a
            // "menu closed" event. Lua flushes pending config.json writes here so
            // a slider change made just before closing (or quitting) survives.
            if ((prev & MT_WANT_VISIBLE) != 0)
            {
                mt_cmd closed{};
                closed.kind = MT_CMD_MENU_CLOSED;
                dispatch_to_lua(closed);
            }
        }

        // MT_WANT_AIM drives the 100 ms aim trace in phase 2b.
    }

    auto on_engine_tick(Hook::TCallbackIterationData<void>&, UEngine* engine, float, bool) -> void
    {
        // Idle cost: one atomic load for the queue, one for the dirty flag. The
        // pipe is only used by RaceCam now; identity, the aim sample and the
        // settings all arrive through the Lua side of this table.
        g_ticks.fetch_add(1, std::memory_order_relaxed);
        if (g_has_work.load(std::memory_order_acquire))
        {
            drain_once(engine);
        }
        apply_want_flags(engine);
        // The aim sample is no longer a side effect of a pipe poll: while the
        // overlay asks for it (a menu is open or the meter is pinned) the Lua
        // trace is requested here, on the tick, and nothing samples otherwise.
        if ((g_want_flags.load(std::memory_order_acquire) & MT_WANT_AIM) != 0)
        {
            const auto now = std::chrono::steady_clock::now();
            if (now - g_last_aim_sample >= kAimSampleInterval)
            {
                g_last_aim_sample = now;
                mt_cmd sample{};
                sample.kind = MT_CMD_SAMPLE_AIM;
                sample.seq = ++g_sample_seq;
                dispatch_to_lua(sample);
            }
        }
        // Bumps seq only when a setter ran, so the overlay can tell a fresh
        // snapshot from a repeat without diffing every field.
        publish_state();
    }

    auto register_tick_callback() -> void
    {
        if (g_tick_registered.exchange(true)) return;

        MTC_V("register_tick_callback: registering engine tick pre-callback");

        Hook::FCallbackOptions options{};
        options.bOnce = false;
        options.bReadonly = true;
        options.OwnerModName = kModName;
        options.HookName = STR("ClientCommandDrain");

        g_tick_callback_id = Hook::RegisterEngineTickPreCallback(&on_engine_tick, options);
        if (g_tick_callback_id == Hook::ERROR_ID)
        {
            g_tick_registered.store(false);
            MTC_E("register_tick_callback: FAILED (ERROR_ID) — the direct command path is dead, "
                  "the overlay falls back to the Lua pipe");
            return;
        }
        MTC_N("engine tick hook registered, callback id {}", g_tick_callback_id);
    }

    // ── overlay loading ──────────────────────────────────────────────────────
    auto load_overlay() -> bool
    {
        // Every UE4SS C++ mod is called main.dll, so the overlay cannot find us
        // by module name: the host loads the overlay and hands it the table.
        std::wstring path{UE4SSProgram::get_program().get_mods_directory()};
        path += STR("/MotorTownClientMod/overlay/mt_overlay.dll");
        MTC_V("load_overlay: path '{}'", path);

        g_overlay_module = LoadLibraryW(path.c_str());
        if (!g_overlay_module)
        {
            const DWORD err = GetLastError();
            MTC_W("load_overlay: LoadLibraryW failed (error {}), overlay stays Lua-driven", err);
            return false;
        }
        MTC_V("load_overlay: module 0x{:x}", ptr_of(g_overlay_module));

        auto attach = reinterpret_cast<mt_overlay_attach_fn>(
            GetProcAddress(g_overlay_module, "mt_overlay_attach"));
        if (!attach)
        {
            MTC_E("load_overlay: mt_overlay.dll has no mt_overlay_attach export (stale DLL?)");
            // Deliberately NOT unloaded: DllMain already ran, which starts the
            // pipe server thread and installs the DXGI Present hook. Freeing the
            // module now leaves that hook pointing at unmapped code, and the next
            // Present crashes the game. Windows also hands Lua's package.loadlib
            // the module that is already loaded without a second DllMain, so
            // keeping it costs nothing.
            return false;
        }
        g_overlay_open_url = reinterpret_cast<mt_overlay_open_url_fn>(
            GetProcAddress(g_overlay_module, "mt_overlay_open_url"));
        MTC_V("load_overlay: exports resolved (open_url={})",
              g_overlay_open_url ? STR("yes") : STR("no"));

        const uint32_t dll_version = attach(&g_host_api);
        if (dll_version == 0)
        {
            // 0 is the overlay's refusal, whatever the reason (null table, API
            // version, struct size). Printing a version comparison here said
            // "dll 0 != host 2", which reads like a mismatch of two versions.
            MTC_E("load_overlay: overlay refused the host table, staying on the pipe path");
            return false;
        }
        MTC_V("load_overlay: mt_overlay_attach returned api_version {}", dll_version);
        if (dll_version != MT_API_VERSION)
        {
            MTC_E("load_overlay: API mismatch (dll {} != host {}), not using the direct path",
                  dll_version, MT_API_VERSION);
            // Same reason as above: the hooks are live, so the module stays.
            return false;
        }

        g_overlay_attached.store(true);
        MTC_N("overlay attached (api {}), direct command path active", dll_version);
        return true;
    }

    // ── settings (phase 2) ───────────────────────────────────────────────────
    // The six impulse settings are owned here at runtime, so the panel, the
    // keybinds and any Lua reader see one value, and the overlay reads it from
    // this snapshot instead of a pipe reply that predates the click (that stale
    // reply is what made a mode change snap back for one poll).
    //
    // config.json stays the persistence layer and is written ONLY by Lua's
    // ModConfig: exactly one writer of that file survives. Lua pushes every
    // persisted value here at load and after each write, so the two cannot
    // drift; if Lua never loads, the defaults below apply.
    constexpr double kStrengthMin = 1000.0;
    constexpr double kStrengthMax = 1000000000.0;
    constexpr double kSpeedMinKmh = 1.0;
    constexpr double kSpeedMaxKmh = 1000.0;

    auto one_of(std::string_view value, std::initializer_list<std::string_view> allowed) -> bool
    {
        for (const auto& candidate : allowed)
        {
            if (value == candidate) return true;
        }
        return false;
    }

    // Both of these assume g_state_mutex is held.
    auto apply_string_setting(std::string_view name, std::string_view value) -> bool
    {
        std::string folded(value);
        for (auto& c : folded) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));

        char* dst = nullptr;
        size_t dst_len = 0;
        if (name == "impulse_mode")
        {
            if (!one_of(folded, {"raw", "speed"})) return false;
            dst = g_state.impulse_mode;
            dst_len = sizeof(g_state.impulse_mode);
        }
        else if (name == "direction")
        {
            if (!one_of(folded, {"angled", "ray", "up"})) return false;
            dst = g_state.direction;
            dst_len = sizeof(g_state.direction);
        }
        else if (name == "origin")
        {
            if (!one_of(folded, {"impact", "com"})) return false;
            dst = g_state.origin;
            dst_len = sizeof(g_state.origin);
        }
        else if (name == "right_click")
        {
            if (!one_of(folded, {"despawn", "trunk", "engine"})) return false;
            dst = g_state.right_click;
            dst_len = sizeof(g_state.right_click);
        }
        else
        {
            return false;
        }

        copy_into(dst, dst_len, folded.c_str());
        return true;
    }

    auto apply_number_setting(std::string_view name, double value) -> bool
    {
        if (!std::isfinite(value)) return false;

        if (name == "impulse_strength")
        {
            // Same rounding and clamp as Shortcuts.ClampImpulse so a value set
            // from the panel and the same value set by a keybind agree.
            double v = std::floor(value + 0.5);
            v = std::clamp(v, kStrengthMin, kStrengthMax);
            g_state.impulse_strength = v;
            return true;
        }
        if (name == "speed_kmh")
        {
            double v = std::floor(value * 10.0 + 0.5) / 10.0;
            v = std::clamp(v, kSpeedMinKmh, kSpeedMaxKmh);
            g_state.speed_kmh = v;
            return true;
        }
        return false;
    }

    auto set_setting(std::string_view name, bool numeric, std::string_view string_value, double number_value) -> bool
    {
        std::lock_guard<std::mutex> lock(g_state_mutex);
        const bool ok = numeric ? apply_number_setting(name, number_value)
                                : apply_string_setting(name, string_value);
        if (ok) g_state_dirty.store(true, std::memory_order_release);
        return ok;
    }

    // ── Lua command dispatch (phase 3) ───────────────────────────────────────
    // Any command kind without a C++ body runs in Lua on this same game-thread
    // tick, through a global the bridge installs. That keeps the proven action
    // bodies (line trace, class checks, RPC params) where they are — and still
    // takes the pipe round trip off the overlay's button path, which is what
    // the phase was for. Same pattern as the server's LuaHttpServer dispatch.
    auto dispatch_to_lua(const mt_cmd& cmd) -> bool
    {
        lua_State* state = g_lua_state.load(std::memory_order_acquire);
        if (!state) return false;

        lua_getglobal(state, "__MTCommandDispatch");
        if (!lua_isfunction(state, -1))
        {
            lua_pop(state, 1);
            MTC_W("dispatch: __MTCommandDispatch is not a function (kind {})", cmd.kind);
            return false;
        }

        lua_pushinteger(state, static_cast<lua_Integer>(cmd.kind));
        lua_pushlstring(state, cmd.str, std::strlen(cmd.str));
        lua_pushnumber(state, static_cast<lua_Number>(cmd.num));

        if (lua_pcall(state, 3, 0, 0) != LUA_OK)
        {
            const char* error = lua_tostring(state, -1);
            MTC_E("dispatch: Lua error for kind {}: {}", cmd.kind,
                  to_wstring(error ? error : "unknown"));
            lua_pop(state, 1);
            return false;
        }
        return true;
    }

    // ── aim sample (phase 2b) ────────────────────────────────────────────────
    // The line trace itself stays in Lua: UEPseudo ships FHitResult as an empty
    // struct, so reading the actor out of a C++ trace would mean hand-coding
    // the engine's FHitResult layout and re-deriving it per game patch. Lua
    // already gets a validated table (behind pcall) and pushes the three values
    // here, which is the part the overlay actually needs to stop reading them
    // from a pipe reply.
    //
    // has_aimed_distance doubles as "a sample exists": distance < 0 means the
    // trace hit nothing, so Rust clears the meter instead of freezing it.
    auto set_aim_sample(std::string_view class_name, double distance_m, double mass_kg) -> void
    {
        std::lock_guard<std::mutex> lock(g_state_mutex);
        if (class_name.empty() || !(distance_m >= 0.0))
        {
            g_state.aimed_class[0] = '\0';
            g_state.aimed_distance_m = -1.0;
            g_state.has_aimed_distance = 1;
            g_state.aimed_mass_kg = 0.0;
            g_state.has_aimed_mass = 0;
        }
        else
        {
            copy_into(g_state.aimed_class, sizeof(g_state.aimed_class), std::string(class_name).c_str());
            g_state.aimed_distance_m = distance_m;
            g_state.has_aimed_distance = 1;
            if (std::isfinite(mass_kg) && mass_kg > 0.0)
            {
                g_state.aimed_mass_kg = mass_kg;
                g_state.has_aimed_mass = 1;
            }
            else
            {
                g_state.aimed_mass_kg = 0.0;
                g_state.has_aimed_mass = 0;
            }
        }
        g_state_dirty.store(true, std::memory_order_release);
    }

    // ── pipe-replacement state (phase 5 prep) ────────────────────────────────
    // These three are the last things only the pipe reply carried: the RaceCam
    // status blob, the teleport point list and Lua→overlay events. Pushing them
    // through the snapshot means deleting the pipe becomes a deletion, not a
    // redesign.
    auto set_racecam_status(std::string_view json) -> void
    {
        std::lock_guard<std::mutex> lock(g_state_mutex);
        copy_into(g_state.racecam_status, sizeof(g_state.racecam_status), std::string(json).c_str());
        g_state.racecam_armed = json.empty() ? 0 : 1;
        g_state_dirty.store(true, std::memory_order_release);
    }

    auto set_teleport_points(std::string_view joined) -> void
    {
        std::lock_guard<std::mutex> lock(g_state_mutex);
        copy_into(g_state.teleport_points, sizeof(g_state.teleport_points), std::string(joined).c_str());
        g_state_dirty.store(true, std::memory_order_release);
    }

    // One line per event, "<seq>\t<kind>\t<payload>". The overlay remembers the
    // last seq it consumed, so a lost event is impossible inside the buffer and
    // an overflow is loud rather than silent.
    auto push_event(std::string_view kind, std::string_view payload) -> bool
    {
        std::lock_guard<std::mutex> lock(g_state_mutex);
        const uint32_t next_seq = g_state.events_seq + 1;
        char line[256]{};
        std::snprintf(line, sizeof(line), "%u\t%.*s\t%.*s",
                      next_seq,
                      static_cast<int>(kind.size()), kind.data(),
                      static_cast<int>(payload.size()), payload.data());

        std::string buffer(line);
        buffer.push_back('\n');
        const size_t used = std::strlen(g_state.events);
        const size_t capacity = sizeof(g_state.events) - 1;
        if (used + buffer.size() > capacity)
        {
            // Clear and keep the new event: the alternative is dropping from the
            // front, which would need a memmove per event. Losing unread events at
            // 512 bytes means the overlay is not draining at all, which is a bug
            // worth the warning either way (this comment used to claim the oldest
            // were dropped, which was not what the code did).
            MTC_W("push_event: buffer full at {} bytes, dropping {} unread event(s)",
                  used, g_state.events_seq);
            g_state.events[0] = '\0';
        }
        std::strncat(g_state.events, buffer.c_str(), sizeof(g_state.events) - std::strlen(g_state.events) - 1);
        g_state.events_seq = next_seq;
        g_state_dirty.store(true, std::memory_order_release);
        return true;
    }

    // ── state snapshot ───────────────────────────────────────────────────────
    auto publish_state() -> void
    {
        // Bumping seq is the only work when nothing changed: the overlay polls
        // read_state, so an unchanged snapshot must stay cheap.
        if (!g_state_dirty.exchange(false, std::memory_order_acq_rel)) return;

        std::lock_guard<std::mutex> lock(g_state_mutex);
        g_state.seq += 1;
        // Only a settings change is worth a line: the aim sample marks the state
        // dirty ten times a second, and logging those buried the log in
        // "publish_state: seq N" with nothing in it.
        if (std::strncmp(g_logged_settings, g_state.impulse_mode, sizeof(g_logged_settings)) != 0
            || g_logged_strength != g_state.impulse_strength
            || g_logged_speed != g_state.speed_kmh)
        {
            copy_into(g_logged_settings, sizeof(g_logged_settings), g_state.impulse_mode);
            g_logged_strength = g_state.impulse_strength;
            g_logged_speed = g_state.speed_kmh;
            MTC_V("publish_state: seq {} settings '{}' {:.1f} {:.1f} '{}' '{}' '{}'",
                  g_state.seq,
                  to_wstring(g_state.impulse_mode),
                  g_state.impulse_strength,
                  g_state.speed_kmh,
                  to_wstring(g_state.direction),
                  to_wstring(g_state.origin),
                  to_wstring(g_state.right_click));
        }
    }
} // namespace

// ── the mod ──────────────────────────────────────────────────────────────────
class MotorTownClientMods : public CppUserModBase
{
public:
    MotorTownClientMods() : CppUserModBase()
    {
        ModName = kModName;
        ModVersion = kModVersion;
        ModDescription = STR("In-process host for the MotorTownClientMod egui overlay");
        ModAuthors = STR("ASEAN Motor Club");

        MTC_N("{} v{} constructed", kModName, kModVersion);
    }

    ~MotorTownClientMods() override
    {
        MTC_N("~MotorTownClientMods: shutting down");
        if (g_tick_registered.exchange(false) && g_tick_callback_id != Hook::ERROR_ID)
        {
            Hook::UnregisterCallback(g_tick_callback_id);
            MTC_V("~MotorTownClientMods: tick callback {} unregistered", g_tick_callback_id);
            g_tick_callback_id = Hook::ERROR_ID;
        }
    }

    auto on_unreal_init() -> void override
    {
        // Deliberately no Output::DefaultTargets::set_default_log_level here:
        // that is a process-wide switch and would turn on verbose output for
        // every other UE4SS mod (and its file writes) in player builds too.
        // Verbose lines of this mod exist only when it was compiled with
        // MT_CLIENT_VERBOSE_LOG.
#ifdef MT_CLIENT_VERBOSE_LOG
        MTC_V("verbose tracing compiled in (MT_CLIENT_VERBOSE_LOG)");
#endif
        MTC_N("on_unreal_init: registering tick hook");
        register_tick_callback();

        MTC_N("on_unreal_init: loading overlay");
        const bool attached = load_overlay();
        if (!attached)
        {
            MTC_W("on_unreal_init: overlay not attached; Lua keeps the pipe path");
        }
        MTC_V("on_unreal_init: done (attached={})", attached);
    }

    auto on_lua_stop(StringViewType mod_name,
                     LuaMadeSimple::Lua& lua,
                     LuaMadeSimple::Lua& main_lua,
                     LuaMadeSimple::Lua& async_lua,
                     LuaMadeSimple::Lua* hook_lua) -> void override
    {
        (void)lua;
        (void)main_lua;
        (void)async_lua;
        (void)hook_lua;
        if (mod_name != STR("MotorTownClientMod")) return;

        // The state is about to be torn down: any further tick must not call
        // into it, and a hot reload re-registers through on_lua_start.
        g_lua_state.store(nullptr, std::memory_order_release);
        MTC_V("on_lua_stop: Lua dispatch disconnected (hot reload or shutdown)");
    }

    auto on_lua_start(StringViewType mod_name,
                      LuaMadeSimple::Lua& lua,
                      LuaMadeSimple::Lua& main_lua,
                      LuaMadeSimple::Lua& async_lua,
                      LuaMadeSimple::Lua* hook_lua) -> void override
    {
        (void)main_lua;
        (void)async_lua;
        (void)hook_lua;

        // Register into the MOD's own state (`lua`), which is where the mod's
        // scripts execute. `main_lua` is UE4SS's shared state: a table placed
        // there is invisible to OverlayBridge.lua, so every `type(MTClient)`
        // guard falls through and the bridge quietly reloads the overlay DLL
        // the host already mapped.
        // No static latch, because a hot reload creates a fresh Lua state and
        // a one-shot registration would leave it without MTClient — the bridge
        // then silently falls back to the pipe.
        if (mod_name != STR("MotorTownClientMod"))
        {
            MTC_V("on_lua_start: mod '{}' is not MotorTownClientMod, skipping", mod_name);
            return;
        }

        MTC_V("on_lua_start: mod '{}', registering MTClient", mod_name);
        g_lua_state.store(lua.get_lua_state(), std::memory_order_release);

        auto table = lua.prepare_new_table();
        // A LuaMadeSimple table defaults to m_has_userdata = true, which pushes
        // functions as LuaFunctionType::Local: UE4SS then requires a userdata
        // `self` as argument #1 and raises "A function requiring userdata as
        // param #1 was called without userdata" on every plain call. MTClient
        // is a namespace, not an object, so opt out.
        table.set_has_userdata(false);
        table.add_pair("OverlayActive", [](const LuaMadeSimple::Lua& state) -> int {
            const bool active = g_overlay_attached.load();
            state.set_bool(active);
            return 1;
        });
        table.add_pair("OverlayLoaded", [](const LuaMadeSimple::Lua& state) -> int {
            // The module is mapped, whether or not it accepted our table. Lua's
            // M.Load uses this to skip a redundant package.loadlib.
            state.set_bool(g_overlay_module != nullptr);
            return 1;
        });
        table.add_pair("WantsVisible", [](const LuaMadeSimple::Lua& state) -> int {
            // The overlay raises MT_WANT_VISIBLE while a panel is open; reading
            // the flag here means Lua no longer needs a pipe round trip to learn
            // its own visibility.
            state.set_bool((g_want_flags.load(std::memory_order_acquire) & MT_WANT_VISIBLE) != 0);
            return 1;
        });
        table.add_pair("SetIdentity", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.SetIdentity(name, guid) — name/guid stay Lua's to read
            // (a C++ read of them crashed), but the overlay reads them here.
            // Both are read in reverse: get_string removes what it reads.
            const std::string guid(state.is_string(2) ? std::string(state.get_string(2)) : std::string());
            const std::string name(state.is_string(1) ? std::string(state.get_string(1)) : std::string());
            std::lock_guard<std::mutex> lock(g_state_mutex);
            bool changed = false;
            // Compare before writing: this is called every 5 s, and bumping seq
            // unconditionally makes the overlay re-read an identical snapshot.
            if (!name.empty() && std::strncmp(g_state.self_name, name.c_str(), sizeof(g_state.self_name) - 1) != 0)
            { copy_into(g_state.self_name, sizeof(g_state.self_name), name.c_str()); changed = true; }
            if (!guid.empty() && std::strncmp(g_state.self_guid, guid.c_str(), sizeof(g_state.self_guid) - 1) != 0)
            { copy_into(g_state.self_guid, sizeof(g_state.self_guid), guid.c_str()); changed = true; }
            if (changed) g_state_dirty.store(true, std::memory_order_release);
            state.set_bool(changed);
            return 1;
        });
        table.add_pair("SetApiUrl", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.SetApiUrl(url) — config.json stays Lua's, the value does not.
            const std::string url(state.is_string(1) ? std::string(state.get_string(1)) : std::string());
            std::lock_guard<std::mutex> lock(g_state_mutex);
            const bool changed = std::strncmp(g_state.api_url, url.c_str(), sizeof(g_state.api_url) - 1) != 0;
            if (changed)
            {
                copy_into(g_state.api_url, sizeof(g_state.api_url), url.c_str());
                g_state_dirty.store(true, std::memory_order_release);
            }
            state.set_bool(changed);
            return 1;
        });
        table.add_pair("ApiVersion", [](const LuaMadeSimple::Lua& state) -> int {
            state.set_integer(static_cast<int64_t>(MT_API_VERSION));
            return 1;
        });
        table.add_pair("HostApiVersion", [](const LuaMadeSimple::Lua& state) -> int {
            state.set_integer(static_cast<int64_t>(g_host_api.api_version));
            return 1;
        });
        table.add_pair("GetSetting", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.GetSetting(name) -> string | number | nil
            if (state.get_stack_size() < 1)
            {
                state.throw_error("MTClient.GetSetting(name)");
                return 0;
            }
            const std::string name(state.get_string(1));
            std::lock_guard<std::mutex> lock(g_state_mutex);
            if (name == "impulse_strength")
            {
                state.set_number(g_state.impulse_strength);
                return 1;
            }
            if (name == "speed_kmh")
            {
                state.set_number(g_state.speed_kmh);
                return 1;
            }
            if (name == "impulse_mode")
            {
                state.set_string(g_state.impulse_mode);
                return 1;
            }
            if (name == "direction")
            {
                state.set_string(g_state.direction);
                return 1;
            }
            if (name == "origin")
            {
                state.set_string(g_state.origin);
                return 1;
            }
            if (name == "right_click")
            {
                state.set_string(g_state.right_click);
                return 1;
            }
            state.set_nil();
            return 1;
        });
        table.add_pair("SetSetting", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.SetSetting(name, value) -> boolean
            // Validates and clamps; it does NOT write config.json — Shortcuts
            // owns that write so the file keeps a single writer.
            if (state.get_stack_size() < 2)
            {
                state.throw_error("MTClient.SetSetting(name, value)");
                return 0;
            }
            // LuaMadeSimple's get_string/get_number REMOVE the stack slot they
            // read, so arguments are read highest index first. Reading the name
            // first shifted the value down and every call looked like it had no
            // value at all, which left the host unseeded and the panel blank.
            const bool is_num = state.is_number(2);
            const bool is_str = state.is_string(2);
            std::string name;
            bool ok = false;
            if (is_num)
            {
                const double value = state.get_number(2);
                name = state.get_string(1);
                ok = set_setting(name, true, {}, value);
                MTC_V("MTClient.SetSetting('{}', {:.3f}) -> {}", to_wstring(name), value, ok);
            }
            else if (is_str)
            {
                const std::string value(state.get_string(2));
                name = state.get_string(1);
                ok = set_setting(name, false, value, 0.0);
                MTC_V("MTClient.SetSetting('{}', '{}') -> {}", to_wstring(name), to_wstring(value), ok);
            }
            else
            {
                name = state.get_string(1);
                MTC_W("MTClient.SetSetting('{}'): value must be a string or a number", to_wstring(name));
            }
            state.set_bool(ok);
            return 1;
        });

        table.add_pair("SetRaceCamStatus", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.SetRaceCamStatus(json) — "" clears it.
            if (state.get_stack_size() < 1)
            {
                state.throw_error("MTClient.SetRaceCamStatus(json)");
                return 0;
            }
            set_racecam_status(state.is_string(1) ? std::string(state.get_string(1)) : std::string());
            return 0;
        });
        table.add_pair("SetTeleportPoints", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.SetTeleportPoints({"A","B",…}) — joined with newlines.
            if (state.get_stack_size() < 1 || !state.is_table(1))
            {
                state.throw_error("MTClient.SetTeleportPoints(names)");
                return 0;
            }
            // No table helpers on LuaMadeSimple: walk it with the raw API, which
            // is what the module already includes for the dispatch calls.
            lua_State* raw = state.get_lua_state();
            const int count = static_cast<int>(lua_rawlen(raw, 1));
            std::string joined;
            for (int index = 1; index <= count; ++index)
            {
                lua_rawgeti(raw, 1, index);
                if (const char* item = lua_tostring(raw, -1))
                {
                    if (!joined.empty()) joined.push_back('\n');
                    joined.append(item);
                }
                lua_pop(raw, 1);
            }
            set_teleport_points(joined);
            MTC_V("SetTeleportPoints: {} name(s)", count);
            return 0;
        });
        table.add_pair("PushEvent", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.PushEvent(kind, payload)
            if (state.get_stack_size() < 1)
            {
                state.throw_error("MTClient.PushEvent(kind, payload)");
                return 0;
            }
            // Reverse order for the same reason as everywhere else here.
            const std::string payload(state.is_string(2) ? std::string(state.get_string(2)) : std::string());
            const std::string kind(state.is_string(1) ? std::string(state.get_string(1)) : std::string());
            state.set_bool(push_event(kind, payload));
            return 1;
        });
        table.add_pair("SetAim", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.SetAim(className, distanceM, massKg) — massKg < 0 when the
            // aimed actor is not a vehicle. Clears the meter when className is ""
            // or the distance is negative (the trace hit nothing).
            if (state.get_stack_size() < 3)
            {
                state.throw_error("MTClient.SetAim(className, distanceM, massKg)");
                return 0;
            }
            // Highest index first: each get_* removes its slot.
            const double mass_kg = state.get_number(3);
            const double distance_m = state.get_number(2);
            const std::string class_name(state.get_string(1));
            set_aim_sample(class_name, distance_m, mass_kg);
            // Ten samples a second of the same empty trace is noise; log only
            // when the sample actually changes.
            if (class_name != g_logged_aim_class
                || std::abs(distance_m - g_logged_aim_distance) > 0.05
                || std::abs(mass_kg - g_logged_aim_mass) > 0.5)
            {
                g_logged_aim_class = class_name;
                g_logged_aim_distance = distance_m;
                g_logged_aim_mass = mass_kg;
                MTC_V("MTClient.SetAim('{}', {:.1f} m, {:.0f} kg)",
                      to_wstring(class_name), distance_m, mass_kg);
            }
            return 0;
        });
        table.add_pair("WantsAim", [](const LuaMadeSimple::Lua& state) -> int {
            // The overlay sets MT_WANT_AIM when a menu is open or a pinned Impulse
            // panel is on screen, which Lua cannot know on its own.
            const bool want = (g_want_flags.load(std::memory_order_acquire) & MT_WANT_AIM) != 0;
            state.set_bool(want);
            return 1;
        });
        table.add_pair("Enqueue", [](const LuaMadeSimple::Lua& state) -> int {
            // MTClient.Enqueue(kind, str, num) — for Lua code that wants the
            // direct path without going through the overlay.
            // Three arguments, no self: this checked for four while the table
            // still pushed userdata-bound functions, so it always threw.
            if (state.get_stack_size() < 3)
            {
                state.throw_error("MTClient.Enqueue(kind, str, num)");
                return 0;
            }
            mt_cmd cmd{};
            cmd.num = state.get_number(3);
            copy_into(cmd.str, sizeof(cmd.str), std::string(state.get_string(2)).c_str());
            cmd.kind = static_cast<uint32_t>(state.get_integer(1));
            const int rc = host_enqueue(&cmd);
            MTC_V("MTClient.Enqueue(kind={}) -> {}", cmd.kind, rc);
            state.set_bool(rc == 0);
            return 1;
        });
        table.add_pair("Stats", [](const LuaMadeSimple::Lua& state) -> int {
            auto out = state.prepare_new_table();
            out.add_pair("ticks", static_cast<long long>(g_ticks.load()));
            out.add_pair("commands_run", static_cast<long long>(g_commands_run.load()));
            out.add_pair("commands_failed", static_cast<long long>(g_commands_failed.load()));
            out.add_pair("queued", static_cast<int>(g_has_work.load() ? 1 : 0));
            out.make_global("MTClientStats");
            state.set_bool(true);
            return 1;
        });
        table.make_global("MTClient");

        MTC_N("MTClient table registered in the Lua globals");
    }

    auto on_update() -> void override
    {
        // Intentionally empty: everything happens in the tick callback. This
        // hook exists so the mod is visibly alive in a stack dump.
    }
};

// UE4SS C++ mod entry points.
extern "C"
{
    __declspec(dllexport) CppUserModBase* start_mod()
    {
        return new MotorTownClientMods();
    }

    __declspec(dllexport) void uninstall_mod(CppUserModBase* mod)
    {
        delete mod;
    }
}
